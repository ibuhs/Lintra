#ifndef WINVM_FB_DISPLAY_H
#define WINVM_FB_DISPLAY_H

#include <pthread.h>
#include <stdint.h>

#include "fw_cfg.h"
#include "machine.h"
#include "pcie.h"

#define HV_DISPLAY_MAX_EDGE 2868u
#define HV_DISPLAY_MAX_PIXELS (2752u * 2064u)

static inline int hv_fb_display_valid_size(uint32_t w, uint32_t h) {
    return w && h && w <= HV_DISPLAY_MAX_EDGE && h <= HV_DISPLAY_MAX_EDGE &&
           w * h <= HV_DISPLAY_MAX_PIXELS;
}

typedef struct HvFbDisplay {
    HvMachine *m;
    pthread_mutex_t mu;

    /* Active scanout geometry (protected by mu) */
    uint64_t fb_pa;
    const uint8_t *fb_host;
    uint32_t width;
    uint32_t height;
    uint32_t stride;
    uint32_t fourcc; /* DRM fourcc, e.g. XR24 / AR24 (32-bit BGRX) */
    int active;
    uint8_t *scanout;
    int prefer_scanout;
    uint32_t scanout_width, scanout_height;
    uint64_t scanout_generation;

    /* Metal presenter handle (created lazily by fb_metal.m) */
    void *metal;
} HvFbDisplay;

HvFbDisplay *hv_fb_display_create(HvMachine *m, HvFwCfg *fw_cfg);
/* Release a successful frame lock with hv_fb_display_unlock_frame.
   Generation is zero for the firmware framebuffer, whose pixels are guest-owned. */
int hv_fb_display_lock_frame(HvFbDisplay *fb, const uint8_t **pixels, uint32_t *w, uint32_t *h,
                            uint32_t *stride, uint64_t *generation);
void hv_fb_display_unlock_frame(HvFbDisplay *fb);
int hv_fb_display_set_scanout(HvFbDisplay *fb, uint32_t w, uint32_t h, const uint8_t *pixels, uint32_t stride);
void hv_fb_display_update_scanout(HvFbDisplay *fb, uint32_t x, uint32_t y, uint32_t w, uint32_t h,
                                  const uint8_t *pixels, uint32_t stride);
void hv_fb_display_clear_scanout(HvFbDisplay *fb);
void hv_fb_display_prefer_scanout(HvFbDisplay *fb, int prefer);

/* Metal layer presentation & PNG screenshot helpers (implemented in devices/fb_metal.m) */
void hv_fb_metal_set_layer(HvFbDisplay *fb, void *ca_metal_layer, int fill);
uint64_t hv_fb_metal_frames(HvFbDisplay *fb);
int hv_fb_save_png(HvFbDisplay *fb, const char *path);

#endif
