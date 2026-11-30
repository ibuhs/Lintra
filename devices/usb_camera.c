/* SPDX-License-Identifier: GPL-2.0-or-later */
#include "usb_camera.h"

#include <pthread.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

#define LE16(value) ((value) & 255), (((value) >> 8) & 255)
#define LE32(value) LE16((value) & 65535), LE16((value) >> 16)
#define FRAME_INTERVAL (10000000u / HV_CAMERA_FPS)

/* High-speed USB Video Class 1.0 with one bulk MJPEG stream. */
static const uint8_t device[] = {
    18, 1, LE16(0x0200), 0xef, 2, 1, 64, LE16(0x1af4), LE16(0x10f0), LE16(0x0100), 1, 2, 0, 1
};
static const uint8_t qualifier[] = {10, 6, LE16(0x0200), 0xef, 2, 1, 64, 1, 0};
static const uint8_t configuration[] = {
    9, 2, LE16(143), 2, 1, 0, 0x80, 50,
    8, 11, 0, 2, 0x0e, 3, 0, 0,                           /* Video interface association */
    9, 4, 0, 0, 0, 0x0e, 1, 0, 0,                         /* VideoControl interface */
    13, 0x24, 1, LE16(0x0100), LE16(40), LE32(48000000), 1, 1,
    18, 0x24, 2, 1, LE16(0x0201), 0, 0, 0, 0, 0, 0, 0, 0, 3, 0, 0, 0,
    9, 0x24, 3, 2, LE16(0x0101), 0, 1, 0,                 /* USB streaming terminal */
    9, 4, 1, 0, 1, 0x0e, 2, 0, 0,                         /* VideoStreaming interface */
    14, 0x24, 1, 1, LE16(61), 0x81, 0, 2, 0, 0, 0, 1, 0,
    11, 0x24, 6, 1, 1, 0, 1, 0, 0, 0, 0,                 /* MJPEG format */
    30, 0x24, 7, 1, 0, LE16(HV_CAMERA_WIDTH), LE16(HV_CAMERA_HEIGHT),
    LE32(1000000), LE32(HV_CAMERA_MAX_JPEG * 8 * HV_CAMERA_FPS),
    LE32(HV_CAMERA_MAX_JPEG), LE32(FRAME_INTERVAL), 1, LE32(FRAME_INTERVAL),
    6, 0x24, 0x0d, 1, 1, 4,                              /* BT.709 primaries, BT.601 matrix */
    7, 5, 0x81, 2, LE16(512), 0,                          /* Bulk IN endpoint */
};
_Static_assert(sizeof configuration == 143, "USB camera descriptor length");

static const uint8_t probe[] = {
    LE16(1), 1, 1, LE32(FRAME_INTERVAL), LE16(0), LE16(0), LE16(0), LE16(0), LE16(0),
    LE32(HV_CAMERA_MAX_JPEG), LE32(HV_CAMERA_PAYLOAD)
};

struct HvUsbCamera {
    pthread_mutex_t lock;
    atomic_bool streaming;
    atomic_bool ready;
    uint8_t buffers[2][HV_CAMERA_MAX_JPEG];
    unsigned writing;
    uint32_t length, available, offset;
    uint8_t frame_id;
};

HvUsbCamera *hv_usb_camera_create(void) {
    HvUsbCamera *camera = calloc(1, sizeof *camera);
    if (camera) {
        pthread_mutex_init(&camera->lock, NULL);
        atomic_init(&camera->streaming, 0);
        atomic_init(&camera->ready, 0);
    }
    return camera;
}

void hv_usb_camera_destroy(HvUsbCamera *camera) {
    if (!camera) return;
    pthread_mutex_destroy(&camera->lock);
    free(camera);
}

void hv_usb_camera_reset(HvUsbCamera *camera) {
    pthread_mutex_lock(&camera->lock);
    atomic_store(&camera->streaming, 0);
    atomic_store(&camera->ready, 0);
    camera->available = camera->length = camera->offset = 0;
    camera->frame_id = 0;
    pthread_mutex_unlock(&camera->lock);
}

int hv_usb_camera_streaming(HvUsbCamera *camera) {
    return camera && atomic_load(&camera->streaming);
}

int hv_usb_camera_ready(HvUsbCamera *camera) {
    return atomic_load(&camera->ready);
}

void hv_usb_camera_frame(HvUsbCamera *camera, const uint8_t *jpeg, uint32_t length) {
    if (!camera || !jpeg || length < 4 || length > HV_CAMERA_MAX_JPEG) return;
    pthread_mutex_lock(&camera->lock);
    if (hv_usb_camera_streaming(camera)) {
        memcpy(camera->buffers[camera->writing], jpeg, length);
        camera->available = length;
        atomic_store(&camera->ready, 1);
    }
    pthread_mutex_unlock(&camera->lock);
}

uint32_t hv_usb_camera_payload(HvUsbCamera *camera, uint8_t *bytes, uint32_t capacity) {
    if (capacity <= 2 || !hv_usb_camera_streaming(camera)) return 0;
    if (capacity > HV_CAMERA_PAYLOAD) capacity = HV_CAMERA_PAYLOAD;
    pthread_mutex_lock(&camera->lock);
    if (camera->offset == camera->length) {
        if (!camera->available) {
            pthread_mutex_unlock(&camera->lock);
            return 0;
        }
        camera->writing ^= 1;
        camera->length = camera->available;
        camera->available = camera->offset = 0;
        camera->frame_id ^= 1;
    }
    uint32_t count = camera->length - camera->offset;
    if (count > capacity - 2) count = capacity - 2;
    bytes[0] = 2;
    bytes[1] = 0x80 | camera->frame_id;                     /* EOH and frame ID */
    memcpy(bytes + 2, camera->buffers[camera->writing ^ 1] + camera->offset, count);
    camera->offset += count;
    if (camera->offset == camera->length) bytes[1] |= 2;    /* EOF */
    if (camera->offset == camera->length && !camera->available) atomic_store(&camera->ready, 0);
    pthread_mutex_unlock(&camera->lock);
    return count + 2;
}

int hv_usb_camera_control(HvUsbCamera *camera, uint8_t *configured, const uint8_t setup[8],
                          uint8_t *reply, unsigned capacity) {
    unsigned type = setup[0], request = setup[1], index = setup[4] | setup[5] << 8;
    unsigned value = setup[2] | setup[3] << 8;
    uint8_t result[64] = {0};
    const uint8_t *data = result;
    unsigned length = 0;
    if (type == 0x80 && request == 6) {
        switch (setup[3]) {
        case 1: data = device; length = sizeof device; break;
        case 2: data = configuration; length = sizeof configuration; break;
        case 6: data = qualifier; length = sizeof qualifier; break;
        case 3:
            if (setup[2] == 0) {
                result[0] = 4; result[1] = 3; result[2] = 9; result[3] = 4;
                length = 4;
            } else if (setup[2] <= 2) {
                const char *name = setup[2] == 1 ? "Lintra" : "Lintra Camera";
                length = 2 + 2 * (unsigned)strlen(name);
                result[0] = (uint8_t)length; result[1] = 3;
                for (unsigned i = 0; name[i]; i++) result[2 + 2 * i] = (uint8_t)name[i];
            } else return -1;
            break;
        default: return -1;
        }
    } else if (type == 0x00 && request == 9 && value <= 1) {
        *configured = (uint8_t)value;
        hv_usb_camera_reset(camera);
    } else if (type == 0x80 && request == 8) {
        result[0] = *configured;
        length = 1;
    } else if (type == 0x81 && request == 10 && index <= 1) {
        length = 1; /* Both interfaces have only alternate setting zero. */
    } else if (type == 0x01 && request == 11 && index <= 1 && value == 0) {
        /* No alternate setting to apply. */
    } else if ((type == 0x80 || type == 0x81 || type == 0x82) && request == 0) {
        length = 2;
    } else if (type == 0x02 && request == 1 && value == 0 && index == 0x81) {
        hv_usb_camera_reset(camera); /* clear endpoint halt / end the current stream */
    } else if (index == 1 && (value == 0x0100 || value == 0x0200) && type == 0xa1) {
        switch (request) {
        case 0x81: case 0x82: case 0x83: case 0x84: case 0x87:
            data = probe; length = sizeof probe; break;
        case 0x85: result[0] = sizeof probe; length = 2; break;
        case 0x86: result[0] = 3; length = 1; break;
        default: return -1;
        }
    } else if (index == 1 && (value == 0x0100 || value == 0x0200) && type == 0x21 && request == 1 &&
               capacity == sizeof probe) {
        if (value == 0x0200) atomic_store(&camera->streaming, 1);
    } else {
        return -1;
    }
    if (length > capacity) length = capacity;
    memcpy(reply, data, length);
    return (int)length;
}
