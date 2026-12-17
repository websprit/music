/* A worker-thread entry point can call moonplay_server_run just like main.
 * With --stream the program waits for a speaker, then stops after 40 chunks
 * have been supplied and an extra 800 ms have elapsed.
 * With no arguments it checks lifecycle and error handling. */
#ifndef _WIN32
#define _POSIX_C_SOURCE 200809L
#include <signal.h>
#endif
#include "moonplay_server.h"
#include <stddef.h>
#include <stdio.h>
#include <string.h>

typedef struct {
    moonplay_server_options *options;
    int starts, errors, ticks, reads, grace, stream, invalid, replies, events, sent;
    char stream_id[32];
} App;

static int32_t read_pcm(void *context, int64_t first, int32_t count, uint8_t *dst, int32_t size) {
    App *app = context;
    if (count <= 0 || first < 0 || first + count > 48000 || size != count * 4) {
        app->invalid = 1;
        return -1;
    }
    app->reads++;
    /* Repeat an exact 1 kHz stereo pattern with opposite channel polarity. */
    for (int32_t i = 0; i < count; i++) {
        int value = (int)((first + i) % 48) * 256 - 6016;
        dst[4 * i] = (uint8_t)value;
        dst[4 * i + 1] = (uint8_t)((uint16_t)value >> 8);
        dst[4 * i + 2] = (uint8_t)-value;
        dst[4 * i + 3] = (uint8_t)((uint16_t)-value >> 8);
    }
    return size;
}

static void ready(void *context, int32_t port, int32_t udp_port) {
    App *app = context;
    if (port <= 0 || udp_port <= 0 || moonplay_server_run(app->options) != MOONPLAY_BUSY)
        app->invalid = 1;
    app->starts++;
    if (app->stream) {
        printf("ready %d %d\n", (int)port, (int)udp_port);
        fflush(stdout);
    }
}

static int32_t should_stop(void *context) {
    App *app = context;
    if (app->stream == 2)
        return app->invalid || app->replies == 5 || ++app->ticks > 250;
    return !app->stream || (app->reads >= 40 && ++app->grace >= 40) || ++app->ticks > 600;
}

/* Exercise the local host protocol without an HTTP client. Real applications
 * should use a JSON parser. These checks apply to this fixed fixture only. */
static int32_t poll_request(void *context, uint8_t *dst, int32_t capacity) {
    App *app = context;
    if (app->replies != app->sent || app->sent >= 5)
        return 0;
    const char *group = "/api/v1/groups/default";
    int n;
    switch (++app->sent) {
    case 1:
        n = snprintf((char *)dst, capacity,
            "{\"id\":1,\"method\":\"PATCH\",\"path\":\"%s\",\"body\":{\"source\":"
            "{\"kind\":\"pcm\",\"uri\":\"live\",\"channels\":1}}}", group);
        break;
    case 2:
        n = snprintf((char *)dst, capacity,
            "{\"id\":2,\"method\":\"POST\",\"path\":\"%s/pcm/push\",\"stream_id\":\"%s\"}\n",
            group, app->stream_id);
        if (n < 1 || n > capacity - 1920)
            return -1;
        memset(dst + n, 0x13, 1920);
        return n + 1920;
    case 3:
    case 4:
        n = snprintf((char *)dst, capacity,
            "{\"id\":%d,\"method\":\"POST\",\"path\":\"%s/control\","
            "\"body\":{\"command\":\"%s\",\"stream_id\":\"%s\"}}",
            app->sent, group, app->sent == 3 ? "flush" : "end", app->stream_id);
        break;
    default:
        n = snprintf((char *)dst, capacity,
            "{\"id\":5,\"method\":\"GET\",\"path\":\"/api/v1/snapshot\"}");
    }
    return n > 0 && n < capacity ? n : -1;
}

static void event(void *context, const char *json) {
    App *app = context;
    if (strncmp(json, "{\"type\":\"reply\"", 15) != 0) {
        app->events++;
        return;
    }
    ++app->replies;
    if (!strstr(json, "\"status\":200"))
        app->invalid = 1;
    if (app->replies == 1) {
        const char *id = strstr(json, "\"stream_id\":\"");
        if (!id || sscanf(id, "\"stream_id\":\"%31[0-9]", app->stream_id) != 1)
            app->invalid = 1;
    }
    if (app->replies == 2 && !strstr(json, "\"buffered_frames\":960"))
        app->invalid = 1;
    if (app->replies == 5 && !strstr(json, "\"finished\":true"))
        app->invalid = 1;
}

static void on_error(void *context, const char *message) {
    App *app = context;
    app->errors++;
    if (!message || !*message || strstr(message, "secret-value"))
        app->invalid = 1;
    if (app->stream)
        fprintf(stderr, "%s\n", message);
}

#ifndef _WIN32
static void ignore_signal(int signo) { (void)signo; }
#endif

int main(int argc, char **argv) {
    moonplay_pcm_source pcm = {"test-pattern", 48000, 2, 16, 48000, read_pcm};
    moonplay_server_options options = {0};
    App app = {0};
    app.options = &options;
    options.struct_size = sizeof(options);
    options.context = &app;
    options.pcm = &pcm;
    options.server_id = "example-app";
    options.name = "Example";
    options.on_ready = ready;
    options.on_error = on_error;
    if (moonplay_server_run(&options) != MOONPLAY_INVALID_OPTIONS)
        return 1;
    options.should_stop = should_stop;
    if (argc > 1 && !strcmp(argv[1], "--local")) {
        app.stream = 2;
        options.pcm = NULL;
        options.poll = poll_request;
        options.on_event = event;
        if (moonplay_server_run(&options) || app.errors || app.invalid ||
            app.events < 3 || app.replies != 5)
            return 11;
        puts("moonplay in-process live PCM, flush, end and events OK");
        return 0;
    }
    if (argc > 1 && !strcmp(argv[1], "--stream")) {
        app.stream = 1;
        if (moonplay_server_run(&options) != MOONPLAY_OK)
            return 2;
        printf("reads %d\n", app.reads);
        return app.starts != 1 || app.reads < 40 || app.errors || app.invalid;
    }
    if (argc > 1)
        options.state_path = argv[1];
#ifndef _WIN32
    struct sigaction action = {0}, after;
    sigset_t before_mask, after_mask;
    action.sa_handler = ignore_signal;
    sigemptyset(&action.sa_mask);
    if (sigaction(SIGUSR2, &action, NULL) || sigaction(SIGPIPE, &action, NULL) ||
        sigprocmask(SIG_SETMASK, NULL, &before_mask))
        return 6;
#endif
    options.port = -1;
    if (moonplay_server_run(&options) != MOONPLAY_FAILED || app.starts != 0 || app.errors != 1)
        return 3;
    options.port = 0;
    options.control_token = "secret-value\n";
    if (moonplay_server_run(&options) != MOONPLAY_FAILED || app.starts != 0 || app.errors != 2)
        return 7;
    options.control_token = NULL;
    options.name = "\xff";
    if (moonplay_server_run(&options) != MOONPLAY_FAILED || app.starts != 0 || app.errors != 3)
        return 8;
    options.name = "Example";
    for (int i = 0; i < 20; i++) {
        options.struct_size = i % 3 == 0 ? offsetof(moonplay_server_options, library_root) :
                              i % 3 == 1 ? offsetof(moonplay_server_options, identity_path) :
                                           sizeof(options);
        if (moonplay_server_run(&options) != MOONPLAY_OK)
            return 4;
    }
    if (app.starts != 20 || app.errors != 3 || app.invalid || app.reads)
        return 5;
#ifndef _WIN32
    if (sigaction(SIGPIPE, NULL, &after) || after.sa_handler != ignore_signal ||
        sigaction(SIGUSR2, NULL, &after) || after.sa_handler != ignore_signal ||
        sigprocmask(SIG_SETMASK, NULL, &after_mask))
        return 9;
    const int signals[] = {SIGUSR1, SIGUSR2, SIGPIPE, SIGCHLD, SIGINT, SIGTERM, SIGHUP};
    for (size_t i = 0; i < sizeof(signals) / sizeof(signals[0]); ++i) {
        if (sigismember(&before_mask, signals[i]) != sigismember(&after_mask, signals[i]))
            return 10;
    }
#endif
    puts("moonplay host lifecycle OK");
    return 0;
}
