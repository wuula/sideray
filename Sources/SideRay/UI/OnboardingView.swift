import AppKit
import SwiftUI

@MainActor
@Observable
final class PermissionsModel {
    var granted: [PermissionKind: Bool] = [:]
    /// Screen recording grants only apply after relaunch; remember we asked so we can offer it.
    var screenRequested = false

    init() { refresh() }

    func refresh() {
        for kind in PermissionKind.allCases { granted[kind] = Permissions.isGranted(kind) }
    }
}

struct OnboardingView: View {
    @Bindable var model: PermissionsModel
    @ObservedObject private var l10n = L10nState.shared

    var body: some View {
        let _ = l10n.language
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.s("SideRay 需要这些权限", "SideRay Needs These Permissions")).font(.title2.bold())
            Text(L10n.s("全部在本机处理；截图只在内存里，不落盘。", "Everything is processed on your Mac; screenshots stay in memory and are never saved to disk.")).font(.callout).foregroundStyle(.secondary)

            ForEach(PermissionKind.allCases, id: \.self) { kind in
                row(kind)
            }

            if !Permissions.runningFromAppBundle {
                Label(L10n.s("当前不是以 .app 运行，权限会记到终端名下。请用 scripts/build-app.sh 构建后运行。",
                             "Not running from a .app bundle — permissions will attach to your terminal. Build and run with scripts/build-app.sh."),
                      systemImage: "exclamationmark.triangle")
                    .font(.footnote).foregroundStyle(.orange)
            }

            if model.screenRequested && model.granted[.screenRecording] != true {
                HStack {
                    Text(L10n.s("在系统设置里打开屏幕录制后，需要重启 SideRay 才会生效。",
                                "After enabling Screen Recording in System Settings, relaunch SideRay for it to take effect.")).font(.footnote)
                    Spacer()
                    Button(L10n.s("重启 SideRay", "Relaunch SideRay")) { Permissions.relaunch() }
                }
            }
        }
        .padding(22)
        .frame(width: 480)
    }

    @ViewBuilder
    private func row(_ kind: PermissionKind) -> some View {
        let ok = model.granted[kind] == true
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: ok ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(ok ? .green : .secondary)
                .font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text(kind.title + (kind.required ? "" : L10n.s("（可选，语音需要）", " (optional, for voice)"))).font(.headline)
                Text(kind.purpose).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if !ok {
                Button(L10n.s("授权", "Grant")) {
                    if kind == .screenRecording { model.screenRequested = true }
                    Permissions.request(kind)
                }
            }
        }
    }
}

@MainActor
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let model = PermissionsModel()
    private var timer: Timer?
    private let onClose: () -> Void

    init(onClose: @escaping () -> Void) {
        self.onClose = onClose
        window = NSWindow(contentViewController: NSHostingController(rootView: OnboardingView(model: model)))
        super.init()
        window.title = L10n.s("SideRay 权限", "SideRay Permissions")
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.delegate = self
    }

    func refreshTitle() {
        window.title = L10n.s("SideRay 权限", "SideRay Permissions")
    }

    func show() {
        refreshTitle()
        model.refresh()
        window.center()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        // Poll only while this window is open (TCC has no change notification). Cheap checks, 1 Hz.
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.model.refresh() }
        }
    }

    func windowWillClose(_ notification: Notification) {
        timer?.invalidate()
        timer = nil
        onClose()
    }
}
