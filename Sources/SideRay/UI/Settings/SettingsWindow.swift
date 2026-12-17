import AppKit
import SwiftUI

/// Created when opened, released when closed (no SwiftUI hierarchy kept alive in the background).
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let model: SettingsModel
    private let onClose: () -> Void

    init(model: SettingsModel, onClose: @escaping () -> Void) {
        self.model = model
        self.onClose = onClose
        window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(model: model)))
        super.init()
        window.title = L10n.s("SideRay 设置", "SideRay Settings")
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isOpaque = true
        window.backgroundColor = .windowBackgroundColor
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 780, height: 620))
        window.setFrameAutosaveName("SideRaySettings")
        window.delegate = self
    }

    func refreshTitle() {
        window.title = L10n.s("SideRay 设置", "SideRay Settings")
    }

    func show() {
        refreshTitle()
        if !window.isVisible { window.center() }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        // Don't start with the first number field focused (and its text selected).
        DispatchQueue.main.async { [weak self] in self?.window.makeFirstResponder(nil) }
    }

    func windowWillClose(_ notification: Notification) {
        model.saveNow()
        model.suspendHotkeys(false)
        onClose()
    }
}
