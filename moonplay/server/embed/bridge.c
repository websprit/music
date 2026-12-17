#include "include/moonplay_server.h"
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

typedef const moonplay_server_options *Host;

extern int32_t moonplay_sender_main(void *, int32_t, int32_t, int32_t, int32_t, int32_t, int64_t);

int32_t moonplay_server_run(Host host) {
#ifdef _WIN32
    static volatile LONG busy = 0;
#else
    static atomic_flag busy = ATOMIC_FLAG_INIT;
#endif
    static int initialized = 0;
    if (!host || (host->struct_size != sizeof(*host) &&
                  host->struct_size != offsetof(moonplay_server_options, identity_path) &&
                  host->struct_size != offsetof(moonplay_server_options, library_root)) ||
        !host->should_stop ||
        (host->pcm && (!host->pcm->id || !host->pcm->read_at || host->source_path))) {
        return MOONPLAY_INVALID_OPTIONS;
    }
    moonplay_server_options copy = {0};
    memcpy(&copy, host, host->struct_size);
    if (copy.poll && !copy.on_event)
        return MOONPLAY_INVALID_OPTIONS;
    host = &copy;
#ifdef _WIN32
    if (InterlockedCompareExchange(&busy, 1, 0))
        return MOONPLAY_BUSY;
#else
    if (atomic_flag_test_and_set(&busy))
        return MOONPLAY_BUSY;
    /* Native async uses SIGUSR2 for worker cancellation and ignores SIGPIPE.
     * Preserve the host's signal configuration across a complete run. */
    struct sigaction pipe_action, usr2_action;
    sigset_t mask;
    if (sigaction(SIGPIPE, NULL, &pipe_action) || sigaction(SIGUSR2, NULL, &usr2_action) ||
        pthread_sigmask(SIG_SETMASK, NULL, &mask)) {
        atomic_flag_clear(&busy);
        return MOONPLAY_FAILED;
    }
#endif
    if (!initialized) {
        moonbit_init();
        initialized = 1;
    }
    const moonplay_pcm_source *pcm = host->pcm;
    int32_t status = moonplay_sender_main((void *)host, host->port, host->udp_port,
                                          pcm ? pcm->sample_rate : 0, pcm ? pcm->channels : 0,
                                          pcm ? pcm->bit_depth : 0, pcm ? pcm->frames : 0);
#ifdef _WIN32
    InterlockedExchange(&busy, 0);
#else
    pthread_sigmask(SIG_SETMASK, &mask, NULL);
    sigaction(SIGUSR2, &usr2_action, NULL);
    sigaction(SIGPIPE, &pipe_action, NULL);
    atomic_flag_clear(&busy);
#endif
    return status;
}

/* Preserve NULL vs. empty by including the terminating NUL when present. */
moonbit_bytes_t moonplay_host_text(void *context, int32_t field) {
    Host host = context;
    const char *fields[] = {
        host->bind_ip,       host->server_id,    host->name,
        host->source_path,   host->state_path,   host->discovery_name,
        host->control_token, host->device_token, host->pcm ? host->pcm->id : NULL,
        host->library_root, host->library_index, host->network_origins, host->identity_path};
    const char *value = fields[field];
    if (!value)
        return moonbit_make_bytes(0, 0);
    size_t n = strlen(value);
    if (n > 4096)
        return moonbit_make_bytes(1, 0xff);
    moonbit_bytes_t bytes = moonbit_make_bytes_raw((int32_t)n + 1);
    memcpy(bytes, value, n + 1);
    return bytes;
}

void moonplay_host_ready(void *context, int32_t port, int32_t udp) {
    Host host = context;
    if (host->on_ready)
        host->on_ready(host->context, port, udp);
}

int32_t moonplay_host_require_trust(void *context) {
    return ((Host)context)->require_trusted_device != 0;
}

int32_t moonplay_host_stop(void *context) {
    Host host = context;
    return host->should_stop(host->context) != 0;
}

int32_t moonplay_host_read(void *context, int64_t first, int32_t count, moonbit_bytes_t dst) {
    Host host = context;
    return host->pcm->read_at(host->context, first, count, dst, Moonbit_array_length(dst));
}

void moonplay_host_error(void *context, moonbit_bytes_t msg) {
    Host host = context;
    if (host->on_error)
        host->on_error(host->context, (const char *)msg);
}

int32_t moonplay_host_callbacks(Host host) {
    return host->poll ? 2 : (host->on_event ? 1 : 0);
}

int32_t moonplay_host_poll(Host host, moonbit_bytes_t dst) {
    return host->poll ? host->poll(host->context, dst, Moonbit_array_length(dst)) : 0;
}

void moonplay_host_event(Host host, moonbit_bytes_t json) {
    if (host->on_event)
        host->on_event(host->context, (const char *)json);
}
