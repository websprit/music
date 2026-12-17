#include "moonplay_esp.h"
#include "esp_http_server.h"
#include "esp_timer.h"
#include "esp_log.h"
#include "esp_transport_tcp.h"
#include "esp_transport_ws.h"
#include "freertos/FreeRTOS.h"
#include "freertos/semphr.h"
#include "freertos/task.h"
#include "lwip/sockets.h"
#include <moonbit.h>
#include <stdatomic.h>
#include <string.h>
#include "../engine/io.h"

#if !CONFIG_HTTPD_WS_SUPPORT || !CONFIG_HTTPD_WS_PRE_HANDSHAKE_CB_SUPPORT || \
    !CONFIG_HTTPD_WS_POST_HANDSHAKE_CB_SUPPORT || !CONFIG_WS_TRANSPORT
#error "Enable the TCP WebSocket transport and both esp_http_server handshake callbacks"
#endif

/* The HTTP server task or the outgoing transport task owns the MoonBit runtime.
   Avoid a second socket task that could re-enter the runtime from lwIP. */
typedef struct {
    httpd_handle_t http;
    esp_transport_handle_t ws;
    int fd, udp, browser;
    int32_t generation;
    int64_t next_poll;
    moonplay_esp_config config;
    char id[129], bearer[264], pin[129], address[16];
    uint8_t packet[8192];
    int partial;
    size_t used;
    struct sockaddr_storage peer;
    struct sockaddr_in candidate, answer;
    bool ambiguous;
    TaskHandle_t worker;
    SemaphoreHandle_t done;
    atomic_bool scheduled, stopping;
} Board;

static Board board;
static bool initialized;

static int32_t network(void) {
    const moonplay_esp_config *c = &board.config;
    return c->network_generation ? c->network_generation(c->context) : 0;
}

static void clock_send(Board *b, const uint8_t *data, size_t n, uint16_t port) {
    if (b->udp < 0) {
        struct sockaddr_storage remote = b->peer;
        socklen_t size;
        if (remote.ss_family == AF_INET) {
            ((struct sockaddr_in *)&remote)->sin_port = htons(port);
            size = sizeof(struct sockaddr_in);
#if CONFIG_LWIP_IPV6
        } else if (remote.ss_family == AF_INET6) {
            ((struct sockaddr_in6 *)&remote)->sin6_port = htons(port);
            size = sizeof(struct sockaddr_in6);
#endif
        } else {
            return;
        }
        int fd = socket(remote.ss_family, SOCK_DGRAM, IPPROTO_UDP);
        if (fd < 0) return;
        if (connect(fd, (struct sockaddr *)&remote, size) != 0) {
            close(fd);
            return;
        }
        int tos = 46 << 2;
        if (remote.ss_family == AF_INET)
            setsockopt(fd, IPPROTO_IP, IP_TOS, &tos, sizeof(tos));
        b->udp = fd;
    }
    (void)send(b->udp, data, n, MSG_DONTWAIT);
}

static int32_t emit(void *context, int32_t kind, const uint8_t *data, size_t n, int64_t due) {
    Board *b = context;
    moonplay_esp_config *c = &b->config;
    switch (kind) {
    case BOARD_FLUSH:
        c->flush(c->context);
        return 0;
    case BOARD_PCM:
        return c->on_pcm(c->context, data, n, due);
    case BOARD_UDP:
        clock_send(b, data, n, (uint16_t)due);
        return 0;
    case BOARD_EVENT:
        if (c->on_event) c->on_event(c->context, data, n);
        return 0;
    case BOARD_FOCUS_REQUEST:
        return c->on_focus_request ? c->on_focus_request(c->context) : 0;
    case BOARD_MDNS: {
        struct sockaddr_in dest = {.sin_family = AF_INET, .sin_port = htons(5353),
                                   .sin_addr.s_addr = htonl(0xe00000fb)};
        return sendto(b->browser, data, n, 0, (struct sockaddr *)&dest, sizeof(dest)) == (int)n ? 0 : -1;
    }
    case BOARD_FOUND:
        if (n == strlen(b->pin) && memcmp(data, b->pin, n) == 0) {
            b->answer.sin_port = htons((uint16_t)due);
            if (b->candidate.sin_port && (b->answer.sin_port != b->candidate.sin_port ||
                b->answer.sin_addr.s_addr != b->candidate.sin_addr.s_addr))
                b->ambiguous = true;
            b->candidate = b->answer;
        }
        return 0;
    case BOARD_WRITE:
        if (b->ws) {
            /* The IDF client masks frames in place. Never pass a borrowed MoonBit string. */
            char text[2048];
            if (n > sizeof(text)) return -1;
            memcpy(text, data, n);
            int rc = esp_transport_ws_send_raw(b->ws,
                WS_TRANSPORT_OPCODES_TEXT | WS_TRANSPORT_OPCODES_FIN, text, (int)n, 1000);
            return rc == (int)n ? 0 : -1;
        }
        httpd_ws_frame_t frame = {.final = true, .type = HTTPD_WS_TYPE_TEXT,
                                  .payload = (uint8_t *)data, .len = n};
        return httpd_ws_send_frame_async(b->http, b->fd, &frame) == ESP_OK ? 0 : -1;
    default:
        if (kind >= BOARD_BINARY_BASE && c->on_data)
            c->on_data(c->context, kind - BOARD_BINARY_BASE, data, n, due);
        return 0;
    }
}

static int step(int op, const void *data, size_t size, int32_t arg) {
    moonplay_board_io io = {data, size, &board, emit, board.config.flags, board.pin};
    return moonplay_board_step(&io, op, esp_timer_get_time(), arg);
}

static void release_session(void) {
    step(BOARD_RESET, NULL, 0, 0);
    if (board.udp >= 0) close(board.udp);
    board.udp = board.fd = -1;
    board.partial = 0;
    board.used = 0;
}

static int begin(int fd) {
    socklen_t len = sizeof(board.peer);
    if (fd < 0 || getpeername(fd, (struct sockaddr *)&board.peer, &len)) return -1;
#if CONFIG_LWIP_IPV6
    /* The default IDF HTTP listener returns IPv4-mapped IPv6 addresses. */
    if (board.peer.ss_family == AF_INET6) {
        const struct sockaddr_in6 *v6 = (const struct sockaddr_in6 *)&board.peer;
        if (IN6_IS_ADDR_V4MAPPED(&v6->sin6_addr)) {
            struct sockaddr_in v4 = {.sin_family = AF_INET, .sin_len = sizeof(v4)};
            memcpy(&v4.sin_addr, &v6->sin6_addr.s6_addr[12], sizeof(v4.sin_addr));
            memcpy(&board.peer, &v4, sizeof(v4));
        }
    }
#endif
    board.fd = fd;
    board.next_poll = 0;
    return step(BOARD_START, board.id, strlen(board.id), board.config.latency_us);
}

static int pump(void) {
    if (atomic_load(&board.stopping) || network() != board.generation) return -1;
    if (board.udp >= 0) {
        uint8_t data[41];
        for (int i = 0; i < 4; ++i) {
            int n = recv(board.udp, data, sizeof(data), MSG_DONTWAIT);
            if (n < 0) break;
            if (n == 40) step(BOARD_CLOCK, data, 40, 0);
        }
    }
    int64_t now = esp_timer_get_time();
    if (board.config.poll && now >= board.next_poll) {
        board.next_poll = now + 10000;
        int32_t value = 0;
        int32_t code = board.config.poll(board.config.context, &value);
        if (code >= MOONPLAY_ESP_PLAY && code <= MOONPLAY_ESP_LOCAL_DELAY_US &&
            step(BOARD_KEY, &value, sizeof(value), code)) return -1;
    }
    return step(BOARD_TICK, NULL, 0, 0);
}

static int deliver(int opcode, size_t size, bool final) {
    if (opcode == 1 || opcode == 2) {
        if (board.partial) return -1;
        board.partial = opcode;
    } else if (opcode != 0 || !board.partial) return -1;
    board.used += size;
    if (!final) return 0;
    int op = board.partial == 1 ? BOARD_TEXT : BOARD_AUDIO;
    size_t n = board.used;
    board.used = board.partial = 0;
    return step(op, board.packet, n, 0);
}

static esp_err_t authorize(httpd_req_t *r) {
    if (board.fd >= 0 || network() < 0 || atomic_load(&board.stopping) || httpd_req_get_hdr_value_len(r, "Origin") != 0) {
        httpd_resp_set_status(r, "403 Forbidden");
        httpd_resp_send(r, NULL, 0);
        return ESP_FAIL;
    }
    char actual[sizeof(board.bearer)];
    size_t n = strlen(board.bearer);
    unsigned mismatch = 1;
    if (httpd_req_get_hdr_value_len(r, "Authorization") == n &&
        httpd_req_get_hdr_value_str(r, "Authorization", actual, sizeof(actual)) == ESP_OK) {
        mismatch = 0;
        for (size_t i = 0; i < n; ++i) mismatch |= (unsigned)(actual[i] ^ board.bearer[i]);
    }
    if (!mismatch) return ESP_OK;
    httpd_resp_set_status(r, "401 Unauthorized");
    httpd_resp_set_hdr(r, "WWW-Authenticate", "Bearer");
    httpd_resp_send(r, NULL, 0);
    return ESP_FAIL;
}

static esp_err_t connected(httpd_req_t *r) {
    board.generation = network();
    return board.generation >= 0 && !begin(httpd_req_to_sockfd(r)) ? ESP_OK : ESP_FAIL;
}

static esp_err_t receive_frame(httpd_req_t *r) {
    if (r->method == HTTP_GET || board.fd < 0 || httpd_req_to_sockfd(r) != board.fd)
        return ESP_FAIL;
    httpd_ws_frame_t frame = {0};
    size_t space = sizeof(board.packet) - board.used;
    if (httpd_ws_recv_frame(r, &frame, 0) != ESP_OK || frame.len > space) return ESP_FAIL;
    if (frame.len) {
        frame.payload = board.packet + board.used;
        if (httpd_ws_recv_frame(r, &frame, space) != ESP_OK) return ESP_FAIL;
    }
    return deliver(frame.type, frame.len, frame.final) ? ESP_FAIL : ESP_OK;
}

static void disconnected(httpd_handle_t server, int fd) {
    (void)server;
    if (fd == board.fd) release_session();
    close(fd);
}

static void tick(void *ctx) {
    (void)ctx;
    if (board.fd >= 0 && pump()) httpd_sess_trigger_close(board.http, board.fd);
    atomic_store(&board.scheduled, false);
}

static void schedule(void *ctx) {
    (void)ctx;
    TickType_t period = pdMS_TO_TICKS(2);
    while (!atomic_load(&board.stopping)) {
        vTaskDelay(period ? period : 1);
        if (!atomic_exchange(&board.scheduled, true) &&
            httpd_queue_work(board.http, tick, NULL) != ESP_OK)
            atomic_store(&board.scheduled, false);
    }
    xSemaphoreGive(board.done);
    vTaskDelete(NULL);
}

/* Require both the paired public ID and the application's independent endpoint
   check. A matching multicast announcement alone cannot authorize a token. */
static int discover(char *ip, uint16_t *port) {
    int fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
    if (fd < 0) return -1;
    board.browser = fd;
    board.candidate.sin_port = 0;
    board.ambiguous = false;
    uint8_t ttl = 255;
    setsockopt(fd, IPPROTO_IP, IP_MULTICAST_TTL, &ttl, sizeof(ttl));
    int64_t start = esp_timer_get_time();
    int64_t next = start;
    unsigned packets = 0;
    while (!atomic_load(&board.stopping) && network() == board.generation) {
        int64_t now = esp_timer_get_time();
        if (now - start >= 1000000) break;
        if (now >= next) {
            next += 500000;
            if (step(BOARD_QUERY, NULL, 0, 0)) break;
        }
        socklen_t len = sizeof(board.answer);
        int n = recvfrom(fd, board.packet, 4097, MSG_DONTWAIT,
                         (struct sockaddr *)&board.answer, &len);
        if (n <= 0) {
            if (ulTaskNotifyTake(pdTRUE, pdMS_TO_TICKS(20) + 1)) break;
            continue;
        }
        if (++packets > 128) {
            board.ambiguous = true;
            break;
        }
        if (n <= 4096 && board.answer.sin_port == htons(5353))
            step(BOARD_ANSWER, board.packet, n, (int32_t)ntohl(board.answer.sin_addr.s_addr));
    }
    close(fd);
    board.browser = -1;
    if (atomic_load(&board.stopping) || network() != board.generation ||
        board.ambiguous || !board.candidate.sin_port ||
        !inet_ntop(AF_INET, &board.candidate.sin_addr, ip, 16)) return -1;
    *port = ntohs(board.candidate.sin_port);
    return board.config.accept_sender(board.config.context, board.pin, ip, *port) > 0 ? 0 : -1;
}

static int next_message(void) {
    int ready = esp_transport_poll_read(board.ws, 2);
    if (ready <= 0) return ready;
    int left = (int)(sizeof(board.packet) - board.used);
    if (left <= 0) return -1;
    char *dst = (char *)board.packet + board.used;
    int n = esp_transport_read(board.ws, dst, left, 250);
    int op = esp_transport_ws_get_read_opcode(board.ws);
    if (n < 0 || op == WS_TRANSPORT_OPCODES_CLOSE) return -1;
    if (op == WS_TRANSPORT_OPCODES_NONE || op >= WS_TRANSPORT_OPCODES_PING) return 0;
    int expected = esp_transport_ws_get_read_payload_len(board.ws);
    if (expected < n || expected > left || expected < 0) return -1;
    while (n < expected) {
        int r = esp_transport_read(board.ws, dst + n, expected - n, 250);
        if (r <= 0 || atomic_load(&board.stopping)) return -1;
        n += r;
    }
    return deliver(op, n, esp_transport_ws_get_fin_flag(board.ws));
}

static void connect_once(void) {
    char address[16];
    uint16_t port = board.config.port;
    if (strcmp(board.address, "auto") == 0) {
        if (discover(address, &port)) return;
    } else {
        strcpy(address, board.address);
    }
    if (network() != board.generation || atomic_load(&board.stopping)) return;
    esp_transport_handle_t tcp = esp_transport_tcp_init();
    if (!tcp) return;
    board.ws = esp_transport_ws_init(tcp);
    if (board.ws) {
        const esp_transport_ws_config_t config = {
            .ws_path = "/moonplay", .auth = board.bearer, .propagate_control_frames = false,
        };
        /* The IDF debug log for transport_ws includes the Authorization header. */
        if (esp_log_level_get("transport_ws") <= ESP_LOG_INFO &&
            esp_transport_ws_set_config(board.ws, &config) == ESP_OK &&
            esp_transport_connect(board.ws, address, port, 3000) == 0 &&
            !begin(esp_transport_get_socket(tcp))) {
            while (!pump() && !next_message()) {}
        }
        release_session();
        esp_transport_close(board.ws);
        esp_transport_destroy(board.ws);
        board.ws = NULL;
    }
    esp_transport_destroy(tcp);
}

static void dial(void *context) {
    (void)context;
    unsigned delay = 250;
    while (!atomic_load(&board.stopping)) {
        board.generation = network();
        if (board.generation < 0) {
            ulTaskNotifyTake(pdTRUE, pdMS_TO_TICKS(40) + 1);
            delay = 250;
            continue;
        }
        int64_t start = esp_timer_get_time();
        connect_once();
        if (esp_timer_get_time() - start > 5000000) delay = 250;
        int64_t deadline = esp_timer_get_time() + 1000 * delay;
        while (!atomic_load(&board.stopping) && network() == board.generation &&
               esp_timer_get_time() < deadline)
            ulTaskNotifyTake(pdTRUE, pdMS_TO_TICKS(40) + 1);
        delay = network() != board.generation ? 250 : (delay < 8000 ? delay * 2 : 8000);
    }
    xSemaphoreGive(board.done);
    vTaskDelete(NULL);
}

static esp_err_t listen_for_sender(void) {
    httpd_config_t cfg = HTTPD_DEFAULT_CONFIG();
    cfg.server_port = board.config.port;
    cfg.stack_size = (board.config.flags & MOONPLAY_ESP_OPUS) ? 49152 : 24576;
    cfg.close_fn = disconnected;
    cfg.recv_wait_timeout = 2;
    cfg.send_wait_timeout = 2;
    esp_err_t rc = httpd_start(&board.http, &cfg);
    if (rc != ESP_OK) {
        board.http = NULL;
        return rc;
    }
    const httpd_uri_t handler = {
        .uri = "/moonplay", .method = HTTP_GET, .handler = receive_frame, .is_websocket = true,
        .ws_pre_handshake_cb = authorize, .ws_post_handshake_cb = connected,
    };
    return httpd_register_uri_handler(board.http, &handler);
}

esp_err_t moonplay_esp_start(const moonplay_esp_config *config) {
    if (board.done) return ESP_ERR_INVALID_STATE;
    if (!config || !config->on_pcm || !config->flush || !config->client_id ||
        !*config->client_id || strlen(config->client_id) > 128 || !config->device_token ||
        !*config->device_token || strlen(config->device_token) > 256 ||
        config->latency_us < 0 || config->latency_us > 5000000 ||
        (config->server_id && (!*config->server_id || strlen(config->server_id) > 128)) ||
        (config->flags & ~511u)) return ESP_ERR_INVALID_ARG;
    for (const unsigned char *p = (const unsigned char *)config->device_token; *p; ++p)
        if (*p < 33 || *p > 126) return ESP_ERR_INVALID_ARG;
    if (config->host && !strcmp(config->host, "auto")) {
        if (!config->server_id || !config->accept_sender) return ESP_ERR_INVALID_ARG;
    } else {
        if (!config->port) return ESP_ERR_INVALID_ARG;
        if (config->host) {
            struct in_addr addr;
            if (strlen(config->host) >= sizeof(board.address) ||
                inet_pton(AF_INET, config->host, &addr) != 1 ||
                ntohl(addr.s_addr) >> 24 == 0 || ntohl(addr.s_addr) >> 24 >= 224)
                return ESP_ERR_INVALID_ARG;
        }
    }
    if (config->host && esp_log_level_get("transport_ws") > ESP_LOG_INFO)
        return ESP_ERR_INVALID_STATE;
    if (!initialized) {
        moonbit_init();
        initialized = true;
    }
    board.done = xSemaphoreCreateBinary();
    if (!board.done) return ESP_ERR_NO_MEM;
    board.config = *config;
    strcpy(board.id, config->client_id);
    strcpy(board.bearer, "Bearer ");
    strcat(board.bearer, config->device_token);
    if (config->host) strcpy(board.address, config->host);
    if (config->server_id) strcpy(board.pin, config->server_id);
    board.udp = board.fd = board.browser = -1;
    atomic_init(&board.stopping, false);
    atomic_init(&board.scheduled, false);
    bool active = config->host != NULL;
    esp_err_t rc = active ? ESP_OK : listen_for_sender();
    unsigned stack = (config->flags & MOONPLAY_ESP_OPUS) ? 49152 : 24576;
    if (rc == ESP_OK && xTaskCreate(active ? dial : schedule, "moonplay",
            active ? stack : 4096, NULL, 5, &board.worker) == pdPASS)
        return ESP_OK;
    if (board.http) httpd_stop(board.http);
    vSemaphoreDelete(board.done);
    memset(&board, 0, sizeof(board));
    return rc == ESP_OK ? ESP_ERR_NO_MEM : rc;
}

esp_err_t moonplay_esp_stop(void) {
    if (!board.done) return ESP_ERR_INVALID_STATE;
    atomic_store(&board.stopping, true);
    if (board.worker) {
        xSemaphoreTake(board.done, portMAX_DELAY);
        board.worker = NULL;
    }
    esp_err_t status = board.http ? httpd_stop(board.http) : ESP_OK;
    if (status == ESP_OK) {
        vSemaphoreDelete(board.done);
        memset(&board, 0, sizeof(board));
    }
    return status;
}
