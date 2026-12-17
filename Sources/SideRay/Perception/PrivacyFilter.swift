import Foundation

enum PrivacyDecision: Equatable, Sendable {
    case allow
    case block(String)

    var isBlocked: Bool { if case .block = self { true } else { false } }
    var reason: String? { if case .block(let r) = self { r } else { nil } }
}

/// Second privacy layer (after ScreenCaptureKit app exclusion): decides from text context alone
/// whether the current screen may be captured. Pure string matching — effectively free.
enum PrivacyFilter {
    static func evaluate(_ ctx: ScreenContext, config: PrivacyConfig) -> PrivacyDecision {
        if config.excludedBundleIDs.contains(ctx.bundleID) {
            return .block("excluded app \(ctx.bundleID)")
        }
        guard ctx.isBrowser else { return .allow }

        if ctx.browserPrivateMode { return .block("incognito window") }
        if let title = ctx.windowTitle?.lowercased(),
           let kw = config.incognitoKeywords.first(where: { !$0.isEmpty && title.contains($0.lowercased()) }) {
            return .block("private window (\(kw))")
        }
        if let host = host(of: ctx.url), let rule = config.sensitiveDomains.first(where: { matches(host: host, rule: $0) }) {
            return .block("sensitive domain \(rule)")
        }
        if ctx.browserLookupPending { return .block("browser lookup pending") }
        return .allow
    }

    static func host(of url: String?) -> String? {
        guard let url, let comps = URLComponents(string: url), let host = comps.host, !host.isEmpty else { return nil }
        return host.lowercased()
    }

    /// "bank.com" and "*.bank.com" both match "bank.com" and any subdomain; never "notbank.com".
    static func matches(host: String, rule: String) -> Bool {
        var r = rule.lowercased().trimmingCharacters(in: .whitespaces)
        if r.hasPrefix("*.") { r.removeFirst(2) }
        if r.hasPrefix(".") { r.removeFirst() }
        guard !r.isEmpty else { return false }
        return host == r || host.hasSuffix("." + r)
    }
}
