#include "moonplay_speaker.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    const moonplay_speaker_options *options;
    int packets, events, meters, starts, step, failed, network_checks;
    int requests, denied;
    int64_t last;
} Speaker;

static int32_t generation(void *context) {
    Speaker *s = context;
    return ++s->network_checks < 3 ? -1 : 1;
}

static int32_t request_focus(void *context) {
    Speaker *s = context;
    ++s->requests;
    return 1; /* Another application holds the device until we grant it in poll. */
}

static int32_t poll_host(void *context, int32_t *value) {
    Speaker *s = context;
    if (s->requests && !s->starts && ++s->denied == 8) return MOONPLAY_FOCUS_FULL;
    if (!s->starts) return MOONPLAY_IDLE;
    if (s->step == 0) {
        s->step++;
        *value = -15;
        return MOONPLAY_FOCUS_DUCK;
    }
    if (s->step == 1 && s->packets >= 3) {
        s->step++;
        return MOONPLAY_FOCUS_FULL;
    }
    return MOONPLAY_IDLE;
}

static int32_t format(void *context, int32_t rate, int32_t bits) {
    Speaker *s = context;
    s->starts++;
    return s->denied != 8 || rate != 48000 || bits != 16 ||
           moonplay_speaker_run(s->options) != MOONPLAY_SPEAKER_BUSY;
}

static int32_t pcm(void *context, const uint8_t *data, int32_t size, int64_t pts) {
    Speaker *s = context;
    if (size != 3840 || !data || pts <= s->last) return -1;
    s->last = pts;
    int peak = 0;
    for (int i = 0; i < size; i += 2) {
        int n = abs((int)(int16_t)(data[i] | ((unsigned)data[i+1] << 8)));
        if (n > peak) peak = n;
    }
    if (peak == 0 || (s->packets == 0 && peak > 1500) ||
        (s->packets > 8 && peak < 5000)) s->failed = 1;
    s->packets++;
    return 0;
}

static void event(void *context, const char *json) {
    Speaker *s = context;
    if (strstr(json, "server/state") && strstr(json, "metadata")) s->events++;
}

static void data(void *context, int32_t type, const uint8_t *p, int32_t size, int64_t pts) {
    Speaker *s = context;
    if (type == 16 && p && size == 2 && pts > 0) s->meters++;
}

static void error(void *context, const char *message) {
    Speaker *s = context;
    s->failed = 1;
    fprintf(stderr, "%s\n", message);
}

int main(int argc, char **argv) {
    moonplay_speaker_options options = {0};
    Speaker s = {0};
    s.options = &options;
    if (argc != 2 || moonplay_speaker_run(&options) != MOONPLAY_SPEAKER_INVALID) return 1;
    options.struct_size = sizeof(options);
    options.host = "127.0.0.1";
    options.client_id = "host-device";
    options.port = atoi(argv[1]);
    options.codec = "flac";
    options.bit_depth = 16;
    options.chunk_limit = 20;
    options.context = &s;
    options.poll = poll_host;
    options.on_format = format;
    options.on_pcm = pcm;
    options.on_data = data;
    options.on_event = event;
    options.on_error = error;
    options.network_generation = generation;
    options.on_focus_request = request_focus;
    if (moonplay_speaker_run(&options) || s.failed || s.packets != 20 || s.starts != 1 ||
        s.step != 2 || s.events < 1 || s.meters < 1 || s.network_checks < 3 ||
        s.requests != 1 || s.denied != 8) return 2;
    printf("moonplay C receiver OK, %d packets, %d state events, %d meters\n",
           s.packets, s.events, s.meters);
    return 0;
}
