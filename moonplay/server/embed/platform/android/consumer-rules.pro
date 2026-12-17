-keep class org.moonplay.server.MoonplaySender {
    native <methods>;
    private boolean shouldStop();
    private byte[] read(long, int);
    private byte[] poll();
    private void event(byte[]);
    private void ready(int, int);
    private void error(byte[]);
}
