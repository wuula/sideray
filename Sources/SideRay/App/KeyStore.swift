import Foundation
import Security
import Synchronization

/// API keys, one per provider instance name.
///
/// Stored in `~/.sideray/keys.json` (mode 0600), like `~/.aws/credentials` or `gh`'s hosts file.
/// Why not the login Keychain: with a self-signed (non-Team-ID) code signature the Keychain partition
/// list is keyed by cdhash, so every rebuild of the app re-triggers the "enter your login password"
/// prompt — and we read keys on every model call. Legacy Keychain items are still read once and then
/// migrated into the file. Lookup order: env `SIDERAY_KEY_<PROVIDER>` → memory cache → file → Keychain.
enum KeyStore {
    static let legacyKeychainService = "com.sideray.app"
    static var file: URL { Paths.home.appendingPathComponent("keys.json") }

    private static let cache = Mutex<[String: String]?>(nil)

    static func apiKey(for provider: String) -> String? {
        let envName = "SIDERAY_KEY_" + provider.uppercased().map { $0.isLetter || $0.isNumber ? $0 : "_" }
        if let v = ProcessInfo.processInfo.environment[String(envName)], !v.isEmpty { return v }
        if let v = loadAll()[provider] { return v }
        // Legacy: one-time Keychain read, then move it into the file so we never ask again.
        guard mayReadLegacyKeychain, let v = legacyKeychainKey(provider) else { return nil }
        _ = setAPIKey(v, for: provider)
        return v
    }

    @discardableResult
    static func setAPIKey(_ key: String, for provider: String) -> Bool {
        var all = loadAll()
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        all[provider] = trimmed.isEmpty ? nil : trimmed
        do {
            try FileManager.default.createDirectory(at: Paths.home, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let data = try JSONSerialization.data(withJSONObject: all, options: [.prettyPrinted, .sortedKeys])
            // Atomic 0600 write: create a sibling temp file with O_CREAT + 0600 so plaintext secrets
            // are never written to a 0644 temp file (unlike Data.write(options: .atomic)).
            let tmp = file.deletingLastPathComponent().appendingPathComponent(".keys-\(UUID().uuidString).tmp")
            let fd = open(tmp.path, O_WRONLY | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR)
            guard fd >= 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            do {
                let fh = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                try fh.write(contentsOf: data)
                try fh.synchronize()
                try fh.close()
                if rename(tmp.path, file.path) != 0 {
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                }
            } catch {
                try? FileManager.default.removeItem(at: tmp)
                throw error
            }
            cache.withLock { $0 = all }
            return true
        } catch {
            Log.app.error("key store write failed: \(String(describing: error), privacy: .public)")
            return false
        }
    }

    static func hasKey(for provider: String) -> Bool {
        let envName = "SIDERAY_KEY_" + provider.uppercased().map { $0.isLetter || $0.isNumber ? $0 : "_" }
        if let v = ProcessInfo.processInfo.environment[String(envName)], !v.isEmpty { return true }
        return loadAll()[provider] != nil      // never touches the Keychain (menus call this a lot)
    }

    /// The Keychain is only a migration source: consulted solely by the real app home before
    /// keys.json exists. Never for `SIDERAY_HOME` dev/test runs (a temp home has no keys.json and would
    /// otherwise pop the "enter your login password" dialog), and never again once the file exists.
    static var mayReadLegacyKeychain: Bool {
        let overridden = !(ProcessInfo.processInfo.environment["SIDERAY_HOME"] ?? "").isEmpty
        return !overridden && !FileManager.default.fileExists(atPath: file.path)
    }

    /// Re-read the file on next access (after an external edit).
    static func invalidate() { cache.withLock { $0 = nil } }

    private static func loadAll() -> [String: String] {
        if let c = cache.withLock({ $0 }) { return c }
        let all = (try? Data(contentsOf: file)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: String] } ?? [:]
        cache.withLock { $0 = all }
        return all
    }

    private static func legacyKeychainKey(_ provider: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: legacyKeychainService,
            kSecAttrAccount as String: provider,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
