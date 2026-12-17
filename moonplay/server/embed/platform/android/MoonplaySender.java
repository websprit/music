package org.moonplay.server;

import java.nio.charset.StandardCharsets;
import java.util.Arrays;
import java.util.concurrent.ArrayBlockingQueue;

/** Call run on a worker thread. Use a fresh sender for each run. */
public final class MoonplaySender {
    public interface Listener {
        void onReady(int port, int udpPort);
        void onError(String message);
        /** JSON reply or revision event. Runs on the sender thread. */
        default void onEvent(String json) {}
    }

    /** Optional settings read once at startup. The app owns the paths. */
    public static final class Options {
        public int port, udpPort;
        public boolean requireTrustedDevice;
        public String identityPath;
        public String statePath, discoveryName, libraryRoot, libraryIndex, networkOrigins;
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
    private final ArrayBlockingQueue<byte[]> inbox = new ArrayBlockingQueue<>(32);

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

    /** Queue a compact JSON command with optional raw PCM. A false result
     * means the local queue is full, the packet is invalid or shutdown began. */
    public boolean submit(String json, byte[] pcmBytes) {
        if (stopping || json == null || json.isEmpty() || json.indexOf('\n') >= 0) return false;
        byte[] header = encode(json);
        if (header.length > 1_114_112) return false;
        if (pcmBytes == null) return inbox.offer(header);
        if (pcmBytes.length > 1_048_576 || header.length + 1 + pcmBytes.length > 1_114_112)
            return false;
        byte[] packet = Arrays.copyOf(header, header.length + 1 + pcmBytes.length);
        packet[header.length] = '\n';
        System.arraycopy(pcmBytes, 0, packet, header.length + 1, pcmBytes.length);
        return inbox.offer(packet);
    }

    /** Host callbacks run on the worker. Marshal UI updates to the UI thread. */
    public int run(String id, String name, String bindIP, String token, String file) {
        return run(id, name, bindIP, token, null, file);
    }

    /** Without an initial file or PCM source, rooms start stopped. */
    public int run(String id, String name, String bindIP, String token,
                   String deviceToken, String file) {
        return run(id, name, bindIP, token, deviceToken, file, new Options());
    }

    public int run(String id, String name, String bindIP, String token,
                   String deviceToken, String file, Options options) {
        if (file != null && pcm != null) throw new IllegalArgumentException("choose one source");
        return nativeRun(encode(id), encode(name), encode(bindIP), encode(token),
                         encode(deviceToken), encode(file), pcm == null ? null : encode(pcm.id),
                         pcm == null ? 0 : pcm.sampleRate, pcm == null ? 0 : pcm.channels,
                         pcm == null ? 0 : pcm.bitDepth, pcm == null ? 0 : pcm.frames,
                         options.port, options.udpPort, encode(options.statePath),
                         encode(options.discoveryName), encode(options.libraryRoot),
                         encode(options.libraryIndex), encode(options.networkOrigins),
                         encode(options.identityPath), options.requireTrustedDevice);
    }

    private byte[] poll() { return inbox.poll(); }

    private void event(byte[] json) {
        listener.onEvent(new String(json, StandardCharsets.UTF_8));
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
                                 int channels, int bitDepth, long frames, int port, int udpPort,
                                 byte[] statePath, byte[] discoveryName, byte[] libraryRoot,
                                 byte[] libraryIndex, byte[] networkOrigins, byte[] identityPath,
                                 boolean requireTrustedDevice);
}
