#ifndef MOONPLAY_BOARD_IO_H
#define MOONPLAY_BOARD_IO_H
#include <stddef.h>
#include <stdint.h>

typedef struct {
    const uint8_t *data;
    size_t size;
    void *context;
    int32_t (*emit)(void *context, int32_t kind, const uint8_t *data, size_t size, int64_t due);
    uint32_t flags;
    const char *expected_id;
} moonplay_board_io;

enum board_operation {
    BOARD_RESET, BOARD_START, BOARD_TEXT, BOARD_AUDIO, BOARD_TICK, BOARD_CLOCK,
    BOARD_KEY, BOARD_QUERY, BOARD_ANSWER
};
enum board_event {
    BOARD_FLUSH, BOARD_WRITE, BOARD_PCM, BOARD_UDP, BOARD_EVENT, BOARD_MDNS,
    BOARD_FOUND, BOARD_FOCUS_REQUEST, BOARD_BINARY_BASE = 32
};
int32_t moonplay_board_step(moonplay_board_io *io, int32_t op, int64_t now_us, int32_t arg);
#endif
