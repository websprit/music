// Optional desktop backend. The device list can be queried without starting a stream.
#include <moonbit.h>
#include <stdint.h>
#include <string.h>
#include <math.h>

#if !defined(MOONPLAY_DISABLE_PORTAUDIO)
#if __has_include(<portaudio.h>)
#include <portaudio.h>
#define MP_PORTAUDIO
#elif defined(__APPLE__) && __has_include("/opt/homebrew/include/portaudio.h")
#include "/opt/homebrew/include/portaudio.h"
#define MP_PORTAUDIO
#endif
#endif

#ifdef MP_PORTAUDIO
#include "ring.h"
#if defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#define symbol(lib, name) ((void *)GetProcAddress((HMODULE)(lib), name))
#define unload(lib) FreeLibrary((HMODULE)(lib))
#else
#include <dlfcn.h>
#define symbol(lib, name) dlsym(lib, name)
#define unload(lib) dlclose(lib)
#endif
#endif

typedef struct {
    int status;
#ifdef MP_PORTAUDIO
    void *lib;
    PaError (*terminate)(void);
    PaError (*start)(PaStream *);
    PaError (*abort)(PaStream *);
    PaError (*close)(PaStream *);
    PaError (*active)(PaStream *);
    PaTime (*time)(PaStream *);
    const PaDeviceInfo *(*device)(PaDeviceIndex);
    PaStream *stream;
    OutputRing queue;
    unsigned fallback;
    int initialized, count, preferred;
#endif
} Desktop;

#ifdef MP_PORTAUDIO
static void *locate(void) {
#if defined(_WIN32)
    return (void *)LoadLibraryExW(L"portaudio.dll", NULL,
        LOAD_LIBRARY_SEARCH_APPLICATION_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32);
#elif defined(__APPLE__)
    const char *names[] = {"/opt/homebrew/lib/libportaudio.2.dylib",
                           "/usr/local/lib/libportaudio.2.dylib", "libportaudio.2.dylib", NULL};
    for (unsigned i = 0; names[i]; ++i) {
        void *lib = dlopen(names[i], RTLD_NOW | RTLD_LOCAL);
        if (lib) return lib;
    }
    return NULL;
#else
    return dlopen("libportaudio.so.2", RTLD_NOW | RTLD_LOCAL);
#endif
}

static unsigned micros(double t) {
    return isfinite(t) && t > 0 && t < 1.0e12 ? (unsigned)(uint64_t)(t * 1e6) : 0;
}

static int render(const void *in, void *out, unsigned long n,
                  const PaStreamCallbackTimeInfo *time, PaStreamCallbackFlags flags, void *ctx) {
    (void)in;
    OutputRing *q = ctx;
    if (!out || n > UINT32_MAX / q->stride) return paAbort;
    double end = time && time->outputBufferDacTime > 0
        ? time->outputBufferDacTime + (double)n / q->rate : 0;
    ring_render(q, out, (unsigned)n, micros(end), flags & paOutputUnderflow);
    return paContinue;
}
#endif

static void release(void *obj) {
    Desktop *s = obj;
#ifdef MP_PORTAUDIO
    if (s->stream) s->close(s->stream);
    if (s->initialized) s->terminate();
    if (s->lib) unload(s->lib);
    s->stream = NULL;
    s->lib = NULL;
    s->initialized = 0;
#endif
    s->status = -1;
}

MOONBIT_FFI_EXPORT
Desktop *moonplay_pa_open(int32_t index, int32_t rate, int32_t bits) {
    Desktop *s = moonbit_make_external_object(release, sizeof(Desktop));
    memset(s, 0, sizeof(*s));
    s->status = -1;
#ifdef MP_PORTAUDIO
    void *lib = s->lib = locate();
    if (!lib) return s;
    PaError (*initialize)(void) = symbol(lib, "Pa_Initialize");
    PaDeviceIndex (*count)(void) = symbol(lib, "Pa_GetDeviceCount");
    PaDeviceIndex (*preferred)(void) = symbol(lib, "Pa_GetDefaultOutputDevice");
    const PaStreamInfo *(*info)(PaStream *) = symbol(lib, "Pa_GetStreamInfo");
    PaError (*open_stream)(PaStream **, const PaStreamParameters *, const PaStreamParameters *,
                           double, unsigned long, PaStreamFlags, PaStreamCallback *, void *) =
        symbol(lib, "Pa_OpenStream");
    s->terminate = symbol(lib, "Pa_Terminate");
    s->device = symbol(lib, "Pa_GetDeviceInfo");
    s->start = symbol(lib, "Pa_StartStream");
    s->abort = symbol(lib, "Pa_AbortStream");
    s->active = symbol(lib, "Pa_IsStreamActive");
    s->close = symbol(lib, "Pa_CloseStream");
    s->time = symbol(lib, "Pa_GetStreamTime");
    if (!initialize || !s->terminate || !count || !preferred || !s->device || !open_stream ||
        !info || !s->start || !s->abort || !s->close || !s->active || !s->time) return s;
    s->status = initialize();
    if (s->status < 0) return s;
    s->initialized = 1;
    s->preferred = preferred();
    s->count = count();
    if (s->count < 0) s->status = s->count;
    if (s->status < 0 || rate == 0) return s;
    if (index == -1) index = s->preferred;
    const PaDeviceInfo *dev = index >= 0 && index < s->count ? s->device(index) : NULL;
    if (!dev || dev->maxOutputChannels < 2 || rate < 8000 || rate > 384000 ||
        (bits != 16 && bits != 24)) {
        s->status = paInvalidDevice;
        return s;
    }
    ring_init(&s->queue, (unsigned)rate, (unsigned)bits / 4);
    PaStreamParameters out = {index, 2, bits == 24 ? paInt24 : paInt16,
                              dev->defaultLowOutputLatency, NULL};
    PaStream *stream = NULL;
    s->status = open_stream(&stream, NULL, &out, rate, paFramesPerBufferUnspecified,
                            paNoFlag, render, &s->queue);
    if (s->status < 0) return s;
    s->stream = stream;
    const PaStreamInfo *p = info(stream);
    if (!p || fabs(p->sampleRate - rate) > 0.01 || !isfinite(p->outputLatency) ||
        p->outputLatency < 0 || p->outputLatency > 0.5) {
        s->status = paInvalidSampleRate;
        return s;
    }
    s->fallback = micros(p->outputLatency);
    s->status = s->start(stream);
#else
    (void)index; (void)rate; (void)bits;
#endif
    return s;
}

MOONBIT_FFI_EXPORT
void moonplay_pa_close(Desktop *s) { release(s); }

MOONBIT_FFI_EXPORT
moonbit_bytes_t moonplay_pa_name(Desktop *s, int32_t index) {
#ifdef MP_PORTAUDIO
    const PaDeviceInfo *dev = s->initialized && index >= 0 && index < s->count
        ? s->device(index) : NULL;
    if (dev && dev->maxOutputChannels >= 2 && dev->name) {
        size_t n = strlen(dev->name);
        if (n <= 4096) {
            moonbit_bytes_t result = moonbit_make_bytes_raw((int)n);
            memcpy(result, dev->name, n);
            return result;
        }
    }
#else
    (void)s; (void)index;
#endif
    return moonbit_make_bytes(0, 0);
}

MOONBIT_FFI_EXPORT
int32_t moonplay_pa_query(Desktop *s, int32_t key) {
    if (s->status < 0 || !key) return s->status;
#ifdef MP_PORTAUDIO
    if (key == 1) return s->count;
    if (key == 2) return s->preferred;
    if (!s->stream) return -1;
    OutputRing *q = &s->queue;
    switch (key) {
        case 3: return ring_queued(q, micros(s->time(s->stream)), s->fallback);
        case 4: return (int32_t)atomic_load(&q->underruns);
        case 5: {
            PaError rc = s->abort(s->stream);
            if (rc < 0 && rc != paStreamIsStopped) return rc;
            atomic_store(&q->read, atomic_load(&q->written));
            atomic_store(&q->dac_end, 0);
            return s->start(s->stream);
        }
        case 6: return (int32_t)(atomic_load(&q->written) - atomic_load(&q->read));
        case 7: return (int32_t)s->fallback;
    }
#endif
    return -1;
}

MOONBIT_FFI_EXPORT
int32_t moonplay_pa_write(Desktop *s, const uint8_t *pcm, int32_t pos) {
#ifdef MP_PORTAUDIO
    int32_t len = Moonbit_array_length(pcm);
    if (!s->stream || s->active(s->stream) != 1 || pos < 0 || pos >= len ||
        pos % s->queue.stride || len % s->queue.stride) return -1;
    return (int32_t)(s->queue.stride *
        ring_write(&s->queue, pcm + pos, (len - pos) / s->queue.stride));
#else
    (void)s; (void)pcm; (void)pos;
    return -1;
#endif
}
