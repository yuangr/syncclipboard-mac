import Foundation

public struct WebDAVResource: Equatable, Sendable {
    public let name: String
    public let href: String
    public let isDirectory: Bool
    public let contentLength: Int64?
    public let etag: String?
    public let lastModified: String?

    public init(
        name: String,
        href: String,
        isDirectory: Bool,
        contentLength: Int64? = nil,
        etag: String? = nil,
        lastModified: String? = nil
    ) {
        self.name = name
        self.href = href
        self.isDirectory = isDirectory
        self.contentLength = contentLength
        self.etag = etag
        self.lastModified = lastModified
    }
}

public enum WebDAVError: LocalizedError {
    case invalidURL
    case notFound
    case httpError(Int, String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Invalid WebDAV URL"
        case .notFound:
            return "WebDAV resource not found (404)"
        case .httpError(let code, let detail):
            return detail.isEmpty ? "WebDAV HTTP \(code)" : "WebDAV HTTP \(code): \(detail)"
        }
    }
}

public final class WebDAVClient: @unchecked Sendable {
    public let baseURL: URL
    private let username: String
    private let password: String
    private let session: URLSession

    public init(baseURL: URL, username: String, password: String) {
        var normalized = baseURL.absoluteString
        while normalized.hasSuffix("/") {
            normalized.removeLast()
        }
        self.baseURL = URL(string: normalized) ?? baseURL
        self.username = username
        self.password = password

        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 120
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: config)
    }

    private var authHeaderValue: String? {
        guard !username.isEmpty || !password.isEmpty else { return nil }
        let raw = "\(username):\(password)"
        guard let data = raw.data(using: .utf8) else { return nil }
        return "Basic \(data.base64EncodedString())"
    }

    private func targetURL(for relativePath: String, isDirectory: Bool = false) -> URL? {
        let segments = relativePath
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)
        var url = baseURL
        for segment in segments {
            url.appendPathComponent(segment, isDirectory: false)
        }
        if isDirectory && !url.absoluteString.hasSuffix("/") {
            url = URL(string: url.absoluteString + "/") ?? url
        }
        return url
    }

    private func makeRequest(url: URL, method: String) -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = method
        if let auth = authHeaderValue {
            req.setValue(auth, forHTTPHeaderField: "Authorization")
        }
        req.setValue("SyncClipboard-macOS/1.0", forHTTPHeaderField: "User-Agent")
        return req
    }

    public func propfind(path: String) async throws -> [WebDAVResource] {
        guard let url = targetURL(for: path, isDirectory: true) else {
            throw WebDAVError.invalidURL
        }
        var req = makeRequest(url: url, method: "PROPFIND")
        req.setValue("1", forHTTPHeaderField: "Depth")
        req.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.httpBody = """
        <?xml version="1.0" encoding="utf-8"?>
        <d:propfind xmlns:d="DAV:">
          <d:prop>
            <d:resourcetype/>
            <d:getcontentlength/>
            <d:getetag/>
            <d:getlastmodified/>
          </d:prop>
        </d:propfind>
        """.data(using: .utf8)

        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        if http.statusCode == 404 {
            throw WebDAVError.notFound
        }
        guard (200...299).contains(http.statusCode) else {
            throw WebDAVError.httpError(http.statusCode, "PROPFIND \(path)")
        }
        return Self.parsePropfindXML(data, baseURL: url)
    }

    public func ensureCollection(path: String) async throws {
        guard let url = targetURL(for: path, isDirectory: true) else {
            throw WebDAVError.invalidURL
        }
        let req = makeRequest(url: url, method: "MKCOL")
        let (_, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        // 200/201/204 created; 301/405 already exists on common WebDAV servers
        guard (200...299).contains(http.statusCode) || http.statusCode == 301 || http.statusCode == 405 else {
            throw WebDAVError.httpError(http.statusCode, "MKCOL \(path)")
        }
    }

    public func downloadData(path: String, maxBytes: Int = 5 * 1024 * 1024) async throws -> Data {
        guard let url = targetURL(for: path, isDirectory: false) else {
            throw WebDAVError.invalidURL
        }
        let req = makeRequest(url: url, method: "GET")
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        if http.statusCode == 404 {
            throw WebDAVError.notFound
        }
        guard (200...299).contains(http.statusCode) else {
            throw WebDAVError.httpError(http.statusCode, "GET \(path)")
        }
        if data.count > maxBytes {
            throw WebDAVError.httpError(413, "GET \(path) exceeds max size (\(data.count))")
        }
        return data
    }

    public func download(path: String, to destinationURL: URL) async throws {
        guard let url = targetURL(for: path, isDirectory: false) else {
            throw WebDAVError.invalidURL
        }
        let req = makeRequest(url: url, method: "GET")
        let (tempURL, response) = try await session.download(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        if http.statusCode == 404 {
            throw WebDAVError.notFound
        }
        guard (200...299).contains(http.statusCode) else {
            throw WebDAVError.httpError(http.statusCode, "GET \(path)")
        }
        try? FileManager.default.removeItem(at: destinationURL)
        try FileManager.default.moveItem(at: tempURL, to: destinationURL)
    }

    public func putFile(from fileURL: URL, path: String) async throws {
        guard let url = targetURL(for: path, isDirectory: false) else {
            throw WebDAVError.invalidURL
        }
        var req = makeRequest(url: url, method: "PUT")
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let (_, response) = try await session.upload(for: req, fromFile: fileURL)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        guard (200...299).contains(http.statusCode) else {
            throw WebDAVError.httpError(http.statusCode, "PUT \(path)")
        }
    }

    /// Moves a WebDAV resource and returns the HTTP status code so callers can handle servers without MOVE support.
    public func move(from sourcePath: String, to destinationPath: String) async throws -> Int {
        guard let sourceURL = targetURL(for: sourcePath, isDirectory: false),
              let destURL = targetURL(for: destinationPath, isDirectory: false) else {
            throw WebDAVError.invalidURL
        }
        var req = makeRequest(url: sourceURL, method: "MOVE")
        req.setValue(destURL.absoluteString, forHTTPHeaderField: "Destination")
        req.setValue("T", forHTTPHeaderField: "Overwrite")
        let (_, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        return http.statusCode
    }

    public func delete(path: String) async {
        guard let url = targetURL(for: path, isDirectory: false) else { return }
        let req = makeRequest(url: url, method: "DELETE")
        _ = try? await session.data(for: req)
    }

    public static func parsePropfindXML(_ data: Data, baseURL: URL) -> [WebDAVResource] {
        let delegate = PropfindXMLParserDelegate(baseURL: baseURL)
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldReportNamespacePrefixes = false
        parser.delegate = delegate
        parser.parse()
        return delegate.resources
    }
}

private final class PropfindXMLParserDelegate: NSObject, XMLParserDelegate {
    private let normalizedBasePath: String
    var resources: [WebDAVResource] = []

    private var insideResponse = false
    private var insidePropstat = false
    private var currentHref = ""
    private var currentIsDirectory = false
    private var currentLength: Int64?
    private var currentEtag: String?
    private var currentLastModified: String?
    private var currentText = ""
    private var elementStack: [String] = []

    init(baseURL: URL) {
        self.normalizedBasePath = Self.normalizePath(baseURL.path)
    }

    private static func localName(_ elementName: String) -> String {
        if let idx = elementName.lastIndex(of: ":") {
            return String(elementName[elementName.index(after: idx)...]).lowercased()
        }
        return elementName.lowercased()
    }

    private static func normalizePath(_ rawPath: String) -> String {
        let decoded = rawPath.removingPercentEncoding ?? rawPath
        var p = decoded
        while p.count > 1 && p.hasSuffix("/") {
            p.removeLast()
        }
        return p
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let name = Self.localName(elementName)
        elementStack.append(name)
        currentText = ""

        if name == "response" {
            insideResponse = true
            insidePropstat = false
            currentHref = ""
            currentIsDirectory = false
            currentLength = nil
            currentEtag = nil
            currentLastModified = nil
        } else if insideResponse && name == "propstat" {
            insidePropstat = true
        } else if insideResponse && insidePropstat && name == "collection" {
            currentIsDirectory = true
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentText += string
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let name = Self.localName(elementName)
        let trimmed = currentText.trimmingCharacters(in: .whitespacesAndNewlines)

        if insideResponse {
            switch name {
            case "href":
                if !trimmed.isEmpty {
                    currentHref = trimmed
                }
            case "getcontentlength":
                if let val = Int64(trimmed) {
                    currentLength = val
                }
            case "getetag":
                if !trimmed.isEmpty {
                    currentEtag = trimmed
                }
            case "getlastmodified":
                if !trimmed.isEmpty {
                    currentLastModified = trimmed
                }
            case "propstat":
                insidePropstat = false
            case "response":
                appendCurrentResourceIfChild()
                insideResponse = false
            default:
                break
            }
        }

        if !elementStack.isEmpty {
            elementStack.removeLast()
        }
        currentText = ""
    }

    private func appendCurrentResourceIfChild() {
        guard !currentHref.isEmpty else { return }
        let rawPath: String
        if let hrefURL = URL(string: currentHref), hrefURL.scheme != nil {
            rawPath = hrefURL.path
        } else {
            rawPath = currentHref
        }

        let normalizedItemPath = Self.normalizePath(rawPath)
        guard normalizedItemPath != normalizedBasePath else {
            return
        }

        let isDir = currentIsDirectory || currentHref.hasSuffix("/")
        let lastSegment = normalizedItemPath.split(separator: "/").last.map(String.init) ?? ""
        let decodedName = lastSegment.removingPercentEncoding ?? lastSegment
        guard !decodedName.isEmpty, decodedName != ".", decodedName != ".." else {
            return
        }

        resources.append(
            WebDAVResource(
                name: decodedName,
                href: currentHref,
                isDirectory: isDir,
                contentLength: currentLength,
                etag: currentEtag,
                lastModified: currentLastModified
            )
        )
    }
}
