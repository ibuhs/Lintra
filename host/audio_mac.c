/* SPDX-License-Identifier: GPL-2.0-or-later */
/* Full-duplex host audio backend for macOS and iOS:
 *   - Playback (Speaker Out): low-latency RemoteIO (iOS) / DefaultOutput (macOS) AudioUnit
 *     pulling S16LE frames straight from HvHda's lock-free TX ring.
 *   - Capture (Microphone In): CoreAudio AudioQueueInput with automatic hardware sample-rate
 *     and mono-to-stereo conversion into HvHda's lock-free RX ring. */
#include "audio_mac.h"

#include <AudioToolbox/AudioToolbox.h>
#include <TargetConditionals.h>
#include <dispatch/dispatch.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <string.h>

#if TARGET_OS_IPHONE
#define HV_OUTPUT_UNIT kAudioUnitSubType_RemoteIO
#else
#define HV_OUTPUT_UNIT kAudioUnitSubType_DefaultOutput
#endif

#define IN_NUM_BUFFERS 4
#define IN_BUFFER_FRAMES 960 /* 20 ms @ 48 kHz */
#define STEAMOS_OUTPUT_PREFILL_MS 32

static pthread_mutex_t audio_mu = PTHREAD_MUTEX_INITIALIZER;

/* ---- HDA Playback (Output AudioUnit) ---- */
static AudioComponentInstance hda_out_unit;
static HvHda *hda_out_device;
static int hda_out_running;
static unsigned hda_out_ch, hda_out_rate;
static uint32_t hda_out_prefill_bytes;
static int hda_out_primed;
static atomic_bool hda_out_draining;
static uintptr_t hda_out_generation;

static uint32_t hda_out_queued(HvHda *hda) {
    uint64_t consumed = atomic_load_explicit(&hda->tx_consumed, memory_order_relaxed);
    uint64_t written = atomic_load_explicit(&hda->tx_written, memory_order_acquire);
    return written > consumed ? (uint32_t)(written - consumed) : 0;
}

static OSStatus hda_out_render(void *ref, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *ts,
                               UInt32 bus, UInt32 frames, AudioBufferList *io) {
    (void)flags, (void)ts, (void)bus, (void)frames;
    HvHda *hda = (HvHda *)ref;
    for (UInt32 i = 0; i < io->mNumberBuffers; i++) {
        AudioBuffer *buffer = &io->mBuffers[i];
        uint32_t bytes = buffer->mDataByteSize;
        if (hda_out_prefill_bytes && !hda_out_primed &&
            !atomic_load_explicit(&hda_out_draining, memory_order_acquire) &&
            hda_out_queued(hda) < hda_out_prefill_bytes + bytes) {
            memset(buffer->mData, 0, bytes);
            continue;
        }
        hda_out_primed = hv_hda_pull_playback(hda, buffer->mData, bytes) == bytes;
    }
    return noErr;
}

static void stop_out_locked(void) {
    if (hda_out_running) {
        AudioOutputUnitStop(hda_out_unit);
        hda_out_running = 0;
    }
}

static void dispose_out_locked(void) {
    if (!hda_out_unit) return;
    stop_out_locked();
    AudioUnitUninitialize(hda_out_unit);
    AudioComponentInstanceDispose(hda_out_unit);
    hda_out_unit = NULL;
    hda_out_device = NULL;
}

static int start_out(void *opaque, unsigned channels, unsigned rate_hz, int buffered) {
    HvHda *hda = (HvHda *)opaque;
    if (channels < 1 || channels > 2) channels = 2;
    if (rate_hz < 8000 || rate_hz > 192000) rate_hz = 48000;
    uint32_t prefill_bytes = 0;
    if (buffered && channels == 2 && rate_hz == 48000)
        prefill_bytes = rate_hz * channels * sizeof(int16_t) * STEAMOS_OUTPUT_PREFILL_MS / 1000u;

    pthread_mutex_lock(&audio_mu);
    ++hda_out_generation;
    atomic_store_explicit(&hda_out_draining, 0, memory_order_release);
    int discard = buffered;
    if (hda_out_unit && (hda != hda_out_device || channels != hda_out_ch ||
                         rate_hz != hda_out_rate || prefill_bytes != hda_out_prefill_bytes)) {
        discard |= hda == hda_out_device && hda_out_prefill_bytes != 0;
        dispose_out_locked();
    }
    if (!hda_out_unit) {
        AudioComponentDescription desc = {
            .componentType = kAudioUnitType_Output,
            .componentSubType = HV_OUTPUT_UNIT,
            .componentManufacturer = kAudioUnitManufacturer_Apple,
        };
        AudioComponent comp = AudioComponentFindNext(NULL, &desc);
        if (!comp || AudioComponentInstanceNew(comp, &hda_out_unit) != noErr) {
            pthread_mutex_unlock(&audio_mu);
            return -1;
        }
        AudioStreamBasicDescription f = {0};
        f.mSampleRate = (Float64)rate_hz;
        f.mFormatID = kAudioFormatLinearPCM;
        f.mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked;
        f.mBytesPerPacket = f.mBytesPerFrame = 2u * channels;
        f.mFramesPerPacket = 1;
        f.mChannelsPerFrame = channels;
        f.mBitsPerChannel = 16;

        AURenderCallbackStruct cb = {hda_out_render, hda};
        if (AudioUnitSetProperty(hda_out_unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &f, sizeof f) != noErr ||
            AudioUnitSetProperty(hda_out_unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &cb, sizeof cb) != noErr ||
            AudioUnitInitialize(hda_out_unit) != noErr) {
            fprintf(stderr, "winvm: audio: output unit refused %u ch @ %u Hz\n", channels, rate_hz);
            AudioComponentInstanceDispose(hda_out_unit);
            hda_out_unit = NULL;
            pthread_mutex_unlock(&audio_mu);
            return -1;
        }
        hda_out_device = hda;
        hda_out_ch = channels;
        hda_out_rate = rate_hz;
        hda_out_prefill_bytes = prefill_bytes;
    }
    if (!hda_out_running) {
        if (discard) {
            uint64_t written = atomic_load_explicit(&hda->tx_written, memory_order_acquire);
            atomic_store_explicit(&hda->tx_consumed, written, memory_order_release);
        }
        hda_out_primed = 0;
        hda_out_running = AudioOutputUnitStart(hda_out_unit) == noErr;
    }
    int ok = hda_out_running ? 0 : -1;
    pthread_mutex_unlock(&audio_mu);
    return ok;
}

static int hda_start_out(void *opaque, unsigned channels, unsigned rate_hz) {
    return start_out(opaque, channels, rate_hz, 0);
}

static int hda_start_buffered_out(void *opaque, unsigned channels, unsigned rate_hz) {
    return start_out(opaque, channels, rate_hz, 1);
}

static void hda_stop_out(void *opaque) {
    pthread_mutex_lock(&audio_mu);
    if (opaque == hda_out_device) {
        ++hda_out_generation;
        stop_out_locked();
    }
    pthread_mutex_unlock(&audio_mu);
}

static void stop_drained_out(void *token) {
    pthread_mutex_lock(&audio_mu);
    if ((uintptr_t)token == hda_out_generation) stop_out_locked();
    pthread_mutex_unlock(&audio_mu);
}

static void hda_stop_buffered_out(void *opaque) {
    pthread_mutex_lock(&audio_mu);
    if (opaque == hda_out_device && hda_out_running) {
        uintptr_t generation = ++hda_out_generation;
        if (hda_out_prefill_bytes) {
            /* Release the prefill gate so the last samples can drain, including short clips. */
            atomic_store_explicit(&hda_out_draining, 1, memory_order_release);
            /* The bounded HDA queue holds at most about 342 ms at 48 kHz stereo. */
            dispatch_after_f(dispatch_time(DISPATCH_TIME_NOW, 500 * NSEC_PER_MSEC),
                             dispatch_get_global_queue(QOS_CLASS_UTILITY, 0),
                             (void *)generation, stop_drained_out);
        } else {
            stop_out_locked();
        }
    }
    pthread_mutex_unlock(&audio_mu);
}

/* ---- HDA Capture (Microphone AudioQueueInput) ---- */
static AudioQueueRef hda_in_queue;
static AudioQueueBufferRef hda_in_bufs[IN_NUM_BUFFERS];
static _Atomic(AudioQueueRef) hda_in_active_queue;
static atomic_bool hda_in_expand_mono;
static HvHda *hda_in_requested;
static unsigned hda_in_ch, hda_in_rate;
static int hda_in_permitted = 1;

static void hda_in_callback(void *opaque, AudioQueueRef aq, AudioQueueBufferRef buf,
                            const AudioTimeStamp *start_time, UInt32 num_packets,
                            const AudioStreamPacketDescription *pkt_desc) {
    (void)start_time, (void)num_packets, (void)pkt_desc;
    if (aq != atomic_load(&hda_in_active_queue)) return;
    if (atomic_load(&hda_in_expand_mono)) {
        const int16_t *mono = buf->mAudioData;
        int16_t stereo[IN_BUFFER_FRAMES * 2];
        UInt32 frames = buf->mAudioDataByteSize / sizeof *mono;
        if (frames > IN_BUFFER_FRAMES) frames = IN_BUFFER_FRAMES;
        for (UInt32 i = 0; i < frames; i++) stereo[i * 2] = stereo[i * 2 + 1] = mono[i];
        hv_hda_push_capture(opaque, stereo, frames * 2 * sizeof *stereo);
    } else {
        hv_hda_push_capture(opaque, buf->mAudioData, buf->mAudioDataByteSize);
    }
    if (aq == atomic_load(&hda_in_active_queue)) AudioQueueEnqueueBuffer(aq, buf, 0, NULL);
}

static void dispose_in_locked(void) {
    if (hda_in_queue) {
        atomic_store(&hda_in_active_queue, NULL);
        AudioQueueStop(hda_in_queue, true);
        AudioQueueDispose(hda_in_queue, true);
        hda_in_queue = NULL;
        memset(hda_in_bufs, 0, sizeof hda_in_bufs);
    }
}

static int start_in_locked(void) {
    if (!hda_in_permitted || !hda_in_requested) return 0;
    if (!hda_in_queue) {
        AudioStreamBasicDescription f = {0};
        f.mSampleRate = hda_in_rate;
        f.mFormatID = kAudioFormatLinearPCM;
        f.mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked;
        f.mBytesPerPacket = f.mBytesPerFrame = 2;
        f.mFramesPerPacket = 1;
        f.mChannelsPerFrame = 1; /* built-in microphones can expose a mono route */
        f.mBitsPerChannel = 16;

        OSStatus st = AudioQueueNewInput(&f, hda_in_callback, hda_in_requested, NULL, NULL, 0, &hda_in_queue);
        if (st != noErr || !hda_in_queue) {
            fprintf(stderr, "winvm: audio: microphone input unavailable (OSStatus=%d)\n", (int)st);
            hda_in_queue = NULL;
            return -1;
        }
        UInt32 buf_bytes = IN_BUFFER_FRAMES * f.mBytesPerFrame;
        for (int i = 0; i < IN_NUM_BUFFERS; i++) {
            if (AudioQueueAllocateBuffer(hda_in_queue, buf_bytes, &hda_in_bufs[i]) == noErr)
                AudioQueueEnqueueBuffer(hda_in_queue, hda_in_bufs[i], 0, NULL);
        }
        atomic_store(&hda_in_expand_mono, hda_in_ch == 2);
        atomic_store(&hda_in_active_queue, hda_in_queue);
        st = AudioQueueStart(hda_in_queue, NULL);
        if (st != noErr) {
            fprintf(stderr, "winvm: audio: AudioQueueStart(input) returned %d (mic permission pending?)\n", (int)st);
            dispose_in_locked();
            return -1;
        }
    }
    return 0;
}

static int hda_start_in(void *opaque, unsigned channels, unsigned rate_hz) {
    channels = channels == 1 ? 1 : 2;
    if (rate_hz < 8000 || rate_hz > 192000) rate_hz = 48000;
    pthread_mutex_lock(&audio_mu);
    if (hda_in_requested != opaque || hda_in_ch != channels || hda_in_rate != rate_hz) dispose_in_locked();
    hda_in_requested = opaque;
    hda_in_ch = channels;
    hda_in_rate = rate_hz;
    int result = start_in_locked();
    pthread_mutex_unlock(&audio_mu);
    return result;
}

static void hda_stop_in(void *opaque) {
    pthread_mutex_lock(&audio_mu);
    dispose_in_locked();
    hda_in_requested = NULL;
    hv_hda_discard_capture(opaque);
    pthread_mutex_unlock(&audio_mu);
}

int hv_audio_allow_capture(int enabled) {
    pthread_mutex_lock(&audio_mu);
    hda_in_permitted = enabled;
    if (!enabled) {
        dispose_in_locked();
        hv_hda_discard_capture(hda_in_requested);
    }
    int result = start_in_locked();
    pthread_mutex_unlock(&audio_mu);
    return result;
}

void hv_audio_attach_hda_input(HvHda *hda) {
    if (hda) hda->backend = (HvHdaBackend){.start_in = hda_start_in, .stop_in = hda_stop_in, .opaque = hda};
}

void hv_audio_set_hda_output(HvHda *hda, int enabled) {
    if (!hda) return;
    hda->backend.start_out = enabled ? hda_start_buffered_out : NULL;
    hda->backend.stop_out = enabled ? hda_stop_buffered_out : NULL;
    if (enabled) hda->backend.opaque = hda;
}

void hv_audio_attach_hda(HvHda *hda) {
    if (!hda) return;
    hda->backend = (HvHdaBackend){
        .start_out = hda_start_out,
        .stop_out = hda_stop_out,
        .start_in = hda_start_in,
        .stop_in = hda_stop_in,
        .opaque = hda,
    };
}

void hv_audio_shutdown(void) {
    pthread_mutex_lock(&audio_mu);
    ++hda_out_generation;
    dispose_out_locked();
    dispose_in_locked();
    hv_hda_discard_capture(hda_in_requested);
    hda_in_requested = NULL;
    pthread_mutex_unlock(&audio_mu);
}

/* ---- Legacy virtio-snd compatibility ---- */
static AudioComponentInstance vsnd_unit;
static int vsnd_running;
static unsigned vsnd_ch, vsnd_fmt, vsnd_rate;

static OSStatus vsnd_render(void *ref, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *ts, UInt32 bus,
                            UInt32 frames, AudioBufferList *io) {
    (void)flags, (void)ts, (void)bus, (void)frames;
    HvVirtioSnd *d = ref;
    for (UInt32 i = 0; i < io->mNumberBuffers; i++)
        hv_virtio_snd_pull(d, io->mBuffers[i].mData, io->mBuffers[i].mDataByteSize);
    return noErr;
}

static int vsnd_start(void *opaque, unsigned channels, unsigned format, unsigned rate_hz) {
    HvVirtioSnd *d = opaque;
    if (vsnd_unit && (channels != vsnd_ch || format != vsnd_fmt || rate_hz != vsnd_rate)) {
        AudioOutputUnitStop(vsnd_unit);
        AudioUnitUninitialize(vsnd_unit);
        AudioComponentInstanceDispose(vsnd_unit);
        vsnd_unit = NULL;
        vsnd_running = 0;
    }
    if (!vsnd_unit) {
        AudioComponentDescription desc = {kAudioUnitType_Output, HV_OUTPUT_UNIT,
                                          kAudioUnitManufacturer_Apple, 0, 0};
        AudioComponent comp = AudioComponentFindNext(NULL, &desc);
        if (!comp || AudioComponentInstanceNew(comp, &vsnd_unit) != noErr) return -1;
        unsigned bytes = format == HV_VSND_FMT_S16 ? 2 : 4;
        AudioStreamBasicDescription f = {0};
        f.mSampleRate = rate_hz;
        f.mFormatID = kAudioFormatLinearPCM;
        f.mFormatFlags = (format == HV_VSND_FMT_FLOAT ? kAudioFormatFlagIsFloat : kAudioFormatFlagIsSignedInteger) |
                         kAudioFormatFlagIsPacked;
        f.mBytesPerPacket = f.mBytesPerFrame = bytes * channels;
        f.mFramesPerPacket = 1;
        f.mChannelsPerFrame = channels;
        f.mBitsPerChannel = bytes * 8;
        AURenderCallbackStruct cb = {vsnd_render, d};
        if (AudioUnitSetProperty(vsnd_unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &f, sizeof f) != noErr ||
            AudioUnitSetProperty(vsnd_unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &cb, sizeof cb) != noErr ||
            AudioUnitInitialize(vsnd_unit) != noErr) {
            AudioComponentInstanceDispose(vsnd_unit);
            vsnd_unit = NULL;
            return -1;
        }
        vsnd_ch = channels, vsnd_fmt = format, vsnd_rate = rate_hz;
    }
    if (!vsnd_running && AudioOutputUnitStart(vsnd_unit) == noErr) vsnd_running = 1;
    return vsnd_running ? 0 : -1;
}

static void vsnd_stop(void *opaque) {
    (void)opaque;
    if (vsnd_unit && vsnd_running) AudioOutputUnitStop(vsnd_unit);
    vsnd_running = 0;
}

void hv_audio_attach(HvVirtioSnd *d) {
    d->backend = (HvVirtioSndBackend){vsnd_start, vsnd_stop, d};
}
