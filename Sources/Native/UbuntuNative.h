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
bool ubuntu_start(const char *firmware, const char *vars, const char *disk, const char *secondary, bool secondary_writable,
                  const char *desktop_media, bool firmware_desktop, bool virtio_storage, bool android_guest,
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
void ubuntu_shutdown(void);
void ubuntu_force_stop(void);
void ubuntu_checkpoint(void);
bool ubuntu_is_running(void);
int ubuntu_exit_reason(void);
uint64_t ubuntu_app_memory_bytes(void);
size_t ubuntu_read_console(uint8_t *buffer, size_t capacity);
bool ubuntu_write_console(const uint8_t *buffer, size_t length);

#endif
