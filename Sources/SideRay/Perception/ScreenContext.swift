import CoreGraphics
import Foundation

/// What the user is looking at, as text. Cheap to obtain (Accessibility API), sent to models
/// far more often than pixels.
struct ScreenContext: Equatable, Sendable {
    var appName: String = ""
    var bundleID: String = ""
    var pid: pid_t = 0
    var windowTitle: String?
    /// Global coordinates, top-left origin (same space as ScreenCaptureKit display frames).
    var windowFrame: CGRect?
    var isFullscreen = false
    var url: String?
    /// Chromium "incognito" mode reported via AppleScript.
    var browserPrivateMode = false
    /// URL/mode lookup in flight; privacy filter treats this as "unknown → block".
    var browserLookupPending = false
    var focusedRole: String?
    /// Never populated for secure text fields.
    var focusedValue: String?
    var selectedText: String?

    var isBrowser: Bool { Browsers.isBrowser(bundleID) }

    /// Identity used to decide whether to write a new timeline row.
    var timelineKey: String { "\(bundleID)|\(windowTitle ?? "")|\(Self.sanitizeURL(url) ?? "")" }

    /// scheme://host/path only — query strings and fragments often carry search terms and tokens.
    static func sanitizeURL(_ url: String?) -> String? {
        guard let url, var comps = URLComponents(string: url), comps.host != nil else { return nil }
        comps.query = nil
        comps.fragment = nil
        comps.user = nil
        comps.password = nil
        return comps.string
    }

    /// System UI that briefly takes focus (notifications, Spotlight…) — not real activity.
    static let transientBundleIDs: Set<String> = [
        "com.apple.UserNotificationCenter", "com.apple.notificationcenterui", "com.apple.loginwindow",
        "com.apple.Spotlight", "com.apple.controlcenter", "com.apple.dock", "com.apple.WindowManager",
        "com.apple.SecurityAgent", "com.apple.coreservices.uiagent",
    ]

    var isTransient: Bool { Self.transientBundleIDs.contains(bundleID) }

    static func truncate(_ s: String?, _ n: Int) -> String? {
        guard let s, !s.isEmpty else { return nil }
        return s.count > n ? String(s.prefix(n)) + "…" : s
    }
}

enum Browsers {
    static let safari: Set<String> = ["com.apple.Safari", "com.apple.SafariTechnologyPreview"]
    static let chromium: Set<String> = [
        "com.google.Chrome", "com.google.Chrome.canary", "com.google.Chrome.beta", "com.brave.Browser",
        "com.microsoft.edgemac", "company.thebrowser.Browser", "com.vivaldi.Vivaldi",
        "com.operasoftware.Opera",
    ]
    static let other: Set<String> = ["org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition", "app.zen-browser.zen"]

    static func isBrowser(_ id: String) -> Bool { safari.contains(id) || chromium.contains(id) || other.contains(id) }
    static func supportsURLLookup(_ id: String) -> Bool { safari.contains(id) || chromium.contains(id) }
}
