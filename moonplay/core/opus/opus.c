// Optional libopus binding. One GC-owned handle holds one codec instance.
// PCM-only builds need neither the development headers nor the shared library.
#if defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#elif !defined(ESP_PLATFORM)
#include <dlfcn.h>
#if defined(__APPLE__)
#include <TargetConditionals.h>
#endif
#endif
#include <moonbit.h>
#include <stdint.h>
#include <string.h>

typedef struct OpusEncoder OpusEncoder;
typedef struct OpusDecoder OpusDecoder;

#ifdef MOONPLAY_STATIC_OPUS_ENCODER
extern OpusEncoder *opus_encoder_create(int32_t, int, int, int *);
extern void opus_encoder_destroy(OpusEncoder *);
extern int opus_encoder_ctl(OpusEncoder *, int, ...);
extern int opus_encode(OpusEncoder *, const int16_t *, int, unsigned char *, int32_t);
#endif

#ifdef MOONPLAY_STATIC_OPUS_DECODER
extern OpusDecoder *opus_decoder_create(int32_t, int, int *);
extern void opus_decoder_destroy(OpusDecoder *);
extern int opus_decode(OpusDecoder *, const unsigned char *, int32_t, int16_t *, int, int);
#endif

typedef struct {
    void *library;
    OpusEncoder *encoder;
    OpusDecoder *decoder;
    void (*destroy_encoder)(OpusEncoder *);
    int (*ctl)(OpusEncoder *, int, ...);
    void (*destroy_decoder)(OpusDecoder *);
    int (*encode)(OpusEncoder *, const int16_t *, int, unsigned char *, int32_t);
    int (*decode)(OpusDecoder *, const unsigned char *, int32_t, int16_t *, int, int);
    int lookahead;
} Codec;

static void release_codec(void *data) {
    Codec *codec = data;
    if (codec->encoder)
        codec->destroy_encoder(codec->encoder);
    if (codec->decoder)
        codec->destroy_decoder(codec->decoder);
    if (codec->library) {
#ifdef _WIN32
        FreeLibrary((HMODULE)codec->library);
#elif !defined(ESP_PLATFORM)
        dlclose(codec->library);
#endif
    }
}

static void *symbol(void *library, const char *name) {
#ifdef _WIN32
    return (void *)GetProcAddress((HMODULE)library, name);
#elif defined(ESP_PLATFORM)
    (void)library;
    (void)name;
    return NULL;
#else
    return dlsym(library, name);
#endif
}

static void *open_library(void) {
#ifdef _WIN32
    const wchar_t *names[] = {L"opus.dll", L"libopus-0.dll", L"libopus.dll", NULL};
    for (int i = 0; names[i]; ++i) {
        HMODULE lib = LoadLibraryExW(
            names[i], NULL, LOAD_LIBRARY_SEARCH_APPLICATION_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32);
        if (lib)
            return (void *)lib;
    }
#elif defined(ESP_PLATFORM) || (defined(__APPLE__) && !TARGET_OS_OSX)
    // Embedded and iOS hosts can link libopus statically.
    return NULL;
#else
#if defined(__APPLE__)
    const char *names[] = {"/opt/homebrew/lib/libopus.0.dylib", "/usr/local/lib/libopus.0.dylib",
                           "libopus.0.dylib", NULL};
#else
    const char *names[] = {"libopus.so.0", "libopus.so", NULL};
#endif
    for (int i = 0; names[i]; ++i) {
        void *lib = dlopen(names[i], RTLD_NOW | RTLD_LOCAL);
        if (lib)
            return lib;
    }
#endif
    return NULL;
}

MOONBIT_FFI_EXPORT
Codec *moonplay_opus_new(int32_t encode, int32_t bitrate) {
    Codec *c = moonbit_make_external_object(release_codec, sizeof(Codec));
    memset(c, 0, sizeof(*c));
    c->lookahead = -1;
    int error = 0;
#ifdef MOONPLAY_STATIC_OPUS_DECODER
    if (!encode) {
        c->destroy_decoder = opus_decoder_destroy;
        c->decode = opus_decode;
        c->decoder = opus_decoder_create(48000, 2, &error);
        if (!error && c->decoder)
            c->lookahead = 0;
        return c;
    }
#endif
    if (encode) {
#ifdef MOONPLAY_STATIC_OPUS_ENCODER
        OpusEncoder *(*create)(int32_t, int, int, int *) = opus_encoder_create;
        int (*ctl)(OpusEncoder *, int, ...) = opus_encoder_ctl;
        c->destroy_encoder = opus_encoder_destroy;
        c->encode = opus_encode;
#else
        c->library = open_library();
        if (!c->library)
            return c;
        OpusEncoder *(*create)(int32_t, int, int, int *) =
            symbol(c->library, "opus_encoder_create");
        int (*ctl)(OpusEncoder *, int, ...) = symbol(c->library, "opus_encoder_ctl");
        c->destroy_encoder = symbol(c->library, "opus_encoder_destroy");
        c->encode = symbol(c->library, "opus_encode");
        if (!create || !ctl || !c->destroy_encoder || !c->encode)
            return c;
#endif
        c->encoder = create(48000, 2, 2049 /* OPUS_APPLICATION_AUDIO */, &error);
        if (error || !c->encoder)
            return c;
        int lookahead = 0;
        if (ctl(c->encoder, 4002 /* SET_BITRATE */, bitrate) ||
            ctl(c->encoder, 4027 /* GET_LOOKAHEAD */, &lookahead))
            return c;
        c->lookahead = lookahead;
        c->ctl = ctl;
    } else {
        c->library = open_library();
        if (!c->library)
            return c;
        OpusDecoder *(*create)(int32_t, int, int *) = symbol(c->library, "opus_decoder_create");
        c->destroy_decoder = symbol(c->library, "opus_decoder_destroy");
        c->decode = symbol(c->library, "opus_decode");
        if (!create || !c->destroy_decoder || !c->decode)
            return c;
        c->decoder = create(48000, 2, &error);
        if (!error && c->decoder)
            c->lookahead = 0;
    }
    return c;
}

MOONBIT_FFI_EXPORT
int32_t moonplay_opus_lookahead(Codec *c) { return c->lookahead; }

MOONBIT_FFI_EXPORT
int32_t moonplay_opus_bitrate(Codec *c, int32_t rate) {
    if (!c->encoder || !c->ctl || rate < 6000 || rate > 510000) return -1;
    return c->ctl(c->encoder, 4002, rate);
}

// Both buffers are borrowed for the duration of this call. Use an aligned
// sample buffer and explicit LE conversion (the libopus ABI is native-endian).
MOONBIT_FFI_EXPORT
int32_t moonplay_opus_process(Codec *c, const uint8_t *input, uint8_t *output) {
    const int len = Moonbit_array_length(input);
    const int cap = Moonbit_array_length(output);
    int16_t pcm[960 * 2];
    if (c->lookahead < 0)
        return -1;
    if (c->encoder) {
        if (len != sizeof(pcm) || cap < 1)
            return -1;
        for (int i = 0; i < 1920; ++i) {
            pcm[i] = (int16_t)(input[2 * i] | (input[2 * i + 1] << 8));
        }
        return c->encode(c->encoder, pcm, 960, output, cap);
    }
    if (!c->decoder || cap < (int)sizeof(pcm))
        return -1;
    int frames = c->decode(c->decoder, len ? input : NULL, len, pcm, 960, 0);
    if (frames != 960)
        return -1;
    for (int i = 0; i < 1920; ++i) {
        output[2 * i] = (uint8_t)pcm[i];
        output[2 * i + 1] = (uint8_t)((uint16_t)pcm[i] >> 8);
    }
    return (int32_t)sizeof(pcm);
}
