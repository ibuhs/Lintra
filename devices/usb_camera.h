/* SPDX-License-Identifier: GPL-2.0-or-later */
#ifndef LINTRA_USB_CAMERA_H
#define LINTRA_USB_CAMERA_H

#include <stdint.h>

#define HV_CAMERA_WIDTH 640
#define HV_CAMERA_HEIGHT 480
#define HV_CAMERA_FPS 15
#define HV_CAMERA_MAX_JPEG (512u * 1024)
#define HV_CAMERA_PAYLOAD (16u * 1024)

typedef struct HvUsbCamera HvUsbCamera;

HvUsbCamera *hv_usb_camera_create(void);
void hv_usb_camera_destroy(HvUsbCamera *camera);
/* The host can publish frames independently of the USB controller. */
void hv_usb_camera_frame(HvUsbCamera *camera, const uint8_t *jpeg, uint32_t length);
void hv_usb_camera_reset(HvUsbCamera *camera);
int hv_usb_camera_streaming(HvUsbCamera *camera);
int hv_usb_camera_ready(HvUsbCamera *camera);
/* Called by the USB controller with the machine device lock held. */
int hv_usb_camera_control(HvUsbCamera *camera, uint8_t *configured, const uint8_t setup[8],
                          uint8_t *reply, unsigned capacity);
uint32_t hv_usb_camera_payload(HvUsbCamera *camera, uint8_t *bytes, uint32_t capacity);

#endif
