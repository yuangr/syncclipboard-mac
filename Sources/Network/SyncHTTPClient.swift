import Foundation
import OSLog

public final class SyncHTTPClient {
    public static let shared = SyncHTTPClient()
    private let logger = Logger(subsystem: "xyz.jericx.syncclipboard.mac", category: "SyncHTTPClient")
    private let session: URLSession

    private init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 60
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: config)
    }

    private var prefs: Preferences {
        return Preferences.shared
    }

    private func encodePathSegment(_ value: String) -> String? {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/\\")
        return value.addingPercentEncoding(withAllowedCharacters: allowed)
    }

    private func makeRequest(endpoint: String, method: String = "GET") -> URLRequest? {
        let baseUrl = prefs.serverUrl
        guard let base = URL(string: baseUrl),
              let scheme = base.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              base.host != nil,
              let url = URL(string: "\(baseUrl)\(endpoint)") else {
            logger.error("SyncClipboard server URL is missing or invalid.")
            return nil
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(prefs.basicAuthHeader, forHTTPHeaderField: "Authorization")
        request.setValue("SyncClipboard-macOS/1.0", forHTTPHeaderField: "User-Agent")
        return request
    }

    // MARK: - Server Version & Health Check

    public func getVersion() async throws -> String {
        guard var req = makeRequest(endpoint: "/api/version") else {
            throw URLError(.badURL)
        }
        req.httpMethod = "GET"

        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        guard http.statusCode == 200 else {
            throw NSError(domain: "SyncHTTPClient", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "Server returned HTTP \(http.statusCode)"])
        }

        let ver = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return ver.replacingOccurrences(of: "\"", with: "")
    }

    // MARK: - Profile Sync (GET/PUT SyncClipboard.json)

    public func getCurrentProfile() async throws -> ProfileDto? {
        guard var req = makeRequest(endpoint: "/SyncClipboard.json") else {
            throw URLError(.badURL)
        }
        req.httpMethod = "GET"

        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        if http.statusCode == 404 {
            return nil
        }
        guard http.statusCode == 200 else {
            throw NSError(domain: "SyncHTTPClient", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode) on GET SyncClipboard.json"])
        }

        let decoder = JSONDecoder()
        return try decoder.decode(ProfileDto.self, from: data)
    }

    public func putProfile(_ dto: ProfileDto) async throws {
        guard var req = makeRequest(endpoint: "/SyncClipboard.json", method: "PUT") else {
            throw URLError(.badURL)
        }
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let encoder = JSONEncoder()
        req.httpBody = try encoder.encode(dto)

        let (_, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        guard (200...299).contains(http.statusCode) else {
            throw NSError(domain: "SyncHTTPClient", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode) on PUT SyncClipboard.json"])
        }
    }

    // MARK: - File Transfer (Streamed)

    /// Streamed upload of a binary file (e.g. image) to /file/{fileName} directly from disk
    public func uploadFile(from fileURL: URL, fileName: String) async throws {
        guard let escapedFileName = encodePathSegment(fileName) else {
            throw URLError(.badURL)
        }
        guard var req = makeRequest(endpoint: "/file/\(escapedFileName)", method: "PUT") else {
            throw URLError(.badURL)
        }
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")

        let (_, response) = try await session.upload(for: req, fromFile: fileURL)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        guard (200...299).contains(http.statusCode) else {
            throw NSError(domain: "SyncHTTPClient", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode) on PUT /file/\(fileName)"])
        }
    }

    /// Streamed download of a binary file from /file/{fileName} directly into a local destination file URL
    public func downloadFile(fileName: String, to destinationURL: URL) async throws {
        guard let escapedFileName = encodePathSegment(fileName) else {
            throw URLError(.badURL)
        }
        guard let req = makeRequest(endpoint: "/file/\(escapedFileName)", method: "GET") else {
            throw URLError(.badURL)
        }

        let (tempURL, response) = try await session.download(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        guard (200...299).contains(http.statusCode) else {
            throw NSError(domain: "SyncHTTPClient", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode) on GET /file/\(fileName)"])
        }

        try? FileManager.default.removeItem(at: destinationURL)
        try FileManager.default.moveItem(at: tempURL, to: destinationURL)
    }
}
