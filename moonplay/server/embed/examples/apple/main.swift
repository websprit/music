import Foundation

let started = DispatchSemaphore(value: 0)
let stopped = DispatchSemaphore(value: 0)
let replied = DispatchSemaphore(value: 0)
let input = CommandLine.arguments.dropFirst().first.map { URL(fileURLWithPath: $0) }
// The integration test also exercises a 44.1 kHz S16LE stereo memory clip.
func memorySource(_ file: URL) throws -> MoonplaySender.PCMSource {
    let data = try Data(contentsOf: file)
    precondition(data.count % 4 == 0)
    return MoonplaySender.PCMSource(id: "memory-音乐", sampleRate: 44100, channels: 2,
                                    bitDepth: 16, frames: Int64(data.count / 4)) { first, count in
        let offset = Int(first) * 4
        return data.subdata(in: offset..<(offset + count * 4))
    }
}
let pcm = try input.flatMap { $0.pathExtension == "pcm" ? try memorySource($0) : nil }
let sender = MoonplaySender(
    pcm: pcm,
    onReady: { port, udp in
        precondition(port > 0 && udp > 0)
        print("ready \(port) \(udp)")
        fflush(nil)
        started.signal()
    },
    onError: { error in print(error) },
    onEvent: { json in
        if json.contains("\"type\":\"reply\"") && json.contains("\"status\":200") &&
            json.contains("\"default_group_id\":\"default\"") {
            replied.signal()
        }
    }
)
DispatchQueue.global(qos: .userInitiated).async {
    // These demonstration credentials are for loopback tests only.
    let result = sender.run(id: "apple-example", name: "客厅 🎵",
                            token: "test-control", deviceToken: "test-speaker",
                            file: pcm == nil ? input : nil)
    precondition(result == 0)
    stopped.signal()
}
precondition(started.wait(timeout: .now() + 10) == .success)
precondition(sender.submit(#"{"method":"GET","path":"/api/v1/snapshot","id":1}"#))
precondition(replied.wait(timeout: .now() + 3) == .success)
if input != nil { Thread.sleep(forTimeInterval: 5.5) }
sender.stop()
precondition(stopped.wait(timeout: .now() + 5) == .success)
print("moonplay Swift lifecycle OK")
