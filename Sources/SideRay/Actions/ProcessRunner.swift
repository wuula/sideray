import Foundation

/// Runs a process with a timeout, capturing output without deadlocking on full pipes.
enum ProcessRunner {
    struct Output: Sendable {
        var status: Int32
        var stdout: String
        var stderr: String
        var timedOut: Bool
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
            if let stdin {
                let inPipe = Pipe()
                p.standardInput = inPipe
                inPipe.fileHandleForWriting.write(Data(stdin.utf8))
                try? inPipe.fileHandleForWriting.close()
            } else {
                p.standardInput = FileHandle.nullDevice
            }
            let state = State()
            // Drain pipes continuously so a chatty process never blocks on a full buffer.
            out.fileHandleForReading.readabilityHandler = { h in state.append(out: h.availableData) }
            err.fileHandleForReading.readabilityHandler = { h in state.append(err: h.availableData) }
            p.terminationHandler = { proc in
                out.fileHandleForReading.readabilityHandler = nil
                err.fileHandleForReading.readabilityHandler = nil
                state.append(out: out.fileHandleForReading.readDataToEndOfFile())
                state.append(err: err.fileHandleForReading.readDataToEndOfFile())
                let (o, e, t) = state.snapshot()
                cont.resume(returning: Output(status: proc.terminationStatus, stdout: o, stderr: e, timedOut: t))
            }
            do { try p.run() } catch {
                cont.resume(returning: Output(status: -1, stdout: "", stderr: "\(error)", timedOut: false))
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                guard p.isRunning else { return }
                state.markTimedOut()
                p.terminate()
                DispatchQueue.global().asyncAfter(deadline: .now() + 2) { if p.isRunning { kill(p.processIdentifier, SIGKILL) } }
            }
        }
    }

    private final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var out = Data(), err = Data(), timedOut = false
        private let cap = 2_000_000
        func append(out d: Data) { lock.lock(); if out.count < cap { out.append(d) }; lock.unlock() }
        func append(err d: Data) { lock.lock(); if err.count < cap { err.append(d) }; lock.unlock() }
        func markTimedOut() { lock.lock(); timedOut = true; lock.unlock() }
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
