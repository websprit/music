#include "io.h"
#include <moonbit.h>
#include <string.h>

MOONBIT_FFI_EXPORT
int32_t moonplay_board_flags(void *context) {
    return (int32_t)((moonplay_board_io *)context)->flags;
}

MOONBIT_FFI_EXPORT
moonbit_bytes_t moonplay_board_expected(void *context) {
    const char *id = ((moonplay_board_io *)context)->expected_id;
    size_t n = id ? strlen(id) : 0;
    if (n > 128) return moonbit_make_bytes_raw(0);
    moonbit_bytes_t data = moonbit_make_bytes_raw((int32_t)n);
    if (n) memcpy(data, id, n);
    return data;
}

MOONBIT_FFI_EXPORT
moonbit_bytes_t moonplay_board_read(void *context) {
    const moonplay_board_io *io = context;
    if (!io->data || io->size > 8192) return moonbit_make_bytes_raw(0);
    moonbit_bytes_t data = moonbit_make_bytes_raw((int32_t)io->size);
    if (io->size > 0) memcpy(data, io->data, io->size);
    return data;
}

MOONBIT_FFI_EXPORT
int32_t moonplay_board_emit(void *context, int32_t kind, moonbit_bytes_t data, int64_t due) {
    const moonplay_board_io *io = context;
    if (!io->emit) return -1;
    return io->emit(io->context, kind, data, (size_t)Moonbit_array_length(data), due);
}
