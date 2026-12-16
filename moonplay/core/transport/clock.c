#if defined(__APPLE__)
#define _DARWIN_C_SOURCE
#elif defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#else
#define _POSIX_C_SOURCE 200809L
#endif
#include <stdint.h>
#include <time.h>
#include <moonbit.h>

MOONBIT_FFI_EXPORT
int64_t moonplay_monotonic_us(void) {
#if defined(_WIN32)
    LARGE_INTEGER counter, frequency;
    if (!QueryPerformanceFrequency(&frequency) || frequency.QuadPart <= 0 ||
        !QueryPerformanceCounter(&counter)) {
        return -1;
    }
    const int64_t hz = frequency.QuadPart;
    return (counter.QuadPart / hz) * 1000000 + (counter.QuadPart % hz) * 1000000 / hz;
#else
    struct timespec ts;
#if defined(__APPLE__)
    const clockid_t clock_id = CLOCK_UPTIME_RAW;
#elif defined(CLOCK_MONOTONIC_RAW)
    const clockid_t clock_id = CLOCK_MONOTONIC_RAW;
#else
    const clockid_t clock_id = CLOCK_MONOTONIC;
#endif
    if (clock_gettime(clock_id, &ts) != 0) {
        return -1;
    }
    return (int64_t)ts.tv_sec * 1000000 + ts.tv_nsec / 1000;
#endif
}
