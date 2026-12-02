import Foundation

public struct RimeInstallationConfig: Equatable, Sendable {
    public let installationId: String
    public let syncDir: String?

    public init(installationId: String, syncDir: String? = nil) {
        self.installationId = installationId
        self.syncDir = syncDir
    }

    public static func parse(_ yamlText: String) -> RimeInstallationConfig? {
        var installationId: String?
        var syncDir: String?

        for rawLine in yamlText.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("#") {
                continue
            }
            guard let colonIndex = trimmed.firstIndex(of: ":") else {
                continue
            }
            let key = trimmed[..<colonIndex].trimmingCharacters(in: .whitespacesAndNewlines)
            let rawValue = String(trimmed[trimmed.index(after: colonIndex)...])
            let value = cleanYAMLValue(rawValue)
            guard !value.isEmpty else { continue }

            if key == "installation_id" {
                installationId = value
            } else if key == "sync_dir" {
                syncDir = value
            }
        }

        guard let id = installationId, !id.isEmpty else {
            return nil
        }
        return RimeInstallationConfig(installationId: id, syncDir: syncDir)
    }

    private static func cleanYAMLValue(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("\"") {
            if let endQuote = trimmed.dropFirst().firstIndex(of: "\"") {
                return String(trimmed[trimmed.index(after: trimmed.startIndex)..<endQuote])
            }
        } else if trimmed.hasPrefix("'") {
            if let endQuote = trimmed.dropFirst().firstIndex(of: "'") {
                return String(trimmed[trimmed.index(after: trimmed.startIndex)..<endQuote])
            }
        }
        let withoutComment: Substring
        if let commentIndex = trimmed.firstIndex(of: "#") {
            withoutComment = trimmed[..<commentIndex]
        } else {
            withoutComment = trimmed[...]
        }
        return withoutComment.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public enum RimeSyncSafety {
    private static let headerMarker = "# Rime user dictionary"

    public static func isValidUserDbText(_ data: Data) -> Bool {
        guard !data.isEmpty else { return false }
        let sample = data.prefix(4096)
        guard let text = String(data: sample, encoding: .utf8) else {
            return false
        }
        return text.contains(headerMarker)
    }

    public static func isValidUserDbFile(at url: URL) -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? Int64,
              size > 0,
              let handle = try? FileHandle(forReadingFrom: url) else {
            return false
        }
        defer { try? handle.close() }
        let prefixData = handle.readData(ofLength: 4096)
        return isValidUserDbText(prefixData)
    }

    /// Blocks uploading a suspiciously shrunken local userdb over a much larger remote snapshot.
    public static func shouldBlockRegressionUpload(localSize: Int64, remoteSize: Int64?) -> Bool {
        guard let remote = remoteSize, remote >= 4096 else {
            return false
        }
        return localSize * 2 < remote
    }

    /// Decides whether the remote snapshot for self device should be staged locally for Rime to merge first.
    public static func shouldRecoverRemoteSelfFile(
        localSize: Int64?,
        remoteSize: Int64,
        hasUploadedBaseline: Bool
    ) -> Bool {
        guard remoteSize > 0 else { return false }
        guard let local = localSize, local > 0 else {
            return true
        }
        if !hasUploadedBaseline && remoteSize >= 4096 && local * 2 < remoteSize {
            return true
        }
        return false
    }
}

public struct RimeDictManifest: Codable, Equatable, Sendable {
    public let version: String
    public let sha256: String
    public let size: Int64?
    public let updatedAt: String?
    public let fileName: String?

    public init(
        version: String,
        sha256: String,
        size: Int64? = nil,
        updatedAt: String? = nil,
        fileName: String? = nil
    ) {
        self.version = version
        self.sha256 = sha256
        self.size = size
        self.updatedAt = updatedAt
        self.fileName = fileName
    }
}

public enum RimeStaticDictSafety {
    private static let protectedExactNames: Set<String> = [
        "installation.yaml",
        "user.yaml",
        "default.custom.yaml",
        "weasel.custom.yaml",
        "squirrel.custom.yaml",
        "custom_phrase.txt"
    ]
    private static let protectedTopDirs: Set<String> = ["sync", "build"]

    public static func isSafeArchiveEntryPath(_ entryPath: String) -> Bool {
        let trimmed = entryPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.hasPrefix("/") || trimmed.hasPrefix("\\") {
            return false
        }
        let norm = trimmed.replacingOccurrences(of: "\\", with: "/")
        if norm.count >= 2 {
            let second = norm[norm.index(after: norm.startIndex)]
            if second == ":" && norm.first?.isLetter == true {
                return false
            }
        }
        let parts = norm.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        for p in parts where p.isEmpty || p == "." || p == ".." {
            return false
        }
        return true
    }

    public static func isProtectedPath(_ relativePath: String) -> Bool {
        guard isSafeArchiveEntryPath(relativePath) else {
            return true
        }
        let norm = relativePath
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "/")
        let parts = norm.split(separator: "/").map(String.init)
        guard let first = parts.first?.lowercased(),
              let leaf = parts.last?.lowercased() else {
            return true
        }
        if first.hasPrefix(".") || protectedTopDirs.contains(first) || first.hasSuffix(".userdb") {
            return true
        }
        if protectedExactNames.contains(leaf) {
            return true
        }
        if leaf.hasSuffix(".custom.yaml") || leaf.hasSuffix(".userdb.txt") {
            return true
        }
        return false
    }
}
