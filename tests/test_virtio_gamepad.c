/* SPDX-License-Identifier: GPL-2.0-or-later */
#include "virtio_input.h"

#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum {
    INPUT_BAR = 4,
    DEVICE_CONFIG = 0x2000,
    CFG_ID_NAME = 0x01,
    CFG_ID_DEVIDS = 0x03,
    CFG_EV_BITS = 0x11,
    CFG_ABS_INFO = 0x12,
    QUEUE_SIZE = 64,
    DESCRIPTORS = 0x000,
    AVAILABLE = 0x400,
    USED = 0x500,
    EVENT_BYTES = 0x800,
    DESCRIPTOR_WRITE = 2,
};

typedef struct InputEvent {
    uint16_t type, code;
    int32_t value;
} InputEvent;

typedef struct Descriptor {
    uint64_t address;
    uint32_t length;
    uint16_t flags, next;
} Descriptor;

_Static_assert(sizeof(InputEvent) == 8, "VirtIO input event layout");
_Static_assert(sizeof(Descriptor) == 16, "VirtIO descriptor layout");

static _Alignas(16) uint8_t ram[0x1000];
static unsigned interrupts;

void *hv_phys_ptr(HvMachine *machine, uint64_t address, uint64_t length) {
    (void)machine;
    return address <= sizeof ram && length <= sizeof ram - address ? ram + address : NULL;
}

void hv_machine_wake(HvMachine *machine) {
    (void)machine;
}

void hv_pci_init(HvPciDev *device, uint16_t vendor, uint16_t id, uint32_t class_rev,
                 uint16_t sub_vendor, uint16_t sub_id) {
    (void)device; (void)vendor; (void)id; (void)class_rev; (void)sub_vendor; (void)sub_id;
}

void hv_pci_add_bar(HvPciDev *device, int bar, uint64_t size, int is64) {
    (void)device; (void)bar; (void)size; (void)is64;
}

void hv_pci_set_intx(HvPciDev *device, int level) {
    (void)device;
    if (level) interrupts++;
}

int hv_pcie_attach(HvPcie *bus, HvPciDev *device) {
    (void)bus; (void)device;
    return 0;
}

static void register_write(HvVirtioInput *device, unsigned offset, uint64_t value, unsigned size) {
    HvPciDev *pci = &device->vio.pci;
    pci->bar_write(pci, INPUT_BAR, offset, value, size);
}

static uint64_t register_read(HvVirtioInput *device, unsigned offset, unsigned size) {
    HvPciDev *pci = &device->vio.pci;
    return pci->bar_read(pci, INPUT_BAR, offset, size);
}

static void setup_event_queue(HvVirtioInput *device) {
    memset(ram, 0, sizeof ram);
    interrupts = 0;
    register_write(device, 0x18, QUEUE_SIZE, 2);
    register_write(device, 0x20, DESCRIPTORS, 4);
    register_write(device, 0x28, AVAILABLE, 4);
    register_write(device, 0x30, USED, 4);
    register_write(device, 0x1c, 1, 2);
    register_write(device, 0x14, 15, 1);
}

static uint16_t used_index(void) {
    uint16_t index;
    memcpy(&index, ram + USED + 2, sizeof index);
    return index;
}

/* Supply exactly one buffer to exercise packets spanning polling calls. */
static int next_event(HvVirtioInput *device, InputEvent *event) {
    uint16_t before = used_index();
    uint16_t *available = (uint16_t *)(ram + AVAILABLE);
    unsigned slot = before % QUEUE_SIZE;
    if (available[1] == before) {
        Descriptor descriptor = {
            .address = EVENT_BYTES + slot * sizeof *event,
            .length = sizeof *event,
            .flags = DESCRIPTOR_WRITE,
        };
        memcpy(ram + DESCRIPTORS + slot * sizeof descriptor, &descriptor, sizeof descriptor);
        available[2 + slot] = (uint16_t)slot;
        available[1]++;
    }
    unsigned old_interrupts = interrupts;
    hv_virtio_input_poll(device);
    if (used_index() == before) {
        assert(interrupts == old_interrupts);
        return 0;
    }

    assert(used_index() == (uint16_t)(before + 1));
    assert(interrupts == old_interrupts + 1);
    uint32_t used[2];
    memcpy(used, ram + USED + 4 + slot * sizeof used, sizeof used);
    assert(used[0] == slot && used[1] == sizeof *event);
    memcpy(event, ram + EVENT_BYTES + slot * sizeof *event, sizeof *event);
    return 1;
}

static unsigned select_config(HvVirtioInput *device, uint8_t select, uint8_t subselect) {
    register_write(device, DEVICE_CONFIG, select | (unsigned)subselect << 8, 2);
    return (unsigned)register_read(device, DEVICE_CONFIG + 2, 1);
}

static int config_bit(HvVirtioInput *device, unsigned code, unsigned size) {
    if (code / 8 >= size)
        return 0;
    return (register_read(device, DEVICE_CONFIG + 8 + code / 8, 1) >> (code % 8)) & 1;
}

static const uint16_t buttons[] = {
    0x130, 0x131, 0x133, 0x134, 0x136, 0x137, 0x13a, 0x13b, 0x13c, 0x13d, 0x13e,
};

static const struct {
    uint16_t code;
    int32_t minimum, maximum;
} axes[] = {
    {0, -32767, 32767}, {1, -32767, 32767}, {3, -32767, 32767}, {4, -32767, 32767},
    {2, 0, 255}, {5, 0, 255}, {0x10, -1, 1}, {0x11, -1, 1},
};

#define COUNT(array) (sizeof(array) / sizeof((array)[0]))

static void check_config(HvVirtioInput *device) {
    static const char name[] = "Lintra Gamepad";
    assert(select_config(device, CFG_ID_NAME, 0) == sizeof name - 1);
    for (unsigned i = 0; i < sizeof name - 1; ++i)
        assert(register_read(device, DEVICE_CONFIG + 8 + i, 1) == (uint8_t)name[i]);
    assert(select_config(device, CFG_ID_DEVIDS, 0) == 8);
    assert(register_read(device, DEVICE_CONFIG + 8, 2) == 0x06); /* BUS_VIRTUAL */
    assert(register_read(device, DEVICE_CONFIG + 10, 2) == 0x0627);
    assert(register_read(device, DEVICE_CONFIG + 12, 2) == 5);
    assert(register_read(device, DEVICE_CONFIG + 14, 2) == 1);

    unsigned size = select_config(device, CFG_EV_BITS, HV_EV_KEY);
    for (unsigned i = 0; i < COUNT(buttons); ++i)
        assert(config_bit(device, buttons[i], size));
    assert(!config_bit(device, HV_BTN_LEFT, size));
    assert(!config_bit(device, HV_BTN_TOUCH, size));
    assert(!select_config(device, CFG_EV_BITS, HV_EV_REL));

    size = select_config(device, CFG_EV_BITS, HV_EV_ABS);
    for (unsigned i = 0; i < COUNT(axes); ++i)
        assert(config_bit(device, axes[i].code, size));
    assert(!config_bit(device, 6, size));
    for (unsigned i = 0; i < COUNT(axes); ++i) {
        assert(select_config(device, CFG_ABS_INFO, (uint8_t)axes[i].code) == 20);
        assert((int32_t)register_read(device, DEVICE_CONFIG + 8, 4) == axes[i].minimum);
        assert((int32_t)register_read(device, DEVICE_CONFIG + 12, 4) == axes[i].maximum);
    }
    assert(!select_config(device, CFG_ABS_INFO, 6));
    assert(!register_read(device, DEVICE_CONFIG + 8, 4));
}

enum { FRAME_EVENTS = COUNT(buttons) + COUNT(axes) + 1 };

static void finish_frame(HvVirtioInput *device, InputEvent events[FRAME_EVENTS], unsigned count) {
    for (unsigned i = count; i < FRAME_EVENTS; ++i)
        assert(next_event(device, &events[i]));
    for (unsigned i = 0; i < FRAME_EVENTS - 1; ++i)
        assert(events[i].type != HV_EV_SYN);
    InputEvent sync = events[FRAME_EVENTS - 1];
    assert(sync.type == HV_EV_SYN && sync.code == 0 && sync.value == 0);
}

static int32_t frame_value(const InputEvent events[FRAME_EVENTS], uint16_t type, uint16_t code) {
    int found = 0;
    int32_t value = 0;
    for (unsigned i = 0; i < FRAME_EVENTS - 1; ++i) {
        if (events[i].type == type && events[i].code == code) {
            assert(!found);
            found = 1;
            value = events[i].value;
        }
    }
    assert(found);
    return value;
}

static void check_frame(const InputEvent events[FRAME_EVENTS], uint32_t mask,
                        const int32_t values[COUNT(axes)]) {
    for (unsigned i = 0; i < COUNT(buttons); ++i)
        assert(frame_value(events, HV_EV_KEY, buttons[i]) == (int32_t)((mask >> i) & 1));
    for (unsigned i = 0; i < COUNT(axes); ++i)
        assert(frame_value(events, HV_EV_ABS, axes[i].code) == values[i]);
}

static void check_state_delivery(HvVirtioInput *device) {
    InputEvent events[FRAME_EVENTS];
    finish_frame(device, events, 0);
    check_frame(events, 0, (int32_t[COUNT(axes)]){0});

    HvVInputGamepadFrame state = {
        .buttons = 0x575,
        .left_x = INT16_MIN, .left_y = INT16_MAX,
        .right_x = 16000, .right_y = -16384,
        .left_trigger = 17, .right_trigger = 255,
        .dpad_x = -8, .dpad_y = 7,
    };
    hv_virtio_input_send_gamepad(device, &state);
    uint16_t before = used_index();
    unsigned old_interrupts = interrupts;
    hv_virtio_input_poll(device); /* No guest buffers posted yet. */
    assert(used_index() == before && interrupts == old_interrupts);
    finish_frame(device, events, 0);
    check_frame(events, state.buttons, (int32_t[COUNT(axes)]){
        -32767, 32767, 16000, -16384, 17, 255, -1, 1,
    });

    state.left_x = -32767;
    state.dpad_x = -1;
    state.dpad_y = 1;
    hv_virtio_input_send_gamepad(device, &state);
    assert(!next_event(device, &events[0])); /* Same normalized state. */
}

static void check_controller_removal(HvVirtioInput *device) {
    InputEvent events[FRAME_EVENTS];
    HvVInputGamepadFrame state = {.buttons = 1, .left_x = 777, .right_trigger = 255};
    hv_virtio_input_send_gamepad(device, &state);
    assert(next_event(device, &events[0]));
    HvVInputGamepadFrame pending = {.buttons = 2, .left_y = -1234};
    hv_virtio_input_send_gamepad(device, &pending);
    hv_virtio_input_reset_gamepad(device);

    finish_frame(device, events, 1);
    check_frame(events, state.buttons, (int32_t[COUNT(axes)]){777, 0, 0, 0, 0, 255});
    finish_frame(device, events, 0);
    check_frame(events, 0, (int32_t[COUNT(axes)]){0});
    assert(!next_event(device, &events[0])); /* No stale pending state. */
}

static void check_full_queue(HvVirtioInput *device) {
    enum { BURST_STATES = 160 };
    InputEvent events[FRAME_EVENTS];
    HvVInputGamepadFrame state = {.buttons = 4, .left_x = -71};
    hv_virtio_input_send_gamepad(device, &state);
    assert(next_event(device, &events[0]));
    for (int i = 1; i <= BURST_STATES; ++i) {
        HvVInputGamepadFrame queued = {.buttons = 8, .left_x = (int16_t)i};
        hv_virtio_input_send_gamepad(device, &queued);
    }

    /* Overflow must keep the partially sent report intact and retain the
       newest complete reports in order. */
    finish_frame(device, events, 1);
    check_frame(events, state.buttons, (int32_t[COUNT(axes)]){-71});
    int32_t last = 0;
    unsigned received = 0;
    while (next_event(device, &events[0])) {
        finish_frame(device, events, 1);
        int32_t value = frame_value(events, HV_EV_ABS, axes[0].code);
        assert(value > 0 && value <= BURST_STATES && (!last || value == last + 1));
        check_frame(events, 8, (int32_t[COUNT(axes)]){value});
        last = value;
        assert(++received < BURST_STATES);
    }
    assert(last == BURST_STATES && received > 0);
}

static void check_transport_reset(HvVirtioInput *device) {
    InputEvent events[FRAME_EVENTS];
    HvVInputGamepadFrame state = {.buttons = 1u << 10, .dpad_y = -1};
    hv_virtio_input_send_gamepad(device, &state);
    assert(next_event(device, &events[0]));
    register_write(device, 0x14, 0, 1);
    setup_event_queue(device);
    finish_frame(device, events, 0);
    check_frame(events, state.buttons, (int32_t[COUNT(axes)]){0, 0, 0, 0, 0, 0, 0, -1});
    assert(!next_event(device, &events[0]));
}

int main(void) {
    HvVirtioInput *device = hv_virtio_input_create(NULL, NULL, HV_VINPUT_GAMEPAD);
    assert(device);
    check_config(device);
    register_write(device, 0x14, 0, 1);
    setup_event_queue(device);
    check_state_delivery(device);
    check_controller_removal(device);
    check_full_queue(device);
    check_transport_reset(device);
    pthread_mutex_destroy(&device->mu);
    free(device);
    puts("VirtIO gamepad configuration and event delivery passed.");
    return 0;
}
