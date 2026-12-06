/* SPDX-License-Identifier: GPL-2.0-or-later */
#ifndef LINTRA_GPU_VENUS_H
#define LINTRA_GPU_VENUS_H

#include "virtio_gpu.h"

/* The owner closes the backend after the GPU stops dispatching commands. */
int hv_venus_open(HvGpuBackend *backend, HvFbDisplay *display);
void hv_venus_close(HvGpuBackend *backend);

#endif
