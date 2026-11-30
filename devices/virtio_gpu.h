/* SPDX-License-Identifier: GPL-2.0-or-later */
#ifndef UBUNTUIOS_VIRTIO_GPU_H
#define UBUNTUIOS_VIRTIO_GPU_H

#include "fb_display.h"
#include "virtio.h"

/* Single-head, software-rendered 2D display for the Ubuntu guest. */
HvVirtio *hv_virtio_gpu_create(HvMachine *m, HvPcie *bus, HvFbDisplay *display);
/* Call with the device lock held or while the vCPUs are stopped. Zero restores the default modes. */
void hv_virtio_gpu_set_mode(HvVirtio *v, uint32_t width, uint32_t height);
void hv_virtio_gpu_poll(HvVirtio *v);

#endif
