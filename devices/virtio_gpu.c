/* SPDX-License-Identifier: GPL-2.0-or-later */
#include "virtio_gpu.h"

#include <stdbool.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

/* VirtIO §5.7, split queues and little-endian GPU commands. */
enum {
    GPU_GET_DISPLAY_INFO = 0x0100,
    GPU_CREATE_2D = 0x0101,
    GPU_UNREF = 0x0102,
    GPU_SET_SCANOUT = 0x0103,
    GPU_FLUSH = 0x0104,
    GPU_TRANSFER = 0x0105,
    GPU_ATTACH_BACKING = 0x0106,
    GPU_DETACH_BACKING = 0x0107,
    GPU_GET_CAPSET_INFO = 0x0108,
    GPU_GET_CAPSET = 0x0109,
    GPU_GET_EDID = 0x010a,
    GPU_CREATE_BLOB = 0x010c,
    GPU_SET_SCANOUT_BLOB = 0x010d,
    GPU_CTX_CREATE = 0x0200,
    GPU_CTX_DESTROY = 0x0201,
    GPU_CTX_ATTACH_RESOURCE = 0x0202,
    GPU_CTX_DETACH_RESOURCE = 0x0203,
    GPU_CREATE_3D = 0x0204,
    GPU_TRANSFER_TO_HOST_3D = 0x0205,
    GPU_TRANSFER_FROM_HOST_3D = 0x0206,
    GPU_SUBMIT_3D = 0x0207,
    GPU_MAP_BLOB = 0x0208,
    GPU_UNMAP_BLOB = 0x0209,
    GPU_OK = 0x1100,
    GPU_DISPLAY_INFO = 0x1101,
    GPU_CAPSET_INFO = 0x1102,
    GPU_CAPSET = 0x1103,
    GPU_EDID = 0x1104,
    GPU_MAP_INFO = 0x1106,
    GPU_ERR_UNSPEC = 0x1200,
    GPU_ERR_OUT_OF_MEMORY = 0x1201,
    GPU_ERR_SCANOUT = 0x1202,
    GPU_ERR_RESOURCE = 0x1203,
    GPU_ERR_CONTEXT = 0x1204,
    GPU_ERR_PARAMETER = 0x1205,
    GPU_FORMAT_BGRA = 1,
    GPU_FORMAT_BGRX = 2,
    GPU_FLAG_FENCE = 1,
    GPU_FLAG_INFO_RING_IDX = 2,
    GPU_FEATURE_EDID = 1 << 1,
    GPU_CAPSET_VIRGL = 1,
    GPU_CAPSET_VIRGL2 = 2,
    GPU_CAPSET_VENUS = 4,
    GPU_MAX_CAPSETS = 3,
    GPU_SHM_BAR = 2,
    GPU_SHM_REGION = 1,
    GPU_MAX_BLOB_MAPPINGS = 256,
    GPU_SHM_PAGE_SIZE = 4096,
    GPU_MAP_CACHE_CACHED = 1,
    GPU_MAP_CACHE_WC = 3,
    GPU_MAX_BLOB_BYTES = 1u << 30,
    GPU_MAX_CAPSET_BYTES = 64 * 1024,
    GPU_MAX_SUBMIT_BYTES = 16 * 1024 * 1024,
    GPU_EVENT_DISPLAY = 1,
    GPU_DEFAULT_WIDTH = 1280,
    GPU_DEFAULT_HEIGHT = 960,
    GPU_MAX_RESOURCES = 32,
    GPU_MAX_BACKING_ENTRIES = 8192,
    GPU_MAX_RESOURCE_EDGE = (HV_DISPLAY_MAX_EDGE + 63u) & ~63u,
    GPU_RESOURCE_BUDGET = 96 * 1024 * 1024,
    EDID_BLOCK_BYTES = 128,
    EDID_BLOCK_COUNT = 4,
};

typedef struct GpuHeader {
    uint32_t type, flags;
    uint64_t fence;
    uint32_t context;
    uint8_t ring;
    uint8_t padding[3];
} GpuHeader;

typedef struct GpuReply {
    GpuHeader header;
    uint32_t map_info, padding;
} GpuReply;

typedef struct GpuFence {
    uint64_t token;
    HvVirtqElem elem;
    GpuReply response;
    uint32_t response_size;
    struct GpuFence *next;
} GpuFence;

typedef struct GpuBlobMapping {
    uint64_t offset, size;
    uint8_t *bytes;
    uint32_t resource_id;
} GpuBlobMapping;

typedef struct GpuRect {
    uint32_t x, y, width, height;
} GpuRect;

typedef struct GpuBacking {
    const uint8_t *bytes;
    uint32_t offset, length;
} GpuBacking;

typedef struct GpuResource {
    uint32_t id, width, height;
    uint8_t *pixels;
    GpuBacking *backing;
    uint32_t backing_count, backing_size;
} GpuResource;

typedef struct HvGpu {
    HvVirtio virtio;
    HvFbDisplay *display;
    GpuResource resources[GPU_MAX_RESOURCES];
    size_t allocated;
    uint32_t scanout_id;
    GpuRect scanout;
    uint32_t width, height;
    uint32_t edid_size;
    bool disconnected;
    uint64_t reconnect_after;
    uint8_t edid[EDID_BLOCK_COUNT * EDID_BLOCK_BYTES];
    HvGpuBackend backend;
    bool backend_handles_2d, backend_scanout;
    HvGpuCapset capsets[GPU_MAX_CAPSETS];
    GpuBlobMapping maps[GPU_MAX_BLOB_MAPPINGS];
    unsigned map_count, last_map;
    uint64_t (*virtio_bar_read)(HvPciDev *, int, uint64_t, unsigned);
    void (*virtio_bar_write)(HvPciDev *, int, uint64_t, uint64_t, unsigned);
    uint64_t next_fence;
    GpuFence *fences;
    bool pending_heads[HV_VIRTQ_MAX_SIZE];
    unsigned completed_fences;
} HvGpu;

_Static_assert(sizeof(GpuHeader) == 24, "VirtIO GPU control header");

static void detailed_timing(uint8_t *d, uint32_t w, uint32_t h) {
    /* Synthetic 60 Hz timing with reduced blanking for the virtual connector. */
    const uint32_t hb = 160, vb = 48;
    uint32_t clock = ((w + hb) * (h + vb) * 60 + 5000) / 10000;
    d[0] = (uint8_t)clock;
    d[1] = (uint8_t)(clock >> 8);
    d[2] = (uint8_t)w;
    d[3] = (uint8_t)hb;
    d[4] = (uint8_t)(((w >> 8) << 4) | (hb >> 8));
    d[5] = (uint8_t)h;
    d[6] = (uint8_t)vb;
    d[7] = (uint8_t)(((h >> 8) << 4) | (vb >> 8));
    d[8] = 48;
    d[9] = 32;
    d[10] = 0x34;
    d[12] = 250;
    d[13] = 188;
    d[17] = 0x1a;
}

static void checksum_edid_block(uint8_t block[EDID_BLOCK_BYTES]) {
    uint8_t sum = 0;
    for (size_t i = 0; i < EDID_BLOCK_BYTES - 1; i++) sum += block[i];
    block[EDID_BLOCK_BYTES - 1] = (uint8_t)-sum;
}

static void make_timing_extension(uint8_t block[EDID_BLOCK_BYTES],
                                  const uint16_t modes[][2], size_t count) {
    /* CTA-861 extension containing detailed timings and no data blocks. */
    block[0] = 0x02;
    block[1] = 0x03;
    block[2] = 4;
    for (size_t i = 0; i < count; i++)
        detailed_timing(block + 4 + i * 18, modes[i][0], modes[i][1]);
    checksum_edid_block(block);
}

static void make_edid(HvGpu *gpu, bool single_mode) {
    uint8_t *edid = gpu->edid;
    memset(edid, 0, sizeof gpu->edid);
    const uint8_t magic[] = {0, 255, 255, 255, 255, 255, 255, 0};
    memcpy(edid, magic, sizeof magic);
    edid[8] = 0x55; /* Vendor code UBU */
    edid[9] = 0x55;
    edid[10] = 1;
    edid[16] = 1;
    edid[17] = 36; /* 2026 */
    edid[18] = 1;
    edid[19] = 4;
    edid[20] = 0x80; /* Digital input */
    edid[21] = 25;
    edid[22] = 19;
    edid[23] = 120; /* Gamma 2.2 */
    edid[24] = 0x06; /* sRGB and preferred timing */
    memset(edid + 38, 1, 16);
    detailed_timing(edid + 54, gpu->width, gpu->height);
    if (single_mode) {
        checksum_edid_block(edid);
        gpu->edid_size = EDID_BLOCK_BYTES;
        return;
    }
    edid[35] = 0x01; /* 800 × 600 at 60 Hz */
    edid[36] = 0x08; /* 1024 × 768 at 60 Hz */
    const uint16_t standard_widths[] = {1152, 1440, 1600, 1920};
    for (size_t i = 0; i < sizeof standard_widths / sizeof standard_widths[0]; i++) {
        edid[38 + i * 2] = (uint8_t)(standard_widths[i] / 8 - 31);
        edid[39 + i * 2] = 0x40; /* 4:3 at 60 Hz */
    }
    detailed_timing(edid + 72, 2048, 1536);
    detailed_timing(edid + 90, 2732, 2048);
    detailed_timing(edid + 108, 2752, 2064);
    edid[126] = EDID_BLOCK_COUNT - 1;
    checksum_edid_block(edid);

    const uint16_t portrait_modes[6][2] = {
        {960, 1280}, {1080, 1920}, {1536, 2048},
        {1878, 2670}, {2048, 2732}, {2064, 2752},
    };
    const uint16_t phone_modes[6][2] = {
        {900, 1950}, {1206, 2622}, {1320, 2868},
        {1950, 900}, {2622, 1206}, {2868, 1320},
    };
    const uint16_t landscape_modes[2][2] = {{1920, 1080}, {2670, 1878}};
    make_timing_extension(edid + EDID_BLOCK_BYTES, portrait_modes, 6);
    make_timing_extension(edid + 2 * EDID_BLOCK_BYTES, phone_modes, 6);
    make_timing_extension(edid + 3 * EDID_BLOCK_BYTES, landscape_modes, 2);
    gpu->edid_size = sizeof gpu->edid;
}

static void gpu_config_write(HvVirtio *v, uint32_t off, uint64_t val, unsigned size) {
    if (off == 4 && size == 4 && (val & GPU_EVENT_DISPLAY)) {
        v->config[0] &= ~GPU_EVENT_DISPLAY;
        HvGpu *gpu = v->dev;
        if (gpu->disconnected)
            gpu->reconnect_after = clock_gettime_nsec_np(CLOCK_MONOTONIC) + 500000000;
    }
}

static void display_changed(HvVirtio *v) {
    v->config[0] |= GPU_EVENT_DISPLAY;
    hv_virtio_config_interrupt(v);
}

void hv_virtio_gpu_set_mode(HvVirtio *v, uint32_t width, uint32_t height) {
    bool single_mode = width || height;
    if (single_mode && !hv_fb_display_valid_size(width, height)) return;
    if (!single_mode) {
        width = GPU_DEFAULT_WIDTH;
        height = GPU_DEFAULT_HEIGHT;
    }
    HvGpu *gpu = v->dev;
    if (width == gpu->width && height == gpu->height &&
        single_mode == (gpu->edid_size == EDID_BLOCK_BYTES)) return;

    gpu->width = width;
    gpu->height = height;
    make_edid(gpu, single_mode);
    if (v->status & 4) { /* DRIVER_OK */
        if (gpu->disconnected) return;
        /* Android's DRM composer picks the preferred mode when it binds a connector. */
        if (single_mode && gpu->scanout_id) {
            gpu->disconnected = true;
            gpu->reconnect_after = clock_gettime_nsec_np(CLOCK_MONOTONIC) + 2000000000;
        }
        display_changed(v);
    }
}

static void complete_fence(HvGpu *gpu, GpuFence **link) {
    GpuFence *fence = *link;
    *link = fence->next;
    gpu->pending_heads[fence->elem.head] = false;
    uint32_t size = hv_virtq_write(&gpu->virtio, &fence->elem, 0, &fence->response,
                                   fence->response_size);
    hv_virtq_push(&gpu->virtio, 0, &fence->elem, size);
    free(fence);
}

static void cancel_context_fences(HvGpu *gpu, uint32_t context) {
    bool completed = false;
    GpuFence **link = &gpu->fences;
    while (*link) {
        GpuFence *fence = *link;
        if (fence->response.header.context != context) {
            link = &fence->next;
            continue;
        }
        fence->response.header.type = GPU_ERR_CONTEXT;
        fence->response_size = sizeof(GpuHeader);
        complete_fence(gpu, link);
        completed = true;
    }
    if (completed) hv_virtio_interrupt(&gpu->virtio);
}

static void retire_fence(void *opaque, uint64_t token) {
    HvGpu *gpu = opaque;
    GpuHeader completed = {0};
    for (GpuFence *fence = gpu->fences; fence; fence = fence->next) {
        if (fence->token != token) continue;
        completed = fence->response.header;
        break;
    }
    if (!completed.type) return;

    GpuFence **link = &gpu->fences;
    while (*link) {
        GpuFence *fence = *link;
        const GpuHeader response = fence->response.header;
        bool same_timeline = (completed.flags & response.flags & GPU_FLAG_INFO_RING_IDX) &&
                             completed.context == response.context && completed.ring == response.ring;
        if (fence->token != token && (!same_timeline || response.fence > completed.fence)) {
            link = &fence->next;
            continue;
        }
        complete_fence(gpu, link);
        gpu->completed_fences++;
    }
}

void hv_virtio_gpu_poll(HvVirtio *v) {
    HvGpu *gpu = v->dev;
    if (gpu->disconnected && clock_gettime_nsec_np(CLOCK_MONOTONIC) >= gpu->reconnect_after) {
        gpu->disconnected = false;
        display_changed(v);
    }
    if (gpu->backend.poll) {
        gpu->completed_fences = 0;
        gpu->backend.poll(gpu->backend.opaque, retire_fence, gpu);
        if (gpu->completed_fences) hv_virtio_interrupt(v);
    }
}

static GpuResource *find_resource(HvGpu *gpu, uint32_t id) {
    if (id)
        for (size_t i = 0; i < GPU_MAX_RESOURCES; i++)
            if (gpu->resources[i].id == id) return &gpu->resources[i];
    return NULL;
}

static void clear_scanout(HvGpu *gpu) {
    gpu->scanout_id = 0;
    gpu->backend_scanout = false;
    hv_fb_display_clear_scanout(gpu->display);
}

static void free_resource(HvGpu *gpu, GpuResource *res) {
    if (!res->id) return;
    if (gpu->scanout_id == res->id) clear_scanout(gpu);
    gpu->allocated -= (size_t)res->width * res->height * 4;
    free(res->backing);
    free(res->pixels);
    *res = (GpuResource){0};
}

static int mapped_resource(const HvGpu *gpu, uint32_t id) {
    for (unsigned i = 0; i < gpu->map_count; i++)
        if (gpu->maps[i].resource_id == id) return (int)i;
    return -1;
}

static void release_mapping(HvGpu *gpu, unsigned index) {
    gpu->backend.unmap_blob(gpu->backend.opaque, gpu->maps[index].resource_id);
    gpu->maps[index] = gpu->maps[--gpu->map_count];
    gpu->last_map = 0;
}

static uint32_t map_blob(HvGpu *gpu, uint32_t id, uint64_t offset, uint32_t *map_info) {
    if (!id || mapped_resource(gpu, id) >= 0) return GPU_ERR_RESOURCE;
    if ((offset & (GPU_SHM_PAGE_SIZE - 1)) || offset >= gpu->backend.host_visible_size)
        return GPU_ERR_PARAMETER;
    if (gpu->map_count == GPU_MAX_BLOB_MAPPINGS) return GPU_ERR_OUT_OF_MEMORY;

    void *bytes = NULL;
    uint64_t size = 0;
    if (gpu->backend.map_blob(gpu->backend.opaque, id, &bytes, &size, map_info))
        return GPU_ERR_RESOURCE;
    bool valid = bytes && size && size <= gpu->backend.host_visible_size - offset &&
                 *map_info >= GPU_MAP_CACHE_CACHED && *map_info <= GPU_MAP_CACHE_WC;
    for (unsigned i = 0; valid && i < gpu->map_count; i++) {
        const GpuBlobMapping *map = &gpu->maps[i];
        if (offset < map->offset + map->size && map->offset < offset + size) valid = false;
    }
    if (!valid) {
        gpu->backend.unmap_blob(gpu->backend.opaque, id);
        return GPU_ERR_PARAMETER;
    }
    gpu->maps[gpu->map_count++] = (GpuBlobMapping){offset, size, bytes, id};
    return GPU_MAP_INFO;
}

static uint8_t *blob_bytes(HvGpu *gpu, uint64_t offset, unsigned size) {
    if (!size || size > 8 || !gpu->map_count) return NULL;
    for (unsigned i = 0; i < gpu->map_count; i++) {
        unsigned index = (gpu->last_map + i) % gpu->map_count;
        const GpuBlobMapping *map = &gpu->maps[index];
        uint64_t pos = offset - map->offset;
        if (pos < map->size && size <= map->size - pos) {
            gpu->last_map = index;
            return map->bytes + pos;
        }
    }
    return NULL;
}

static uint64_t gpu_bar_read(HvPciDev *pci, int bar, uint64_t offset, unsigned size) {
    HvVirtio *v = pci->opaque;
    HvGpu *gpu = v->dev;
    if (bar != GPU_SHM_BAR) return gpu->virtio_bar_read(pci, bar, offset, size);
    const uint8_t *bytes = blob_bytes(gpu, offset, size);
    if (!bytes) return ~0ull;
    uint64_t value = 0;
    memcpy(&value, bytes, size);
    return value;
}

static void gpu_bar_write(HvPciDev *pci, int bar, uint64_t offset, uint64_t value, unsigned size) {
    HvVirtio *v = pci->opaque;
    HvGpu *gpu = v->dev;
    if (bar != GPU_SHM_BAR) {
        gpu->virtio_bar_write(pci, bar, offset, value, size);
        return;
    }
    uint8_t *bytes = blob_bytes(gpu, offset, size);
    if (bytes) memcpy(bytes, &value, size);
}

static void gpu_reset(HvVirtio *v) {
    HvGpu *gpu = v->dev;
    v->config[0] = 0;
    gpu->disconnected = false;
    while (gpu->map_count) release_mapping(gpu, gpu->map_count - 1);
    if (gpu->backend.reset) {
        gpu->backend.reset(gpu->backend.opaque);
        if (gpu->scanout_id) clear_scanout(gpu);
    }
    memset(gpu->pending_heads, 0, sizeof gpu->pending_heads);
    while (gpu->fences) {
        GpuFence *fence = gpu->fences;
        gpu->fences = fence->next;
        free(fence);
    }
    for (size_t i = 0; i < GPU_MAX_RESOURCES; i++) free_resource(gpu, &gpu->resources[i]);
}

static uint32_t create_resource(HvGpu *gpu, uint32_t id, uint32_t format, uint32_t w, uint32_t h) {
    if (!id || find_resource(gpu, id) ||
        (gpu->backend.owns_resource && gpu->backend.owns_resource(gpu->backend.opaque, id)))
        return GPU_ERR_RESOURCE;
    /* A guest can add alignment padding to its backing surface. The visible
       scanout is validated separately and total resource memory stays capped. */
    if (!w || !h || w > GPU_MAX_RESOURCE_EDGE || h > GPU_MAX_RESOURCE_EDGE ||
        (format != GPU_FORMAT_BGRA && format != GPU_FORMAT_BGRX)) return GPU_ERR_PARAMETER;
    size_t bytes = (size_t)w * h * 4;
    if (bytes > GPU_RESOURCE_BUDGET - gpu->allocated) return GPU_ERR_OUT_OF_MEMORY;
    for (size_t i = 0; i < GPU_MAX_RESOURCES; i++) {
        GpuResource *res = &gpu->resources[i];
        if (res->id) continue;
        uint8_t *pixels = calloc(1, bytes);
        if (!pixels) return GPU_ERR_OUT_OF_MEMORY;
        *res = (GpuResource){.id = id, .width = w, .height = h, .pixels = pixels};
        gpu->allocated += bytes;
        return GPU_OK;
    }
    return GPU_ERR_OUT_OF_MEMORY;
}

static uint32_t attach_backing(HvVirtio *v, const HvVirtqElem *elem, GpuResource *res, uint32_t count) {
    if (!count || count > GPU_MAX_BACKING_ENTRIES || res->backing) return GPU_ERR_PARAMETER;
    GpuBacking *spans = calloc(count, sizeof *spans);
    if (!spans) return GPU_ERR_OUT_OF_MEMORY;
    uint32_t total = 0;
    for (uint32_t i = 0; i < count; i++) {
        struct { uint64_t address; uint32_t length, padding; } entry;
        uint32_t offset = sizeof(GpuHeader) + 8 + i * sizeof entry;
        if (hv_virtq_read(v, elem, offset, &entry, sizeof entry) != sizeof entry ||
            !entry.length || entry.length > GPU_RESOURCE_BUDGET - total ||
            entry.address > UINT64_MAX - entry.length) {
            free(spans);
            return GPU_ERR_PARAMETER;
        }
        const uint8_t *bytes = hv_phys_ptr(v->m, entry.address, entry.length);
        if (!bytes) {
            free(spans);
            return GPU_ERR_PARAMETER;
        }
        spans[i] = (GpuBacking){bytes, total, entry.length};
        total += entry.length;
    }
    if (total < (size_t)res->width * res->height * 4) {
        free(spans);
        return GPU_ERR_PARAMETER;
    }
    res->backing = spans;
    res->backing_count = count;
    res->backing_size = total;
    return GPU_OK;
}

static int valid_rect(const GpuResource *res, GpuRect r) {
    return r.width && r.height && r.x < res->width && r.y < res->height &&
           r.width <= res->width - r.x && r.height <= res->height - r.y;
}

static const uint8_t *pixel_at(const GpuResource *res, uint32_t x, uint32_t y) {
    return res->pixels + ((size_t)y * res->width + x) * 4;
}

static uint32_t transfer(const GpuResource *res, GpuRect r, uint64_t offset) {
    if (!valid_rect(res, r) || !res->backing || offset >= res->backing_size) return GPU_ERR_PARAMETER;
    uint32_t stride = res->width * 4, row_bytes = r.width * 4;
    if (offset + (uint64_t)(r.height - 1) * stride + row_bytes > res->backing_size)
        return GPU_ERR_PARAMETER;
    uint32_t index = 0;
    for (uint32_t row = 0; row < r.height; row++) {
        uint32_t pos = (uint32_t)offset + row * stride;
        uint8_t *target = res->pixels + (size_t)(r.y + row) * stride + r.x * 4;
        uint32_t left = row_bytes;
        while (left) {
            while (index < res->backing_count &&
                   pos >= res->backing[index].offset + res->backing[index].length) index++;
            if (index == res->backing_count) return GPU_ERR_PARAMETER;
            const GpuBacking *span = &res->backing[index];
            uint32_t start = pos - span->offset;
            uint32_t bytes = span->length - start;
            if (bytes > left) bytes = left;
            memcpy(target, span->bytes + start, bytes);
            pos += bytes;
            target += bytes;
            left -= bytes;
        }
    }
    return GPU_OK;
}

static uint32_t flush(HvGpu *gpu, const GpuResource *res, GpuRect r) {
    if (!valid_rect(res, r)) return GPU_ERR_PARAMETER;
    if (res->id != gpu->scanout_id) return GPU_OK;
    GpuRect s = gpu->scanout;
    uint32_t x0 = r.x > s.x ? r.x : s.x;
    uint32_t y0 = r.y > s.y ? r.y : s.y;
    uint32_t x1 = r.x + r.width < s.x + s.width ? r.x + r.width : s.x + s.width;
    uint32_t y1 = r.y + r.height < s.y + s.height ? r.y + r.height : s.y + s.height;
    if (x0 < x1 && y0 < y1) {
        hv_fb_display_update_scanout(gpu->display, x0 - s.x, y0 - s.y, x1 - x0, y1 - y0,
                                     pixel_at(res, x0, y0), res->width * 4);
    }
    return GPU_OK;
}

static void disable_backend_scanout(HvGpu *gpu) {
    if (!gpu->backend_scanout) return;
    struct {
        GpuHeader header;
        uint32_t args[18];
    } request = {.header.type = GPU_SET_SCANOUT_BLOB};
    gpu->backend.control(gpu->backend.opaque, gpu->virtio.m, &request, sizeof request);
    clear_scanout(gpu);
}

static uint32_t set_scanout(HvGpu *gpu, uint32_t head, uint32_t id, GpuRect rect) {
    if (head != 0) return GPU_ERR_SCANOUT;
    if (!id) {
        if (gpu->backend_scanout) disable_backend_scanout(gpu);
        else clear_scanout(gpu);
        return GPU_OK;
    }
    GpuResource *res = find_resource(gpu, id);
    if (!res) return GPU_ERR_RESOURCE;
    if (!valid_rect(res, rect)) return GPU_ERR_PARAMETER;
    disable_backend_scanout(gpu);
    if (hv_fb_display_set_scanout(gpu->display, rect.width, rect.height,
                                  pixel_at(res, rect.x, rect.y), res->width * 4) != 0)
        return GPU_ERR_OUT_OF_MEMORY;
    gpu->scanout = rect;
    gpu->scanout_id = id;
    return GPU_OK;
}

static GpuHeader response_header(HvVirtio *v, const GpuHeader *request) {
    GpuHeader response = {
        .type = GPU_ERR_PARAMETER,
        .flags = request->flags & GPU_FLAG_FENCE,
        .fence = request->fence,
        .context = request->context,
    };
    if ((v->driver_features & HV_GPU_F_CONTEXT_INIT) &&
        (request->flags & GPU_FLAG_INFO_RING_IDX) && request->ring < 64) {
        response.flags |= GPU_FLAG_INFO_RING_IDX;
        response.ring = request->ring;
    }
    return response;
}

static uint32_t capset_request(HvVirtio *v, const HvVirtqElem *elem,
                               GpuHeader response, uint32_t type) {
    HvGpu *gpu = v->dev;
    uint32_t args[2];
    if (hv_virtq_read(v, elem, sizeof response, args, sizeof args) != sizeof args)
        return hv_virtq_write(v, elem, 0, &response, sizeof response);
    if (type == GPU_GET_CAPSET_INFO && args[0] < gpu->backend.capset_count) {
        HvGpuCapset capset = gpu->capsets[args[0]];
        if (hv_virtq_writable(elem) >= sizeof response + 16) {
            struct {
                GpuHeader header;
                HvGpuCapset info;
                uint32_t padding;
            } reply = {response, capset, 0};
            reply.header.type = GPU_CAPSET_INFO;
            return hv_virtq_write(v, elem, 0, &reply, sizeof reply);
        }
    }
    if (type == GPU_GET_CAPSET) {
        for (uint32_t i = 0; i < gpu->backend.capset_count; i++) {
            HvGpuCapset capset = gpu->capsets[i];
            if (capset.id != args[0] || args[1] > capset.max_version ||
                hv_virtq_writable(elem) < sizeof response + capset.size) continue;
            uint8_t *reply = calloc(1, sizeof response + capset.size);
            if (!reply) {
                response.type = GPU_ERR_OUT_OF_MEMORY;
                break;
            }
            bool success = !gpu->backend.capset_data(gpu->backend.opaque, capset.id, args[1],
                                                      reply + sizeof response, capset.size);
            response.type = success ? GPU_CAPSET : GPU_ERR_UNSPEC;
            memcpy(reply, &response, sizeof response);
            uint32_t written = hv_virtq_write(v, elem, 0, reply,
                                              sizeof response + (success ? capset.size : 0));
            free(reply);
            return written;
        }
    }
    return hv_virtq_write(v, elem, 0, &response, sizeof response);
}

/* Return the fixed payload size, with variable-length data measured separately. */
static uint32_t renderer_payload_size(uint32_t type) {
    switch (type) {
    case GPU_CTX_DESTROY: return 0;
    case GPU_UNREF: case GPU_ATTACH_BACKING: case GPU_DETACH_BACKING:
    case GPU_CTX_ATTACH_RESOURCE: case GPU_CTX_DETACH_RESOURCE: case GPU_SUBMIT_3D:
    case GPU_UNMAP_BLOB: return 8;
    case GPU_CREATE_2D: case GPU_MAP_BLOB: return 16;
    case GPU_SET_SCANOUT: case GPU_FLUSH: return 24;
    case GPU_TRANSFER: case GPU_CREATE_BLOB: return 32;
    case GPU_CREATE_3D: return 48;
    case GPU_TRANSFER_TO_HOST_3D: case GPU_TRANSFER_FROM_HOST_3D: return 48;
    case GPU_CTX_CREATE: return 72;
    case GPU_SET_SCANOUT_BLOB: return 72;
    default: return UINT32_MAX;
    }
}

static uint32_t renderer_control(HvVirtio *v, const HvVirtqElem *elem, const GpuHeader *request) {
    HvGpu *gpu = v->dev;
    GpuReply reply = {.header = response_header(v, request)};
    GpuHeader *response = &reply.header;
    uint32_t reply_size = sizeof *response;
    uint32_t payload_size = renderer_payload_size(request->type);
    if (payload_size == UINT32_MAX) {
        response->type = GPU_ERR_UNSPEC;
        goto reply;
    }
    if ((request->flags & GPU_FLAG_INFO_RING_IDX) && !(response->flags & GPU_FLAG_INFO_RING_IDX))
        goto reply;
    bool blob_command = request->type == GPU_CREATE_BLOB || request->type == GPU_MAP_BLOB ||
                        request->type == GPU_UNMAP_BLOB || request->type == GPU_SET_SCANOUT_BLOB;
    if (blob_command && !(v->driver_features & HV_GPU_F_RESOURCE_BLOB)) {
        response->type = GPU_ERR_UNSPEC;
        goto reply;
    }
    if (hv_virtq_writable(elem) < sizeof *response) return 0;

    /* Keep the validated header and the fixed arguments in host memory. */
    uint32_t args[18];
    if (hv_virtq_read(v, elem, sizeof *request, args, payload_size) != payload_size)
        goto reply;
    if ((request->type == GPU_CREATE_3D || request->type == GPU_CREATE_BLOB) &&
        find_resource(gpu, args[0])) {
        response->type = GPU_ERR_RESOURCE;
        goto reply;
    }
    uint32_t extra_size = 0;
    if (request->type == GPU_SUBMIT_3D) {
        if ((args[0] & 3) || args[0] > GPU_MAX_SUBMIT_BYTES) goto reply;
        extra_size = args[0];
    } else if (request->type == GPU_ATTACH_BACKING) {
        if (!args[1] || args[1] > GPU_MAX_BACKING_ENTRIES) goto reply;
        extra_size = args[1] * 16;
    } else if (request->type == GPU_CREATE_BLOB) {
        uint64_t blob_size = args[6] | (uint64_t)args[7] << 32;
        if (!args[0] || args[1] < 1 || args[1] > 3 || args[3] > GPU_MAX_BACKING_ENTRIES ||
            (args[1] == 2 && args[3]) || !blob_size || blob_size > GPU_MAX_BLOB_BYTES) goto reply;
        extra_size = args[3] * 16;
    } else if (request->type == GPU_CTX_CREATE) {
        if (args[0] > 64) goto reply;
        args[1] = (v->driver_features & HV_GPU_F_CONTEXT_INIT) ? args[1] & 0xff : 0;
        if (args[1]) {
            bool found = false;
            for (uint32_t i = 0; i < gpu->backend.capset_count; i++)
                if (gpu->capsets[i].id == args[1]) found = true;
            if (!found) goto reply;
        }
    }

    if (request->type >= GPU_CTX_CREATE && request->type <= GPU_CTX_DETACH_RESOURCE &&
        !request->context) {
        response->type = GPU_ERR_CONTEXT;
        goto reply;
    }

    uint32_t size = sizeof *request + payload_size + extra_size;
    uint64_t readable = 0;
    for (int i = 0; i < elem->nseg; i++) {
        const HvVirtqSeg *seg = &elem->seg[i];
        if (seg->addr > UINT64_MAX - seg->len) goto reply;
        if (!seg->write) readable += seg->len;
    }
    if (readable < size) goto reply;
    uint8_t *copy = malloc(size);
    if (!copy) {
        response->type = GPU_ERR_OUT_OF_MEMORY;
        goto reply;
    }
    GpuHeader normalized = *request;
    normalized.flags = response->flags;
    normalized.ring = response->ring;
    memcpy(copy, &normalized, sizeof normalized);
    memcpy(copy + sizeof *request, args, payload_size);
    if (extra_size && hv_virtq_read(v, elem, sizeof *request + payload_size,
                                  copy + sizeof *request + payload_size, extra_size) != extra_size) {
        free(copy);
        goto reply;
    }

    GpuFence *fence = NULL;
    if (response->flags & GPU_FLAG_FENCE) {
        fence = malloc(sizeof *fence);
        if (!fence) {
            free(copy);
            response->type = GPU_ERR_OUT_OF_MEMORY;
            goto reply;
        }
    }
    uint32_t result;
    if (request->type == GPU_MAP_BLOB) {
        uint64_t offset = args[2] | (uint64_t)args[3] << 32;
        result = hv_virtq_writable(elem) >= sizeof reply ? map_blob(gpu, args[0], offset, &reply.map_info)
                                                        : GPU_ERR_PARAMETER;
    } else if (request->type == GPU_UNMAP_BLOB) {
        int index = mapped_resource(gpu, args[0]);
        result = index >= 0 ? GPU_OK : GPU_ERR_RESOURCE;
        if (index >= 0) release_mapping(gpu, (unsigned)index);
    } else {
        if (request->type == GPU_UNREF) {
            int index = mapped_resource(gpu, args[0]);
            if (index >= 0) release_mapping(gpu, (unsigned)index);
        }
        result = gpu->backend.control(gpu->backend.opaque, v->m, copy, size);
    }
    free(copy);
    bool success = result == GPU_OK || result == GPU_MAP_INFO;
    if (success) {
        response->type = result;
        if (result == GPU_MAP_INFO) reply_size = sizeof reply;
        if (request->type == GPU_SET_SCANOUT || request->type == GPU_SET_SCANOUT_BLOB) {
            gpu->scanout_id = args[5];
            gpu->backend_scanout = args[5] != 0;
        }
        if (request->type == GPU_UNREF && gpu->scanout_id == args[0]) {
            gpu->scanout_id = 0;
            gpu->backend_scanout = false;
        }
    } else {
        response->type = result >= GPU_ERR_UNSPEC && result <= GPU_ERR_PARAMETER ? result : GPU_ERR_UNSPEC;
    }
    if (success && request->type == GPU_CTX_DESTROY) {
        /* The backend will never report pending work for a destroyed context. */
        cancel_context_fences(gpu, response->context);
    } else if (fence && success) {
        uint64_t token = ++gpu->next_fence;
        bool context_specific = response->flags & GPU_FLAG_INFO_RING_IDX;
        if (!gpu->backend.queue_fence(gpu->backend.opaque, response->context,
                                      response->ring, context_specific, token)) {
            *fence = (GpuFence){.token = token, .elem = *elem, .response = reply,
                                .response_size = reply_size};
            GpuFence **link = &gpu->fences;
            while (*link) link = &(*link)->next;
            *link = fence;
            gpu->pending_heads[elem->head] = true;
            return UINT32_MAX; /* The backend will retire this element from poll(). */
        }
        response->type = GPU_ERR_UNSPEC;
        reply_size = sizeof *response;
    }
    free(fence);

reply:
    return hv_virtq_write(v, elem, 0, &reply, reply_size);
}

static bool renderer_owns_resource(const HvGpu *gpu, uint32_t id) {
    return id && gpu->backend.owns_resource && (gpu->virtio.driver_features & HV_GPU_F_VIRGL) &&
           gpu->backend.owns_resource(gpu->backend.opaque, id);
}

static uint32_t gpu_control(HvVirtio *v, const HvVirtqElem *elem) {
    HvGpu *gpu = v->dev;
    GpuHeader request;
    if (hv_virtq_read(v, elem, 0, &request, sizeof request) != sizeof request) return 0;
    if ((v->driver_features & HV_GPU_F_VIRGL) && gpu->backend.control) {
        if (request.type == GPU_GET_CAPSET_INFO || request.type == GPU_GET_CAPSET)
            return capset_request(v, elem, response_header(v, &request), request.type);
        if (request.type == GPU_CREATE_BLOB || request.type == GPU_SET_SCANOUT_BLOB ||
            request.type >= GPU_CTX_CREATE ||
            (gpu->backend_handles_2d && request.type != GPU_GET_DISPLAY_INFO && request.type != GPU_GET_EDID))
            return renderer_control(v, elem, &request);
    }
    union {
        GpuHeader header;
        struct {
            GpuHeader header;
            struct { GpuRect rect; uint32_t enabled, flags; } heads[16];
        } display;
        struct { GpuHeader header; uint32_t size, padding; uint8_t bytes[1024]; } edid;
    } response = {0};
    response.header = response_header(v, &request);
    uint32_t response_size = sizeof(GpuHeader);
    const uint32_t off = sizeof request;

    switch (request.type) {
    case GPU_GET_DISPLAY_INFO:
        response.header.type = GPU_DISPLAY_INFO;
        response.display.heads[0].enabled = !gpu->disconnected;
        response.display.heads[0].rect.width = gpu->width;
        response.display.heads[0].rect.height = gpu->height;
        response_size = sizeof response.display;
        break;
    case GPU_GET_EDID: {
        uint32_t head[2];
        if (hv_virtq_read(v, elem, off, head, sizeof head) != sizeof head) break;
        if (head[0] != 0) {
            response.header.type = GPU_ERR_SCANOUT;
            break;
        }
        response.header.type = GPU_EDID;
        response.edid.size = gpu->edid_size;
        memcpy(response.edid.bytes, gpu->edid, gpu->edid_size);
        response_size = sizeof response.edid;
        break;
    }
    case GPU_CREATE_2D: {
        uint32_t args[4];
        if (hv_virtq_read(v, elem, off, args, sizeof args) == sizeof args)
            response.header.type = create_resource(gpu, args[0], args[1], args[2], args[3]);
        break;
    }
    case GPU_SET_SCANOUT: case GPU_FLUSH: {
        struct { GpuRect rect; uint32_t first, second; } args;
        if (hv_virtq_read(v, elem, off, &args, sizeof args) != sizeof args) break;
        uint32_t id = request.type == GPU_SET_SCANOUT ? args.second : args.first;
        if (renderer_owns_resource(gpu, id)) return renderer_control(v, elem, &request);
        if (request.type == GPU_SET_SCANOUT) {
            response.header.type = set_scanout(gpu, args.first, args.second, args.rect);
        } else {
            GpuResource *res = find_resource(gpu, args.first);
            response.header.type = res ? flush(gpu, res, args.rect) : GPU_ERR_RESOURCE;
        }
        break;
    }
    case GPU_TRANSFER: {
        struct { GpuRect rect; uint64_t offset; uint32_t id, padding; } args;
        if (hv_virtq_read(v, elem, off, &args, sizeof args) != sizeof args) break;
        if (renderer_owns_resource(gpu, args.id)) return renderer_control(v, elem, &request);
        GpuResource *res = find_resource(gpu, args.id);
        response.header.type = res ? transfer(res, args.rect, args.offset) : GPU_ERR_RESOURCE;
        break;
    }
    case GPU_UNREF: case GPU_ATTACH_BACKING: case GPU_DETACH_BACKING: {
        uint32_t args[2];
        if (hv_virtq_read(v, elem, off, args, sizeof args) != sizeof args) break;
        if (renderer_owns_resource(gpu, args[0])) return renderer_control(v, elem, &request);
        GpuResource *res = find_resource(gpu, args[0]);
        if (!res) {
            response.header.type = GPU_ERR_RESOURCE;
        } else if (request.type == GPU_ATTACH_BACKING) {
            response.header.type = attach_backing(v, elem, res, args[1]);
        } else {
            if (request.type == GPU_UNREF) {
                free_resource(gpu, res);
            } else {
                free(res->backing);
                res->backing = NULL;
                res->backing_count = res->backing_size = 0;
            }
            response.header.type = GPU_OK;
        }
        break;
    }
    default:
        response.header.type = GPU_ERR_UNSPEC;
        break;
    }
    return hv_virtq_write(v, elem, 0, &response, response_size);
}

static void gpu_notify(HvVirtio *v, int queue) {
    HvGpu *gpu = v->dev;
    HvVirtqElem elem;
    unsigned completed = 0;
    for (unsigned processed = 0; processed < v->q[queue].size; processed++) {
        int result = hv_virtq_pop(v, queue, &elem);
        if (!result) break;
        if (queue == 0 && gpu->pending_heads[elem.head]) continue;
        /* Xorg uses a software cursor. Complete cursor requests without a payload. */
        uint32_t written = result > 0 && queue == 0 ? gpu_control(v, &elem) : 0;
        if (written == UINT32_MAX) continue;
        hv_virtq_push(v, queue, &elem, written);
        completed++;
    }
    if (completed) hv_virtio_interrupt(v);
}

HvVirtio *hv_virtio_gpu_create(HvMachine *m, HvPcie *bus, HvFbDisplay *display) {
    HvGpu *gpu = calloc(1, sizeof *gpu);
    if (!gpu) return NULL;
    HvVirtio *virtio = &gpu->virtio;
    hv_virtio_init(virtio, m, 16, 0x038000, 2, GPU_FEATURE_EDID);
    virtio->dev = gpu;
    virtio->notify = gpu_notify;
    virtio->on_reset = gpu_reset;
    virtio->config_write = gpu_config_write;
    virtio->config_len = 16;
    virtio->config[8] = 1; /* num_scanouts */
    gpu->display = display;
    hv_virtio_gpu_set_mode(virtio, 0, 0);
    if (hv_pcie_attach(bus, &virtio->pci) < 0) {
        free(gpu);
        return NULL;
    }
    return virtio;
}

int hv_virtio_gpu_attach_backend(HvVirtio *v, const HvGpuBackend *backend) {
    if (!v || !backend) return -1;
    HvGpu *gpu = v->dev;
    const uint64_t supported = HV_GPU_F_VIRGL | HV_GPU_F_CONTEXT_INIT | HV_GPU_F_RESOURCE_BLOB;
    if (v->status || gpu->backend.control || !(backend->features & HV_GPU_F_VIRGL) ||
        (backend->features & ~supported) || !backend->capset_count ||
        backend->capset_count > GPU_MAX_CAPSETS || !backend->capset_info || !backend->capset_data ||
        !backend->control || !backend->queue_fence || !backend->poll || !backend->reset)
        return -1;

    bool has_blobs = backend->features & HV_GPU_F_RESOURCE_BLOB;
    uint64_t visible_size = backend->host_visible_size;
    if (has_blobs && (visible_size < GPU_SHM_PAGE_SIZE || visible_size > GPU_MAX_BLOB_BYTES ||
                      (visible_size & (visible_size - 1)) || !backend->map_blob || !backend->unmap_blob))
        return -1;

    HvGpuCapset capsets[GPU_MAX_CAPSETS] = {0};
    uint32_t seen = 0;
    for (uint32_t i = 0; i < backend->capset_count; i++) {
        HvGpuCapset *capset = &capsets[i];
        if (backend->capset_info(backend->opaque, i, capset)) return -1;
        bool venus = capset->id == GPU_CAPSET_VENUS && has_blobs &&
                     (backend->features & HV_GPU_F_CONTEXT_INIT);
        if ((!venus && capset->id != GPU_CAPSET_VIRGL && capset->id != GPU_CAPSET_VIRGL2) ||
            !capset->size || capset->size > GPU_MAX_CAPSET_BYTES ||
            (seen & (1u << capset->id)))
            return -1;
        seen |= 1u << capset->id;
    }
    bool handles_2d = seen & ((1u << GPU_CAPSET_VIRGL) | (1u << GPU_CAPSET_VIRGL2));
    if (!handles_2d && !backend->owns_resource) return -1;
    gpu->backend = *backend;
    gpu->backend_handles_2d = handles_2d;
    memcpy(gpu->capsets, capsets, sizeof capsets);
    if (has_blobs) {
        hv_pci_add_bar_flags(&v->pci, GPU_SHM_BAR, visible_size, 1, 1);
        hv_virtio_add_shm_cap(v, GPU_SHM_BAR, GPU_SHM_REGION, visible_size);
        gpu->virtio_bar_read = v->pci.bar_read;
        gpu->virtio_bar_write = v->pci.bar_write;
        v->pci.bar_read = gpu_bar_read;
        v->pci.bar_write = gpu_bar_write;
    }
    v->features |= backend->features;
    v->config[12] = (uint8_t)backend->capset_count; /* num_capsets */
    return 0;
}
