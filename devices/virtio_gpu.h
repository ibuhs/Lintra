/* SPDX-License-Identifier: GPL-2.0-or-later */
#ifndef UBUNTUIOS_VIRTIO_GPU_H
#define UBUNTUIOS_VIRTIO_GPU_H

#include "fb_display.h"
#include "virtio.h"

enum {
    HV_GPU_F_VIRGL = 1u << 0,
    HV_GPU_F_RESOURCE_BLOB = 1u << 3,
    HV_GPU_F_CONTEXT_INIT = 1u << 4,
};

typedef struct HvGpuCapset {
    uint32_t id, max_version, size;
} HvGpuCapset;

/* Handles control commands while the device lock is held. A Venus-only
   backend shares the device with the built-in 2D presentation path.
   The request is valid only during control(), which returns a GPU response type. */
typedef struct HvGpuBackend {
    void *opaque;
    uint64_t features;
    uint32_t capset_count;
    uint64_t host_visible_size; /* Nonzero power of two when RESOURCE_BLOB is set. */
    int (*capset_info)(void *, uint32_t index, HvGpuCapset *);
    int (*capset_data)(void *, uint32_t id, uint32_t version, void *, uint32_t size);
    int (*owns_resource)(void *, uint32_t id); /* Required for Venus-only backends. */
    uint32_t (*control)(void *, HvMachine *, const void *request, uint32_t request_size);
    /* Hold a host-visible blob's mapping until unmap_blob() is called. */
    int (*map_blob)(void *, uint32_t resource_id, void **bytes, uint64_t *size, uint32_t *map_info);
    void (*unmap_blob)(void *, uint32_t resource_id);
    /* A zero return queues a completion. poll() retires the supplied token
       only after the work on the selected synchronization timeline finishes. */
    int (*queue_fence)(void *, uint32_t context, uint8_t ring, int context_specific, uint64_t token);
    void (*poll)(void *, void (*retire)(void *, uint64_t token), void *retire_opaque);
    void (*reset)(void *);
} HvGpuBackend;

/* Single-head, software-rendered 2D display for the Ubuntu guest. */
HvVirtio *hv_virtio_gpu_create(HvMachine *m, HvPcie *bus, HvFbDisplay *display);
/* Attach an initialized renderer before guest boot. A Venus backend must
   provide blob mapping and context-specific synchronization. */
int hv_virtio_gpu_attach_backend(HvVirtio *v, const HvGpuBackend *backend);
/* Call with the device lock held or while the vCPUs are stopped. Zero restores the default modes. */
void hv_virtio_gpu_set_mode(HvVirtio *v, uint32_t width, uint32_t height);
void hv_virtio_gpu_poll(HvVirtio *v);

#endif
