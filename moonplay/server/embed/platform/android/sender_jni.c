#include "moonplay_server.h"
#include <jni.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    JNIEnv *env;
    jobject sender;
    jmethodID ready, error, stop, read;
} Callbacks;

static void ready(void *ctx, int32_t port, int32_t udp) {
    Callbacks *cb = ctx;
    JNIEnv *env = cb->env;
    (*env)->CallVoidMethod(env, cb->sender, cb->ready, port, udp);
}

static int32_t should_stop(void *ctx) {
    Callbacks *cb = ctx;
    JNIEnv *env = cb->env;
    if ((*env)->ExceptionCheck(env))
        return 1;
    jboolean result = (*env)->CallBooleanMethod(env, cb->sender, cb->stop);
    return (*env)->ExceptionCheck(env) || result;
}

static int32_t read_pcm(void *ctx, int64_t first, int32_t count, uint8_t *dst, int32_t capacity) {
    Callbacks *cb = ctx;
    JNIEnv *env = cb->env;
    if ((*env)->ExceptionCheck(env))
        return -1;
    jbyteArray data =
        (jbyteArray)(*env)->CallObjectMethod(env, cb->sender, cb->read, (jlong)first, (jint)count);
    if ((*env)->ExceptionCheck(env) || !data)
        return -1;
    int32_t result = -1;
    if ((*env)->GetArrayLength(env, data) == capacity) {
        (*env)->GetByteArrayRegion(env, data, 0, capacity, (jbyte *)dst);
        if (!(*env)->ExceptionCheck(env))
            result = capacity;
    }
    // A session may run for hours in a single JNI call.
    (*env)->DeleteLocalRef(env, data);
    return result;
}

static void error(void *ctx, const char *text) {
    Callbacks *cb = ctx;
    JNIEnv *env = cb->env;
    if ((*env)->ExceptionCheck(env))
        return;
    jsize len = (jsize)strlen(text);
    jbyteArray message = (*env)->NewByteArray(env, len);
    if (!message)
        return;
    (*env)->SetByteArrayRegion(env, message, 0, len, (const jbyte *)text);
    if (!(*env)->ExceptionCheck(env))
        (*env)->CallVoidMethod(env, cb->sender, cb->error, message);
    (*env)->DeleteLocalRef(env, message);
}

JNIEXPORT jint JNICALL Java_org_moonplay_server_MoonplaySender_nativeRun(
    JNIEnv *env, jobject sender, jbyteArray id, jbyteArray name, jbyteArray ip, jbyteArray token,
    jbyteArray device, jbyteArray file, jbyteArray content, jint sample_rate, jint channels,
    jint bit_depth, jlong frames) {
    jclass cls = (*env)->GetObjectClass(env, sender);
    if (!cls)
        return MOONPLAY_FAILED;
    Callbacks cb = {.env = env, .sender = sender};
    cb.ready = (*env)->GetMethodID(env, cls, "ready", "(II)V");
    if (!cb.ready)
        return MOONPLAY_FAILED;
    cb.error = (*env)->GetMethodID(env, cls, "error", "([B)V");
    if (!cb.error)
        return MOONPLAY_FAILED;
    cb.stop = (*env)->GetMethodID(env, cls, "shouldStop", "()Z");
    if (!cb.stop)
        return MOONPLAY_FAILED;
    if (content) {
        cb.read = (*env)->GetMethodID(env, cls, "read", "(JI)[B");
        if (!cb.read)
            return MOONPLAY_FAILED;
    }
    jbyteArray input[] = {id, name, ip, token, device, file, content};
    enum { FIELD_COUNT = sizeof(input) / sizeof(input[0]) };
    char *values[FIELD_COUNT] = {0};
    jint result = MOONPLAY_INVALID_OPTIONS;
    for (int i = 0; i < FIELD_COUNT; i++) {
        if (!input[i])
            continue;
        jsize size = (*env)->GetArrayLength(env, input[i]);
        if (size > 4096)
            goto done;
        values[i] = malloc((size_t)size + 1);
        if (!values[i]) {
            result = MOONPLAY_FAILED;
            goto done;
        }
        (*env)->GetByteArrayRegion(env, input[i], 0, size, (jbyte *)values[i]);
        if ((*env)->ExceptionCheck(env) || memchr(values[i], 0, (size_t)size))
            goto done;
        values[i][size] = 0;
    }
    moonplay_pcm_source clip = {values[6], sample_rate, channels, bit_depth, frames, read_pcm};
    moonplay_server_options options = {
        .struct_size = sizeof(options),
        .context = &cb,
        .server_id = values[0],
        .name = values[1],
        .bind_ip = values[2],
        .control_token = values[3],
        .device_token = values[4],
        .source_path = values[5],
        .pcm = content ? &clip : NULL,
        .on_ready = ready,
        .should_stop = should_stop,
        .on_error = error,
    };
    result = moonplay_server_run(&options);
done:
    for (int i = 0; i < FIELD_COUNT; i++)
        free(values[i]);
    return result;
}
