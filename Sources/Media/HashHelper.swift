import Foundation
import CryptoKit

public enum HashHelper {
    /// Computes uppercase SHA256 hex string for given Data
    public static func sha256(data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02X", $0) }.joined()
    }

    /// Computes uppercase SHA256 hex string for a file at given URL (streamed to avoid huge memory allocations)
    public static func sha256(fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }

        var hasher = SHA256()
        let bufferSize = 64 * 1024 // 64KB buffer
        while autoreleasepool(invoking: {
            let chunk = handle.readData(ofLength: bufferSize)
            if chunk.isEmpty { return false }
            hasher.update(data: chunk)
            return true
        }) {}

        let digest = hasher.finalize()
        return digest.map { String(format: "%02X", $0) }.joined()
    }

    /// Calculates Hash for TextProfile strictly following docs/Hash.md:
    /// Hash = SHA256(UTF8(text))
    public static func textHash(text: String) -> String {
        guard let data = text.data(using: .utf8) else { return "" }
        return sha256(data: data)
    }

    /// Calculates Hashes for ImageProfile & FileProfile strictly following docs/Hash.md:
    /// ContentHash = SHA256(FileContent)
    /// CombinedString = FileName + "|" + ToUpperCase(ContentHash)
    /// ProfileHash = SHA256(UTF8(CombinedString))
    public static func fileProfileHashes(fileName: String, fileURL: URL) throws -> (contentHash: String, profileHash: String) {
        let contentHash = try sha256(fileURL: fileURL)
        let combinedString = "\(fileName)|\(contentHash)"
        guard let combinedData = combinedString.data(using: .utf8) else {
            throw NSError(domain: "HashHelper", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to encode combined string"])
        }
        let profileHash = sha256(data: combinedData)
        return (contentHash: contentHash, profileHash: profileHash)
    }

    /// Calculates Hashes for ImageProfile from in-memory Data (used for small images)
    public static func fileProfileHashes(fileName: String, data: Data) -> (contentHash: String, profileHash: String) {
        let contentHash = sha256(data: data)
        let combinedString = "\(fileName)|\(contentHash)"
        guard let combinedData = combinedString.data(using: .utf8) else {
            return (contentHash: contentHash, profileHash: "")
        }
        let profileHash = sha256(data: combinedData)
        return (contentHash: contentHash, profileHash: profileHash)
    }

    /// Case-insensitive hash equality check
    public static func areEqual(_ hash1: String?, _ hash2: String?) -> Bool {
        guard let h1 = hash1, let h2 = hash2 else { return false }
        return h1.caseInsensitiveCompare(h2) == .orderedSame
    }
}
