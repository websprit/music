// Exercise the exact same generated MoonBit receiver as the IDF component.
#include <assert.h>
#include <moonbit.h>
#include <stdint.h>
#include <string.h>

#include "../engine/io.h"

static struct {
    char control[2048];
    uint8_t clock[40];
    int events, clocks, frames;
    int64_t due;
    int flushes, blocks, queries, deny;
    size_t size;
    uint8_t expect;
} state;

static int32_t emit(void *ctx, int32_t op, const uint8_t *data, size_t n, int64_t due) {
    assert(ctx == &state);
    if (op == 0) {
        ++state.flushes;
    } else if (op == 1) {
        assert(n > 0 && (size_t)n < sizeof(state.control));
        memcpy(state.control, data, n);
        state.control[n] = 0;
    } else if (op == BOARD_EVENT) {
        assert(n > 0 && data[0] == '{');
        ++state.events;
    } else if (op == BOARD_UDP) {
        assert(n == 40 && due == 8928);
        memcpy(state.clock, data, n);
        ++state.clocks;
    } else if (op == BOARD_MDNS) {
        assert(n > 12 && data[5] == 1);
        ++state.queries;
    } else if (op == BOARD_FOCUS_REQUEST) {
        return state.deny;
    } else if (op >= BOARD_BINARY_BASE) {
        assert(due == 2120000 && n == 2 && data[0] == 0x55);
        ++state.frames;
    } else {
        assert(op == 2 && n == state.size);
        for (size_t i = 0; i < n; ++i) assert(data[i] == state.expect);
        ++state.blocks;
        state.due = due;
    }
    return 0;
}

static int input(int op, const char *s, int64_t now) {
    moonplay_board_io io = { (const uint8_t *)s, strlen(s), &state, emit, 0, NULL };
    return moonplay_board_step(&io, op, now, 1000);
}

static int packet(int64_t pts, int length) {
    uint8_t data[3849] = {4};
    for (int i = 8; i > 0; --i) {
        data[i] = (uint8_t)pts;
        pts >>= 8;
    }
    for (int i = 9; i < 3849; ++i) data[i] = (i - 9) % 4 < 2 ? 0x11 : 0x33;
    moonplay_board_io io = { data, (size_t)length, &state, emit, 0, NULL };
    return moonplay_board_step(&io, 3, 1000300, 1000);
}

static int raw(int op, const void *data, size_t size, int64_t now, int arg) {
    moonplay_board_io io = { data, size, &state, emit, 125, "studio" };
    return moonplay_board_step(&io, op, now, arg);
}

static int key(int action) {
    uint8_t value[4] = {0};
    return raw(BOARD_KEY, value, 4, 1130000, action);
}

static void be64(uint8_t *p, uint64_t n) {
    for (int i = 7; i >= 0; --i) {
        p[i] = (uint8_t)n;
        n >>= 8;
    }
}

static void features(const char *start) {
    assert(input(BOARD_QUERY, "", 0) == 0 && state.queries == 1);
    assert(raw(BOARD_START, "desk", 4, 1000000, 1000) == 0);
    assert(strstr(state.control, "controller@v1") && strstr(state.control, "flac"));
    assert(strstr(state.control, "visualizer@v1") && strstr(state.control, "artwork@v1"));
    assert(input(BOARD_TEXT, "{\"type\":\"server/hello\",\"payload\":{\"version\":1,"
                            "\"server_id\":\"other\",\"active_roles\":[\"player@v1\"]}}",
                 1000000) == -1);
    assert(input(BOARD_RESET, "", 1000000) == 0);
    const char *hello = "{\"type\":\"server/hello\",\"payload\":{\"version\":1,"
                        "\"server_id\":\"studio\",\"udp_sync_port\":8928,"
                        "\"active_roles\":[\"player@v1\",\"controller@v1\"]}}";
    state.size = 8;
    state.expect = 0x33;
    for (int valid = 0; valid <= 1; ++valid) {
        assert(raw(BOARD_START, "desk", 4, 1000000, 1000) == 0);
        assert(input(BOARD_TEXT, hello, 1000000) == 0 && state.clocks > 0);
        state.clock[7] |= 1;
        if (!valid) state.clock[15] ^= 1;
        be64(state.clock + 24, 2000050);
        be64(state.clock + 32, 2000060);
        assert(raw(BOARD_CLOCK, state.clock, 40, 1000110, 0) == 0);
        assert(input(BOARD_TEXT, start, 1000200) == 0);
        int blocks = state.blocks, frames = state.frames;
        assert(packet(2120000, 17) == 0);
        uint8_t sideband[11] = {16};
        be64(sideband + 1, 2120000);
        sideband[9] = 0x55;
        assert(raw(BOARD_AUDIO, sideband, sizeof(sideband), 1000400, 0) == 0);
        sideband[0] = 8;
        assert(raw(BOARD_AUDIO, sideband, sizeof(sideband), 1000500, 0) == 0);
        assert(state.frames == frames + 2);
        assert(input(BOARD_TEXT, "{\"type\":\"stream/clear\",\"payload\":"
                                "{\"roles\":[\"artwork\"]}}", 1000600) == 0);
        assert(input(BOARD_TICK, "", 1119000) == 0 && state.blocks == blocks + valid);
        assert(key(5) == 0 && strstr(state.control, "next"));
        assert(key(16) == 0 && strstr(state.control, "pause"));
        assert(key(14) == 0 && strstr(state.control, "client/state"));
        assert(input(BOARD_TEXT, "{\"type\":\"server/error\",\"payload\":"
                                "{\"code\":\"forbidden\"}}", 1130000) == 0);
        int events = state.events;
        assert(key(3) == 0 && state.events == events + 1);
        assert(input(BOARD_RESET, "", 1200000) == 0);
    }
    assert(raw(BOARD_START, "desk", 4, 1000000, 1000) == 0);
    assert(input(BOARD_TEXT, hello, 1000000) == 0);
    assert(input(BOARD_TEXT, "{\"type\":\"server/time\",\"payload\":{\"client_transmitted\":1000000,"
                            "\"server_received\":2000050,\"server_transmitted\":2000060}}", 1000110) == 0);
    int blocks = state.blocks;
    state.deny = 1;
    assert(input(BOARD_TEXT, start, 1000200) == 0 && strstr(state.control, "external_source"));
    assert(packet(2120000, 17) == 0);
    assert(input(BOARD_TICK, "", 1119000) == 0 && state.blocks == blocks);
    assert(key(14) == 0 && !strstr(state.control, "external_source"));
    assert(packet(2140000, 17) == 0);
    assert(input(BOARD_TICK, "", 1139000) == 0 && state.blocks == blocks + 1);
    assert(input(BOARD_RESET, "", 1200000) == 0);
}

int main(void) {
    const char *start = "{\"type\":\"stream/start\",\"payload\":{\"player\":{\"codec\":\"pcm\","
                        "\"sample_rate\":48000,\"bit_depth\":16,\"channels\":2,\"channel_role\":\"right\"}}}";
    moonbit_init();
    state.size = 3840;
    assert(input(1, " invalid id", 1000000) == -1);
    assert(input(4, "", 1000000) == -1);
    for (int i = 0; i < 20; ++i) {
        assert(input(1, "desk", 1000000) == 0);
        assert(strstr(state.control, "client/hello") && strstr(state.control, "desk"));
        assert(input(2, "{\"type\":\"server/hello\",\"payload\":{\"version\":1,"
                        "\"active_roles\":[\"player@v1\"]}}", 1000000) == 0);
        assert(strstr(state.control, "client/state"));
        assert(input(2, "{\"type\":\"server/time\",\"payload\":{\"client_transmitted\":1000000,"
                        "\"server_received\":2000050,\"server_transmitted\":2000060}}", 1000110) == 0);
        assert(input(2, start, 1000200) == 0);
        /* A final short block may contain any whole number of stereo frames. */
        assert(packet(2120000, 18) == -1);
        assert(packet(2120000, 3849) == 0);
        assert(packet(2120000, 3849) == 0);
        int previous = state.blocks;
        state.expect = 0x33;
        assert(input(4, "", 1100000) == 0 && state.blocks == previous);
        assert(input(4, "", 1119000) == 0 && state.blocks == previous + 1);
        assert(state.due == 1119000);
        assert(packet(2140000, 3849) == 0);
        assert(input(2, "{\"type\":\"stream/end\",\"payload\":{}}", 1120000) == 0);
        assert(input(4, "", 1140000) == 0 && state.blocks == previous + 1);
        assert(input(2, start, 1140000) == 0);
        assert(input(2, "{\"type\":\"server/command\",\"payload\":{\"player\":"
                        "{\"command\":\"mute\",\"mute\":true}}}", 1140100) == 0);
        assert(packet(2160000, 3849) == 0);
        state.expect = 0;
        assert(input(4, "", 1159000) == 0 && state.blocks == previous + 2);
        assert(input(0, "", 1200000) == 0);
        assert(state.flushes == (i + 1) * 4);
    }
    features(start);
    return 0;
}
