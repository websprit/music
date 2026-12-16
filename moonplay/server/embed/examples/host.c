/* A worker-thread entry point can call moonplay_server_run just like main.
 * With --stream the program waits for a speaker, then stops after 40 chunks
 * have been supplied and an extra 800 ms have elapsed.
 * With no arguments it checks lifecycle and error handling. */
#ifndef _WIN32
#define _POSIX_C_SOURCE 200809L
#include <signal.h>
#endif
#include "moonplay_server.h"
#include <stdio.h>
#include <string.h>

typedef struct {
    moonplay_server_options *options;
    int starts, errors, ticks, reads, grace, stream, invalid;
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
    return !app->stream || (app->reads >= 40 && ++app->grace >= 40) || ++app->ticks > 600;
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
