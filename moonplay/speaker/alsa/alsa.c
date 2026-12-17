// ALSA is optional. Build the binding when headers are available and load
// libasound only for users that explicitly select an ALSA playback device.
#include <errno.h>
#include <moonbit.h>
#include <stdint.h>
#include <string.h>
#include <time.h>

#if defined(__linux__) && __has_include(<alsa/asoundlib.h>)
#include <alsa/asoundlib.h>
#include <dlfcn.h>
#define MOONPLAY_ALSA 1
#endif

typedef struct {
    int status;
    int quality, age_us;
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
    snd_pcm_status_t *info;
    __typeof__(&snd_pcm_status_free) free_info;
    __typeof__(&snd_pcm_status) snapshot;
    __typeof__(&snd_pcm_status_get_htstamp) timestamp;
    __typeof__(&snd_pcm_status_get_delay) samples;
    __typeof__(&snd_pcm_status_get_state) state;
    int rate;
    int recoveries;
#endif
} Sink;

static void release_sink(void *data) {
    Sink *sink = data;
#ifdef MOONPLAY_ALSA
    if (sink->info) sink->free_info(sink->info);
    sink->info = NULL;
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
    if (len < 2 || name[len-1] != 0 || (bits != 16 && bits != 24 && bits != 32) || rate <= 0) {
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
    sink->rate = rate;
    sink->stride = bits / 4;
    snd_pcm_format_t format = bits == 16 ? SND_PCM_FORMAT_S16_LE :
                              bits == 24 ? SND_PCM_FORMAT_S24_3LE : SND_PCM_FORMAT_S32_LE;
    sink->status = params(pcm, format,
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
    // Timestamp support is optional. Both the snapshot and the age check
    // must use CLOCK_MONOTONIC, never wall time or the server clock.
    __typeof__(&snd_pcm_sw_params_set_tstamp_mode) stamp_mode =
        dlsym(lib, "snd_pcm_sw_params_set_tstamp_mode");
    __typeof__(&snd_pcm_sw_params_set_tstamp_type) stamp_type =
        dlsym(lib, "snd_pcm_sw_params_set_tstamp_type");
    __typeof__(&snd_pcm_status_malloc) make_info = dlsym(lib, "snd_pcm_status_malloc");
    sink->free_info = dlsym(lib, "snd_pcm_status_free");
    sink->snapshot = dlsym(lib, "snd_pcm_status");
    sink->timestamp = dlsym(lib, "snd_pcm_status_get_htstamp");
    sink->samples = dlsym(lib, "snd_pcm_status_get_delay");
    sink->state = dlsym(lib, "snd_pcm_status_get_state");
    if (sink->status >= 0 && stamp_mode && stamp_type && make_info && sink->free_info &&
        sink->snapshot && sink->timestamp && sink->samples && sink->state &&
        stamp_mode(pcm, sw, SND_PCM_TSTAMP_ENABLE) == 0 &&
        stamp_type(pcm, sw, SND_PCM_TSTAMP_TYPE_MONOTONIC) == 0 &&
        apply(pcm, sw) == 0 && make_info(&sink->info) < 0)
        sink->info = NULL;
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

#ifdef MOONPLAY_ALSA
static int32_t write_frames(Sink *sink, const uint8_t *data, int len, int offset) {
    if (offset < 0 || offset >= len || offset % sink->stride || len % sink->stride)
        return -EINVAL;
    snd_pcm_sframes_t n = sink->writei(sink->pcm, data + offset, (len - offset) / sink->stride);
    if (n == -EAGAIN || n == -EINTR) return 0;
    if (n == -EPIPE || n == -ESTRPIPE) {
        ++sink->recoveries;
        return sink->prepare(sink->pcm);
    }
    return n < 0 ? (int32_t)n : (int32_t)n * sink->stride;
}
#endif

// Positive results count bytes. Zero requests an asynchronous retry.
// The buffer is borrowed only until writei returns.
MOONBIT_FFI_EXPORT
int32_t moonplay_alsa_write(Sink *sink, const uint8_t *data, int32_t offset) {
    if (sink->status < 0) return sink->status;
#ifdef MOONPLAY_ALSA
    return write_frames(sink, data, Moonbit_array_length(data), offset);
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

#ifdef MOONPLAY_ALSA
static int32_t adjust_delay(Sink *sink, const struct timespec *now, const struct timespec *stamp,
                            snd_pcm_sframes_t frames) {
    if (frames < 0 || frames > INT32_MAX || stamp->tv_sec < 0 || stamp->tv_nsec < 0 ||
        stamp->tv_nsec >= 1000000000L || (!stamp->tv_sec && !stamp->tv_nsec)) return -1;
    int64_t seconds = (int64_t)now->tv_sec - stamp->tv_sec;
    if (seconds < 0 || seconds > 1) return -1;
    int64_t age = (seconds * 1000000000 + now->tv_nsec - stamp->tv_nsec) / 1000;
    if (age < 0 || age > 100000) return -1;
    sink->quality = 2;
    sink->age_us = (int)age;
    int elapsed = (int)((age * sink->rate + 500000) / 1000000);
    return frames > elapsed ? (int32_t)frames - elapsed : 0;
}
#endif

MOONBIT_FFI_EXPORT
int32_t moonplay_alsa_observation(Sink *sink) {
    return sink->quality == 2 ? sink->age_us : sink->quality == 1 ? -1 : -2;
}

MOONBIT_FFI_EXPORT
int32_t moonplay_alsa_delay(Sink *sink) {
    sink->quality = 0;
    if (sink->status < 0) return -1;
#ifdef MOONPLAY_ALSA
    if (sink->info && sink->snapshot(sink->pcm, sink->info) == 0 &&
        sink->state(sink->info) == SND_PCM_STATE_RUNNING) {
        snd_htimestamp_t stamp;
        struct timespec now;
        sink->timestamp(sink->info, &stamp);
        snd_pcm_sframes_t pending = sink->samples(sink->info);
        if (pending > 0 && clock_gettime(CLOCK_MONOTONIC, &now) == 0) {
            int n = adjust_delay(sink, &now, &stamp, pending);
            if (n >= 0) return n;
        }
    }
    snd_pcm_sframes_t frames = 0;
    if (sink->delay(sink->pcm, &frames) < 0 || frames < 0 || frames > INT32_MAX) return -1;
    sink->quality = 1;
    return (int32_t)frames;
#else
    return -1;
#endif
}

MOONBIT_FFI_EXPORT
int32_t moonplay_alsa_clear(Sink *sink) {
    sink->quality = 0;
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
