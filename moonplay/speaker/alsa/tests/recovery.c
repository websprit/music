// Run inside the ARM sysroot against the same ALSA ABI as the board.
#include "../alsa.c"
#include <assert.h>

static uint8_t pcm[16];
static int written, prepared, next, result;

static snd_pcm_sframes_t write_script(snd_pcm_t *device, const void *p, snd_pcm_uframes_t frames) {
    (void)device;
    assert(p == pcm + written && frames == (sizeof(pcm) - written)/4);
    if (next > 0) written += next * 4;
    return next;
}

static int prepare_script(snd_pcm_t *device) {
    (void)device;
    ++prepared;
    return result;
}

int main(void) {
    Sink s = {.stride = 4, .writei = write_script, .prepare = prepare_script};
    assert(write_frames(&s, pcm, 15, 0) == -EINVAL);
    assert(write_frames(&s, pcm, 16, 1) == -EINVAL);
    next = 1;
    assert(write_frames(&s, pcm, 16, 0) == 4);
    next = -EAGAIN;
    assert(write_frames(&s, pcm, 16, 4) == 0);
    next = -EINTR;
    assert(write_frames(&s, pcm, 16, 4) == 0 && prepared == 0);
    next = -EPIPE;
    assert(write_frames(&s, pcm, 16, 4) == 0 && prepared == 1);
    next = -ESTRPIPE;
    assert(write_frames(&s, pcm, 16, 4) == 0 && prepared == 2);
    next = 2;
    assert(write_frames(&s, pcm, 16, 4) == 8);
    result = -EBUSY;
    next = -EPIPE;
    assert(write_frames(&s, pcm, 16, 12) == -EBUSY && prepared == 3);
    next = -EIO;
    assert(write_frames(&s, pcm, 16, 12) == -EIO);
    assert(moonplay_alsa_recoveries(&s) == 3 && written == 12);
    s.rate = 48000;
    struct timespec now = {10, 2000000};
    struct timespec stamp = {9, 997000000};
    assert(adjust_delay(&s, &now, &stamp, 480) == 240);
    assert(moonplay_alsa_observation(&s) == 5000);
    assert(adjust_delay(&s, &now, &stamp, 100) == 0);
    stamp = (struct timespec){8, 0};
    assert(adjust_delay(&s, &now, &stamp, 480) == -1);
    stamp = (struct timespec){10, 3000000};
    assert(adjust_delay(&s, &now, &stamp, 480) == -1);
    stamp = (struct timespec){0, 0};
    assert(adjust_delay(&s, &now, &stamp, 480) == -1);
    return 0;
}
