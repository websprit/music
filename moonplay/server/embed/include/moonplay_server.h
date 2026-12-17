#ifndef MOONPLAY_SERVER_H
#define MOONPLAY_SERVER_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* A finite clip with random access. A read returns the byte count written,
 * or a negative value on error. Never retain dst beyond the callback.
 * Samples are signed interleaved little-endian integers. */
typedef struct moonplay_pcm_source {
    const char *id;
    int32_t sample_rate;
    int32_t channels;
    int32_t bit_depth;
    int64_t frames;
    int32_t (*read_at)(void *context, int64_t first_frame, int32_t count, uint8_t *dst,
                       int32_t capacity);
} moonplay_pcm_source;

typedef struct moonplay_server_options {
    uint32_t struct_size;           /* Set to sizeof(moonplay_server_options). */
    const char *bind_ip;            /* NULL selects 127.0.0.1. */
    int32_t port;                   /* HTTP + WebSocket. 0 chooses a free port. */
    int32_t udp_port;               /* Clock. 0 chooses a free port. */
    const char *server_id;          /* Stable, public identifier. */
    const char *name;               /* Display name. */
    const char *source_path;        /* WAV or FLAC. Mutually exclusive with pcm. */
    const moonplay_pcm_source *pcm; /* Without a source the app starts stopped. */
    const char *state_path;         /* Optional local file for group state. */
    const char *discovery_name;     /* Optional mDNS instance on a specific IPv4. */
    const char *control_token;      /* Required for non-loopback addresses. */
    const char *device_token;       /* Defaults to control_token. */
    void *context;
    void (*on_ready)(void *context, int32_t port, int32_t udp_port);
    int32_t (*should_stop)(void *context); /* Required. Return nonzero to stop. */
    void (*on_error)(void *context, const char *message);
    /* Optional v2 fields. Directories and origins must be granted by the host. */
    const char *library_root;
    const char *library_index;
    const char *network_origins; /* Comma-separated exact HTTP(S) origins. */
    /* Return 0 when idle or the count written to dst. Write a UTF-8 JSON
     * request (id, method, path, body), then LF + bytes only for a PCM push.
     * The engine guarantees capacity >= 1114112. Never retain dst. */
    int32_t (*poll)(void *context, uint8_t *dst, int32_t capacity);
    /* UTF-8 JSON reply or revision event, valid until the callback returns.
     * A reply echoes the request id. Do not block the worker thread. */
    void (*on_event)(void *context, const char *json);
    /* Optional. A persistent public ID in an app-owned file overrides server_id.
     * Require explicit authorization before accepting any device role. */
    const char *identity_path;
    int32_t require_trusted_device;
} moonplay_server_options;

enum moonplay_result {
    MOONPLAY_OK = 0,
    MOONPLAY_INVALID_OPTIONS = 1,
    MOONPLAY_BUSY = 2,
    MOONPLAY_FAILED = 3
};

/* Blocking. Call on a dedicated worker thread. Only one active call per
 * process. Zero-initialize options and supply struct_size and should_stop.
 * All strings are UTF-8. Keep options, source, strings, and context alive
 * until return. Callbacks run serially on this thread and must return promptly.
 * on_error text is valid only during the callback. */
int32_t moonplay_server_run(const moonplay_server_options *options);

#ifdef __cplusplus
}
#endif
#endif
