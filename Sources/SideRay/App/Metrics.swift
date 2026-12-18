import Foundation

/// Append-only JSON lines at ~/.sideray/logs/metrics.jsonl (latency, sizes, skips, cache hits…).
/// Rotates automatically once the file exceeds `maxFileBytes` (keeps one backup `metrics.1.jsonl`).
enum Metrics {
    private static let queue = DispatchQueue(label: "sideray.metrics", qos: .utility)
    nonisolated(unsafe) private static var handle: FileHandle?
    nonisolated(unsafe) private static var writeCount = 0
    nonisolated(unsafe) private static let iso: ISO8601DateFormatter = { // only used on `queue`
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    /// Rotate metrics.jsonl when it grows past 10 MB so long-running installs never fill the disk.
    static let maxFileBytes: UInt64 = 10 * 1024 * 1024
    private static let checkEvery = 100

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
            let url = Paths.logsDir.appendingPathComponent("metrics.jsonl")
            if handle == nil || writeCount >= checkEvery {
                writeCount = 0
                if rotateIfNeeded(at: url, maxBytes: maxFileBytes) {
                    try? handle?.close()
                    handle = nil
                }
            }
            if handle == nil {
                try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                if !FileManager.default.fileExists(atPath: url.path) {
                    FileManager.default.createFile(atPath: url.path, contents: nil)
                }
                handle = try? FileHandle(forWritingTo: url)
                _ = try? handle?.seekToEnd()
            }
            try? handle?.write(contentsOf: line)
            writeCount += 1
        }
    }

    /// Rotates `url` to `<stem>.1.<ext>` when its size reaches `maxBytes`. Returns true if rotated.
    @discardableResult
    static func rotateIfNeeded(at url: URL, maxBytes: UInt64 = maxFileBytes) -> Bool {
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? UInt64, size >= maxBytes else { return false }
        let ext = url.pathExtension
        let stem = url.deletingPathExtension().lastPathComponent
        let backup = url.deletingLastPathComponent().appendingPathComponent(ext.isEmpty ? "\(stem).1" : "\(stem).1.\(ext)")
        try? fm.removeItem(at: backup)
        do {
            try fm.moveItem(at: url, to: backup)
            return true
        } catch {
            return false
        }
    }
}
