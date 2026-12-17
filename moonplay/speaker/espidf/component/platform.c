// ESP-IDF has no process environment. Provide the runtime hooks used by the
// generated receiver without depending on Unix argv, getenv or getentropy.
#include <moonbit.h>
#include "esp_random.h"
#include <stdio.h>

extern void moonbit_allocator_init(void);

void moonbit_runtime_init(int argc, char **argv) {
    (void)argc;
    (void)argv;
    moonbit_allocator_init();
}

int32_t moonbit_rt_get_random(moonbit_bytes_t data) {
    esp_fill_random(data, Moonbit_array_length(data));
    return 0;
}

void moonbit_eprintln(moonbit_string_t text) {
    int n = Moonbit_array_length(text);
    for (int i = 0; i < n; ++i)
        fputc(text[i] >= 32 && text[i] < 127 ? text[i] : '?', stderr);
    fputc('\n', stderr);
}
