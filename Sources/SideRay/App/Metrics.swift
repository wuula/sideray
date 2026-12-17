import Foundation

/// Append-only JSON lines at ~/.sideray/logs/metrics.jsonl (latency, sizes, skips, cache hits…).
enum Metrics {
    private static let queue = DispatchQueue(label: "sideray.metrics", qos: .utility)
    nonisolated(unsafe) private static var handle: FileHandle?
    nonisolated(unsafe) private static let iso: ISO8601DateFormatter = { // only used on `queue`
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    /// `--eval` turns this on before any call: dozens of synthetic decisions would skew the real latency stats.
    nonisolated(unsafe) static var disabled = false

    static func log(_ event: String, _ fields: [String: any Sendable] = [:]) {
        if disabled { return }
        let now = Date()
        queue.async {
            var obj: [String: Any] = fields
            obj["event"] = event
            obj["ts"] = iso.string(from: now)
            guard JSONSerialization.isValidJSONObject(obj),
                  var line = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]) else { return }
            line.append(0x0A)
            if handle == nil {
                let url = Paths.logsDir.appendingPathComponent("metrics.jsonl")
                if !FileManager.default.fileExists(atPath: url.path) {
                    FileManager.default.createFile(atPath: url.path, contents: nil)
                }
                handle = try? FileHandle(forWritingTo: url)
                _ = try? handle?.seekToEnd()
            }
            try? handle?.write(contentsOf: line)
        }
    }
}
