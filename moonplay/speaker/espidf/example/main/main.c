// Link test and integration example. The parent app provisions the token
// in NVS and owns network setup, device identity, and the actual DAC queue.
#include "moonplay_esp.h"
#include "esp_log.h"
#include "esp_netif.h"
#include "nvs.h"
#include "nvs_flash.h"

static unsigned frames;

static int pcm(void *ctx, const uint8_t *bytes, size_t n, int64_t due_us) {
    (void)ctx;
    (void)bytes;
    (void)due_us;
    if (!n || n > 3840 || n % 4 != 0) return -1;
    frames += n / 4;
    return 0;
}

static void flush(void *ctx) {
    (void)ctx;
    ESP_LOGI("moonplay", "flushed after %u frames", frames);
    frames = 0;
}

void app_main(void) {
    ESP_ERROR_CHECK(nvs_flash_init());
    ESP_ERROR_CHECK(esp_netif_init());
    nvs_handle_t store;
    char token[257];
    size_t n = sizeof(token);
    if (nvs_open("moonplay", NVS_READONLY, &store) != ESP_OK) return;
    esp_err_t rc = nvs_get_str(store, "token", token, &n);
    nvs_close(store);
    if (rc != ESP_OK) return;
    moonplay_esp_config config = {.client_id = "esp-speaker", .device_token = token, .port = 8929,
                                  .flags = MOONPLAY_ESP_FLAC | MOONPLAY_ESP_OPUS,
                                  .on_pcm = pcm, .flush = flush};
    ESP_ERROR_CHECK(moonplay_esp_start(&config));
}
