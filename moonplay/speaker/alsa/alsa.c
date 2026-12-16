// ALSA is optional. Build the binding when headers are available and load
// libasound only for users that explicitly select an ALSA playback device.
#include <errno.h>
#include <moonbit.h>
#include <stdint.h>
#include <string.h>

#if defined(__linux__) && __has_include(<alsa/asoundlib.h>)
#include <alsa/asoundlib.h>
#include <dlfcn.h>
#define MOONPLAY_ALSA 1
#endif

typedef struct {
    int status;
#ifdef MOONPLAY_ALSA
    void *library;
    snd_pcm_t *pcm;
    int stride;
    __typeof__(&snd_pcm_close) close;
    __typeof__(&snd_pcm_writei) writei;
    __typeof__(&snd_pcm_prepare) prepare;
    __typeof__(&snd_pcm_drain) drain;
    __typeof__(&snd_pcm_delay) delay;
    __typeof__(&snd_pcm_drop) drop;
    int recoveries;
#endif
} Sink;

static void release_sink(void *data) {
    Sink *sink = data;
#ifdef MOONPLAY_ALSA
    if (sink->pcm) sink->close(sink->pcm);
    if (sink->library) dlclose(sink->library);
    sink->pcm = NULL;
    sink->library = NULL;
#endif
    sink->status = -EBADF;
}

MOONBIT_FFI_EXPORT
void moonplay_alsa_close(Sink *sink) {
    release_sink(sink);
}

MOONBIT_FFI_EXPORT
Sink *moonplay_alsa_open(const uint8_t *name, int32_t rate, int32_t bits) {
    Sink *sink = moonbit_make_external_object(release_sink, sizeof(Sink));
    memset(sink, 0, sizeof(*sink));
    sink->status = -ENOSYS;
#ifdef MOONPLAY_ALSA
    int len = Moonbit_array_length(name);
    if (len < 2 || name[len-1] != 0 || (bits != 16 && bits != 24) || rate <= 0) {
        sink->status = -EINVAL;
        return sink;
    }
    void *lib = dlopen("libasound.so.2", RTLD_NOW | RTLD_LOCAL);
    if (!lib) return sink;
    sink->library = lib;
    __typeof__(&snd_pcm_open) open = dlsym(lib, "snd_pcm_open");
    __typeof__(&snd_pcm_set_params) params = dlsym(lib, "snd_pcm_set_params");
    sink->writei = dlsym(lib, "snd_pcm_writei");
    sink->prepare = dlsym(lib, "snd_pcm_prepare");
    sink->close = dlsym(lib, "snd_pcm_close");
    sink->drain = dlsym(lib, "snd_pcm_drain");
    sink->delay = dlsym(lib, "snd_pcm_delay");
    sink->drop = dlsym(lib, "snd_pcm_drop");
    __typeof__(&snd_pcm_sw_params_malloc) alloc = dlsym(lib, "snd_pcm_sw_params_malloc");
    __typeof__(&snd_pcm_sw_params_free) release = dlsym(lib, "snd_pcm_sw_params_free");
    __typeof__(&snd_pcm_sw_params_current) current = dlsym(lib, "snd_pcm_sw_params_current");
    __typeof__(&snd_pcm_sw_params_set_start_threshold) threshold =
        dlsym(lib, "snd_pcm_sw_params_set_start_threshold");
    __typeof__(&snd_pcm_sw_params) apply = dlsym(lib, "snd_pcm_sw_params");
    if (!open || !params || !sink->writei || !sink->prepare || !sink->close || !sink->drain ||
        !sink->delay || !sink->drop || !alloc || !release || !current || !threshold || !apply)
        return sink;
    snd_pcm_t *pcm = NULL;
    sink->status = open(&pcm, (const char *)name, SND_PCM_STREAM_PLAYBACK, SND_PCM_NONBLOCK);
    if (sink->status < 0) return sink;
    sink->pcm = pcm;
    sink->stride = bits / 4;
    sink->status = params(pcm, bits == 16 ? SND_PCM_FORMAT_S16_LE : SND_PCM_FORMAT_S24_3LE,
                          SND_PCM_ACCESS_RW_INTERLEAVED, 2, (unsigned)rate, 1, 80000);
    if (sink->status < 0) return sink;
    // The scheduler supplies the startup silence. Start on the first write,
    // instead of waiting for an arbitrary amount of the ALSA ring to fill.
    snd_pcm_sw_params_t *sw = NULL;
    sink->status = alloc(&sw);
    if (sink->status < 0) return sink;
    sink->status = current(pcm, sw);
    if (sink->status >= 0) sink->status = threshold(pcm, sw, 1);
    if (sink->status >= 0) sink->status = apply(pcm, sw);
    release(sw);
#else
    (void)name;
    (void)rate;
    (void)bits;
#endif
    return sink;
}

MOONBIT_FFI_EXPORT
int32_t moonplay_alsa_status(Sink *sink) {
    return sink->status;
}

// Positive results count bytes. Zero requests an asynchronous retry.
// The buffer is borrowed only until writei returns.
MOONBIT_FFI_EXPORT
int32_t moonplay_alsa_write(Sink *sink, const uint8_t *data, int32_t offset) {
    if (sink->status < 0) return sink->status;
#ifdef MOONPLAY_ALSA
    int len = Moonbit_array_length(data);
    if (offset < 0 || offset >= len || offset % sink->stride || len % sink->stride)
        return -EINVAL;
    snd_pcm_sframes_t n = sink->writei(sink->pcm, data + offset, (len - offset) / sink->stride);
    if (n == -EAGAIN || n == -EINTR) return 0;
    if (n == -EPIPE || n == -ESTRPIPE) {
        ++sink->recoveries;
        return sink->prepare(sink->pcm);
    }
    return n < 0 ? (int32_t)n : (int32_t)n * sink->stride;
#else
    (void)data;
    (void)offset;
    return -ENOSYS;
#endif
}

MOONBIT_FFI_EXPORT
int32_t moonplay_alsa_drain(Sink *sink) {
    if (sink->status < 0) return sink->status;
#ifdef MOONPLAY_ALSA
    int rc = sink->drain(sink->pcm);
    if (rc == -EAGAIN || rc == -EINTR) return 0;
    return rc < 0 ? rc : 1;
#else
    return -ENOSYS;
#endif
}

MOONBIT_FFI_EXPORT
int32_t moonplay_alsa_delay(Sink *sink) {
    if (sink->status < 0) return -1;
#ifdef MOONPLAY_ALSA
    snd_pcm_sframes_t frames = 0;
    if (sink->delay(sink->pcm, &frames) < 0 || frames < 0 || frames > INT32_MAX) return -1;
    return (int32_t)frames;
#else
    return -1;
#endif
}

MOONBIT_FFI_EXPORT
int32_t moonplay_alsa_clear(Sink *sink) {
    if (sink->status < 0) return sink->status;
#ifdef MOONPLAY_ALSA
    int rc = sink->drop(sink->pcm);
    return rc < 0 ? rc : sink->prepare(sink->pcm);
#else
    return -ENOSYS;
#endif
}

MOONBIT_FFI_EXPORT
int32_t moonplay_alsa_recoveries(Sink *sink) {
#ifdef MOONPLAY_ALSA
    return sink->recoveries;
#else
    (void)sink;
    return 0;
#endif
}
