/* SPDX-License-Identifier: GPL-2.0-or-later */
#include "winvm.h"
#include "virtio_blk.h"
#include "virtio_gpu.h"

#include <CoreFoundation/CoreFoundation.h>
#include <TargetConditionals.h>
#include <os/lock.h>
#include <pthread.h>
#include <pthread/qos.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ucontext.h>
#include <time.h>
#include <unistd.h>

#include "audio_mac.h"
#include "dispatch.h"
#include "net_slirp.h"
#include "share.h"

#ifdef LINTRA_WITH_VENUS
#include "gpu_venus.h"
static HvGpuBackend venus_backend;
#endif

static HvMachine m;
static HvCpu cpus[HV_MAX_CPUS];
static pthread_t sec_threads[HV_MAX_CPUS];
static int ncpus = 1;
static HvWinVirt board;
static HvDisk disk0 = {.fd = -1};
static HvDisk firmware_disk = {.fd = -1, .readonly = 1};
static HvDisk disk1 = {.fd = -1, .readonly = 1};
static HvXhci *usb_input;
static HvXhci *usb_camera;
static HvDisk desktop_media = {.fd = -1, .readonly = 1};
static HvNvme *desktop_nvme;
static HvVirtioBlk *virtio_disks[3];
static int virtio_storage;
static int net_on;
static int share_on;
static _Atomic int stop_requested;

static os_unfair_lock storage_lock = OS_UNFAIR_LOCK_INIT;
static os_unfair_lock display_lock = OS_UNFAIR_LOCK_INIT;
static CFTypeRef display_layer;
static int display_layer_set;
static int display_layer_fill;
static _Atomic(HvFbDisplay *) display_fb;
static _Atomic uint64_t requested_gpu_mode;

static void (*exit_cb)(int reason);
static pthread_t kicker;
static int kicker_started;

int hv_winvm_share_up(void) { return share_on && hv_net_share_up(); }
HvMachine *hv_winvm_machine(void) { return &m; }
HvWinVirt *hv_winvm_board(void) { return &board; }

const char *hv_winvm_reason_name(int r) {
    switch (r) {
    case HV_EXIT_HALT: return "halt";
    case HV_EXIT_WFI: return "wfi with nothing to wake it";
    case HV_EXIT_UNSUPPORTED: return "unsupported instruction";
    case HV_EXIT_FAULT_LOOP: return "fault loop on exception vector";
    default: return "other";
    }
}

static void board_poll(void) {
    if (atomic_load_explicit(&requested_gpu_mode, memory_order_relaxed)) {
        uint64_t mode = atomic_exchange_explicit(&requested_gpu_mode, 0, memory_order_relaxed);
        if (mode == UINT64_MAX) mode = 0;
        if (board.gpu) hv_virtio_gpu_set_mode(board.gpu, mode >> 32, (uint32_t)mode);
    }
    if (board.gpu) hv_virtio_gpu_poll(board.gpu);
    if (net_on) hv_net_poll();
    if (virtio_storage) {
        for (size_t i = 0; i < 3; i++) hv_virtio_blk_poll(virtio_disks[i]);
        /* EDK2 uses NVMe, while the Armbian kernel probes the modern VirtIO disk. */
        if (board.nvme0 && virtio_disks[0] && (virtio_disks[0]->vio.status & 4)) {
            board.pcie->dev[board.nvme0->pci.slot] = NULL;
        }
    }
}

void hv_winvm_request_display_mode(uint32_t width, uint32_t height) {
    uint64_t mode = (uint64_t)width << 32 | height;
    atomic_store_explicit(&requested_gpu_mode, mode ? mode : UINT64_MAX, memory_order_relaxed);
}

static int fail(char *err, size_t n, const char *msg) {
    if (err && n) snprintf(err, n, "%s", msg);
    return -1;
}

static struct sigaction prior_ill, prior_bus, prior_segv;
static void on_ill(int sig, siginfo_t *info, void *ctx) {
    ucontext_t *uc = ctx;
    uint64_t pc = uc->uc_mcontext->__ss.__pc;
    uint64_t rx = (uint64_t)(uintptr_t)m.jit.base;
    uint64_t size = (uint64_t)m.jit.capacity * 4;
    int in_rx = pc >= rx && pc < rx + size;
    if (sig == SIGILL || in_rx) {
        fprintf(stderr, "winvm: signal %d in JIT: host_pc=%llx (rx=%llx +%lld) addr=%p\n",
                sig, (unsigned long long)pc, (unsigned long long)rx, (long long)(pc - rx), info->si_addr);
        for (int i = 0; i < ncpus; i++) {
            fprintf(stderr, "  cpu %d: guest_pc=%llx el=%u sctlr=%llx\n",
                    i, (unsigned long long)cpus[i].pc, cpus[i].el, (unsigned long long)cpus[i].sctlr_el1);
        }
        fflush(stderr);
    }
    struct sigaction *prior = sig == SIGILL ? &prior_ill : sig == SIGBUS ? &prior_bus : &prior_segv;
    sigaction(sig, prior, NULL);
}

static void prepare_cpu_thread(void) {
    static __thread int done;
    if (done) return;
    done = 1;
    stack_t ss = {.ss_sp = malloc(1u << 16), .ss_size = 1u << 16, .ss_flags = 0};
    if (ss.ss_sp) sigaltstack(&ss, NULL);
    sigset_t set;
    sigfillset(&set);
    sigdelset(&set, SIGSEGV);
    sigdelset(&set, SIGBUS);
    sigdelset(&set, SIGILL);
    sigdelset(&set, SIGTRAP);
    sigdelset(&set, SIGFPE);
    pthread_sigmask(SIG_BLOCK, &set, NULL);

    const char *q = getenv("HV_QOS");
#if TARGET_OS_IPHONE
    /* Schedule guest vCPUs on P-cores while staying strictly below UI (USER_INTERACTIVE) */
    qos_class_t c = QOS_CLASS_USER_INITIATED;
#else
    qos_class_t c = QOS_CLASS_USER_INTERACTIVE;
#endif
    if (q && !strcmp(q, "ui")) c = QOS_CLASS_USER_INTERACTIVE;
    else if (q && !strcmp(q, "init")) c = QOS_CLASS_USER_INITIATED;
    else if (q && !strcmp(q, "default")) c = QOS_CLASS_DEFAULT;
    if (c != QOS_CLASS_DEFAULT) pthread_set_qos_class_self_np(c, 0);
}

void hv_winvm_set_display_layer(void *layer, int fill) {
    CFTypeRef retained = layer ? CFRetain(layer) : NULL;
    os_unfair_lock_lock(&display_lock);
    CFTypeRef previous = display_layer;
    display_layer = retained;
    display_layer_set = 1;
    display_layer_fill = fill;
    HvFbDisplay *fb = atomic_load_explicit(&display_fb, memory_order_acquire);
    if (fb) hv_fb_metal_set_layer(fb, layer, fill);
    os_unfair_lock_unlock(&display_lock);
    if (previous) CFRelease(previous);
}

int hv_winvm_display_size(uint32_t *w, uint32_t *h) {
    HvFbDisplay *fb = atomic_load_explicit(&display_fb, memory_order_acquire);
    if (!fb) return -1;
    const uint8_t *px = NULL;
    uint32_t fw = 0, fh = 0, st = 0;
    if (hv_fb_display_lock_frame(fb, &px, &fw, &fh, &st, NULL) != 0) return -1;
    hv_fb_display_unlock_frame(fb);
    if (w) *w = fw;
    if (h) *h = fh;
    return 0;
}

void hv_winvm_prefer_virtual_display(int prefer) {
    HvFbDisplay *fb = atomic_load_explicit(&display_fb, memory_order_acquire);
    hv_fb_display_prefer_scanout(fb, prefer);
}

uint64_t hv_winvm_display_frames(void) {
    HvFbDisplay *fb = atomic_load_explicit(&display_fb, memory_order_acquire);
    return fb ? hv_fb_metal_frames(fb) : 0;
}

int hv_winvm_save_png(const char *path) {
    HvFbDisplay *fb = atomic_load_explicit(&display_fb, memory_order_acquire);
    return fb ? hv_fb_save_png(fb, path) : -1;
}

int hv_winvm_set_desktop_devices(int firmware_display, int use_usb_input) {
    /* FreeBSD uses the EFI framebuffer and depends on USB HID. */
    int enable_usb = firmware_display || use_usb_input;
    if (enable_usb && !usb_input) {
        usb_input = hv_xhci_create(&m, board.pcie);
        if (!usb_input) return -1;
    }
    if (usb_input) {
        board.pcie->dev[usb_input->pci.slot] = enable_usb ? &usb_input->pci : NULL;
    }
    /* FreeBSD 15.1 stalls in the modern VirtIO GPU probe. Keep its EFI framebuffer. */
    if (board.gpu) {
        board.pcie->dev[board.gpu->pci.slot] = firmware_display ? NULL : &board.gpu->pci;
    }
    board.usb = enable_usb ? usb_input : NULL;
    if (board.gamepad) {
        HvPciDev *gamepad = &board.gamepad->vio.pci;
        board.pcie->dev[gamepad->slot] = enable_usb ? NULL : gamepad;
    }
    return 0;
}

void hv_winvm_set_virtio_storage(int enabled) {
    HvDisk *disks[] = {&disk0, &disk1, &desktop_media};
    HvNvme *nvme[] = {board.nvme0, board.nvme1, desktop_nvme};
    if (board.nvme0) {
        firmware_disk = disk0;
        firmware_disk.readonly = 1;
        board.nvme0->disk = enabled ? &firmware_disk : &disk0;
    }
    for (size_t i = 0; i < 3; i++) {
        if (nvme[i]) board.pcie->dev[nvme[i]->pci.slot] = !enabled || i == 0 ? &nvme[i]->pci : NULL;
        if (enabled && !virtio_disks[i] && disks[i]->fd >= 0) {
            virtio_disks[i] = hv_virtio_blk_create(&m, board.pcie, disks[i], HV_VBLK_PLAIN);
        }
        HvVirtioBlk *disk = virtio_disks[i];
        if (disk) {
            hv_virtio_blk_refresh_disk(disk);
        board.pcie->dev[disk->vio.pci.slot] =
                enabled && disks[i]->fd >= 0 && (i != 2 || disk1.readonly) ? &disk->vio.pci : NULL;
        }
    }
    virtio_storage = enabled;
}

static void finish_virtio_requests(void) {
    if (!virtio_storage) return;
    for (size_t i = 0; i < 3; i++) {
        HvVirtioBlk *disk = virtio_disks[i];
        if (!disk) continue;
        while (disk->published != disk->submitted) hv_virtio_blk_drain(disk);
        hv_virtio_reset(&disk->vio);
    }
}

void hv_winvm_set_touchscreen(int enabled) {
    hv_virtio_input_set_touchscreen(board.tablet, enabled);
}

void hv_winvm_share_camera(int enabled) {
    if (!usb_camera) return;
    atomic_store(&usb_camera->camera_connected, enabled);
    hv_machine_wake(&m);
}

int hv_winvm_camera_streaming(void) {
    return usb_camera && atomic_load(&usb_camera->camera_connected) &&
        hv_usb_camera_streaming(usb_camera->camera);
}

void hv_winvm_camera_frame(const uint8_t *bytes, uint32_t length) {
    if (!hv_winvm_camera_streaming()) return;
    hv_usb_camera_frame(usb_camera->camera, bytes, length);
    hv_machine_wake(&m);
}

int hv_winvm_share_microphone(int enabled) {
    if (enabled && !board.hda) return -1;
    return hv_audio_allow_capture(enabled);
}

void hv_winvm_set_audio_output(int enabled) {
    hv_audio_set_hda_output(board.hda, enabled);
}

int hv_winvm_set_android_media(int enabled) {
    if (enabled && !usb_camera) {
        HvUsbCamera *camera = hv_usb_camera_create();
        if (!camera) return -1;
        usb_camera = hv_xhci_create_camera(&m, board.pcie, camera);
        if (!usb_camera) {
            hv_usb_camera_destroy(camera);
            return -1;
        }
    }
    if (usb_camera) {
        hv_winvm_share_camera(0);
        hv_usb_camera_reset(usb_camera->camera);
        board.pcie->dev[usb_camera->pci.slot] = enabled ? &usb_camera->pci : NULL;
    }
    board.camera_usb = enabled ? usb_camera : NULL;
    hv_audio_allow_capture(0);
    if (enabled) hv_audio_attach_hda_input(board.hda);
    else if (board.hda) board.hda->backend = (HvHdaBackend){0};
    return 0;
}

int hv_winvm_set_cpu_count(int count) {
    if (hv_winvirt_set_cpu_count(&board, count) != 0) return -1;
    ncpus = count;
    m.big_lock_on = ncpus > 1 && getenv("HV_BIG_LOCK") != NULL;
    return 0;
}

int hv_winvm_create(const HvWinVmConfig *c, char *err, size_t errlen) {
    if (!c || !c->code_fd || !c->vars_fd)
        return fail(err, errlen, "UEFI firmware (code.fd) and NVRAM (vars.fd) are required.");

    atomic_store(&stop_requested, 0);

    struct sigaction ill = {.sa_flags = SA_SIGINFO | SA_ONSTACK};
    ill.sa_sigaction = on_ill;
    sigaction(SIGILL, &ill, &prior_ill);
    sigaction(SIGBUS, &ill, &prior_bus);
    sigaction(SIGSEGV, &ill, &prior_segv);
    signal(SIGPIPE, SIG_IGN);

    HvDisk *d0_ptr = NULL, *d1_ptr = NULL;
    if (c->disk0 && *c->disk0) {
        if (hv_disk_open(&disk0, c->disk0, 0, 0) != 0)
            return fail(err, errlen, "Cannot open primary NVMe disk image.");
        d0_ptr = &disk0;
    }
    if (c->disk1 && *c->disk1) {
        if (hv_disk_open(&disk1, c->disk1, 0, !c->disk1_writable) != 0)
            return fail(err, errlen, "Cannot open secondary/installer disk image.");
        d1_ptr = &disk1;
    }
    if (c->desktop_media) {
        if (hv_disk_open(&desktop_media, c->desktop_media, 0, 1) != 0)
            return fail(err, errlen, "Cannot open the desktop setup disk.");
        /* Keep the cloud-init controller at the same PCI address when an imported guest has no seed. */
        d1_ptr = &disk1;
    }

    size_t jit = c->jit_bytes ? c->jit_bytes : ((size_t)768 << 20);
    int r = c->jit_rx ? hv_machine_init_jit(&m, c->jit_rx, c->jit_rw, jit) : hv_machine_init(&m, jit);
    if (r != 0) return fail(err, errlen, "Cannot initialize ARM64 JIT region (is JIT active?).");

    m.log = c->log;
    m.stats_interval = c->stats_interval;
    if (getenv("HV_SLOW_MEM")) m.slow_mem = 1;
    ncpus = c->ncpus < 1 ? 1 : c->ncpus > HV_MAX_CPUS ? HV_MAX_CPUS : c->ncpus;
    m.big_lock_on = ncpus > 1 && getenv("HV_BIG_LOCK") != NULL;

    uint64_t ram_bytes = (c->ram_mb ? c->ram_mb : 4096ULL) << 20;
    static const uint8_t mac[6] = {0x02, 0x57, 0x49, 0x4e, 0x00, 0x01};
    if (hv_winvirt_create(&board, &m, cpus, ncpus, ram_bytes, c->prealloc_ram, c->code_fd, c->vars_fd,
                          d0_ptr, d1_ptr, mac, c->enable_sound) != 0) {
        return fail(err, errlen, "Cannot create virtual ARM64 board (insufficient RAM or missing firmware).");
    }
    if (desktop_media.fd >= 0) {
        desktop_nvme = hv_nvme_create(&m, board.pcie, &desktop_media, "UBUNTUIOSGUI");
        board.keyboard = hv_virtio_input_create(&m, board.pcie, HV_VINPUT_KEYBOARD);
        board.tablet = hv_virtio_input_create(&m, board.pcie, HV_VINPUT_TABLET);
        board.gpu = hv_virtio_gpu_create(&m, board.pcie, board.fb);
        if (!board.gpu) return fail(err, errlen, "Cannot create the virtual display.");
#ifdef LINTRA_WITH_VENUS
        const char *enable_venus = getenv("LINTRA_VENUS");
        if (enable_venus && !strcmp(enable_venus, "1")) {
            if (hv_venus_open(&venus_backend, board.fb) ||
                hv_virtio_gpu_attach_backend(board.gpu, &venus_backend)) {
                hv_venus_close(&venus_backend);
                return fail(err, errlen, "Cannot initialize the experimental Venus renderer.");
            }
        }
#endif
    }
    if (hv_winvm_set_desktop_devices(c->firmware_desktop, c->usb_input) != 0)
        return fail(err, errlen, "Cannot create the virtual USB keyboard and tablet.");
    if (c->virtio_storage) hv_winvm_set_virtio_storage(1);
    if (c->touchscreen) hv_winvm_set_touchscreen(1);
    if (c->android_media && hv_winvm_set_android_media(1) != 0)
        return fail(err, errlen, "Cannot create the virtual webcam.");
    if (desktop_media.fd >= 0) {
        board.gamepad = hv_virtio_input_create(&m, board.pcie, HV_VINPUT_GAMEPAD);
        if (!board.gamepad) return fail(err, errlen, "Cannot create the virtual gamepad.");
        if (board.usb) board.pcie->dev[board.gamepad->vio.pci.slot] = NULL;
    }
    hv_winvirt_reset_cpu(&board);

    share_on = 0;
    if (c->share_dir && *c->share_dir && c->share_sock && *c->share_sock) {
        int result = c->share_page ? hv_share_start_transfer(c->share_dir, c->share_sock, c->share_page)
                                   : hv_share_start(c->share_dir, c->share_sock, NULL);
        if (result == 0) {
            hv_net_set_share_socket(c->share_sock);
            share_on = 1;
        }
    }
    if (board.net && !c->no_net) {
        if (hv_net_attach(&m, board.net) == 0) net_on = 1;
        else fprintf(stderr, "winvm: user-mode SLIRP networking unavailable\n");
    }
    if (board.hda && c->enable_sound) hv_audio_attach_hda(board.hda);
    board.poll = board_poll;

    os_unfair_lock_lock(&display_lock);
    if (display_layer_set && board.fb) hv_fb_metal_set_layer(board.fb, (void *)display_layer, display_layer_fill);
    atomic_store_explicit(&display_fb, board.fb, memory_order_release);
    os_unfair_lock_unlock(&display_lock);

    return 0;
}

static void *kicker_thread(void *unused) {
    (void)unused;
    while (!atomic_load_explicit(&stop_requested, memory_order_relaxed)) {
#if TARGET_OS_IPHONE
        usleep(2500);
#else
        usleep(1000);
#endif
        hv_machine_kick_all(&m);
    }
    return NULL;
}

static void *secondary_thread(void *arg) {
    HvCpu *c = arg;
    prepare_cpu_thread();
    int r = hv_run(c);
    if (!c->halted) {
        fprintf(stderr, "winvm: cpu %u stopped (%s) at pc=%llx el=%u\n",
                c->index, hv_winvm_reason_name(r), (unsigned long long)c->pc, c->el);
    }
    return NULL;
}

static void spawn_secondaries(void) {
    pthread_attr_t attr;
    pthread_attr_init(&attr);
    pthread_attr_setstacksize(&attr, 8u << 20);
    for (int i = 1; i < ncpus; i++) {
        pthread_create(&sec_threads[i], &attr, secondary_thread, &cpus[i]);
    }
    pthread_attr_destroy(&attr);
}

static void join_secondaries(void) {
    for (int i = 1; i < ncpus; i++) {
        cpus[i].halted = 1;
        hv_cpu_wake(&cpus[i]);
    }
    hv_machine_kick_all(&m);
    for (int i = 1; i < ncpus; i++) {
        if (sec_threads[i]) {
            pthread_join(sec_threads[i], NULL);
            sec_threads[i] = 0;
        }
    }
}

void hv_winvm_flush_disks(void) {
    os_unfair_lock_lock(&storage_lock);
    if (disk0.fd >= 0) hv_disk_sync(&disk0);
    if (disk1.fd >= 0 && !disk1.readonly) hv_disk_sync(&disk1);
    os_unfair_lock_unlock(&storage_lock);
}

int hv_winvm_replace_storage(const char *vars, const char *disk, const char *disk1_path,
                             int disk1_writable, char *err, size_t errlen) {
    HvDisk next_disk = {.fd = -1};
    HvDisk next_secondary = {.fd = -1, .readonly = 1};
    if (!board.nvme0 || !board.nvme1 || (disk && hv_disk_open(&next_disk, disk, 0, 0) != 0))
        return fail(err, errlen, "Cannot open the selected guest disk.");
    if (disk1_path && hv_disk_open(&next_secondary, disk1_path, 0, !disk1_writable) != 0) {
        hv_disk_close(&next_disk);
        return fail(err, errlen, "Cannot open the selected guest's second disk.");
    }

    os_unfair_lock_lock(&storage_lock);
    if (hv_disk_sync(&disk0) != 0 ||
        (disk1.fd >= 0 && !disk1.readonly && hv_disk_sync(&disk1) != 0) ||
        hv_pflash_replace_vars(board.flash1, vars) != 0) {
        os_unfair_lock_unlock(&storage_lock);
        hv_disk_close(&next_disk);
        hv_disk_close(&next_secondary);
        return fail(err, errlen, "Cannot switch guest disks and UEFI settings.");
    }
    hv_disk_close(&disk0);
    hv_disk_close(&disk1);
    disk0 = next_disk;
    disk1 = next_secondary;
    os_unfair_lock_unlock(&storage_lock);

    /* Guests reuse one VM allocation. The selected guest starts with clean RAM. */
    if (disk) memset(board.ram, 0, (size_t)board.ram_size);
    return 0;
}

static void reset_guest(void) {
    if (virtio_storage && board.nvme0) {
        board.pcie->dev[board.nvme0->pci.slot] = &board.nvme0->pci;
    }
    /* Reset GIC, ITS, PCIe, and pflash state for warm reboot */
    if (board.gic) {
        pthread_mutex_lock(&board.gic->mu);
        board.gic->ctlr = 0;
        memset(board.gic->enabled, 0, sizeof board.gic->enabled);
        memset(board.gic->latch, 0, sizeof board.gic->latch);
        memset(board.gic->level, 0, sizeof board.gic->level);
        memset(board.gic->active, 0, sizeof board.gic->active);
        memset(board.gic->spi_on, 0, sizeof board.gic->spi_on);
        for (int c = 0; c < HV_MAX_CPUS; c++) {
            memset(&board.gic->cpu[c], 0, sizeof board.gic->cpu[c]);
            board.gic->cpu[c].waker = 6;
            for (int q = 0; q < 16; q++) board.gic->cpu[c].edge[q] = 1;
            m.percpu[c].irq_line = 0;
            m.percpu[c].fiq_line = 0;
        }
        pthread_mutex_unlock(&board.gic->mu);
    }
    hv_gicv3_its_reset(board.its);
    if (board.gpu) hv_virtio_reset(board.gpu);
    hv_xhci_reset_gamepad(usb_input);
    if (board.gamepad) {
        hv_virtio_reset(&board.gamepad->vio);
        hv_virtio_input_reset_gamepad(board.gamepad);
    }
    hv_pcie_reset(board.pcie);
    if (board.flash1) {
        board.flash1->cmd = 0xff;
        board.flash1->wcycle = 0;
        board.flash1->status = 0x80;
    }
    if (board.fb) {
        pthread_mutex_lock(&board.fb->mu);
        board.fb->active = 0;
        pthread_mutex_unlock(&board.fb->mu);
    }
    hv_winvirt_reset_cpu(&board);
    m.flush_pending = 1;
}

void hv_winvm_prepare_restart(void) {
    reset_guest();
    atomic_store(&stop_requested, 0);
}

int hv_winvm_run_cpu0(void) {
    prepare_cpu_thread();
    for (;;) {
        int r = hv_run(&cpus[0]);
        int reboot = cpus[0].halted == 2 && !atomic_load(&stop_requested);
        if (virtio_storage || reboot) join_secondaries();
        finish_virtio_requests();
        hv_winvm_flush_disks();
        /* PSCI SYSTEM_RESET sets halted == 2: perform warm reboot without tearing down RAM/JIT! */
        if (reboot) {
            fprintf(stderr, "winvm: guest requested PSCI SYSTEM_RESET — rebooting...\n");
            hv_audio_shutdown();
            reset_guest();
            spawn_secondaries();
            continue;
        }
        return r;
    }
}

static void *cpu0_thread(void *unused) {
    (void)unused;
    int r = hv_winvm_run_cpu0();
    atomic_store(&stop_requested, 1);
    join_secondaries();
    if (kicker_started) pthread_join(kicker, NULL);
    kicker_started = 0;
    hv_winvm_share_camera(0);
    hv_audio_shutdown();
    if (exit_cb) exit_cb(r);
    return NULL;
}

void hv_winvm_start(int spawn_cpu0, void (*on_exit)(int reason)) {
    exit_cb = on_exit;
    spawn_secondaries();
    kicker_started = pthread_create(&kicker, NULL, kicker_thread, NULL) == 0;
    if (!spawn_cpu0 && kicker_started) pthread_detach(kicker);
    if (spawn_cpu0) {
        pthread_attr_t attr;
        pthread_attr_init(&attr);
        pthread_attr_setstacksize(&attr, 8u << 20);
        pthread_t ct;
        pthread_create(&ct, &attr, cpu0_thread, NULL);
        pthread_detach(ct);
        pthread_attr_destroy(&attr);
    }
}

void hv_winvm_stop(void) {
    atomic_store(&stop_requested, 1);
    hv_audio_shutdown();
    for (int i = 0; i < ncpus; i++) cpus[i].halted = 3;
    hv_machine_kick_all(&m);
    for (int i = 0; i < ncpus; i++) hv_cpu_wake(&cpus[i]);
    hv_winvm_flush_disks();
}

void hv_winvm_power_button(void) {
    hv_winvirt_power_button(&board);
}

void hv_winvm_key_hid(uint8_t usage, int down) {
    if (board.usb) hv_xhci_key(board.usb, usage, down);
    else if (board.keyboard) hv_winvm_key_linux(hv_key_hid_to_linux(usage), down);
}

void hv_winvm_key_linux(uint16_t code, int down) {
    if (board.usb) hv_xhci_key_linux(board.usb, code, down);
    else if (board.keyboard && code) {
        hv_virtio_input_send(board.keyboard, HV_EV_KEY, code, down != 0);
        hv_virtio_input_send(board.keyboard, HV_EV_SYN, 0, 0);
    }
}

void hv_winvm_tablet(double x_norm, double y_norm, uint8_t buttons, int8_t wheel) {
    if (!board.usb && !board.tablet) return;
    if (x_norm < 0.0) x_norm = 0.0;
    if (x_norm > 1.0) x_norm = 1.0;
    if (y_norm < 0.0) y_norm = 0.0;
    if (y_norm > 1.0) y_norm = 1.0;
    int ax = (int)(x_norm * HV_TABLET_MAX + 0.5);
    int ay = (int)(y_norm * HV_TABLET_MAX + 0.5);
    if (board.usb) hv_xhci_tablet(board.usb, ax, ay, buttons, wheel);
    else if (board.tablet) {
        hv_virtio_input_send(board.tablet, HV_EV_ABS, HV_ABS_X, ax);
        hv_virtio_input_send(board.tablet, HV_EV_ABS, HV_ABS_Y, ay);
        if (board.tablet->kind == HV_VINPUT_TOUCHSCREEN) {
            hv_virtio_input_send(board.tablet, HV_EV_KEY, HV_BTN_TOUCH, (buttons & 1) != 0);
        } else {
            hv_virtio_input_send(board.tablet, HV_EV_KEY, HV_BTN_LEFT, (buttons & 1) != 0);
            hv_virtio_input_send(board.tablet, HV_EV_KEY, HV_BTN_RIGHT, (buttons & 2) != 0);
            hv_virtio_input_send(board.tablet, HV_EV_KEY, HV_BTN_MIDDLE, (buttons & 4) != 0);
            if (wheel) hv_virtio_input_send(board.tablet, HV_EV_REL, HV_REL_WHEEL, wheel);
        }
        hv_virtio_input_send(board.tablet, HV_EV_SYN, 0, 0);
    }
}

void hv_winvm_gamepad(const HvVInputGamepadFrame *frame) {
    if (board.usb) hv_xhci_gamepad(board.usb, frame);
    else if (board.gamepad) hv_virtio_input_send_gamepad(board.gamepad, frame);
}

void hv_winvm_reset_gamepad(void) {
    if (board.usb) hv_xhci_reset_gamepad(board.usb);
    else if (board.gamepad) hv_virtio_input_reset_gamepad(board.gamepad);
}

void hv_winvm_send_ctrl_alt_del(void) {
    if (!board.usb) return;
    /* Left Ctrl (0xe0), Left Alt (0xe2), Delete (0x4c) */
    hv_xhci_key(board.usb, 0xe0, 1);
    hv_xhci_key(board.usb, 0xe2, 1);
    hv_xhci_key(board.usb, 0x4c, 1);
    hv_xhci_key(board.usb, 0x4c, 0);
    hv_xhci_key(board.usb, 0xe2, 0);
    hv_xhci_key(board.usb, 0xe0, 0);
}

void hv_winvm_usb_stats(int *kbd_ready, int *tab_ready, uint64_t *delivered) {
    HvXhci *x = board.usb;
    if (!x) {
        if (kbd_ready) *kbd_ready = 0;
        if (tab_ready) *tab_ready = 0;
        if (delivered) *delivered = 0;
        return;
    }
    pthread_mutex_lock(&x->mu);
    int ks = x->kbd_slot;
    int ts = x->tab_slot;
    if (kbd_ready) *kbd_ready = (ks >= 1 && ks <= HV_XHCI_SLOTS && x->slots[ks].ep_running[3]) ? 1 : 0;
    if (tab_ready) *tab_ready = (ts >= 1 && ts <= HV_XHCI_SLOTS && x->slots[ts].ep_running[3]) ? 1 : 0;
    if (delivered) *delivered = x->delivered;
    pthread_mutex_unlock(&x->mu);
}

void hv_winvm_engine_stats(uint64_t *jit_used_bytes, uint64_t *jit_cap_bytes,
                           uint64_t *jit_full_flushes, uint64_t *wfi_ticks) {
    if (jit_used_bytes) *jit_used_bytes = (uint64_t)m.jit.used * 4ull;
    if (jit_cap_bytes) *jit_cap_bytes = (uint64_t)m.jit.capacity * 4ull;
    if (jit_full_flushes) *jit_full_flushes = m.stats.flush_full;
    if (wfi_ticks) *wfi_ticks = m.stats.wfi_ticks;
}
