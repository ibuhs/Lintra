#ifndef HENGEVM_VIRTIO_INPUT_H
#define HENGEVM_VIRTIO_INPUT_H

#include <pthread.h>

#include "virtio.h"

/* virtio-input (device type 18), Linux input event codes, as macOS's
   AppleVirtIOInput drivers expect: it calls a device with relative X/Y a
   mouse, one with absolute X/Y a trackpad, and one with keys but no left
   button a keyboard. Events come from the host UI on any thread
   (hv_virtio_input_send) and reach the guest from the CPU thread
   (hv_virtio_input_poll, from the board's tick). */
enum { HV_VINPUT_KEYBOARD, HV_VINPUT_MOUSE, HV_VINPUT_TABLET, HV_VINPUT_TOUCHSCREEN, HV_VINPUT_GAMEPAD };

#define HV_EV_SYN 0
#define HV_EV_KEY 1
#define HV_EV_REL 2
#define HV_EV_ABS 3
#define HV_ABS_X 0
#define HV_ABS_Y 1
#define HV_TABLET_MAX 32767
#define HV_REL_X 0
#define HV_REL_Y 1
#define HV_REL_HWHEEL 6
#define HV_REL_WHEEL 8
#define HV_BTN_LEFT 0x110
#define HV_BTN_RIGHT 0x111
#define HV_BTN_MIDDLE 0x112
#define HV_BTN_TOUCH 0x14a

enum {
    HV_GAMEPAD_SOUTH = 1u << 0,
    HV_GAMEPAD_EAST = 1u << 1,
    HV_GAMEPAD_WEST = 1u << 2,
    HV_GAMEPAD_NORTH = 1u << 3,
    HV_GAMEPAD_LEFT_SHOULDER = 1u << 4,
    HV_GAMEPAD_RIGHT_SHOULDER = 1u << 5,
    HV_GAMEPAD_SELECT = 1u << 6,
    HV_GAMEPAD_START = 1u << 7,
    HV_GAMEPAD_MODE = 1u << 8,
    HV_GAMEPAD_LEFT_STICK = 1u << 9,
    HV_GAMEPAD_RIGHT_STICK = 1u << 10,
};

typedef struct HvVInputGamepadFrame {
    uint32_t buttons;
    int16_t left_x, left_y, right_x, right_y; /* -32767 to 32767, Y up is negative. */
    uint8_t left_trigger, right_trigger;   /* 0 to 255. */
    int8_t dpad_x, dpad_y;                  /* -1 to 1, left/up are negative. */
} HvVInputGamepadFrame;

#define HV_VINPUT_RING 4096
#define HV_VINPUT_GAMEPAD_RING 64

typedef struct HvVirtioInput {
    HvVirtio vio;
    int kind;
    pthread_mutex_t mu;
    struct { uint16_t type, code; uint32_t value; } ring[HV_VINPUT_RING];
    HvVInputGamepadFrame gamepad_ring[HV_VINPUT_GAMEPAD_RING];
    HvVInputGamepadFrame gamepad_latest, gamepad_active;
    unsigned gamepad_index; /* Next event in a partially delivered snapshot, or zero. */
    uint32_t head, tail; /* under mu */
    uint64_t delivered, dropped;
} HvVirtioInput;

HvVirtioInput *hv_virtio_input_create(HvMachine *m, HvPcie *bus, int kind);
void hv_virtio_input_set_touchscreen(HvVirtioInput *d, int enabled);
/* Any thread: queue one event (send HV_EV_SYN, 0, 0 after each group). */
void hv_virtio_input_send(HvVirtioInput *d, uint16_t type, uint16_t code, int32_t value);
/* Any thread: queue one gamepad snapshot. A zero frame releases all controls. */
void hv_virtio_input_send_gamepad(HvVirtioInput *d, const HvVInputGamepadFrame *frame);
/* Any thread: discard queued snapshots and release all controls after the current frame. */
void hv_virtio_input_reset_gamepad(HvVirtioInput *d);
/* CPU thread: hand queued events to the guest's buffers. */
void hv_virtio_input_poll(HvVirtioInput *d);

#endif
