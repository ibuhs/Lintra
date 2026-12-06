/* SPDX-License-Identifier: GPL-2.0-or-later */
#ifndef HV_WINVM_H
#define HV_WINVM_H

#include <stddef.h>
#include <stdint.h>

#include "winvirt.h"

typedef struct HvWinVmConfig {
    const char *code_fd;      /* 64 MB EDK2 UEFI firmware (read-only) */
    const char *vars_fd;      /* 64 MB UEFI NVRAM (read/write persistent) */
    const char *disk0;        /* Primary NVMe disk image (raw or .hvsparse) */
    const char *disk1;        /* Optional secondary disk, read-only unless disk1_writable */
    int disk1_writable;
    const char *desktop_media; /* Optional guest desktop bootstrap ISO (read-only to guest) */
    const char *share_dir;    /* Optional host folder shared over WebDAV at http://10.0.2.4/ */
    const char *share_sock;   /* Path for internal WebDAV Unix domain socket */
    const char *share_page;   /* Optional Lintra transfer page, restricted to files and text */
    int ncpus;
    uint64_t ram_mb;
    size_t jit_bytes;
    void *jit_rx;             /* Optional split RX/RW JIT pointers for iOS TXM */
    void *jit_rw;
    void *prealloc_ram;       /* Optional pre-allocated Guest RAM (ledger-exempt on iOS) */
    int no_net;
    int enable_sound;
    int firmware_desktop;
    int usb_input;
    int virtio_storage;
    int touchscreen;
    int android_media;
    int log;
    int stats_interval;
} HvWinVmConfig;

int hv_winvm_create(const HvWinVmConfig *cfg, char *err, size_t errlen);
/* Change the CPU count while the guest is stopped, before preparing its next boot. */
int hv_winvm_set_cpu_count(int count);
/* Replace the guest's files after it stops, or pass NULL paths to detach them. */
int hv_winvm_replace_storage(const char *vars, const char *disk, const char *disk1_path,
                             int disk1_writable, char *err, size_t errlen);
/* Select the display and input devices while the guest is stopped. */
int hv_winvm_set_desktop_devices(int firmware_display, int use_usb_input);
void hv_winvm_set_virtio_storage(int enabled);
void hv_winvm_set_touchscreen(int enabled);
int hv_winvm_set_android_media(int enabled);
/* Configure speaker output while the guest is stopped. */
void hv_winvm_set_audio_output(int enabled);
int hv_winvm_share_microphone(int enabled);
void hv_winvm_share_camera(int enabled);
int hv_winvm_camera_streaming(void);
void hv_winvm_camera_frame(const uint8_t *bytes, uint32_t length);
void hv_winvm_prepare_restart(void);
void hv_winvm_start(int spawn_cpu0, void (*on_exit)(int reason));
int hv_winvm_run_cpu0(void);
void hv_winvm_stop(void);
void hv_winvm_power_button(void);
void hv_winvm_flush_disks(void);

/* Display & screenshot hooks (any thread) */
void hv_winvm_set_display_layer(void *ca_metal_layer, int fill);
void hv_winvm_request_display_mode(uint32_t width, uint32_t height);
int hv_winvm_display_size(uint32_t *w, uint32_t *h);
void hv_winvm_prefer_virtual_display(int prefer);
uint64_t hv_winvm_display_frames(void);
int hv_winvm_save_png(const char *path);

/* Input hooks (any thread) */
void hv_winvm_key_hid(uint8_t usage, int down);
void hv_winvm_key_linux(uint16_t code, int down);
/* Normalized tablet pointer: x_norm, y_norm in [0.0, 1.0] mapped to 0..32767;
 * buttons: bit0=Left, bit1=Right, bit2=Middle; wheel: -127..127. */
void hv_winvm_tablet(double x_norm, double y_norm, uint8_t buttons, int8_t wheel);
void hv_winvm_gamepad(const HvVInputGamepadFrame *frame);
void hv_winvm_reset_gamepad(void);
void hv_winvm_send_ctrl_alt_del(void);
void hv_winvm_usb_stats(int *kbd_ready, int *tab_ready, uint64_t *delivered);
void hv_winvm_engine_stats(uint64_t *jit_used_bytes, uint64_t *jit_cap_bytes,
                           uint64_t *jit_full_flushes, uint64_t *wfi_ticks);
int hv_winvm_share_up(void);

HvMachine *hv_winvm_machine(void);
HvWinVirt *hv_winvm_board(void);
const char *hv_winvm_reason_name(int reason);

#endif
