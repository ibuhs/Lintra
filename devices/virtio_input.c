#include "virtio_input.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define EVENTQ 0
#define STATUSQ 1

/* Config space (virtio 1.x, 5.8.4): the driver writes select and subsel,
   then reads size and up to 128 bytes of data from offset 8. */
#define CFG_ID_NAME 0x01
#define CFG_ID_SERIAL 0x02
#define CFG_ID_DEVIDS 0x03
#define CFG_PROP_BITS 0x10
#define CFG_EV_BITS 0x11
#define CFG_ABS_INFO 0x12
#define EV_REP 0x14

enum {
    GAMEPAD_ABS_Z = 0x02, GAMEPAD_ABS_RX = 0x03, GAMEPAD_ABS_RY = 0x04,
    GAMEPAD_ABS_RZ = 0x05, GAMEPAD_ABS_HAT0X = 0x10, GAMEPAD_ABS_HAT0Y = 0x11,
    GAMEPAD_BTN_SOUTH = 0x130, GAMEPAD_BTN_EAST = 0x131, GAMEPAD_BTN_X = 0x133,
    GAMEPAD_BTN_Y = 0x134, GAMEPAD_BTN_TL = 0x136, GAMEPAD_BTN_TR = 0x137,
    GAMEPAD_BTN_SELECT = 0x13a, GAMEPAD_BTN_START = 0x13b, GAMEPAD_BTN_MODE = 0x13c,
    GAMEPAD_BTN_THUMBL = 0x13d, GAMEPAD_BTN_THUMBR = 0x13e,
    GAMEPAD_STICK_MAX = 32767,
};

static const uint16_t gamepad_buttons[] = {
    GAMEPAD_BTN_SOUTH, GAMEPAD_BTN_EAST, GAMEPAD_BTN_X, GAMEPAD_BTN_Y,
    GAMEPAD_BTN_TL, GAMEPAD_BTN_TR, GAMEPAD_BTN_SELECT, GAMEPAD_BTN_START,
    GAMEPAD_BTN_MODE, GAMEPAD_BTN_THUMBL, GAMEPAD_BTN_THUMBR,
};
static const uint16_t gamepad_axes[] = {
    HV_ABS_X, HV_ABS_Y, GAMEPAD_ABS_RX, GAMEPAD_ABS_RY, GAMEPAD_ABS_Z,
    GAMEPAD_ABS_RZ, GAMEPAD_ABS_HAT0X, GAMEPAD_ABS_HAT0Y,
};

enum {
    GAMEPAD_BUTTON_COUNT = sizeof gamepad_buttons / sizeof gamepad_buttons[0],
    GAMEPAD_AXIS_COUNT = sizeof gamepad_axes / sizeof gamepad_axes[0],
    GAMEPAD_FRAME_EVENTS = GAMEPAD_BUTTON_COUNT + GAMEPAD_AXIS_COUNT + 1,
};

typedef struct InputEvent {
    uint16_t type, code;
    int32_t value;
} InputEvent;

_Static_assert(sizeof(InputEvent) == 8, "VirtIO input event layout");
_Static_assert(sizeof(HvVInputGamepadFrame) == 16, "gamepad snapshot has no padding");
_Static_assert(HV_GAMEPAD_RIGHT_STICK == 1u << (GAMEPAD_BUTTON_COUNT - 1), "gamepad button mask layout");

static void set_bit(uint8_t *bits, unsigned n) {
    bits[n / 8] |= (uint8_t)(1u << (n % 8));
}

/* Answer a query: fill size and data for the current select/subsel. */
static void answer(HvVirtioInput *d) {
    uint8_t *c = d->vio.config;
    uint8_t select = c[0], subsel = c[1];
    uint8_t *data = c + 8;
    memset(c + 2, 0, 6 + 128);
    uint32_t size = 0;
    int kbd = d->kind == HV_VINPUT_KEYBOARD;
    int touch = d->kind == HV_VINPUT_TOUCHSCREEN;
    int gamepad = d->kind == HV_VINPUT_GAMEPAD;
    int absolute = d->kind == HV_VINPUT_TABLET || touch;
    switch (select) {
    case CFG_ID_NAME: {
        const char *name = kbd ? "HengeVM Keyboard" : touch ? "Lintra Touchscreen"
            : gamepad ? "Lintra Gamepad" : absolute ? "HengeVM Tablet" : "HengeVM Mouse";
        size = (uint32_t)strlen(name);
        memcpy(data, name, size);
        break;
    }
    case CFG_ID_SERIAL:
        data[0] = '0';
        size = 1;
        break;
    case CFG_ID_DEVIDS: { /* bustype BUS_VIRTUAL, vendor, product, version */
        /* AppleVirtIOInputKeyboard always says vendor Apple (0x5ac) and takes the
           product from here; HV_KBD_PRODUCT tries others (experiment). */
        uint16_t prod = (uint16_t)(kbd ? (getenv("HV_KBD_PRODUCT") ? atoi(getenv("HV_KBD_PRODUCT")) : 1)
                                      : gamepad ? 5 : touch ? 4 : absolute ? 3 : 2);
        uint16_t ids[4] = {0x06, 0x0627, prod, 1};
        memcpy(data, ids, sizeof ids);
        size = sizeof ids;
        break;
    }
    case CFG_PROP_BITS:
        if (d->kind == HV_VINPUT_MOUSE) {
            data[0] = 1; /* INPUT_PROP_POINTER */
            size = 1;
        } else if (touch) {
            data[0] = 2; /* INPUT_PROP_DIRECT */
            size = 1;
        }
        break;
    case CFG_EV_BITS:
        if (gamepad) {
            if (subsel == HV_EV_KEY) {
                for (unsigned i = 0; i < GAMEPAD_BUTTON_COUNT; i++) set_bit(data, gamepad_buttons[i]);
                size = GAMEPAD_BTN_THUMBR / 8 + 1;
            } else if (subsel == HV_EV_ABS) {
                for (unsigned i = 0; i < GAMEPAD_AXIS_COUNT; i++) set_bit(data, gamepad_axes[i]);
                size = GAMEPAD_ABS_HAT0Y / 8 + 1;
            }
        } else if (kbd && subsel == HV_EV_KEY) {
            for (unsigned k = 1; k < 0x100; k++) set_bit(data, k); /* every key, no buttons */
            size = 0x100 / 8;
        } else if (kbd && subsel == EV_REP) {
            data[0] = 3; /* REP_DELAY and REP_PERIOD */
            size = 1;
        } else if (touch && subsel == HV_EV_KEY) {
            set_bit(data, HV_BTN_TOUCH);
            size = HV_BTN_TOUCH / 8 + 1;
        } else if (!kbd && subsel == HV_EV_KEY) {
            set_bit(data, HV_BTN_LEFT);
            set_bit(data, HV_BTN_RIGHT);
            set_bit(data, HV_BTN_MIDDLE);
            size = HV_BTN_MIDDLE / 8 + 1;
        } else if (!kbd && !touch && subsel == HV_EV_REL) {
            if (!absolute) {
                set_bit(data, HV_REL_X);
                set_bit(data, HV_REL_Y);
                set_bit(data, HV_REL_HWHEEL);
            }
            set_bit(data, HV_REL_WHEEL);
            size = 2;
        } else if (absolute && subsel == HV_EV_ABS) {
            set_bit(data, HV_ABS_X);
            set_bit(data, HV_ABS_Y);
            size = 1;
        }
        break;
    case CFG_ABS_INFO:
        if (gamepad) {
            int32_t bounds[5] = {0};
            if (subsel == GAMEPAD_ABS_Z || subsel == GAMEPAD_ABS_RZ) {
                bounds[1] = UINT8_MAX;
            } else if (subsel == GAMEPAD_ABS_HAT0X || subsel == GAMEPAD_ABS_HAT0Y) {
                bounds[0] = -1;
                bounds[1] = 1;
            } else if (subsel == HV_ABS_X || subsel == HV_ABS_Y ||
                       subsel == GAMEPAD_ABS_RX || subsel == GAMEPAD_ABS_RY) {
                bounds[0] = -GAMEPAD_STICK_MAX;
                bounds[1] = GAMEPAD_STICK_MAX;
            }
            if (bounds[1]) {
                memcpy(data, bounds, sizeof bounds);
                size = sizeof bounds;
            }
        } else if (absolute && (subsel == HV_ABS_X || subsel == HV_ABS_Y)) {
            const uint32_t bounds[5] = {0, HV_TABLET_MAX, 0, 0, 0};
            memcpy(data, bounds, sizeof bounds);
            size = sizeof bounds;
        }
        break;
    default:
        break;
    }
    c[2] = (uint8_t)size;
    if (getenv("HV_INPUT_LOG")) /* debugging: what the guest driver asks */
        fprintf(stderr, "virtio-input %s: select %#x subsel %u -> size %u\n", kbd ? "keyboard" : gamepad ? "gamepad" : "pointer", select, subsel, size);
}

void hv_virtio_input_set_touchscreen(HvVirtioInput *d, int enabled) {
    if (!d) return;
    int kind = enabled ? HV_VINPUT_TOUCHSCREEN : HV_VINPUT_TABLET;
    pthread_mutex_lock(&d->mu);
    if ((d->kind == HV_VINPUT_TOUCHSCREEN || d->kind == HV_VINPUT_TABLET) && d->kind != kind) {
        d->head = d->tail;
        d->kind = kind;
        answer(d);
    }
    pthread_mutex_unlock(&d->mu);
}

static void config_write(HvVirtio *v, uint32_t off, uint64_t val, unsigned size) {
    HvVirtioInput *d = v->dev;
    for (unsigned i = 0; i < size && off + i < 2; i++) v->config[off + i] = (uint8_t)(val >> (8 * i));
    answer(d);
}

/* The status queue carries LED changes: hand the buffers straight back. */
static void notify(HvVirtio *v, int q) {
    if (getenv("HV_INPUT_LOG")) fprintf(stderr, "virtio-input %s: notify queue %d\n", ((HvVirtioInput *)v->dev)->kind == HV_VINPUT_KEYBOARD ? "keyboard" : "mouse", q);
    if (q != STATUSQ) return; /* new event buffers: delivered at the next poll */
    static HvVirtqElem e;
    int any = 0;
    while (hv_virtq_pop(v, q, &e) > 0) {
        hv_virtq_push(v, q, &e, 0);
        any = 1;
    }
    if (any) hv_virtio_interrupt(v);
}

static void enqueue_gamepad(HvVirtioInput *d, const HvVInputGamepadFrame *frame) {
    if (d->tail - d->head == HV_VINPUT_GAMEPAD_RING) {
        d->head++;
        d->dropped++;
    }
    d->gamepad_ring[d->tail++ % HV_VINPUT_GAMEPAD_RING] = *frame;
}

static int16_t gamepad_stick(int16_t value) {
    return value < -GAMEPAD_STICK_MAX ? -GAMEPAD_STICK_MAX : value;
}

static int8_t gamepad_hat(int8_t value) {
    return (value > 0) - (value < 0);
}

void hv_virtio_input_send_gamepad(HvVirtioInput *d, const HvVInputGamepadFrame *frame) {
    if (!d || !frame) return;
    HvVInputGamepadFrame next = {
        .buttons = frame->buttons & ((1u << GAMEPAD_BUTTON_COUNT) - 1),
        .left_x = gamepad_stick(frame->left_x), .left_y = gamepad_stick(frame->left_y),
        .right_x = gamepad_stick(frame->right_x), .right_y = gamepad_stick(frame->right_y),
        .left_trigger = frame->left_trigger, .right_trigger = frame->right_trigger,
        .dpad_x = gamepad_hat(frame->dpad_x), .dpad_y = gamepad_hat(frame->dpad_y),
    };
    pthread_mutex_lock(&d->mu);
    int changed = d->kind == HV_VINPUT_GAMEPAD && memcmp(&d->gamepad_latest, &next, sizeof next) != 0;
    if (changed) {
        d->gamepad_latest = next;
        enqueue_gamepad(d, &next);
    }
    pthread_mutex_unlock(&d->mu);
    if (changed) hv_machine_wake(d->vio.m);
}

void hv_virtio_input_reset_gamepad(HvVirtioInput *d) {
    if (!d) return;
    pthread_mutex_lock(&d->mu);
    int gamepad = d->kind == HV_VINPUT_GAMEPAD;
    if (gamepad) {
        d->head = d->tail;
        d->gamepad_latest = (HvVInputGamepadFrame){0};
        enqueue_gamepad(d, &d->gamepad_latest);
    }
    pthread_mutex_unlock(&d->mu);
    if (gamepad) hv_machine_wake(d->vio.m);
}

static void reset_gamepad_transport(HvVirtio *v) {
    HvVirtioInput *d = v->dev;
    pthread_mutex_lock(&d->mu);
    d->head = d->tail;
    d->gamepad_index = 0;
    enqueue_gamepad(d, &d->gamepad_latest);
    v->config[0] = v->config[1] = 0;
    answer(d);
    pthread_mutex_unlock(&d->mu);
}

static InputEvent gamepad_event(const HvVInputGamepadFrame *frame, unsigned index) {
    if (index < GAMEPAD_BUTTON_COUNT)
        return (InputEvent){HV_EV_KEY, gamepad_buttons[index], (frame->buttons >> index) & 1u};
    index -= GAMEPAD_BUTTON_COUNT;
    if (index == GAMEPAD_AXIS_COUNT)
        return (InputEvent){HV_EV_SYN, 0, 0};

    const int32_t values[] = {
        frame->left_x, frame->left_y, frame->right_x, frame->right_y,
        frame->left_trigger, frame->right_trigger, frame->dpad_x, frame->dpad_y,
    };
    return (InputEvent){HV_EV_ABS, gamepad_axes[index], values[index]};
}

/* Keep a partially delivered snapshot outside the ring, so later host updates
   can never drop its release events or interleave with its SYN_REPORT. */
static int poll_gamepad_locked(HvVirtioInput *d) {
    HvVirtio *v = &d->vio;
    HvVirtqElem elem;
    int any = 0;
    for (unsigned n = 0; n < v->q[EVENTQ].size && (d->gamepad_index || d->head != d->tail); n++) {
        int popped = hv_virtq_pop(v, EVENTQ, &elem);
        if (!popped) break;
        uint32_t written = 0;
        if (popped > 0 && hv_virtq_writable(&elem) >= sizeof(InputEvent)) {
            const HvVInputGamepadFrame *frame = d->gamepad_index ? &d->gamepad_active
                : &d->gamepad_ring[d->head % HV_VINPUT_GAMEPAD_RING];
            const InputEvent event = gamepad_event(frame, d->gamepad_index);
            written = hv_virtq_write(v, &elem, 0, &event, sizeof event);
            if (written == sizeof event) {
                if (!d->gamepad_index) {
                    d->gamepad_active = *frame;
                    d->head++;
                }
                d->gamepad_index = (d->gamepad_index + 1) % GAMEPAD_FRAME_EVENTS;
                d->delivered++;
            } else {
                written = 0;
            }
        }
        hv_virtq_push(v, EVENTQ, &elem, written);
        any = 1;
    }
    return any;
}

void hv_virtio_input_send(HvVirtioInput *d, uint16_t type, uint16_t code, int32_t value) {
    if (!d) return;
    pthread_mutex_lock(&d->mu);
    if (d->kind == HV_VINPUT_GAMEPAD) {
        pthread_mutex_unlock(&d->mu);
        return;
    }
    if (d->tail - d->head == HV_VINPUT_RING) {
        d->head++; /* full: lose the oldest */
        d->dropped++;
    }
    uint32_t i = d->tail++ % HV_VINPUT_RING;
    d->ring[i].type = type;
    d->ring[i].code = code;
    d->ring[i].value = (uint32_t)value;
    pthread_mutex_unlock(&d->mu);
    hv_machine_wake(d->vio.m);
}

void hv_virtio_input_poll(HvVirtioInput *d) {
    if (!d) return;
    HvVirtio *v = &d->vio;
    if (!(v->status & 4) || !v->q[EVENTQ].enabled) return; /* DRIVER_OK */
    HvVirtqElem e;
    int any = 0;
    pthread_mutex_lock(&d->mu);
    if (d->kind == HV_VINPUT_GAMEPAD) {
        any = poll_gamepad_locked(d);
        pthread_mutex_unlock(&d->mu);
        if (any) hv_virtio_interrupt(v);
        return;
    }
    while (d->head != d->tail) {
        if (hv_virtq_pop(v, EVENTQ, &e) <= 0) break; /* no buffer posted: keep it for later */
        uint32_t i = d->head++ % HV_VINPUT_RING;
        uint8_t ev[8];
        memcpy(ev, &d->ring[i].type, 2);
        memcpy(ev + 2, &d->ring[i].code, 2);
        memcpy(ev + 4, &d->ring[i].value, 4);
        hv_virtq_write(v, &e, 0, ev, 8);
        hv_virtq_push(v, EVENTQ, &e, 8);
        d->delivered++;
        any = 1;
    }
    pthread_mutex_unlock(&d->mu);
    if (any) hv_virtio_interrupt(v);
}

HvVirtioInput *hv_virtio_input_create(HvMachine *m, HvPcie *bus, int kind) {
    HvVirtioInput *d = calloc(1, sizeof *d);
    if (!d) return NULL;
    HvVirtio *v = &d->vio;
    hv_virtio_init(v, m, 18, 0x098000, 2, 0); /* input device, "other" subclass */
    v->dev = d;
    v->notify = notify;
    v->config_write = config_write;
    if (kind == HV_VINPUT_GAMEPAD) v->on_reset = reset_gamepad_transport;
    v->config_len = 8 + 128;
    d->kind = kind;
    if (pthread_mutex_init(&d->mu, NULL) != 0) {
        free(d);
        return NULL;
    }
    answer(d);
    if (hv_pcie_attach(bus, &v->pci) < 0) {
        pthread_mutex_destroy(&d->mu);
        free(d);
        return NULL;
    }
    return d;
}
