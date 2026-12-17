#include "../ring.h"
#include <assert.h>
#include <limits.h>

static OutputRing q;
static uint8_t data[MP_CAPACITY * 6], out[MP_CAPACITY * 6];

int main(void) {
    for (unsigned stride = 4; stride <= 6; stride += 2) {
        ring_init(&q, 48000, stride);
        assert(atomic_is_lock_free(&q.read));
        atomic_store(&q.written, UINT_MAX - 3);
        atomic_store(&q.read, UINT_MAX - 3);
        for (unsigned i = 0; i < sizeof(data); ++i) data[i] = (uint8_t)(i * 13);
        assert(ring_write(&q, data, MP_CAPACITY) == MP_CAPACITY);
        assert(ring_write(&q, data, 1) == 0);
        ring_render(&q, out, MP_CAPACITY - 4, 16000, 0);
        assert(memcmp(out, data, (MP_CAPACITY - 4) * stride) == 0);
        assert(ring_queued(&q, 6000, 0) == 484);
        assert(ring_queued(&q, UINT_MAX - 3999U, 0) == 964);
        assert(ring_queued(&q, 40000, 5000) == 244);
        ring_render(&q, out, 16, 0, 0);
        assert(memcmp(out, data + (MP_CAPACITY - 4) * stride, 4 * stride) == 0);
        for (unsigned i = 4 * stride; i < 16 * stride; ++i) assert(out[i] == 0);
        assert(atomic_load(&q.underruns) == 1);
        assert(ring_queued(&q, 7000, 0) == 0);
    }
    return 0;
}
