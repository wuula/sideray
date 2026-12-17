import AppKit
import Carbon.HIToolbox

/// Hold right Option to talk; double-tap it for "explain my screen".
/// Uses NSEvent global/local flagsChanged monitors (needs Accessibility, which we already have).
@MainActor
final class PushToTalk {
    var onBegin: (() -> Void)?
    var onEnd: (() -> Void)?
    var onCancel: (() -> Void)?
    var onDoubleTap: (() -> Void)?

    /// Pure gesture logic, separated for tests.
    struct Gesture {
        var holdThreshold: TimeInterval = 0.25
        var doubleTapWindow: TimeInterval = 0.4
        private(set) var downAt: TimeInterval?
        private(set) var holding = false
        private var lastTapAt: TimeInterval?

        enum Action: Equatable { case none, scheduleHoldCheck, begin, end, cancel, doubleTap }

        mutating func press(at t: TimeInterval) -> Action {
            downAt = t
            return .scheduleHoldCheck
        }

        /// Called `holdThreshold` after a press.
        mutating func holdCheck(at t: TimeInterval) -> Action {
            guard let d = downAt, !holding, t - d >= holdThreshold - 0.001 else { return .none }
            holding = true
            lastTapAt = nil
            return .begin
        }

        mutating func release(at t: TimeInterval) -> Action {
            defer { downAt = nil; holding = false }
            if holding { return .end }
            guard downAt != nil else { return .none }
            if let last = lastTapAt, t - last <= doubleTapWindow {
                lastTapAt = nil
                return .doubleTap
            }
            lastTapAt = t
            return .none
        }

        /// Another key while holding (Option+letter typing) → not a talk gesture.
        mutating func otherKey() -> Action {
            defer { downAt = nil; holding = false; lastTapAt = nil }
            return holding ? .cancel : .none
        }
    }

    private var gesture = Gesture()
    private var monitors: [Any] = []
    private var rightOptionDown = false

    func start() {
        guard monitors.isEmpty else { return }
        let flags: (NSEvent) -> Void = { [weak self] e in
            let code = e.keyCode, opt = e.modifierFlags.contains(.option)
            MainActor.assumeIsolated { self?.handleFlags(keyCode: code, optionDown: opt) }
        }
        let keys: (NSEvent) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.handleOtherKey() }
        }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: flags) { monitors.append(m) }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: keys) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged, handler: { flags($0); return $0 }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { keys($0); return $0 }) { monitors.append(m) }
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
    }

    private func handleFlags(keyCode: UInt16, optionDown: Bool) {
        guard keyCode == UInt16(kVK_RightOption) else {
            // Another modifier pressed during the hold (e.g. ⌥⇧) → treat as typing.
            if rightOptionDown { perform(gesture.otherKey()) }
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        if optionDown && !rightOptionDown {
            rightOptionDown = true
            if gesture.press(at: now) == .scheduleHoldCheck {
                DispatchQueue.main.asyncAfter(deadline: .now() + gesture.holdThreshold) { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, self.rightOptionDown else { return }
                        self.perform(self.gesture.holdCheck(at: ProcessInfo.processInfo.systemUptime))
                    }
                }
            }
        } else if !optionDown && rightOptionDown {
            rightOptionDown = false
            perform(gesture.release(at: now))
        }
    }

    private func handleOtherKey() {
        guard rightOptionDown else { return }
        perform(gesture.otherKey())
    }

    private func perform(_ a: Gesture.Action) {
        switch a {
        case .begin: onBegin?()
        case .end: onEnd?()
        case .cancel: onCancel?()
        case .doubleTap: onDoubleTap?()
        case .none, .scheduleHoldCheck: break
        }
    }
}
