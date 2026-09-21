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
