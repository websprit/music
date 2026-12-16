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
    private let lock = NSLock()
    private var stopping = false
    private let ready: Ready
    private let failure: Failure

    public init(pcm: PCMSource? = nil, onReady: @escaping Ready, onError: @escaping Failure) {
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

    /// With no file or PCM source the sender loops a test tone. Callbacks
    /// run on the worker. A separate device token restricts speaker access.
    public func run(
        id: String,
        name: String,
        bindIP: String = "127.0.0.1",
        token: String? = nil,
        deviceToken: String? = nil,
        file: URL? = nil
    ) -> Int32 {
        guard file?.isFileURL != false, pcm == nil || file == nil else {
            return Int32(MOONPLAY_INVALID_OPTIONS.rawValue)
        }
        let path = file?.path
        guard ![id, name, bindIP, token, deviceToken, path, pcm?.id].compactMap({ $0 }).contains(where: {
            $0.utf8.contains(0) || $0.utf8.count > 4096
        }) else { return Int32(MOONPLAY_INVALID_OPTIONS.rawValue) }
        var config = moonplay_server_options()
        config.struct_size = UInt32(MemoryLayout.size(ofValue: config))
        config.context = Unmanaged.passUnretained(self).toOpaque()
        config.on_ready = { context, tcp, udp in MoonplaySender.sender(context).ready(tcp, udp) }
        config.on_error = { context, error in
            MoonplaySender.sender(context).failure(String(cString: error!))
        }
        config.should_stop = { context in MoonplaySender.sender(context).shouldStop ? 1 : 0 }
        return withExtendedLifetime(self) {
            id.withCString { stableID in
                name.withCString { display in
                    bindIP.withCString { address in
                        (token ?? "").withCString { secret in
                            (deviceToken ?? "").withCString { device in
                                (path ?? "").withCString { source in
                                    config.server_id = stableID
                                    config.name = display
                                    config.bind_ip = address
                                    config.control_token = token == nil ? nil : secret
                                    config.device_token = deviceToken == nil ? nil : device
                                    config.source_path = path == nil ? nil : source
                                    return start(config)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
