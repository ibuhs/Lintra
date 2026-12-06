/* SPDX-License-Identifier: GPL-2.0-or-later */
#include "virtio_gpu.h"

#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum {
    Q_DESC = 0x000, Q_AVAIL = 0x100, Q_USED = 0x200, Q_SIZE = 8,
    REQUESTS = 0x400, RESPONSES = 0x800, BUFFER_SIZE = 128,
    GPU_BAR = 4, GPU_NOTIFY = 0x3000,
    CREATE_2D = 0x0101, SET_SCANOUT = 0x0103, GET_CAPSET_INFO = 0x0108, GET_CAPSET = 0x0109,
    SET_SCANOUT_BLOB = 0x010d, CTX_DESTROY = 0x0201, SUBMIT_3D = 0x0207,
    MAP_BLOB = 0x0208, UNMAP_BLOB = 0x0209, SHM_BAR = 2, SHM_SIZE = 0x4000,
    OK = 0x1100, CAPSET_INFO = 0x1102, CAPSET = 0x1103, MAP_INFO = 0x1106,
    UNSUPPORTED = 0x1200, BAD_RESOURCE = 0x1203, BAD_CONTEXT = 0x1204, BAD_PARAM = 0x1205,
};

typedef struct Header {
    uint32_t type, flags;
    uint64_t fence;
    uint32_t context;
    uint8_t ring;
    uint8_t padding[3];
} Header;

typedef struct Descriptor {
    uint64_t address;
    uint32_t length;
    uint16_t flags, next;
} Descriptor;

typedef struct Renderer {
    uint32_t capset;
    uint64_t tokens[5], ready;
    unsigned calls, fences, resets, mapped, unmapped, scanout;
    uint8_t blob[8192];
} Renderer;

static _Alignas(16) uint8_t ram[0x1000];
static unsigned interrupts;

void *hv_phys_ptr(HvMachine *m, uint64_t address, uint64_t length) {
    (void)m;
    return address <= sizeof ram && length <= sizeof ram - address ? ram + address : NULL;
}

void hv_pci_init(HvPciDev *d, uint16_t vendor, uint16_t device, uint32_t class_rev,
                 uint16_t sub_vendor, uint16_t sub_id) {
    (void)d; (void)vendor; (void)device; (void)class_rev; (void)sub_vendor; (void)sub_id;
}

void hv_pci_add_bar(HvPciDev *d, int bar, uint64_t size, int is64) {
    (void)d; (void)bar; (void)size; (void)is64;
}

void hv_pci_add_bar_flags(HvPciDev *d, int bar, uint64_t size, int is64, int prefetch) {
    assert(bar == SHM_BAR && size == SHM_SIZE && is64 && prefetch);
    d->bar_size[bar] = size;
}

void hv_pci_set_intx(HvPciDev *d, int level) {
    (void)d;
    if (level) interrupts++;
}

int hv_pcie_attach(HvPcie *bus, HvPciDev *dev) {
    (void)bus; (void)dev;
    return 0;
}

int hv_fb_display_set_scanout(HvFbDisplay *fb, uint32_t w, uint32_t h, const uint8_t *pixels, uint32_t stride) {
    (void)fb; (void)w; (void)h; (void)pixels; (void)stride;
    return 0;
}

void hv_fb_display_update_scanout(HvFbDisplay *fb, uint32_t x, uint32_t y, uint32_t w, uint32_t h,
                                 const uint8_t *pixels, uint32_t stride) {
    (void)fb; (void)x; (void)y; (void)w; (void)h; (void)pixels; (void)stride;
}

void hv_fb_display_clear_scanout(HvFbDisplay *fb) {
    (void)fb;
}

static int capset_info(void *opaque, uint32_t index, HvGpuCapset *capset) {
    Renderer *renderer = opaque;
    assert(index == 0);
    *capset = (HvGpuCapset){renderer->capset, 2, 16};
    return 0;
}

static int capset_data(void *opaque, uint32_t id, uint32_t version, void *data, uint32_t size) {
    Renderer *renderer = opaque;
    assert(id == renderer->capset && version == 2 && size == 16);
    memset(data, 0xab, size);
    return 0;
}

static uint32_t control(void *opaque, HvMachine *m, const void *request, uint32_t size) {
    (void)m;
    Renderer *renderer = opaque;
    const Header *header = request;
    const uint32_t *args = (const uint32_t *)(header + 1);
    if (header->type == CTX_DESTROY) return OK;
    if (header->type == SET_SCANOUT_BLOB) {
        assert(size == sizeof(Header) + 72 && !args[4]);
        renderer->scanout = args[5];
        return OK;
    }
    assert(header->type == SUBMIT_3D && header->context == 7);
    assert(size == sizeof(Header) + 12 && args[0] == 4 && args[2] == 0xdeadbeef);
    renderer->calls++;
    return OK;
}

static int owns_resource(void *opaque, uint32_t id) {
    (void)opaque;
    return id == 1 || id == 2;
}

static int map_blob(void *opaque, uint32_t resource_id, void **bytes, uint64_t *size, uint32_t *map_info) {
    Renderer *renderer = opaque;
    assert(resource_id == 1 || resource_id == 2);
    renderer->mapped++;
    *bytes = renderer->blob;
    *size = sizeof renderer->blob;
    *map_info = 1;
    return 0;
}

static void unmap_blob(void *opaque, uint32_t resource_id) {
    Renderer *renderer = opaque;
    assert(resource_id == 1 || resource_id == 2);
    renderer->unmapped++;
}

static int queue_fence(void *opaque, uint32_t context, uint8_t ring, int context_specific, uint64_t token) {
    Renderer *renderer = opaque;
    assert(context == 7 && ring < 2 && context_specific && renderer->fences < 5);
    renderer->tokens[renderer->fences++] = token;
    return 0;
}

static void poll_renderer(void *opaque, void (*retire)(void *, uint64_t), void *retire_opaque) {
    Renderer *renderer = opaque;
    if (renderer->ready) {
        retire(retire_opaque, renderer->ready);
        renderer->ready = 0;
    }
}

static void reset_renderer(void *opaque) {
    Renderer *renderer = opaque;
    renderer->resets++;
}

static void setup_queue(HvVirtio *v, uint32_t features) {
    memset(ram, 0, sizeof ram);
    v->pci.bar_write(&v->pci, GPU_BAR, 0x0c, features, 4);
    v->pci.bar_write(&v->pci, GPU_BAR, 0x18, Q_SIZE, 2);
    v->pci.bar_write(&v->pci, GPU_BAR, 0x20, Q_DESC, 4);
    v->pci.bar_write(&v->pci, GPU_BAR, 0x28, Q_AVAIL, 4);
    v->pci.bar_write(&v->pci, GPU_BAR, 0x30, Q_USED, 4);
    v->pci.bar_write(&v->pci, GPU_BAR, 0x1c, 1, 2);
    v->pci.bar_write(&v->pci, GPU_BAR, 0x14, 15, 1);
}

static void submit(unsigned slot, Header header, const uint32_t *args, uint32_t bytes) {
    assert(slot < Q_SIZE / 2 && sizeof header + bytes <= BUFFER_SIZE);
    const unsigned request = REQUESTS + BUFFER_SIZE * slot;
    const unsigned response = RESPONSES + BUFFER_SIZE * slot;
    memcpy(ram + request, &header, sizeof header);
    if (bytes) memcpy(ram + request + sizeof header, args, bytes);
    memset(ram + response, 0, BUFFER_SIZE);
    Descriptor chain[2] = {
        {request, sizeof header + bytes, 1, 2 * slot + 1},
        {response, BUFFER_SIZE, 2, 0},
    };
    memcpy(ram + Q_DESC + 2 * slot * sizeof(Descriptor), chain, sizeof chain);
    uint16_t *avail = (uint16_t *)(ram + Q_AVAIL);
    avail[2 + avail[1] % Q_SIZE] = 2 * slot;
    avail[1]++;
}

static void notify(HvVirtio *v) {
    v->pci.bar_write(&v->pci, GPU_BAR, GPU_NOTIFY, 0, 2);
}

static unsigned used(void) {
    uint16_t result;
    memcpy(&result, ram + Q_USED + 2, sizeof result);
    return result;
}

static Header response(unsigned slot) {
    Header result;
    memcpy(&result, ram + RESPONSES + BUFFER_SIZE * slot, sizeof result);
    return result;
}

int main(void) {
    HvVirtio *v = hv_virtio_gpu_create(NULL, NULL, NULL);
    assert(v && v->features == (HV_VIRTIO_F_VERSION_1 | (1u << 1)) && !v->config[12]);
    setup_queue(v, (uint32_t)v->features);
    submit(0, (Header){.type = CREATE_2D}, (uint32_t[]){1, 1, 32, 32}, 16);
    submit(1, (Header){.type = GET_CAPSET_INFO}, (uint32_t[]){0, 0}, 8);
    notify(v);
    assert(used() == 2 && response(0).type == OK && response(1).type == UNSUPPORTED);

    hv_virtio_reset(v);
    Renderer renderer = {.capset = 4}; /* Venus requires shared memory. */
    HvGpuBackend backend = {
        .opaque = &renderer,
        .features = HV_GPU_F_VIRGL | HV_GPU_F_CONTEXT_INIT,
        .capset_count = 1,
        .capset_info = capset_info,
        .capset_data = capset_data,
        .control = control,
        .queue_fence = queue_fence,
        .poll = poll_renderer,
        .reset = reset_renderer,
    };
    assert(hv_virtio_gpu_attach_backend(v, &backend) < 0 && !v->config[12]);
    renderer.capset = 2;
    assert(hv_virtio_gpu_attach_backend(v, &backend) == 0);
    assert((v->features & backend.features) == backend.features && v->config[12] == 1);

    setup_queue(v, (uint32_t)v->features);
    submit(0, (Header){.type = GET_CAPSET_INFO}, (uint32_t[]){0, 0}, 8);
    submit(1, (Header){.type = GET_CAPSET}, (uint32_t[]){2, 2}, 8);
    submit(2, (Header){.type = SUBMIT_3D, .context = 7}, (uint32_t[]){8, 0, 0xdeadbeef}, 12);
    notify(v);
    assert(used() == 3 && response(0).type == CAPSET_INFO && response(1).type == CAPSET);
    assert(ram[RESPONSES + BUFFER_SIZE + sizeof(Header)] == 0xab);
    assert(response(2).type == BAD_PARAM && !renderer.calls);

    for (unsigned i = 0; i < 3; i++) {
        Header request = {.type = SUBMIT_3D, .flags = 3, .fence = i + 1, .context = 7, .ring = i == 1};
        submit(i, request, (uint32_t[]){4, 0, 0xdeadbeef}, 12);
    }
    unsigned previously_signaled = interrupts;
    notify(v);
    assert(used() == 3 && renderer.calls == 3 && interrupts == previously_signaled);
    renderer.ready = renderer.tokens[2];
    hv_virtio_gpu_poll(v);
    assert(used() == 5 && interrupts == previously_signaled + 1);
    assert(response(0).type == OK && response(0).fence == 1);
    assert(!response(1).type);
    assert(response(2).type == OK && response(2).fence == 3 && response(2).flags == 3);
    renderer.ready = renderer.tokens[1];
    hv_virtio_gpu_poll(v);
    assert(used() == 6 && response(1).type == OK && response(1).ring == 1);

    Header last = {.type = SUBMIT_3D, .flags = 3, .fence = 4, .context = 7};
    submit(3, last, (uint32_t[]){4, 0, 0xdeadbeef}, 12);
    notify(v);
    assert(used() == 6 && renderer.fences == 4);
    submit(2, (Header){.type = CTX_DESTROY, .context = 7}, NULL, 0);
    notify(v);
    assert(used() == 8 && response(2).type == OK && response(3).type == BAD_CONTEXT);
    renderer.ready = renderer.tokens[3];
    hv_virtio_gpu_poll(v);
    assert(used() == 8);

    last.fence = 5;
    submit(3, last, (uint32_t[]){4, 0, 0xdeadbeef}, 12);
    notify(v);
    assert(used() == 8 && renderer.fences == 5);
    hv_virtio_reset(v);
    renderer.ready = renderer.tokens[4];
    hv_virtio_gpu_poll(v);
    assert(used() == 8 && !response(3).type && renderer.resets == 1);
    free(v);

    v = hv_virtio_gpu_create(NULL, NULL, NULL);
    assert(v);
    renderer = (Renderer){.capset = 4};
    backend.features |= HV_GPU_F_RESOURCE_BLOB;
    backend.host_visible_size = SHM_SIZE;
    backend.owns_resource = owns_resource;
    backend.map_blob = map_blob;
    backend.unmap_blob = unmap_blob;
    assert(hv_virtio_gpu_attach_backend(v, &backend) == 0);
    assert(v->pci.bar_size[SHM_BAR] == SHM_SIZE && v->pci.config[0x71] == 0x88);
    assert(v->pci.config[0x8b] == 8 && v->pci.config[0x8c] == SHM_BAR && v->pci.config[0x8d] == 1);
    uint32_t visible_size;
    memcpy(&visible_size, v->pci.config + 0x94, sizeof visible_size);
    assert(visible_size == SHM_SIZE);
    setup_queue(v, (uint32_t)v->features);
    submit(0, (Header){.type = CREATE_2D}, (uint32_t[]){3, 1, 32, 32}, 16);
    submit(1, (Header){.type = CREATE_2D}, (uint32_t[]){1, 1, 32, 32}, 16);
    notify(v);
    assert(used() == 2 && response(0).type == OK && response(1).type == BAD_RESOURCE);
    assert(renderer.calls == 0);
    submit(0, (Header){.type = SET_SCANOUT_BLOB}, (uint32_t[18]){0, 0, 32, 32, 0, 1}, 72);
    notify(v);
    assert(response(0).type == OK && renderer.scanout == 1);
    submit(0, (Header){.type = SET_SCANOUT}, (uint32_t[]){0, 0, 32, 32, 0, 3}, 24);
    notify(v);
    assert(response(0).type == OK && !renderer.scanout);

    submit(0, (Header){.type = MAP_BLOB}, (uint32_t[]){1, 0, 0x1000, 0}, 16);
    submit(1, (Header){.type = MAP_BLOB}, (uint32_t[]){2, 0, 0x2000, 0}, 16);
    submit(2, (Header){.type = MAP_BLOB}, (uint32_t[]){2, 0, 0x3000, 0}, 16);
    submit(3, (Header){.type = MAP_BLOB}, (uint32_t[]){2, 0, 1, 0}, 16);
    notify(v);
    assert(used() == 8 && response(0).type == MAP_INFO && response(1).type == BAD_PARAM);
    assert(response(2).type == BAD_PARAM && response(3).type == BAD_PARAM);
    assert(renderer.mapped == 3 && renderer.unmapped == 2);
    assert(ram[RESPONSES + sizeof(Header)] == 1);

    v->pci.bar_write(&v->pci, SHM_BAR, 0x1008, 0xcafebabedeadbeef, 8);
    assert(renderer.blob[8] == 0xef);
    assert(v->pci.bar_read(&v->pci, SHM_BAR, 0x1008, 8) == 0xcafebabedeadbeef);
    assert(v->pci.bar_read(&v->pci, SHM_BAR, 0x2fff, 2) == UINT64_MAX);
    submit(0, (Header){.type = UNMAP_BLOB}, (uint32_t[]){1, 0}, 8);
    submit(1, (Header){.type = UNMAP_BLOB}, (uint32_t[]){1, 0}, 8);
    submit(2, (Header){.type = MAP_BLOB}, (uint32_t[]){2, 0, 0x1000, 0}, 16);
    notify(v);
    assert(response(0).type == OK && response(1).type == BAD_RESOURCE && response(2).type == MAP_INFO);
    assert(renderer.mapped == 4 && renderer.unmapped == 3);
    hv_virtio_reset(v);
    assert(renderer.unmapped == 4 && renderer.resets == 1);
    assert(v->pci.bar_read(&v->pci, SHM_BAR, 0x1008, 8) == UINT64_MAX);
    free(v);
    puts("VirtIO GPU transport checks passed");
    return 0;
}
