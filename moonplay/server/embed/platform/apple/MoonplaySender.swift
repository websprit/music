import Foundation
import MoonplayServer

/// Call run on a worker. stop() can be called on any thread, including the UI.
/// Create a new instance for each run so a pending stop is never lost.
public final class MoonplaySender: @unchecked Sendable {
    public typealias Ready = @Sendable (Int32, Int32) -> Void
    public typealias Failure = @Sendable (String) -> Void

    /// A seekable, interleaved integer clip. Return exactly the requested
    /// frames in little-endian order, or nil on failure.
    public struct PCMSource: Sendable {
        public typealias Reader = @Sendable (_ firstFrame: Int64, _ frames: Int) -> Data?
        let id: String
        let sampleRate: Int32
        let channels: Int32
        let bitDepth: Int32
        let frames: Int64
        let readAt: Reader

        public init(id: String, sampleRate: Int32, channels: Int32, bitDepth: Int32,
                    frames: Int64, readAt: @escaping Reader) {
            self.id = id
            self.sampleRate = sampleRate
            self.channels = channels
            self.bitDepth = bitDepth
            self.frames = frames
            self.readAt = readAt
        }
    }

    private let pcm: PCMSource?
    private var inbox: [Data] = []
    private let event: @Sendable (String) -> Void
    private let lock = NSLock()
    private var stopping = false
    private let ready: Ready
    private let failure: Failure

    public init(pcm: PCMSource? = nil, onReady: @escaping Ready, onError: @escaping Failure,
                onEvent: @escaping @Sendable (String) -> Void = { _ in }) {
        event = onEvent
        self.pcm = pcm
        ready = onReady
        failure = onError
    }

    public func stop() {
        lock.lock()
        stopping = true
        lock.unlock()
    }

    private var shouldStop: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopping
    }

    private static func sender(_ context: UnsafeMutableRawPointer?) -> MoonplaySender {
        Unmanaged<MoonplaySender>.fromOpaque(context!).takeUnretainedValue()
    }

    private func start(_ options: moonplay_server_options) -> Int32 {
        var config = options
        guard let clip = pcm else { return moonplay_server_run(&config) }
        var input = moonplay_pcm_source()
        input.sample_rate = clip.sampleRate
        input.channels = clip.channels
        input.bit_depth = clip.bitDepth
        input.frames = clip.frames
        input.read_at = { context, first, count, dst, capacity in
            guard let dst, let data = MoonplaySender.sender(context).pcm?.readAt(first, Int(count)),
                  data.count == Int(capacity) else { return -1 }
            data.copyBytes(to: dst, count: data.count)
            return capacity
        }
        return clip.id.withCString { contentID in
            input.id = contentID
            return withUnsafePointer(to: &input) { source in
                config.pcm = source
                return moonplay_server_run(&config)
            }
        }
    }

    /// Queue one JSON command and, only for a push request, raw interleaved PCM.
    /// Replies carry the same id. Returns false on local backpressure or stop.
    @discardableResult
    public func submit(_ json: String, pcm: Data? = nil) -> Bool {
        guard !json.isEmpty, !json.contains("\n"), json.utf8.count <= 1_114_112 else { return false }
        var packet = Data(json.utf8)
        if let pcm {
            guard pcm.count <= 1_048_576, packet.count + 1 + pcm.count <= 1_114_112 else { return false }
            packet.append(10)
            packet.append(pcm)
        }
        lock.lock()
        defer { lock.unlock() }
        guard !stopping, inbox.count < 32 else { return false }
        inbox.append(packet)
        return true
    }

    private func poll() -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return inbox.isEmpty ? nil : inbox.removeFirst()
    }

    /// With no file or PCM source the app starts stopped. The app owns the
    /// library and state files. Callbacks run on the sender worker thread.
    public func run(
        id: String, name: String, bindIP: String = "127.0.0.1",
        token: String? = nil, deviceToken: String? = nil, file: URL? = nil,
        port: Int32 = 0, udpPort: Int32 = 0, state: URL? = nil,
        discoveryName: String? = nil, libraryRoot: URL? = nil,
        libraryIndex: URL? = nil, networkOrigins: [String] = [],
        identity: URL? = nil, requireTrustedDevice: Bool = false
    ) -> Int32 {
        guard [file, state, libraryRoot, libraryIndex, identity].compactMap({ $0 }).allSatisfy(\.isFileURL),
              pcm == nil || file == nil, !networkOrigins.contains(where: { $0.contains(",") })
        else { return Int32(MOONPLAY_INVALID_OPTIONS.rawValue) }
        let values: [String?] = [id, name, bindIP, token, deviceToken, file?.path, state?.path, discoveryName,
                      libraryRoot?.path, libraryIndex?.path, networkOrigins.joined(separator: ","), identity?.path]
        guard !(values + [pcm?.id]).compactMap({ $0 }).contains(where: {
            $0.utf8.contains(0) || $0.utf8.count > 4096
        }) else { return Int32(MOONPLAY_INVALID_OPTIONS.rawValue) }
        // Keep all strings alive until the synchronous C worker returns.
        let storage = values.map { value in value.flatMap { strdup($0) } }
        defer { storage.forEach { free($0) } }
        let strings = storage.map { $0.map { UnsafePointer<CChar>($0) } }
        for (i, value) in values.enumerated() where value != nil && strings[i] == nil {
            return Int32(MOONPLAY_FAILED.rawValue)
        }
        var config = moonplay_server_options()
        config.struct_size = UInt32(MemoryLayout.size(ofValue: config))
        config.context = Unmanaged.passUnretained(self).toOpaque()
        config.server_id = strings[0]
        config.name = strings[1]
        config.bind_ip = strings[2]
        config.control_token = strings[3]
        config.device_token = strings[4]
        config.source_path = strings[5]
        config.state_path = strings[6]
        config.discovery_name = strings[7]
        config.library_root = strings[8]
        config.library_index = strings[9]
        config.network_origins = strings[10]
        config.identity_path = strings[11]
        config.require_trusted_device = requireTrustedDevice ? 1 : 0
        config.port = port
        config.udp_port = udpPort
        config.on_ready = { context, tcp, udp in MoonplaySender.sender(context).ready(tcp, udp) }
        config.on_error = { context, error in
            MoonplaySender.sender(context).failure(String(cString: error!))
        }
        config.poll = { context, dst, capacity in
            guard let dst, let packet = MoonplaySender.sender(context).poll() else { return 0 }
            guard packet.count <= Int(capacity) else { return -1 }
            packet.copyBytes(to: dst, count: packet.count)
            return Int32(packet.count)
        }
        config.on_event = { context, data in
            if let data { MoonplaySender.sender(context).event(String(cString: data)) }
        }
        config.should_stop = { context in MoonplaySender.sender(context).shouldStop ? 1 : 0 }
        return withExtendedLifetime(self) { start(config) }
    }
}
