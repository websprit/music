#include "include/moonplay_speaker.h"
#include <moonbit.h>
#include <stddef.h>
#include <string.h>
#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#else
#include <stdatomic.h>
#include <pthread.h>
#include <signal.h>
#endif

typedef const moonplay_speaker_options *Device;

extern int32_t moonplay_receiver_main(void *);

int32_t moonplay_speaker_run(Device d) {
    static int initialized;
    moonplay_speaker_options normalized = {0};
    if (!d || (d->struct_size != sizeof(*d) &&
               d->struct_size != offsetof(moonplay_speaker_options, on_focus_request) &&
               d->struct_size != offsetof(moonplay_speaker_options, state_path)))
        return MOONPLAY_SPEAKER_INVALID;
    memcpy(&normalized, d, d->struct_size);
    d = &normalized;
    int automatic = d->host && !strcmp(d->host, "auto");
    if (!d->host || !d->client_id || !d->on_pcm ||
        (automatic && (d->listen || !d->interface_ip || (d->token && !d->accept_sender))) ||
        d->port < !automatic || d->port > 65535 || d->max_retries < -1 || d->chunk_limit < 0 ||
        (!!d->queued_frames != !!d->flush) || (!d->chunk_limit && !d->poll && !d->should_stop))
        return MOONPLAY_SPEAKER_INVALID;
#ifdef _WIN32
    static volatile LONG busy;
    if (InterlockedCompareExchange(&busy, 1, 0))
        return MOONPLAY_SPEAKER_BUSY;
#else
    static atomic_flag busy = ATOMIC_FLAG_INIT;
    if (atomic_flag_test_and_set(&busy))
        return MOONPLAY_SPEAKER_BUSY;
    struct sigaction pipe_action, usr2_action;
    sigset_t mask;
    if (sigaction(SIGPIPE, NULL, &pipe_action) || sigaction(SIGUSR2, NULL, &usr2_action) ||
        pthread_sigmask(SIG_SETMASK, NULL, &mask)) {
        atomic_flag_clear(&busy);
        return MOONPLAY_SPEAKER_FAILED;
    }
#endif
    if (!initialized) {
        moonbit_init();
        initialized = 1;
    }
    int32_t result = moonplay_receiver_main((void *)d);
#ifdef _WIN32
    InterlockedExchange(&busy, 0);
#else
    pthread_sigmask(SIG_SETMASK, &mask, NULL);
    sigaction(SIGUSR2, &usr2_action, NULL);
    sigaction(SIGPIPE, &pipe_action, NULL);
    atomic_flag_clear(&busy);
#endif
    return result;
}

moonbit_bytes_t moonplay_rx_text(Device d, int32_t index) {
    const char *fields[] = {d->host, d->client_id, d->name, d->token, d->codec,
                            d->discovery_name, d->state_path, d->server_id, d->server_name_filter};
    const char *s = index == 9 ? d->interface_ip(d->context) : fields[index];
    if (!s) return moonbit_make_bytes(0, 0);
    size_t n = strlen(s);
    if (n > 4096) return moonbit_make_bytes(1, 0xff);
    moonbit_bytes_t out = moonbit_make_bytes_raw((int32_t)n + 1);
    memcpy(out, s, n + 1);
    return out;
}

int32_t moonplay_rx_param(Device d, int32_t index) {
    const int32_t fields[] = {d->port, d->bit_depth, d->latency_us, d->max_retries,
                              d->chunk_limit, d->controller, d->pause_on_loss,
                              !!d->queued_frames, d->lead_us, !!d->should_stop, d->listen,
                              !!d->network_generation, !!d->accept_sender, !!d->on_focus_request};
    return fields[index];
}

int64_t moonplay_rx_poll(Device d) {
    int32_t arg = 0;
    int32_t key = d->poll ? d->poll(d->context, &arg) : 0;
    return (int64_t)key * INT64_C(4294967296) + (uint32_t)arg;
}

int32_t moonplay_rx_sense(Device d, int32_t op) {
    if (op == 0) return d->queued_frames(d->context);
    if (op == 1) d->flush(d->context);
    if (op == 2) return d->should_stop(d->context);
    if (op == 3) return d->network_generation(d->context);
    if (op == 4) return d->on_focus_request(d->context);
    return 0;
}

int32_t moonplay_rx_accept(Device d, moonbit_bytes_t id, moonbit_bytes_t host, int32_t port) {
    return d->accept_sender(d->context, (const char *)id, (const char *)host, port);
}

int32_t moonplay_rx_format(Device d, int32_t rate, int32_t bits) {
    return d->on_format ? d->on_format(d->context, rate, bits) : 0;
}

int32_t moonplay_rx_audio(Device d, int32_t kind, moonbit_bytes_t bytes, int64_t pts) {
    int32_t size = Moonbit_array_length(bytes);
    if (kind == 4) return d->on_pcm(d->context, bytes, size, pts);
    if (d->on_data) d->on_data(d->context, kind, bytes, size, pts);
    return 0;
}

void moonplay_rx_event(Device d, moonbit_bytes_t text, int32_t error) {
    if (error) {
        if (d->on_error) d->on_error(d->context, (const char *)text);
    } else if (d->on_event) {
        d->on_event(d->context, (const char *)text);
    }
}

void moonplay_rx_retry(Device d, int32_t ms) {
    if (d->on_retry) d->on_retry(d->context, ms);
}
