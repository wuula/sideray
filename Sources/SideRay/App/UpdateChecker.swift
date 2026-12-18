import Foundation

/// Zero-dependency update check against GitHub Releases (at most once per 24h in background,
/// or on demand from Settings → General). Never auto-downloads or executes anything.
@MainActor
final class UpdateChecker {
    struct UpdateInfo: Equatable, Sendable {
        let version: String
        let url: URL
        let notes: String
    }

    static let latestReleaseURL = URL(string: "https://api.github.com/repos/wuula/sideray/releases/latest")!
    private static let lastCheckKey = "SideRayLastUpdateCheck"
    private static let checkInterval: TimeInterval = 24 * 3600

    nonisolated static var currentVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.0.0"
    }

    private(set) var available: UpdateInfo?
    var onChange: (() -> Void)?

    /// Quiet background check after launch, throttled to once per 24 hours.
    func checkIfDue() {
        guard !Paths.isTestRun, Permissions.runningFromAppBundle else { return }
        let last = UserDefaults.standard.double(forKey: Self.lastCheckKey)
        if last > 0, Date().timeIntervalSince1970 - last < Self.checkInterval { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            guard !Task.isCancelled, let self else { return }
            _ = await self.checkNow()
        }
    }

    func checkNow() async -> Result<UpdateInfo?, Error> {
        var req = URLRequest(url: Self.latestReleaseURL)
        req.timeoutInterval = 10
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("SideRay/\(Self.currentVersion)", forHTTPHeaderField: "User-Agent")
        do {
            let (data, resp) = try await HTTPStreaming.session.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                return .failure(LLMError.stream(L10n.s("无响应", "No response")))
            }
            guard http.statusCode == 200 else {
                return .failure(LLMError.http(status: http.statusCode, body: String(decoding: data.prefix(160), as: UTF8.self)))
            }
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.lastCheckKey)
            guard let info = Self.parseRelease(data) else {
                available = nil
                onChange?()
                return .success(nil)
            }
            if Self.isNewer(info.version, than: Self.currentVersion) {
                available = info
                onChange?()
                return .success(info)
            } else {
                available = nil
                onChange?()
                return .success(nil)
            }
        } catch {
            return .failure(error)
        }
    }

    nonisolated static func parseRelease(_ data: Data) -> UpdateInfo? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = obj["tag_name"] as? String,
              let urlStr = obj["html_url"] as? String,
              let url = URL(string: urlStr) else { return nil }
        let clean = normalizeVersion(tag)
        guard !clean.isEmpty else { return nil }
        let notes = (obj["body"] as? String) ?? ""
        return UpdateInfo(version: clean, url: url, notes: notes)
    }

    nonisolated static func normalizeVersion(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("v") || s.hasPrefix("V") { s.removeFirst() }
        if let dash = s.firstIndex(of: "-") { s = String(s[..<dash]) }
        return s
    }

    /// True if `candidate` is strictly newer than `current` (semver major.minor.patch).
    nonisolated static func isNewer(_ candidate: String, than current: String) -> Bool {
        let a = normalizeVersion(candidate).split(separator: ".").compactMap { Int($0) }
        let b = normalizeVersion(current).split(separator: ".").compactMap { Int($0) }
        guard !a.isEmpty, !b.isEmpty else { return false }
        let count = max(a.count, b.count)
        for i in 0..<count {
            let av = i < a.count ? a[i] : 0
            let bv = i < b.count ? b[i] : 0
            if av != bv { return av > bv }
        }
        return false
    }
}
