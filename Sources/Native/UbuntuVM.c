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
    atomic_store(&last_exit, reason == HV_EXIT_HALT ? 0 : reason);
    atomic_store(&running, false);
}

void ubuntu_install_jit_guard(void) { winios_jit_install_trap_handler(); }
bool ubuntu_jit_available(void) { return winios_jit_is_live(); }
bool ubuntu_debugger_attached(void) { return winios_jit_is_debugger_attached(); }
bool ubuntu_enable_jit(void) { return winios_jit_acquire(WINIOS_JIT_DEFAULT_BYTES, true); }
const char *ubuntu_jit_status(void) { return winios_jit_status_text(); }

bool ubuntu_start(const char *firmware, const char *vars, const char *disk, const char *seed, const char *desktop_media, bool firmware_desktop, bool virtio_storage,
                  char *error, size_t error_size) {
    if (atomic_load(&running) || !ubuntu_jit_available()) return false;

    os_unfair_lock_lock(&console_lock);
    input_start = input_length = console_start = console_length = 0;
    os_unfair_lock_unlock(&console_lock);
    if (!configured) {
        WinIosDualMapping jit = winios_jit_mapping();
        uint64_t ram_bytes = 0;
        void *ram = winios_jit_guest_ram(&ram_bytes);
        HvWinVmConfig configuration = {
            .code_fd = firmware, .vars_fd = vars, .disk0 = disk, .disk1 = seed,
            .desktop_media = desktop_media, .firmware_desktop = firmware_desktop, .virtio_storage = virtio_storage,
            .ncpus = 1, .ram_mb = GUEST_RAM_MB,
            .jit_bytes = jit.size, .jit_rx = jit.rx_addr, .jit_rw = jit.rw_addr,
            .prealloc_ram = ram_bytes >= ((uint64_t)GUEST_RAM_MB << 20) ? ram : NULL
        };
        if (hv_winvm_create(&configuration, error, error_size) != 0) return false;
        HvWinVirt *board = hv_winvm_board();
        board->uart->output = console_output;
        poll_devices = board->poll;
        board->poll = poll_console;
        configured = true;
    } else {
        if (hv_winvm_set_firmware_desktop(firmware_desktop) != 0) {
            strlcpy(error, "Cannot create the virtual USB keyboard and tablet.", error_size);
            return false;
        }
        if (strcmp(active_disk, disk) != 0 && hv_winvm_replace_storage(vars, disk, seed, error, error_size) != 0)
            return false;
        hv_winvm_set_virtio_storage(virtio_storage);
        hv_winvm_prepare_restart();
    }
    strlcpy(active_disk, disk, sizeof active_disk);

    /* Older guest installs still draw to the firmware framebuffer. */
    hv_winvm_prefer_virtual_display(0);
    atomic_store(&last_exit, 0);
    atomic_store(&running, true);
    hv_winvm_start(1, on_exit);
    return true;
}

void ubuntu_set_display_layer(void *layer) { hv_winvm_set_display_layer(layer, 1); }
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
bool ubuntu_start(const char *f, const char *v, const char *d, const char *s, const char *m, bool usb, bool virtio, char *e, size_t n) { return false; }
void ubuntu_set_display_layer(void *layer) {}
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
