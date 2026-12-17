/* Example Win32 app worker. The main thread owns the stop event. */
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stdint.h>
#include <stdio.h>
#include "moonplay_server.h"

typedef struct {
    HANDLE ready, stop;
    const char *file;
    int started;
} Sender;

static int32_t should_stop(void *context) {
    Sender *app = context;
    return WaitForSingleObject(app->stop, 0) != WAIT_TIMEOUT;
}

static void ready(void *context, int32_t tcp, int32_t udp) {
    Sender *app = context;
    printf("ready %d %d\n", (int)tcp, (int)udp);
    fflush(stdout);
    app->started = 1;
    SetEvent(app->ready);
}

static void on_error(void *context, const char *message) {
    (void)context;
    fprintf(stderr, "%s\n", message);
}

static DWORD WINAPI run_sender(void *context) {
    Sender *app = context;
    moonplay_server_options options = {0};
    options.struct_size = sizeof(options);
    options.context = app;
    options.server_id = "windows-example";
    options.name = "Windows App";
    options.source_path = app->file;
    options.on_ready = ready;
    options.on_error = on_error;
    options.should_stop = should_stop;
    return (DWORD)moonplay_server_run(&options);
}

/* Accept a Unicode path from the desktop and keep its UTF-8 copy alive
 * until the worker returns. Without a file the sender starts idle. */
int wmain(int argc, wchar_t **argv) {
    if (argc > 2)
        return 1;
    char path[4097];
    Sender app = {0};
    if (argc == 2) {
        if (!WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, argv[1], -1, path,
                                 (int)sizeof(path), NULL, NULL))
            return 2;
        app.file = path;
    }
    app.ready = CreateEventW(NULL, TRUE, FALSE, NULL);
    app.stop = CreateEventW(NULL, TRUE, FALSE, NULL);
    DWORD status = MOONPLAY_FAILED;
    if (app.ready && app.stop) {
        HANDLE worker = CreateThread(NULL, 0, run_sender, &app, 0, NULL);
        if (worker) {
            HANDLE handles[] = {app.ready, worker};
            DWORD result = WaitForMultipleObjects(2, handles, FALSE, 10000);
            if (result == WAIT_OBJECT_0 && app.file) {
                /* A GUI would signal stop from the user's stop action. */
                WaitForSingleObject(worker, 6000);
            }
            SetEvent(app.stop);
            WaitForSingleObject(worker, INFINITE);
            if (result == WAIT_OBJECT_0 && app.started)
                GetExitCodeThread(worker, &status);
            CloseHandle(worker);
        }
    }
    if (app.ready)
        CloseHandle(app.ready);
    if (app.stop)
        CloseHandle(app.stop);
    return (int)status;
}
