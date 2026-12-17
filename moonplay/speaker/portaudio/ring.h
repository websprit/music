// Single producer (the app) and single consumer (PortAudio's device thread).
// The callback never enters the MoonBit runtime, allocates or takes a lock.
#ifndef MOONPLAY_OUTPUT_RING_H
#define MOONPLAY_OUTPUT_RING_H

#include <stdatomic.h>
#include <stdint.h>
#include <string.h>

#define MP_CAPACITY 32768U

typedef struct {
    atomic_uint read, written, sequence, dac_end, underruns;
    unsigned stride, rate;
    uint8_t pcm[MP_CAPACITY * 6U];
} OutputRing;

static void ring_init(OutputRing *q, unsigned rate, unsigned stride) {
    q->rate = rate;
    q->stride = stride;
    atomic_init(&q->written, 0);
    atomic_init(&q->read, 0);
    atomic_init(&q->sequence, 0);
    atomic_init(&q->dac_end, 0);
    atomic_init(&q->underruns, 0);
}

static unsigned ring_write(OutputRing *q, const uint8_t *src, unsigned n) {
    unsigned w = atomic_load_explicit(&q->written, memory_order_relaxed);
    unsigned space = MP_CAPACITY - (w - atomic_load_explicit(&q->read, memory_order_acquire));
    if (n > space) n = space;
    unsigned offset = w % MP_CAPACITY, first = MP_CAPACITY - offset;
    if (first > n) first = n;
    memcpy(q->pcm + offset * q->stride, src, first * q->stride);
    memcpy(q->pcm, src + first * q->stride, (n - first) * q->stride);
    atomic_store_explicit(&q->written, w + n, memory_order_release);
    return n;
}

static void ring_render(OutputRing *q, uint8_t *dst, unsigned n, unsigned dac_end, int underflow) {
    unsigned r = atomic_load_explicit(&q->read, memory_order_relaxed);
    unsigned ready = atomic_load_explicit(&q->written, memory_order_acquire) - r;
    unsigned take = ready > n ? n : ready;
    unsigned offset = r % MP_CAPACITY, first = MP_CAPACITY - offset;
    if (first > take) first = take;
    memcpy(dst, q->pcm + offset * q->stride, first * q->stride);
    memcpy(dst + first * q->stride, q->pcm, (take - first) * q->stride);
    if (take < n) memset(dst + take * q->stride, 0, (n - take) * q->stride);
    if (underflow || (take > 0 && take < n)) atomic_fetch_add(&q->underruns, 1);
    atomic_fetch_add(&q->sequence, 1);
    atomic_store(&q->dac_end, dac_end);
    atomic_store(&q->read, r + take);
    atomic_fetch_add(&q->sequence, 1);
}

// Include frames already copied to the host API but not yet at the DAC.
// Unsigned wrapping keeps a consistent time delta on long-running streams.
static int ring_queued(OutputRing *q, unsigned now, unsigned fallback) {
    for (int i = 0; i < 4; ++i) {
        unsigned seq = atomic_load(&q->sequence);
        if (seq & 1U) continue;
        unsigned end = atomic_load(&q->dac_end);
        unsigned queued = atomic_load(&q->written) - atomic_load(&q->read);
        if (seq != atomic_load(&q->sequence)) continue;
        unsigned delta = end - now;
        if (end == 0 || now == 0 || delta > 500000U) delta = fallback;
        return (int)(queued + ((uint64_t)delta * q->rate + 500000U) / 1000000U);
    }
    return -1;
}
#endif
