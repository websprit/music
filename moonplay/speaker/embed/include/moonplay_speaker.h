#ifndef MOONPLAY_SPEAKER_H
#define MOONPLAY_SPEAKER_H
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

enum moonplay_speaker_result {
    MOONPLAY_SPEAKER_OK = 0, MOONPLAY_SPEAKER_INVALID = 1,
    MOONPLAY_SPEAKER_BUSY = 2, MOONPLAY_SPEAKER_FAILED = 3
};

enum moonplay_key {
    MOONPLAY_IDLE, MOONPLAY_STOP_CLIENT, MOONPLAY_PLAY, MOONPLAY_PAUSE,
    MOONPLAY_STOP, MOONPLAY_NEXT, MOONPLAY_PREVIOUS, MOONPLAY_SEEK_MS,
    MOONPLAY_SEEK_RELATIVE_MS, MOONPLAY_VOLUME, MOONPLAY_VOLUME_RELATIVE,
    MOONPLAY_MUTE, MOONPLAY_LOCAL_VOLUME, MOONPLAY_LOCAL_MUTE,
    MOONPLAY_FOCUS_FULL, MOONPLAY_FOCUS_DUCK, MOONPLAY_FOCUS_LOST,
    MOONPLAY_LOCAL_DELAY_US
};

typedef struct moonplay_speaker_options {
    uint32_t struct_size;
    /* codec: NULL / "auto" prefers Opus with PCM fallback, or select
     * "pcm", "opus" or "flac". A 24-bit request excludes Opus. */
    const char *host, *client_id, *name, *token, *codec;
    int32_t port, bit_depth, latency_us, max_retries, chunk_limit;
    int32_t controller, pause_on_loss;
    void *context;
    /* Return a moonplay_key and set its integer argument. Duck accepts negative dB. */
    int32_t (*poll)(void *context, int32_t *argument);
    /* PCM is interleaved stereo signed little endian. Nonzero return aborts playback. */
    int32_t (*on_format)(void *context, int32_t sample_rate, int32_t bits);
    int32_t (*on_pcm)(void *context, const uint8_t *bytes, int32_t size, int64_t pts_us);
    void (*on_event)(void *context, const char *json);
    void (*on_data)(void *context, int32_t type, const uint8_t *bytes,
                    int32_t size, int64_t pts_us);
    void (*on_error)(void *context, const char *error);
    void (*on_retry)(void *context, int32_t delay_ms);
    /* Optional hardware playout. Supply both functions, or neither. */
    int32_t (*queued_frames)(void *context); /* negative for unavailable */
    void (*flush)(void *context);
    int32_t lead_us;
    /* Nonzero stops even during connection or retry backoff. */
    int32_t (*should_stop)(void *context);
    /* Passive mode binds host:port. Use a device token outside loopback. */
    int32_t listen;
    const char *discovery_name;
    /* Optional. One state file per speaker. Stores the last public sender
     * ID, acoustic delay and room EQ. Credentials are never written. */
    const char *state_path;
    /* Return a negative number while offline, otherwise a generation that
     * changes whenever the network changes. Polled even during backoff. */
    int32_t (*network_generation)(void *context);
    /* Set host="auto" to browse on the IPv4 address returned by interface_ip.
     * Strings used by the callbacks only need to live through each call.
     * With a token, accept_sender MUST approve a trusted address before dial.
     * An advertised ID is not proof of identity. Ambiguous matches fail. */
    const char *server_id, *server_name_filter;
    const char *(*interface_ip)(void *context);
    int32_t (*accept_sender)(void *context, const char *server_id,
                             const char *address, int32_t port);
    /* Optional. Return 0 to grant focus before opening the output. A nonzero
       result defers on_format and PCM until poll returns FULL or DUCK. */
    int32_t (*on_focus_request)(void *context);
} moonplay_speaker_options;

/* One active blocking call per process. All callbacks run on the calling
 * worker thread. Keep the zero-initialized options and UTF-8 strings alive
 * until return. Callback arguments are valid only during their callback. */
int32_t moonplay_speaker_run(const moonplay_speaker_options *options);

#ifdef __cplusplus
}
#endif
#endif
