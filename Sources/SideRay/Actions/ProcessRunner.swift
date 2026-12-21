import Darwin
import Foundation

/// Runs a process with a timeout, capturing output without deadlocking on full pipes.
enum ProcessRunner {
    struct Output: Sendable {
        var status: Int32
        var stdout: String
        var stderr: String
        var timedOut: Bool
    }

    /// Recursively signals direct and indirect children of `pid`, then `pid` itself (prevents orphaned
    /// grandchildren holding pipes open after shell/npx/uvx termination).
    static func killTree(pid: pid_t, signal: Int32) {
        guard pid > 0 else { return }
        let count = proc_listchildpids(pid, nil, 0)
        if count > 0 {
            var pids = [pid_t](repeating: 0, count: Int(count))
            let bytes = proc_listchildpids(pid, &pids, Int32(pids.count * MemoryLayout<pid_t>.size))
            let n = Int(bytes) / MemoryLayout<pid_t>.size
            for i in 0..<min(n, pids.count) where pids[i] > 0 {
                killTree(pid: pids[i], signal: signal)
            }
        }
        kill(pid, signal)
    }

    /// PATH for GUI-launched apps is minimal; add the usual developer locations.
    static var environment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        let extra = ["/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin", "\(NSHomeDirectory())/.local/bin",
                     "\(NSHomeDirectory())/.cargo/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        let current = (env["PATH"] ?? "").split(separator: ":").map(String.init)
        env["PATH"] = (current + extra.filter { !current.contains($0) }).joined(separator: ":")
        env["TERM"] = "dumb"
        env["NO_COLOR"] = "1"
        return env
    }

    static func run(_ executable: String, _ args: [String], cwd: String? = nil, stdin: String? = nil,
                    timeout: TimeInterval, env: [String: String]? = nil) async -> Output {
        await withCheckedContinuation { (cont: CheckedContinuation<Output, Never>) in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: executable)
            p.arguments = args
            p.environment = env ?? environment
            p.currentDirectoryURL = URL(fileURLWithPath: cwd ?? NSHomeDirectory())
            let out = Pipe(), err = Pipe()
            p.standardOutput = out
            p.standardError = err
            var inPipe: Pipe?
            if stdin != nil {
                let ip = Pipe()
                p.standardInput = ip
                inPipe = ip
            } else {
                p.standardInput = FileHandle.nullDevice
            }
            let state = State()
            // Drain pipes continuously so a chatty process never blocks on a full buffer.
            out.fileHandleForReading.readabilityHandler = { h in
                let d = h.availableData
                if d.isEmpty { h.readabilityHandler = nil } else { state.append(out: d) }
            }
            err.fileHandleForReading.readabilityHandler = { h in
                let d = h.availableData
                if d.isEmpty { h.readabilityHandler = nil } else { state.append(err: d) }
            }
            p.terminationHandler = { proc in
                out.fileHandleForReading.readabilityHandler = nil
                err.fileHandleForReading.readabilityHandler = nil
                // Only drain remaining unread bytes when we didn't time out; on timeout a surviving
                // grandchild could keep the write end open and block readDataToEndOfFile() forever.
                if !state.isTimedOut {
                    if let d = try? out.fileHandleForReading.readToEnd(), !d.isEmpty { state.append(out: d) }
                    if let d = try? err.fileHandleForReading.readToEnd(), !d.isEmpty { state.append(err: d) }
                }
                try? out.fileHandleForReading.close()
                try? err.fileHandleForReading.close()
                let (o, e, t) = state.snapshot()
                if state.markResumed() {
                    cont.resume(returning: Output(status: proc.terminationStatus, stdout: o, stderr: e, timedOut: t))
                }
            }
            do { try p.run() } catch {
                out.fileHandleForReading.readabilityHandler = nil
                err.fileHandleForReading.readabilityHandler = nil
                try? inPipe?.fileHandleForWriting.close()
                if state.markResumed() {
                    cont.resume(returning: Output(status: -1, stdout: "", stderr: "\(error)", timedOut: false))
                }
                return
            }
            // Write stdin asynchronously *after* p.run() so payloads larger than the pipe buffer never deadlock.
            if let stdin, let ip = inPipe {
                let data = Data(stdin.utf8)
                DispatchQueue.global(qos: .userInitiated).async {
                    try? ip.fileHandleForWriting.write(contentsOf: data)
                    try? ip.fileHandleForWriting.close()
                }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                guard p.isRunning else { return }
                let pid = p.processIdentifier
                state.markTimedOut()
                Self.killTree(pid: pid, signal: SIGTERM)
                DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) {
                    if p.isRunning { Self.killTree(pid: pid, signal: SIGKILL) }
                }
            }
        }
    }

    private final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var out = Data(), err = Data(), timedOut = false, resumed = false
        private let cap = 2_000_000
        var isTimedOut: Bool { lock.withLock { timedOut } }
        func append(out d: Data) { lock.lock(); if out.count < cap { out.append(d) }; lock.unlock() }
        func append(err d: Data) { lock.lock(); if err.count < cap { err.append(d) }; lock.unlock() }
        func markTimedOut() { lock.lock(); timedOut = true; lock.unlock() }
        func markResumed() -> Bool {
            lock.lock(); defer { lock.unlock() }
            if resumed { return false }
            resumed = true
            return true
        }
        func snapshot() -> (String, String, Bool) {
            lock.lock(); defer { lock.unlock() }
            return (String(decoding: out, as: UTF8.self), String(decoding: err, as: UTF8.self), timedOut)
        }
    }

    /// Keep head and tail of long output (errors are usually at the end).
    static func clip(_ s: String, max: Int) -> String {
        guard s.count > max else { return s }
        let head = s.prefix(max / 3), tail = s.suffix(max - max / 3)
        let omitted = s.count - max
        return "\(head)\n…[" + L10n.s("省略 \(omitted) 字符", "omitted \(omitted) chars") + "]…\n\(tail)"
    }
}
