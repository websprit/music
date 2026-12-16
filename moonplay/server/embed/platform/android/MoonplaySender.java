package org.moonplay.server;

import java.nio.charset.StandardCharsets;

/** Call run on a worker thread. Use a fresh sender for each run. */
public final class MoonplaySender {
    public interface Listener {
        void onReady(int port, int udpPort);
        void onError(String message);
    }

    @FunctionalInterface
    public interface Reader {
        /** Return exactly count frames of interleaved integer PCM, or null on failure. */
        byte[] readAt(long firstFrame, int count);
    }

    public static final class PCMSource {
        private final String id;
        private final int sampleRate, channels, bitDepth;
        private final long frames;
        private final Reader reader;

        public PCMSource(String id, int sampleRate, int channels, int bitDepth,
                         long frames, Reader reader) {
            if (id == null || reader == null) throw new IllegalArgumentException("PCM source");
            this.id = id;
            this.sampleRate = sampleRate;
            this.channels = channels;
            this.bitDepth = bitDepth;
            this.frames = frames;
            this.reader = reader;
        }
    }

    private final Listener listener;
    private final PCMSource pcm;
    private volatile boolean stopping;

    public MoonplaySender(Listener listener) {
        this(listener, null);
    }

    public MoonplaySender(Listener listener, PCMSource pcm) {
        this.pcm = pcm;
        if (listener == null) throw new IllegalArgumentException("listener");
        this.listener = listener;
    }

    public void stop() {
        stopping = true;
    }

    /** Host callbacks run on the worker. Marshal UI updates to the UI thread. */
    public int run(String id, String name, String bindIP, String token, String file) {
        return run(id, name, bindIP, token, null, file);
    }

    /** With no file or PCM source the sender loops a test tone. */
    public int run(String id, String name, String bindIP, String token,
                   String deviceToken, String file) {
        if (file != null && pcm != null) throw new IllegalArgumentException("choose one source");
        return nativeRun(encode(id), encode(name), encode(bindIP), encode(token),
                         encode(deviceToken), encode(file), pcm == null ? null : encode(pcm.id),
                         pcm == null ? 0 : pcm.sampleRate, pcm == null ? 0 : pcm.channels,
                         pcm == null ? 0 : pcm.bitDepth, pcm == null ? 0 : pcm.frames);
    }

    private byte[] read(long first, int count) {
        return pcm.reader.readAt(first, count);
    }

    private static byte[] encode(String text) {
        if (text == null) return null;
        if (text.indexOf('\0') >= 0) throw new IllegalArgumentException("embedded NUL");
        // Send standard UTF-8 bytes instead of JNI modified UTF-8.
        return text.getBytes(StandardCharsets.UTF_8);
    }

    private void ready(int port, int udpPort) {
        listener.onReady(port, udpPort);
    }

    private void error(byte[] message) {
        listener.onError(new String(message, StandardCharsets.UTF_8));
    }

    private boolean shouldStop() {
        return stopping;
    }

    private native int nativeRun(byte[] id, byte[] name, byte[] bindIP, byte[] token,
                                 byte[] deviceToken, byte[] file, byte[] contentID, int sampleRate,
                                 int channels, int bitDepth, long frames);
}
