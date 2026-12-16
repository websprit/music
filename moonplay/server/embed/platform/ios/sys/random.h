/* The iOS SDK exposes arc4random_buf in stdlib.h. The native runtime
 * requests up to 256 bytes at a time through the getentropy interface. */
#ifndef MOONPLAY_IOS_RANDOM_H
#define MOONPLAY_IOS_RANDOM_H
#include <stdlib.h>
static inline int moonplay_getentropy(void *dst, size_t n) {
    arc4random_buf(dst, n);
    return 0;
}
#define getentropy moonplay_getentropy
#endif
