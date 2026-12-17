#ifndef MOONPLAY_ESP_H
#define MOONPLAY_ESP_H
#include <stddef.h>
#include <stdint.h>
#include "esp_err.h"
#ifdef __cplusplus
extern "C" {
#endif

enum moonplay_esp_flags {
    MOONPLAY_ESP_FLAC = 1, MOONPLAY_ESP_OPUS = 2, MOONPLAY_ESP_DISPLAY = 4,
    MOONPLAY_ESP_METERS = 8, MOONPLAY_ESP_ARTWORK = 16,
    MOONPLAY_ESP_CONTROLLER = 32, MOONPLAY_ESP_PAUSE_ON_LOSS = 64,
    MOONPLAY_ESP_WS_ONLY = 128, MOONPLAY_ESP_ROOM_EQ = 256
};

/* Numeric values also work with the desktop SDK's moonplay_key. */
enum moonplay_esp_key {
    MOONPLAY_ESP_IDLE = 0, MOONPLAY_ESP_PLAY = 2, MOONPLAY_ESP_PAUSE, MOONPLAY_ESP_STOP,
    MOONPLAY_ESP_NEXT, MOONPLAY_ESP_PREVIOUS, MOONPLAY_ESP_SEEK_MS,
    MOONPLAY_ESP_SEEK_RELATIVE_MS, MOONPLAY_ESP_VOLUME, MOONPLAY_ESP_VOLUME_RELATIVE,
    MOONPLAY_ESP_MUTE, MOONPLAY_ESP_LOCAL_VOLUME, MOONPLAY_ESP_LOCAL_MUTE,
    MOONPLAY_ESP_FOCUS_FULL, MOONPLAY_ESP_FOCUS_DUCK, MOONPLAY_ESP_FOCUS_LOST,
    MOONPLAY_ESP_LOCAL_DELAY_US
};

typedef struct {
    const char *client_id;
    const char *device_token; /* Required printable ASCII, at most 256 bytes. */
    uint16_t port;
    int32_t latency_us; /* Hardware delay to compensate, excluding acoustic delay. */
    void *context;
    /* Copy up to 20 ms of 48 kHz stereo S16_LE into a bounded output
       queue. due_us is in esp_timer_get_time() units. Never wait in this call. */
    int (*on_pcm)(void *context, const uint8_t *pcm, size_t bytes, int64_t due_us);
    void (*flush)(void *context);
    uint32_t flags;
    /* NULL: listen for a sender on port. Fixed IPv4: dial that trusted address.
       "auto": locate server_id on the current interface and require approval. */
    const char *host;
    const char *server_id;
    int (*accept_sender)(void *context, const char *id, const char *ipv4, uint16_t port);
    /* Negative: offline. Change value when changing networks. */
    int32_t (*network_generation)(void *context);
    int32_t (*poll)(void *context, int32_t *argument);
    /* Data is borrowed until the callback returns. Text is UTF-8, not NUL terminated. */
    void (*on_event)(void *context, const uint8_t *json, size_t size);
    void (*on_data)(void *context, uint8_t kind, const uint8_t *data, size_t size, int64_t pts_us);
    /* Optional. A nonzero result blocks PCM until poll returns FULL or DUCK. */
    int32_t (*on_focus_request)(void *context);
} moonplay_esp_config;

/* Start after networking is ready. Serialize start/stop in the owning task.
   Callbacks run on the HTTP or active client task. Never stop from a callback. */
esp_err_t moonplay_esp_start(const moonplay_esp_config *config);
esp_err_t moonplay_esp_stop(void);

#ifdef __cplusplus
}
#endif
#endif
