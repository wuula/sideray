import Foundation

/// Global run state. Perception/Watcher (P1+) subscribe to `onChange` to start/stop work.
@MainActor
final class AppState {
    private(set) var paused = false
    private(set) var resumeAt: Date?
    private var resumeTask: Task<Void, Never>?
    private var observers: [() -> Void] = []

    func onChange(_ handler: @escaping () -> Void) { observers.append(handler) }

    func togglePause() { paused ? resume() : pause(for: nil) }

    /// `duration == nil` pauses until manually resumed.
    func pause(for duration: TimeInterval?) {
        resumeTask?.cancel()
        paused = true
        resumeAt = duration.map { Date().addingTimeInterval($0) }
        if let duration {
            resumeTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(duration))
                guard !Task.isCancelled else { return }
                self?.resume()
            }
        }
        Log.app.info("observation paused")
        notify()
    }

    func resume() {
        resumeTask?.cancel()
        resumeTask = nil
        paused = false
        resumeAt = nil
        Log.app.info("observation resumed")
        notify()
    }

    private func notify() { observers.forEach { $0() } }
}
