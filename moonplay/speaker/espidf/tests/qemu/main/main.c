// QEMU-only Ethernet and UART harness. The runner supplies an ephemeral token,
// the local sender port and a codec choice. No credentials are baked into flash.
#include "moonplay_esp.h"
#include "driver/uart.h"
#include "esp_eth.h"
#include "esp_event.h"
#include "esp_netif.h"
#include "esp_timer.h"
#include "esp_system.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include <stdatomic.h>
#include <stdio.h>
#include <string.h>

static atomic_uint received;
static unsigned nonzero, meters, metadata, ramps;
static unsigned before_eq, after_eq;
static int64_t last_due;
static char codec[12];

static int pcm(void *ctx, const uint8_t *bytes, size_t size, int64_t due) {
    (void)ctx;
    if (!size || size % 4 || size > 3840 || due <= last_due) return -1;
    last_due = due;
    unsigned peak = 0;
    for (size_t i = 0; i < size; i += 2) {
        int sample = (int16_t)(bytes[i] | ((unsigned)bytes[i+1] << 8));
        unsigned amplitude = sample < 0 ? (unsigned)-sample : (unsigned)sample;
        if (amplitude > peak) peak = amplitude;
    }
    if (peak) ++nonzero;
    ++received;
    if (received >= 21 && received <= 25 && peak > before_eq) before_eq = peak;
    if (received >= 46 && received <= 50 && peak > after_eq) after_eq = peak;
    if (received % 25 == 0) {
        printf("BOARD packets=%u audible=%u events=%u meters=%u focus=%u heap=%lu stack=%u\n",
               received, nonzero, metadata, meters, ramps, (unsigned long)esp_get_free_heap_size(),
               (unsigned)uxTaskGetStackHighWaterMark(NULL));
    }
    return 0;
}

static int32_t poll_key(void *ctx, int32_t *arg) {
    (void)ctx;
    if (received >= 8 && !ramps) {
        ++ramps;
        *arg = -9;
        return MOONPLAY_ESP_FOCUS_DUCK;
    }
    if (received >= 15 && ramps == 1) {
        ++ramps;
        return MOONPLAY_ESP_FOCUS_FULL;
    }
    return 0;
}

static void flush(void *ctx) {
    (void)ctx;
    last_due = 0;
}

static void on_event(void *ctx, const uint8_t *json, size_t n) {
    (void)ctx;
    if (n && json[0] == '{') ++metadata;
}

static void on_data(void *ctx, uint8_t type, const uint8_t *data, size_t n, int64_t pts) {
    (void)ctx; (void)data; (void)pts;
    if ((type == 16 && n == 2) || (type == 20 && n == 1)) ++meters;
}

static void online(void *ctx, esp_event_base_t event, int32_t id, void *data) {
    (void)event; (void)id; (void)data;
    xTaskNotifyGive((TaskHandle_t)ctx);
}

void app_main(void) {
    ESP_ERROR_CHECK(esp_netif_init());
    ESP_ERROR_CHECK(esp_event_loop_create_default());
    eth_mac_config_t mc = ETH_MAC_DEFAULT_CONFIG();
    eth_phy_config_t pc = ETH_PHY_DEFAULT_CONFIG();
    pc.reset_gpio_num = -1;
    esp_eth_mac_t *mac = esp_eth_mac_new_openeth(&mc);
    esp_eth_phy_t *phy = esp_eth_phy_new_generic(&pc);
    esp_eth_config_t eth = ETH_DEFAULT_CONFIG(mac, phy);
    esp_eth_handle_t dev;
    ESP_ERROR_CHECK(esp_eth_driver_install(&eth, &dev));
    esp_netif_config_t cfg = ESP_NETIF_DEFAULT_ETH();
    esp_netif_t *netif = esp_netif_new(&cfg);
    ESP_ERROR_CHECK(esp_netif_attach(netif, esp_eth_new_netif_glue(dev)));
    ESP_ERROR_CHECK(esp_event_handler_register(IP_EVENT, IP_EVENT_ETH_GOT_IP,
                                               online, xTaskGetCurrentTaskHandle()));
    ESP_ERROR_CHECK(esp_eth_start(dev));
    uint32_t ready = ulTaskNotifyTake(pdTRUE, pdMS_TO_TICKS(30000));
    ESP_ERROR_CHECK(esp_event_handler_unregister(IP_EVENT, IP_EVENT_ETH_GOT_IP, online));
    if (!ready) {
        puts("BOARD Ethernet timeout");
        return;
    }
    ESP_ERROR_CHECK(uart_driver_install(UART_NUM_0, 1024, 0, 0, NULL, 0));
    puts("BOARD ready");
    char line[164], token[97], mode[12];
    unsigned port;
    size_t pos = 0;
    while (pos < sizeof(line) - 1) {
        if (uart_read_bytes(UART_NUM_0, &line[pos], 1, pdMS_TO_TICKS(10000)) != 1) return;
        if (line[pos] == '\n' || line[pos] == '\r') break;
        ++pos;
    }
    line[pos] = 0;
    if (sscanf(line, "%11s %u %11s %96s", mode, &port, codec, token) != 4 ||
        port == 0 || port > 65535) return;
    uint32_t flags = MOONPLAY_ESP_DISPLAY | MOONPLAY_ESP_METERS | MOONPLAY_ESP_ROOM_EQ;
    if (strcmp(codec, "opus") == 0) flags |= MOONPLAY_ESP_OPUS;
    if (strcmp(codec, "flac") == 0) flags |= MOONPLAY_ESP_FLAC;
    moonplay_esp_config config = {
        .client_id = "board", .device_token = token, .port = (uint16_t)port,
        .host = strcmp(mode, "dial") == 0 ? "10.0.2.2" : NULL,
        .server_id = "qemu-audio", .flags = flags, .on_pcm = pcm, .flush = flush,
        .on_event = on_event, .poll = poll_key, .on_data = on_data,
    };
    ESP_ERROR_CHECK(moonplay_esp_start(&config));
    puts("BOARD connected task");
    for (int i = 0; i < 6000 && received < 50; ++i)
        vTaskDelay(pdMS_TO_TICKS(5));
    ESP_ERROR_CHECK(moonplay_esp_stop());
    printf("BOARD eq before=%u after=%u\n", before_eq, after_eq);
    if (received >= 50 && nonzero >= 45 && meters > 0 && metadata > 1 && ramps == 2 &&
        before_eq > 4000 && after_eq > 400 && after_eq * 3 < before_eq)
        puts("BOARD done");
    else
        puts("BOARD failed");
}
