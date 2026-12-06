/* SPDX-License-Identifier: GPL-2.0-or-later */
#ifndef UBUNTU_NATIVE_H
#define UBUNTU_NATIVE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

int ubuntu_unpack_xz(const char *source, const char *destination, uint64_t minimum_size);
int ubuntu_unpack_sparse_tar_xz(const char *source, const char *destination);
int ubuntu_expand_image(const char *source, const char *destination, uint64_t minimum_size);
void ubuntu_install_jit_guard(void);
bool ubuntu_jit_available(void);
bool ubuntu_debugger_attached(void);
bool ubuntu_enable_jit(void);
const char *ubuntu_jit_status(void);
enum {
    UBUNTU_AUTO_GUEST_RAM = 0,
    UBUNTU_DEFAULT_GUEST_RAM_MB = 1536,
    UBUNTU_MAX_AUTO_GUEST_RAM_MB = 6144,
    UBUNTU_MAX_GUEST_RAM_MB = 8192,
    UBUNTU_GUEST_RAM_STEP_MB = 512,
};
uint32_t ubuntu_available_guest_ram_mb(void);
uint32_t ubuntu_configured_guest_ram_mb(void);
bool ubuntu_start(const char *firmware, const char *vars, const char *disk, const char *secondary, bool secondary_writable,
                  const char *desktop_media, bool firmware_desktop, bool usb_input, bool virtio_storage, bool android_guest,
                  bool steam_performance, bool playback_audio, uint32_t ram_mb,
                  const char *share_dir, const char *share_sock, const char *share_page,
                  char *error, size_t error_size);
bool ubuntu_detach_guest_storage(const char *disk, char *error, size_t error_size);
void ubuntu_set_display_layer(void *layer, bool fill);
void ubuntu_request_display_mode(uint32_t width, uint32_t height);
bool ubuntu_share_microphone(bool enabled);
void ubuntu_share_camera(bool enabled);
bool ubuntu_camera_streaming(void);
bool ubuntu_sharing_available(void);
bool ubuntu_sharing_send_text(const char *text);
/* Free the returned text after reading it. NULL indicates no new guest text. */
char *ubuntu_sharing_take_text(void);
void ubuntu_camera_frame(const uint8_t *bytes, uint32_t length);
bool ubuntu_display_size(uint32_t *width, uint32_t *height);
void ubuntu_prefer_virtual_display(bool prefer);
void ubuntu_desktop_key(uint8_t usage, bool pressed);
void ubuntu_desktop_pointer(double x, double y, uint8_t buttons, int8_t wheel);
/* Bits 0–10: A, B, X, Y, LB, RB, Back, Start, Guide, left stick, right stick.
 * Sticks use [-32767,32767], triggers [0,255], and the D-pad [-1,1]. Up is negative. */
void ubuntu_gamepad_state(uint32_t buttons, int16_t left_x, int16_t left_y,
                         int16_t right_x, int16_t right_y, uint8_t left_trigger,
                         uint8_t right_trigger, int8_t hat_x, int8_t hat_y);
void ubuntu_gamepad_reset(void);
void ubuntu_shutdown(void);
void ubuntu_force_stop(void);
void ubuntu_checkpoint(void);
bool ubuntu_is_running(void);
int ubuntu_exit_reason(void);
uint64_t ubuntu_app_memory_bytes(void);
size_t ubuntu_read_console(uint8_t *buffer, size_t capacity);
bool ubuntu_write_console(const uint8_t *buffer, size_t length);

#endif
