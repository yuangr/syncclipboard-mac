import Foundation
import OSLog

public final class Preferences {
    public static let shared = Preferences()
    private let logger = Logger(subsystem: "xyz.jericx.syncclipboard.mac", category: "Preferences")

    private let userDefaults = UserDefaults.standard
    private let serverUrlKey = "server_url"
    private let usernameKey = "username"
    private let syncEnabledKey = "sync_enabled"
    private let maxFileBytesKey = "max_file_bytes"
    private let pollIntervalSecondsKey = "poll_interval_seconds"
    private let rimeSyncEnabledKey = "rime_sync_enabled"
    private let rimeWebDavUrlKey = "rime_webdav_url"
    private let rimeWebDavUsernameKey = "rime_webdav_username"
    private let rimeSyncIntervalHoursKey = "rime_sync_interval_hours"
    private let rimeLastSyncTimestampKey = "rime_last_sync_timestamp"
    private let rimeLastSyncSummaryKey = "rime_last_sync_summary"
    private let rimeUploadedHashesKey = "rime_uploaded_hashes"
    private let rimeRemoteCacheKey = "rime_remote_cache"
    private let rimeAppliedDictVersionKey = "rime_applied_dict_version"

    public var serverUrl: String {
        get {
            userDefaults.string(forKey: serverUrlKey) ?? ""
        }
        set {
            var url = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            while url.hasSuffix("/") {
                url.removeLast()
            }
            userDefaults.set(url, forKey: serverUrlKey)
        }
    }

    public var username: String {
        get {
            userDefaults.string(forKey: usernameKey) ?? ""
        }
        set {
            userDefaults.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: usernameKey)
        }
    }

    public var password: String {
        get {
            if let pw = KeychainHelper.getPassword(for: username), !pw.isEmpty {
                return pw
            }
            return ""
        }
        set {
            KeychainHelper.savePassword(newValue, for: username)
        }
    }

    public var isSyncEnabled: Bool {
        get {
            if userDefaults.object(forKey: syncEnabledKey) == nil {
                return true
            }
            return userDefaults.bool(forKey: syncEnabledKey)
        }
        set {
            userDefaults.set(newValue, forKey: syncEnabledKey)
        }
    }

    public var maxFileSizeBytes: Int64 {
        get {
            let val = userDefaults.integer(forKey: maxFileBytesKey)
            return val > 0 ? Int64(val) : 20 * 1024 * 1024 // 20MB default
        }
        set {
            userDefaults.set(newValue, forKey: maxFileBytesKey)
        }
    }

    public var pollIntervalSeconds: TimeInterval {
        get {
            let val = userDefaults.double(forKey: pollIntervalSecondsKey)
            return val > 0 ? val : 3.0 // 3 seconds default fallback poll
        }
        set {
            userDefaults.set(newValue, forKey: pollIntervalSecondsKey)
        }
    }

    // MARK: - Rime WebDAV Sync Preferences

    public var rimeSyncEnabled: Bool {
        get {
            userDefaults.bool(forKey: rimeSyncEnabledKey)
        }
        set {
            userDefaults.set(newValue, forKey: rimeSyncEnabledKey)
        }
    }

    public var rimeWebDavUrl: String {
        get {
            userDefaults.string(forKey: rimeWebDavUrlKey) ?? ""
        }
        set {
            var url = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            while url.hasSuffix("/") {
                url.removeLast()
            }
            userDefaults.set(url, forKey: rimeWebDavUrlKey)
        }
    }

    public var rimeWebDavUsername: String {
        get {
            userDefaults.string(forKey: rimeWebDavUsernameKey) ?? ""
        }
        set {
            userDefaults.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: rimeWebDavUsernameKey)
        }
    }

    public var rimeWebDavPassword: String {
        get {
            let account = rimeKeychainAccount
            guard !account.isEmpty, let pw = KeychainHelper.getPassword(for: account) else {
                return ""
            }
            return pw
        }
        set {
            let account = rimeKeychainAccount
            guard !account.isEmpty else { return }
            KeychainHelper.savePassword(newValue, for: account)
        }
    }

    private var rimeKeychainAccount: String {
        let user = rimeWebDavUsername
        guard !user.isEmpty else { return "" }
        return "rime_webdav:\(user)"
    }

    public var rimeSyncIntervalHours: Int {
        get {
            if userDefaults.object(forKey: rimeSyncIntervalHoursKey) == nil {
                return 24
            }
            return userDefaults.integer(forKey: rimeSyncIntervalHoursKey)
        }
        set {
            userDefaults.set(newValue, forKey: rimeSyncIntervalHoursKey)
        }
    }

    public var rimeLastSyncTimestamp: TimeInterval {
        get {
            userDefaults.double(forKey: rimeLastSyncTimestampKey)
        }
        set {
            userDefaults.set(newValue, forKey: rimeLastSyncTimestampKey)
        }
    }

    public var rimeLastSyncSummary: String {
        get {
            userDefaults.string(forKey: rimeLastSyncSummaryKey) ?? "未同步"
        }
        set {
            userDefaults.set(newValue, forKey: rimeLastSyncSummaryKey)
        }
    }

    public var rimeUploadedHashes: [String: String] {
        get { loadStringDict(forKey: rimeUploadedHashesKey) }
        set { saveStringDict(newValue, forKey: rimeUploadedHashesKey) }
    }

    public var rimeRemoteCache: [String: String] {
        get { loadStringDict(forKey: rimeRemoteCacheKey) }
        set { saveStringDict(newValue, forKey: rimeRemoteCacheKey) }
    }

    public var rimeAppliedDictVersion: String {
        get { userDefaults.string(forKey: rimeAppliedDictVersionKey) ?? "" }
        set { userDefaults.set(newValue, forKey: rimeAppliedDictVersionKey) }
    }

    public var maskedRimeWebDavUrl: String {
        guard let url = URL(string: rimeWebDavUrl), let host = url.host else { return "invalid-url" }
        return "\(url.scheme ?? "https")://\(host):\(url.port.map { String($0) } ?? "")"
    }

    private func loadStringDict(forKey key: String) -> [String: String] {
        guard let data = userDefaults.data(forKey: key),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: String] else {
            return [:]
        }
        return dict
    }

    private func saveStringDict(_ dict: [String: String], forKey key: String) {
        if let data = try? JSONSerialization.data(withJSONObject: dict) {
            userDefaults.set(data, forKey: key)
        }
    }

    private init() {
        migrateFromExistingConfigIfNeeded()
    }

    /// Automatically migrates settings from the official Avalonia SyncClipboard.json if present and Keychain is empty
    private func migrateFromExistingConfigIfNeeded() {
        if !password.isEmpty {
            return
        }

        let home = FileManager.default.homeDirectoryForCurrentUser
        let oldConfigPath = home.appendingPathComponent("Library/Application Support/SyncClipboard/SyncClipboard.json")
        guard FileManager.default.fileExists(atPath: oldConfigPath.path) else { return }

        do {
            let data = try Data(contentsOf: oldConfigPath)
            if let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
               let savedAccounts = json["SavedAccounts"] as? [String: Any],
               let syncAccounts = savedAccounts["SyncClipboard"] as? [String: Any],
               let account1 = syncAccounts["1"] as? [String: Any] {
                
                if let remoteURL = account1["RemoteURL"] as? String, !remoteURL.isEmpty {
                    self.serverUrl = remoteURL
                }
                if let user = account1["UserName"] as? String, !user.isEmpty {
                    self.username = user
                }
                if let pass = account1["Password"] as? String, !pass.isEmpty {
                    self.password = pass
                }
                logger.info("Successfully imported existing credentials from official SyncClipboard configuration.")
            }
        } catch {
            logger.error("Failed to auto-migrate old config: \(error.localizedDescription)")
        }
    }

    /// Base64 Basic Authorization Header string
    public var basicAuthHeader: String {
        let authString = "\(username):\(password)"
        guard let data = authString.data(using: .utf8) else { return "" }
        return "Basic \(data.base64EncodedString())"
    }

    /// Returns a masked server URL for safe logging (no credentials)
    public var maskedServerUrl: String {
        guard let url = URL(string: serverUrl), let host = url.host else { return "invalid-url" }
        return "\(url.scheme ?? "https")://\(host):\(url.port.map { String($0) } ?? "")"
    }
}
