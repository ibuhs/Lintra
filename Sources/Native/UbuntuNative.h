/* SPDX-License-Identifier: GPL-2.0-or-later */
#ifndef UBUNTU_NATIVE_H
#define UBUNTU_NATIVE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

int ubuntu_unpack_xz(const char *source, const char *destination, uint64_t minimum_size);
int ubuntu_expand_image(const char *source, const char *destination, uint64_t minimum_size);
void ubuntu_install_jit_guard(void);
bool ubuntu_jit_available(void);
bool ubuntu_debugger_attached(void);
bool ubuntu_enable_jit(void);
const char *ubuntu_jit_status(void);
bool ubuntu_start(const char *firmware, const char *vars, const char *disk, const char *seed, const char *desktop_media, bool firmware_desktop, bool virtio_storage,
                  char *error, size_t error_size);
void ubuntu_set_display_layer(void *layer);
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
