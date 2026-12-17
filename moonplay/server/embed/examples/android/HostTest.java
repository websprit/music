package org.moonplay.example;

import org.moonplay.server.MoonplaySender;

import java.nio.file.Files;
import java.nio.file.Paths;
import java.util.Arrays;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;

/** Checks the Android runtime with app_process. An app can use System.loadLibrary("moonplay"). */
public final class HostTest {
    public static void main(String[] args) throws Exception {
        System.load(args[0]);
        CountDownLatch started = new CountDownLatch(1);
        CountDownLatch replied = new CountDownLatch(1);
        AtomicInteger exit = new AtomicInteger(-1);
        String file = args.length > 1 ? args[1] : null;
        byte[] data = file != null && file.endsWith(".pcm") ?
                Files.readAllBytes(Paths.get(file)) : null;
        MoonplaySender.PCMSource pcm = data == null ? null :
                new MoonplaySender.PCMSource("memory-音乐", 44100, 2, 16, data.length / 4,
                    (first, count) -> Arrays.copyOfRange(data, (int)first * 4, (int)(first + count) * 4));
        MoonplaySender sender = new MoonplaySender(new MoonplaySender.Listener() {
            public void onReady(int port, int udp) {
                if (port <= 0 || udp <= 0) throw new AssertionError();
                System.out.println("ready " + port + " " + udp);
                System.out.flush();
                started.countDown();
            }
            public void onError(String message) {
                System.err.println(message);
            }
            public void onEvent(String message) {
                if (message.contains("\"type\":\"reply\"") && message.contains("\"status\":200") &&
                    message.contains("\"default_group_id\":\"default\"")) replied.countDown();
            }
        }, pcm);
        Thread worker = new Thread(() -> {
            // Only the loopback test uses these fixed credentials.
            exit.set(sender.run("android-example", "客厅 🎵", "127.0.0.1",
                                "test-control", "test-speaker", pcm == null ? file : null));
        }, "moonplay-sender");
        worker.start();
        try {
            if (!started.await(10, TimeUnit.SECONDS)) throw new AssertionError("startup timed out");
            if (!sender.submit("{\"method\":\"GET\",\"path\":\"/api/v1/snapshot\",\"id\":1}", null)
                || !replied.await(3, TimeUnit.SECONDS)) throw new AssertionError("control timed out");
            if (file != null) Thread.sleep(6000);
        } finally {
            sender.stop();
            worker.join(5000);
        }
        if (exit.get() != 0) throw new AssertionError("run returned " + exit.get());
        System.out.println("moonplay Android lifecycle OK");
    }
}
