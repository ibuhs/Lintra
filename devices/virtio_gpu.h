/* SPDX-License-Identifier: GPL-2.0-or-later */
#ifndef UBUNTUIOS_VIRTIO_GPU_H
#define UBUNTUIOS_VIRTIO_GPU_H

#include "fb_display.h"
#include "virtio.h"

/* Single-head, software-rendered 2D display for the Ubuntu guest. */
HvVirtio *hv_virtio_gpu_create(HvMachine *m, HvPcie *bus, HvFbDisplay *display);

#endif
