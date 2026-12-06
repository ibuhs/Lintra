/* SPDX-License-Identifier: GPL-2.0-or-later */
#include "gpu_venus.h"

#include <errno.h>
#include <inttypes.h>
#include <limits.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/uio.h>

#define VIRGL_RENDERER_UNSTABLE_APIS
#include <virglrenderer.h>

enum {
    VENUS_CAPSET = 4,
    VENUS_MAX_CONTEXTS = 32,
    VENUS_MAX_RESOURCES = 4096,
    VENUS_HOST_VISIBLE_BYTES = 1u << 30,
    VENUS_WIRE_HEADER_BYTES = 24,
    VENUS_WIRE_UNREF = 0x0102,
    VENUS_WIRE_FLUSH = 0x0104,
    VENUS_WIRE_CREATE_BLOB = 0x010c,
    VENUS_WIRE_SET_SCANOUT_BLOB = 0x010d,
    VENUS_WIRE_CTX_CREATE = 0x0200,
    VENUS_WIRE_CTX_DESTROY = 0x0201,
    VENUS_WIRE_CTX_ATTACH = 0x0202,
    VENUS_WIRE_CTX_DETACH = 0x0203,
    VENUS_WIRE_SUBMIT = 0x0207,
    VENUS_WIRE_OK = 0x1100,
    VENUS_WIRE_ERR_UNSPEC = 0x1200,
    VENUS_WIRE_ERR_MEMORY = 0x1201,
    VENUS_WIRE_ERR_SCANOUT = 0x1202,
    VENUS_WIRE_ERR_RESOURCE = 0x1203,
    VENUS_WIRE_ERR_CONTEXT = 0x1204,
    VENUS_WIRE_ERR_PARAMETER = 0x1205,
    VENUS_WIRE_FMT_BGRA = 1,
    VENUS_WIRE_FMT_BGRX = 2,
};

typedef struct VenusBlob {
    uint32_t id;
    uint64_t size, mapping_size;
    void *mapping;
    struct iovec *backing;
    struct VenusBlob *next;
} VenusBlob;

typedef struct VenusScanout {
    uint32_t id, x, y, width, height, stride, offset;
} VenusScanout;

typedef struct VenusBackend {
    HvFbDisplay *display;
    uint32_t contexts[VENUS_MAX_CONTEXTS];
    VenusBlob *blobs;
    uint32_t blob_count;
    bool trace;
    VenusScanout scanout;
    uint32_t synchronous_fence_count;
    uint64_t synchronous_fences[HV_VIRTQ_MAX_SIZE];
    void (*retire)(void *, uint64_t);
    void *retire_opaque;
} VenusBackend;

static uint32_t wire32(const void *data, size_t offset)
{
    uint32_t value;
    memcpy(&value, (const uint8_t *)data + offset, sizeof value);
    return value;
}

static uint64_t wire64(const void *data, size_t offset)
{
    return wire32(data, offset) | (uint64_t)wire32(data, offset + 4) << 32;
}

static VenusBlob *find_blob(VenusBackend *venus, uint32_t id)
{
    for (VenusBlob *blob = venus->blobs; blob; blob = blob->next)
        if (blob->id == id) return blob;
    return NULL;
}

static int owns_resource(void *opaque, uint32_t id)
{
    return find_blob(opaque, id) != NULL;
}

static int context_index(const VenusBackend *venus, uint32_t id)
{
    for (int i = 0; i < VENUS_MAX_CONTEXTS; i++)
        if (venus->contexts[i] == id) return i;
    return -1;
}

static int capset_info(void *opaque, uint32_t index, HvGpuCapset *info)
{
    (void)opaque;
    if (index != 0) return -EINVAL;
    info->id = VENUS_CAPSET;
    virgl_renderer_get_cap_set(info->id, &info->max_version, &info->size);
    return info->size ? 0 : -EINVAL;
}

static int capset_data(void *opaque, uint32_t id, uint32_t version, void *data, uint32_t size)
{
    HvGpuCapset info;
    if (capset_info(opaque, 0, &info) || id != info.id ||
        version != info.max_version || size < info.size) return -EINVAL;
    virgl_renderer_fill_caps(id, version, data);
    return 0;
}

static void clear_scanout(VenusBackend *venus)
{
    if (venus->scanout.id && venus->display)
        hv_fb_display_clear_scanout(venus->display);
    venus->scanout = (VenusScanout){0};
}

static uint32_t create_blob(VenusBackend *venus, HvMachine *machine, uint32_t context,
                            const uint8_t *args)
{
    uint32_t id = wire32(args, 0);
    if (id > INT_MAX || find_blob(venus, id)) return VENUS_WIRE_ERR_RESOURCE;
    if (venus->blob_count >= VENUS_MAX_RESOURCES) return VENUS_WIRE_ERR_MEMORY;

    struct virgl_renderer_resource_create_blob_args request = {
        .res_handle = id,
        .ctx_id = context,
        .blob_mem = wire32(args, 4),
        .blob_flags = wire32(args, 8),
        .num_iovs = wire32(args, 12),
        .blob_id = wire64(args, 16),
        .size = wire64(args, 24),
    };
    if (request.blob_mem != VIRGL_RENDERER_BLOB_MEM_GUEST &&
        (!context || context_index(venus, context) < 0)) return VENUS_WIRE_ERR_CONTEXT;
    VenusBlob *blob = calloc(1, sizeof *blob);
    if (!blob) return VENUS_WIRE_ERR_MEMORY;
    uint32_t result = VENUS_WIRE_ERR_PARAMETER;
    int error = 0;
    if (request.num_iovs) {
        blob->backing = calloc(request.num_iovs, sizeof *blob->backing);
        if (!blob->backing) {
            result = VENUS_WIRE_ERR_MEMORY;
            goto fail;
        }
        uint64_t backing_size = 0;
        for (uint32_t i = 0; i < request.num_iovs; i++) {
            const uint8_t *entry = args + 32 + (size_t)i * 16;
            uint32_t length = wire32(entry, 8);
            uint64_t address = wire64(entry, 0);
            void *bytes = length && address <= UINT64_MAX - length
                ? hv_phys_ptr(machine, address, length) : NULL;
            if (!bytes) goto fail;
            blob->backing[i] = (struct iovec){.iov_base = bytes, .iov_len = length};
            backing_size += length;
        }
        if (backing_size < request.size) goto fail;
        request.iovecs = blob->backing;
    }
    error = virgl_renderer_resource_create_blob(&request);
    if (error) {
        result = error == ENOMEM || error == -ENOMEM ? VENUS_WIRE_ERR_MEMORY : VENUS_WIRE_ERR_PARAMETER;
        goto fail;
    }
    blob->id = id;
    blob->size = request.size;
    blob->next = venus->blobs;
    venus->blobs = blob;
    venus->blob_count++;
    return VENUS_WIRE_OK;

fail:
    if (venus->trace) {
        fprintf(stderr,
                "lintra-venus: blob creation failed, context=%u resource=%u memory=%u flags=0x%x"
                " blob=%" PRIu64 " bytes=%" PRIu64 " backing=%u reply=0x%x renderer=%d\n",
                context, id, request.blob_mem, request.blob_flags, request.blob_id, request.size,
                request.num_iovs, result, error);
    }
    free(blob->backing);
    free(blob);
    return result;
}

static uint32_t unref_blob(VenusBackend *venus, uint32_t id)
{
    VenusBlob **link = &venus->blobs;
    while (*link && (*link)->id != id) link = &(*link)->next;
    VenusBlob *blob = *link;
    if (!blob) return VENUS_WIRE_ERR_RESOURCE;
    if (venus->scanout.id == id) clear_scanout(venus);
    if (blob->mapping) virgl_renderer_resource_unmap(id);
    virgl_renderer_resource_unref(id);
    *link = blob->next;
    free(blob->backing);
    free(blob);
    venus->blob_count--;
    return VENUS_WIRE_OK;
}

static int map_blob(void *opaque, uint32_t id, void **bytes, uint64_t *size, uint32_t *info)
{
    VenusBlob *blob = find_blob(opaque, id);
    if (!blob || blob->mapping) return -EINVAL;
    if (virgl_renderer_resource_get_map_info(id, info) ||
        virgl_renderer_resource_map(id, bytes, size)) return -EINVAL;
    blob->mapping = *bytes;
    blob->mapping_size = *size;
    return 0;
}

static void unmap_blob(void *opaque, uint32_t id)
{
    VenusBlob *blob = find_blob(opaque, id);
    if (blob && blob->mapping) {
        virgl_renderer_resource_unmap(id);
        blob->mapping = NULL;
        blob->mapping_size = 0;
    }
}

static uint32_t copy_scanout(VenusBackend *venus, const VenusScanout *scanout)
{
    VenusBlob *blob = find_blob(venus, scanout->id);
    if (!blob) return VENUS_WIRE_ERR_RESOURCE;
    uint64_t offset = scanout->offset + (uint64_t)scanout->y * scanout->stride + (uint64_t)scanout->x * 4;
    uint64_t end = offset + (uint64_t)(scanout->height - 1) * scanout->stride + (uint64_t)scanout->width * 4;
    if (end > blob->size) return VENUS_WIRE_ERR_PARAMETER;

    void *bytes = blob->mapping;
    uint64_t size = blob->mapping_size;
    bool temporary_map = !bytes;
    if (temporary_map && virgl_renderer_resource_map(blob->id, &bytes, &size))
        return VENUS_WIRE_ERR_PARAMETER;
    uint32_t result = VENUS_WIRE_ERR_PARAMETER;
    if (bytes && end <= size) {
        result = hv_fb_display_set_scanout(venus->display, scanout->width, scanout->height,
                                           (const uint8_t *)bytes + offset, scanout->stride)
            ? VENUS_WIRE_ERR_MEMORY : VENUS_WIRE_OK;
    }
    if (temporary_map) virgl_renderer_resource_unmap(blob->id);
    return result;
}

static uint32_t set_scanout(VenusBackend *venus, const uint8_t *args)
{
    if (wire32(args, 16) || !venus->display) return VENUS_WIRE_ERR_SCANOUT;
    VenusScanout scanout = {
        .id = wire32(args, 20),
        .x = wire32(args, 0),
        .y = wire32(args, 4),
        .width = wire32(args, 8),
        .height = wire32(args, 12),
        .stride = wire32(args, 40),
        .offset = wire32(args, 56),
    };
    if (!scanout.id) {
        clear_scanout(venus);
        return VENUS_WIRE_OK;
    }
    uint32_t width = wire32(args, 24);
    uint32_t height = wire32(args, 28);
    uint32_t format = wire32(args, 32);
    if (format != VENUS_WIRE_FMT_BGRA && format != VENUS_WIRE_FMT_BGRX)
        return VENUS_WIRE_ERR_PARAMETER;
    if (!hv_fb_display_valid_size(scanout.width, scanout.height) ||
        width > HV_DISPLAY_MAX_EDGE || height > HV_DISPLAY_MAX_EDGE ||
        scanout.x >= width || scanout.y >= height ||
        scanout.width > width - scanout.x || scanout.height > height - scanout.y ||
        scanout.stride < width * 4u) return VENUS_WIRE_ERR_PARAMETER;
    uint32_t result = copy_scanout(venus, &scanout);
    if (result == VENUS_WIRE_OK) venus->scanout = scanout;
    return result;
}

/* The transport validates request sizes and snapshots them before dispatch. */
static uint32_t control(void *opaque, HvMachine *machine, const void *request, uint32_t size)
{
    (void)size;
    VenusBackend *venus = opaque;
    const uint8_t *args = (const uint8_t *)request + VENUS_WIRE_HEADER_BYTES;
    uint32_t context = wire32(request, 16);
    uint32_t type = wire32(request, 0);
    int index = context ? context_index(venus, context) : -1;

    switch (type) {
    case VENUS_WIRE_CTX_CREATE: {
        uint32_t capset = wire32(args, 4);
        if (venus->trace) fprintf(stderr, "lintra-venus: create context %u capset %u\n", context, capset);
        if (!context || context > INT_MAX || capset != VENUS_CAPSET)
            return VENUS_WIRE_ERR_CONTEXT;
        if (index >= 0) return VENUS_WIRE_OK;
        index = context_index(venus, 0);
        if (index < 0) return VENUS_WIRE_ERR_MEMORY;
        int error = virgl_renderer_context_create_with_flags(context, VENUS_CAPSET, wire32(args, 0),
                                                             (const char *)args + 8);
        if (error) {
            if (venus->trace) fprintf(stderr, "lintra-venus: context %u failed (%d)\n", context, error);
            return VENUS_WIRE_ERR_CONTEXT;
        }
        venus->contexts[index] = context;
        break;
    }
    case VENUS_WIRE_CTX_DESTROY:
        if (index < 0) return VENUS_WIRE_ERR_CONTEXT;
        virgl_renderer_context_destroy(context);
        venus->contexts[index] = 0;
        break;
    case VENUS_WIRE_CTX_ATTACH:
    case VENUS_WIRE_CTX_DETACH: {
        if (index < 0) return VENUS_WIRE_ERR_CONTEXT;
        uint32_t id = wire32(args, 0);
        if (!find_blob(venus, id)) return VENUS_WIRE_ERR_RESOURCE;
        if (type == VENUS_WIRE_CTX_ATTACH)
            virgl_renderer_ctx_attach_resource((int)context, (int)id);
        else
            virgl_renderer_ctx_detach_resource((int)context, (int)id);
        break;
    }
    case VENUS_WIRE_SUBMIT:
        if (index < 0) return VENUS_WIRE_ERR_CONTEXT;
        if (wire32(args, 0) && virgl_renderer_submit_cmd((void *)(args + 8), (int)context, wire32(args, 0) / 4))
            return VENUS_WIRE_ERR_PARAMETER;
        break;
    case VENUS_WIRE_CREATE_BLOB:
        return create_blob(venus, machine, context, args);
    case VENUS_WIRE_UNREF:
        return unref_blob(venus, wire32(args, 0));
    case VENUS_WIRE_SET_SCANOUT_BLOB:
        return set_scanout(venus, args);
    case VENUS_WIRE_FLUSH:
        if (venus->scanout.id == wire32(args, 16)) return copy_scanout(venus, &venus->scanout);
        break;
    default:
        return VENUS_WIRE_ERR_UNSPEC;
    }
    return VENUS_WIRE_OK;
}

static void context_fence(void *opaque, uint32_t context, uint32_t ring, uint64_t token)
{
    (void)context;
    (void)ring;
    VenusBackend *venus = opaque;
    if (venus->retire) venus->retire(venus->retire_opaque, token);
}

static int queue_fence(void *opaque, uint32_t context, uint8_t ring, int context_specific,
                       uint64_t token)
{
    VenusBackend *venus = opaque;
    if (context && context_index(venus, context) >= 0)
        return virgl_renderer_context_create_fence(context, 0, context_specific ? ring : 0, token);
    if (context_specific || venus->synchronous_fence_count == HV_VIRTQ_MAX_SIZE) return -EINVAL;
    venus->synchronous_fences[venus->synchronous_fence_count++] = token;
    return 0;
}

static void poll_fences(void *opaque, void (*retire)(void *, uint64_t), void *retire_opaque)
{
    VenusBackend *venus = opaque;
    for (uint32_t i = 0; i < venus->synchronous_fence_count; i++)
        retire(retire_opaque, venus->synchronous_fences[i]);
    venus->synchronous_fence_count = 0;
    venus->retire = retire;
    venus->retire_opaque = retire_opaque;
    for (int i = 0; i < VENUS_MAX_CONTEXTS; i++)
        if (venus->contexts[i]) virgl_renderer_context_poll(venus->contexts[i]);
    venus->retire = NULL;
    venus->retire_opaque = NULL;
}

static void reset(void *opaque)
{
    VenusBackend *venus = opaque;
    clear_scanout(venus);
    while (venus->blobs) unref_blob(venus, venus->blobs->id);
    virgl_renderer_reset();
    memset(venus->contexts, 0, sizeof venus->contexts);
    venus->synchronous_fence_count = 0;
}

int hv_venus_open(HvGpuBackend *backend, HvFbDisplay *display)
{
    static struct virgl_renderer_callbacks callbacks = {
        .version = VIRGL_RENDERER_CALLBACKS_VERSION,
        .write_context_fence = context_fence,
    };
    VenusBackend *venus = calloc(1, sizeof *venus);
    if (!venus) return -ENOMEM;
    int result = virgl_renderer_init(venus, VIRGL_RENDERER_VENUS | VIRGL_RENDERER_NO_VIRGL |
        VIRGL_RENDERER_RENDER_SERVER | VIRGL_RENDERER_THREAD_SYNC, &callbacks);
    if (result) {
        free(venus);
        return result;
    }
    venus->display = display;
    venus->trace = getenv("LINTRA_VENUS_TRACE") != NULL;
    if (venus->trace) {
        struct rlimit limit;
        if (getrlimit(RLIMIT_NOFILE, &limit) == 0) {
            fprintf(stderr, "lintra-venus: open-file limit soft=%ju hard=%ju\n",
                    (uintmax_t)limit.rlim_cur, (uintmax_t)limit.rlim_max);
        }
    }
    *backend = (HvGpuBackend){
        .opaque = venus,
        .features = HV_GPU_F_VIRGL | HV_GPU_F_RESOURCE_BLOB | HV_GPU_F_CONTEXT_INIT,
        .capset_count = 1,
        .host_visible_size = VENUS_HOST_VISIBLE_BYTES,
        .capset_info = capset_info,
        .capset_data = capset_data,
        .control = control,
        .owns_resource = owns_resource,
        .map_blob = map_blob,
        .unmap_blob = unmap_blob,
        .queue_fence = queue_fence,
        .poll = poll_fences,
        .reset = reset,
    };
    return 0;
}

void hv_venus_close(HvGpuBackend *backend)
{
    if (!backend->opaque) return;
    reset(backend->opaque);
    virgl_renderer_cleanup(backend->opaque);
    free(backend->opaque);
    *backend = (HvGpuBackend){0};
}
