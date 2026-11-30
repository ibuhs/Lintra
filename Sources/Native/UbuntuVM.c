/* SPDX-License-Identifier: GPL-2.0-or-later */
#include "UbuntuNative.h"
#include <TargetConditionals.h>
#include <mach/mach.h>

uint64_t ubuntu_app_memory_bytes(void) {
    task_vm_info_data_t info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    kern_return_t result = task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count);
    return result == KERN_SUCCESS && count >= TASK_VM_INFO_REV1_COUNT ? info.phys_footprint : 0;
}

#if !TARGET_OS_SIMULATOR
#include "winios_jit.h"
#include "winvm.h"
#include "share.h"

#include <os/lock.h>
#include <limits.h>
#include <stdatomic.h>
#include <stdio.h>
#include <string.h>

#define CONSOLE_BUFFER (128u * 1024u)
#define INPUT_BUFFER (16u * 1024u)
#define GUEST_RAM_MB 1536u

static _Atomic bool running;
static _Atomic int last_exit;
static bool configured;
static char active_disk[PATH_MAX];
static os_unfair_lock console_lock = OS_UNFAIR_LOCK_INIT;
static uint8_t console[CONSOLE_BUFFER];
static size_t console_start, console_length;
static uint8_t input[INPUT_BUFFER];
static size_t input_start, input_length;
static void (*poll_devices)(void);

static void console_output(void *opaque, uint8_t byte) {
    (void)opaque;
    os_unfair_lock_lock(&console_lock);
    console[(console_start + console_length) % CONSOLE_BUFFER] = byte;
    if (console_length == CONSOLE_BUFFER) console_start = (console_start + 1) % CONSOLE_BUFFER;
    else console_length++;
    os_unfair_lock_unlock(&console_lock);
}

size_t ubuntu_read_console(uint8_t *buffer, size_t capacity) {
    os_unfair_lock_lock(&console_lock);
    size_t length = capacity < console_length ? capacity : console_length;
    size_t first = length < CONSOLE_BUFFER - console_start ? length : CONSOLE_BUFFER - console_start;
    memcpy(buffer, console + console_start, first);
    memcpy(buffer + first, console, length - first);
    console_start = (console_start + length) % CONSOLE_BUFFER;
    console_length -= length;
    os_unfair_lock_unlock(&console_lock);
    return length;
}

bool ubuntu_write_console(const uint8_t *buffer, size_t length) {
    if (!atomic_load(&running)) return false;
    os_unfair_lock_lock(&console_lock);
    bool fits = length <= INPUT_BUFFER - input_length;
    if (fits) {
        size_t end = (input_start + input_length) % INPUT_BUFFER;
        size_t first = length < INPUT_BUFFER - end ? length : INPUT_BUFFER - end;
        memcpy(input + end, buffer, first);
        memcpy(input, buffer + first, length - first);
        input_length += length;
    }
    os_unfair_lock_unlock(&console_lock);
    if (fits) hv_machine_kick_all(hv_winvm_machine());
    return fits;
}

static void poll_console(void) {
    poll_devices();
    HvPl011 *uart = hv_winvm_board()->uart;
    os_unfair_lock_lock(&console_lock);
    while (input_length && hv_pl011_receive(uart, input[input_start])) {
        input_start = (input_start + 1) % INPUT_BUFFER;
        input_length--;
    }
    os_unfair_lock_unlock(&console_lock);
}

static void on_exit(int reason) {
    hv_share_set_transfer_active(0);
    atomic_store(&last_exit, reason == HV_EXIT_HALT ? 0 : reason);
    atomic_store(&running, false);
}

void ubuntu_install_jit_guard(void) { winios_jit_install_trap_handler(); }
bool ubuntu_jit_available(void) { return winios_jit_is_live(); }
bool ubuntu_debugger_attached(void) { return winios_jit_is_debugger_attached(); }
bool ubuntu_enable_jit(void) { return winios_jit_acquire(WINIOS_JIT_DEFAULT_BYTES, true); }
const char *ubuntu_jit_status(void) { return winios_jit_status_text(); }

bool ubuntu_start(const char *firmware, const char *vars, const char *disk, const char *secondary, bool secondary_writable,
                  const char *desktop_media, bool firmware_desktop, bool virtio_storage, bool android_guest,
                  const char *share_dir, const char *share_sock, const char *share_page,
                  char *error, size_t error_size) {
    if (atomic_load(&running) || !ubuntu_jit_available()) return false;
    const int cpu_count = android_guest ? 2 : 1;

    os_unfair_lock_lock(&console_lock);
    input_start = input_length = console_start = console_length = 0;
    os_unfair_lock_unlock(&console_lock);
    if (!configured) {
        WinIosDualMapping jit = winios_jit_mapping();
        uint64_t ram_bytes = 0;
        void *ram = winios_jit_guest_ram(&ram_bytes);
        HvWinVmConfig configuration = {
            .code_fd = firmware, .vars_fd = vars, .disk0 = disk, .disk1 = secondary, .disk1_writable = secondary_writable,
            .desktop_media = desktop_media, .firmware_desktop = firmware_desktop, .virtio_storage = virtio_storage,
            .touchscreen = android_guest,
            .android_media = android_guest,
            .share_dir = share_dir, .share_sock = share_sock, .share_page = share_page,
            .ncpus = cpu_count, .ram_mb = GUEST_RAM_MB,
            .jit_bytes = jit.size, .jit_rx = jit.rx_addr, .jit_rw = jit.rw_addr,
            .prealloc_ram = ram_bytes >= ((uint64_t)GUEST_RAM_MB << 20) ? ram : NULL
        };
        if (hv_winvm_create(&configuration, error, error_size) != 0) return false;
        HvWinVirt *board = hv_winvm_board();
        board->uart->output = console_output;
        poll_devices = board->poll;
        board->poll = poll_console;
        configured = true;
        strlcpy(active_disk, disk, sizeof active_disk);
    } else {
        if (hv_winvm_set_cpu_count(cpu_count) != 0) {
            strlcpy(error, "Cannot configure the guest’s virtual CPUs.", error_size);
            return false;
        }
        if (hv_winvm_set_firmware_desktop(firmware_desktop) != 0) {
            strlcpy(error, "Cannot create the virtual USB keyboard and tablet.", error_size);
            return false;
        }
        if (strcmp(active_disk, disk) != 0) {
            if (hv_winvm_replace_storage(vars, disk, secondary, secondary_writable, error, error_size) != 0)
                return false;
            strlcpy(active_disk, disk, sizeof active_disk);
        }
        hv_winvm_set_virtio_storage(virtio_storage);
        hv_winvm_set_touchscreen(android_guest);
        if (hv_winvm_set_android_media(android_guest) != 0) {
            strlcpy(error, "Cannot create the virtual webcam.", error_size);
            return false;
        }
        hv_winvm_prepare_restart();
    }
    if (!android_guest) hv_winvm_request_display_mode(0, 0);
    /* Older guest installs still draw to the firmware framebuffer. */
    hv_winvm_prefer_virtual_display(0);
    hv_share_set_transfer_active(hv_winvm_share_up());
    atomic_store(&last_exit, 0);
    atomic_store(&running, true);
    hv_winvm_start(1, on_exit);
    return true;
}

bool ubuntu_sharing_available(void) { return atomic_load(&running) && hv_winvm_share_up(); }
bool ubuntu_sharing_send_text(const char *text) {
    return ubuntu_sharing_available() && hv_share_send_text(text);
}
char *ubuntu_sharing_take_text(void) {
    return ubuntu_sharing_available() ? hv_share_take_clipboard() : NULL;
}

bool ubuntu_detach_guest_storage(const char *disk, char *error, size_t error_size) {
    if (strcmp(active_disk, disk) != 0) return true;
    if (atomic_load(&running)) return false;
    if (hv_winvm_replace_storage(NULL, NULL, NULL, 0, error, error_size) != 0) return false;
    active_disk[0] = '\0';
    os_unfair_lock_lock(&console_lock);
    input_start = input_length = console_start = console_length = 0;
    os_unfair_lock_unlock(&console_lock);
    return true;
}

void ubuntu_set_display_layer(void *layer, bool fill) { hv_winvm_set_display_layer(layer, fill); }
void ubuntu_request_display_mode(uint32_t width, uint32_t height) { hv_winvm_request_display_mode(width, height); }
bool ubuntu_share_microphone(bool enabled) { return hv_winvm_share_microphone(enabled) == 0; }
void ubuntu_share_camera(bool enabled) { hv_winvm_share_camera(enabled); }
bool ubuntu_camera_streaming(void) { return hv_winvm_camera_streaming() != 0; }
void ubuntu_camera_frame(const uint8_t *bytes, uint32_t length) { hv_winvm_camera_frame(bytes, length); }
bool ubuntu_display_size(uint32_t *width, uint32_t *height) { return hv_winvm_display_size(width, height) == 0; }
void ubuntu_prefer_virtual_display(bool prefer) { hv_winvm_prefer_virtual_display(prefer); }
void ubuntu_desktop_key(uint8_t usage, bool pressed) {
    if (atomic_load(&running)) hv_winvm_key_hid(usage, pressed);
}
void ubuntu_desktop_pointer(double x, double y, uint8_t buttons, int8_t wheel) {
    if (atomic_load(&running)) hv_winvm_tablet(x, y, buttons, wheel);
}

void ubuntu_shutdown(void) { if (atomic_load(&running)) hv_winvm_power_button(); }
void ubuntu_force_stop(void) { if (atomic_load(&running)) hv_winvm_stop(); }
void ubuntu_checkpoint(void) { if (atomic_load(&running)) hv_winvm_flush_disks(); }
bool ubuntu_is_running(void) { return atomic_load(&running); }
int ubuntu_exit_reason(void) { return atomic_load(&last_exit); }

#else
void ubuntu_install_jit_guard(void) {}
bool ubuntu_jit_available(void) { return false; }
bool ubuntu_debugger_attached(void) { return false; }
bool ubuntu_enable_jit(void) { return false; }
const char *ubuntu_jit_status(void) { return "Run the ARM64 guest on a physical iPhone or iPad."; }
bool ubuntu_start(const char *f, const char *v, const char *d, const char *s, bool writable,
                  const char *m, bool usb, bool virtio, bool android,
                  const char *share_dir, const char *share_sock, const char *share_page, char *e, size_t n) { return false; }
bool ubuntu_detach_guest_storage(const char *disk, char *error, size_t error_size) { return true; }
void ubuntu_set_display_layer(void *layer, bool fill) {}
void ubuntu_request_display_mode(uint32_t width, uint32_t height) {}
bool ubuntu_share_microphone(bool enabled) { return false; }
void ubuntu_share_camera(bool enabled) {}
bool ubuntu_camera_streaming(void) { return false; }
bool ubuntu_sharing_available(void) { return false; }
bool ubuntu_sharing_send_text(const char *text) { return false; }
char *ubuntu_sharing_take_text(void) { return NULL; }
void ubuntu_camera_frame(const uint8_t *bytes, uint32_t length) {}
bool ubuntu_display_size(uint32_t *width, uint32_t *height) { return false; }
void ubuntu_prefer_virtual_display(bool prefer) {}
void ubuntu_desktop_key(uint8_t usage, bool pressed) {}
void ubuntu_desktop_pointer(double x, double y, uint8_t buttons, int8_t wheel) {}
void ubuntu_shutdown(void) {}
void ubuntu_force_stop(void) {}
void ubuntu_checkpoint(void) {}
bool ubuntu_is_running(void) { return false; }
int ubuntu_exit_reason(void) { return 0; }
size_t ubuntu_read_console(uint8_t *buffer, size_t capacity) { return 0; }
bool ubuntu_write_console(const uint8_t *buffer, size_t length) { return false; }
#endif
