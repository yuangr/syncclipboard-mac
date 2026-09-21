import Foundation
import OSLog

public final class SignalRService: @unchecked Sendable {
    public static let shared = SignalRService()
    private let logger = Logger(subsystem: "xyz.jericx.syncclipboard.mac", category: "SignalRService")

    public var onProfileChanged: ((ProfileDto) -> Void)?
    public var onConnected: (() -> Void)?
    public var onDisconnected: ((String) -> Void)?

    private var webSocketTask: URLSessionWebSocketTask?
    private var webSocketSession: URLSession?
    private var pingTimer: Timer?
    private var handshakeTimeoutWorkItem: DispatchWorkItem?
    private var serverTimeoutWorkItem: DispatchWorkItem?
    private var reconnectWorkItem: DispatchWorkItem?
    private var isConnected = false
    private var isConnecting = false
    private var shouldReconnect = true
    private var retryCount = 0
    private var connectionGeneration: UInt64 = 0
    private let recordSeparator = "\u{1e}"
    private var buffer = ""
    private let handshakeTimeout: TimeInterval = 10
    private let serverTimeout: TimeInterval = 45

    private init() {}

    private struct NegotiateResponse: Codable {
        let connectionId: String?
        let connectionToken: String?
    }

    public func start() {
        shouldReconnect = true
        connect()
    }

    public func stop() {
        shouldReconnect = false
        connectionGeneration &+= 1
        isConnected = false
        isConnecting = false
        stopPing()
        cancelConnectionTimeouts()
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil
        webSocketTask?.cancel(with: .normalClosure, reason: nil)
        webSocketTask = nil
        webSocketSession?.invalidateAndCancel()
        webSocketSession = nil
        buffer = ""
    }

    private func connect() {
        guard !isConnecting, !isConnected else { return }
        connectionGeneration &+= 1
        let generation = connectionGeneration
        isConnecting = true

        Task {
            do {
                let token = try await negotiate()
                await MainActor.run {
                    guard self.shouldReconnect, self.connectionGeneration == generation else { return }
                    self.startWebSocket(token: token, generation: generation)
                }
            } catch {
                await MainActor.run {
                    guard self.shouldReconnect, self.connectionGeneration == generation else { return }
                    self.isConnecting = false
                    self.isConnected = false
                    self.logger.error("SignalR Negotiate failed: \(error.localizedDescription)")
                    self.onDisconnected?(error.localizedDescription)
                    self.scheduleReconnect()
                }
            }
        }
    }

    private func negotiate() async throws -> String {
        let prefs = Preferences.shared
        guard let url = URL(string: "\(prefs.serverUrl)/SyncClipboardHub/negotiate?negotiateVersion=1") else {
            throw URLError(.badURL)
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue(prefs.basicAuthHeader, forHTTPHeaderField: "Authorization")
        req.setValue("SyncClipboard-macOS/1.0", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        guard http.statusCode == 200 else {
            throw NSError(domain: "SignalRService", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "Negotiate returned HTTP \(http.statusCode)"])
        }

        let neg = try JSONDecoder().decode(NegotiateResponse.self, from: data)
        guard let token = neg.connectionToken ?? neg.connectionId, !token.isEmpty else {
            throw NSError(domain: "SignalRService", code: 1, userInfo: [NSLocalizedDescriptionKey: "Negotiate response did not contain a connection token"])
        }
        return token
    }

    private func startWebSocket(token: String, generation: UInt64) {
        let prefs = Preferences.shared
        guard let serverURL = URL(string: prefs.serverUrl),
              var components = URLComponents(url: serverURL, resolvingAgainstBaseURL: false) else {
            handleDisconnect(reason: "Invalid server URL", generation: generation)
            return
        }
        components.scheme = serverURL.scheme == "https" ? "wss" : "ws"
        let basePath = components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path
        components.path = "\(basePath)/SyncClipboardHub"
        components.queryItems = [URLQueryItem(name: "id", value: token)]

        guard let wsUrl = components.url else {
            logger.error("Invalid WebSocket URL")
            handleDisconnect(reason: "Invalid WebSocket URL", generation: generation)
            return
        }

        var req = URLRequest(url: wsUrl)
        req.setValue(prefs.basicAuthHeader, forHTTPHeaderField: "Authorization")
        req.setValue("SyncClipboard-macOS/1.0", forHTTPHeaderField: "User-Agent")

        let session = URLSession(configuration: .default)
        let ws = session.webSocketTask(with: req)
        self.webSocketSession = session
        self.webSocketTask = ws
        self.buffer = ""
        ws.resume()

        scheduleHandshakeTimeout(generation: generation)
        sendHandshake(generation: generation)
    }

    private func sendHandshake(generation: UInt64) {
        let handshake = "{\"protocol\":\"json\",\"version\":1}\(recordSeparator)"
        webSocketTask?.send(.string(handshake)) { [weak self] error in
            guard let service = self else { return }
            DispatchQueue.main.async {
                guard service.connectionGeneration == generation else { return }
                if let error = error {
                    service.logger.error("Failed to send SignalR handshake: \(error.localizedDescription)")
                    service.handleDisconnect(reason: error.localizedDescription, generation: generation)
                    return
                }
                service.listen(generation: generation)
            }
        }
    }

    private func listen(generation: UInt64) {
        webSocketTask?.receive { [weak self] result in
            guard let service = self else { return }
            DispatchQueue.main.async {
                guard service.connectionGeneration == generation else { return }
                switch result {
                case .failure(let error):
                    service.logger.warning("SignalR receive error: \(error.localizedDescription)")
                    service.handleDisconnect(reason: error.localizedDescription, generation: generation)
                case .success(let message):
                    switch message {
                    case .string(let text):
                        service.processIncomingMessage(text, generation: generation)
                    case .data(let data):
                        if let text = String(data: data, encoding: .utf8) {
                            service.processIncomingMessage(text, generation: generation)
                        }
                    @unknown default:
                        break
                    }
                    service.listen(generation: generation)
                }
            }
        }
    }

    private func processIncomingMessage(_ text: String, generation: UInt64) {
        noteServerActivity(generation: generation)
        buffer.append(text)
        let parts = buffer.components(separatedBy: recordSeparator)
        // Keep the last part in buffer (might be incomplete if message was fragmented)
        buffer = parts.last ?? ""

        for part in parts.dropLast() {
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }

            let jsonData = trimmed.data(using: .utf8)
            let json = jsonData.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }

            if let handshakeError = json?["error"] as? String {
                handleDisconnect(reason: "SignalR handshake failed: \(handshakeError)", generation: generation)
                return
            }

            // Handshake response: {}
            if trimmed == "{}" {
                DispatchQueue.main.async {
                    guard self.shouldReconnect,
                          self.connectionGeneration == generation,
                          self.isConnecting else { return }
                    self.handshakeTimeoutWorkItem?.cancel()
                    self.handshakeTimeoutWorkItem = nil
                    self.isConnected = true
                    self.isConnecting = false
                    self.retryCount = 0
                    self.startPing(generation: generation)
                    self.scheduleServerTimeout(generation: generation)
                    self.logger.info("SignalR Hub connected and handshaked successfully.")
                    self.onConnected?()
                }
                continue
            }

            // Parse Invocation: {"type":1,"target":"RemoteProfileChanged","arguments":[...]}
            guard let json = json, let type = json["type"] as? Int else {
                continue
            }

            // Type 6 is Ping
            if type == 6 {
                continue
            }

            // Type 7 is Close. Reconnect unless stop() was requested.
            if type == 7 {
                let reason = (json["error"] as? String) ?? "SignalR server closed the connection"
                handleDisconnect(reason: reason, generation: generation)
                return
            }

            // Type 1 is Invocation
            if type == 1, let target = json["target"] as? String, target == "RemoteProfileChanged",
               let args = json["arguments"] as? [[String: Any]], let firstArg = args.first {
                if let argData = try? JSONSerialization.data(withJSONObject: firstArg),
                   let profileDto = try? JSONDecoder().decode(ProfileDto.self, from: argData) {
                    DispatchQueue.main.async {
                        guard self.shouldReconnect,
                              self.connectionGeneration == generation,
                              self.isConnected else { return }
                        self.logger.info("SignalR RemoteProfileChanged received: \(profileDto.type.rawValue) hash=\(profileDto.hash.prefix(8))...")
                        self.onProfileChanged?(profileDto)
                    }
                }
            }
        }
    }

    private func startPing(generation: UInt64) {
        stopPing()
        let t = Timer(timeInterval: 15.0, repeats: true) { [weak self] _ in
            guard let self = self,
                  self.shouldReconnect,
                  self.connectionGeneration == generation,
                  self.isConnected else { return }
            let ping = "{\"type\":6}\(self.recordSeparator)"
            self.webSocketTask?.send(.string(ping)) { [weak self] error in
                if let error = error {
                    AppLogger.warning("SignalR Ping failed: \(error.localizedDescription)")
                    self?.handleDisconnect(reason: error.localizedDescription, generation: generation)
                }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        pingTimer = t
    }

    private func stopPing() {
        pingTimer?.invalidate()
        pingTimer = nil
    }

    private func handleDisconnect(reason: String, generation: UInt64) {
        DispatchQueue.main.async {
            guard self.connectionGeneration == generation else { return }
            guard self.isConnected || self.isConnecting else { return }
            self.isConnected = false
            self.isConnecting = false
            self.stopPing()
            self.cancelConnectionTimeouts()
            self.webSocketTask?.cancel(with: .goingAway, reason: nil)
            self.webSocketTask = nil
            self.webSocketSession?.invalidateAndCancel()
            self.webSocketSession = nil
            self.buffer = ""
            self.onDisconnected?(reason)
            self.scheduleReconnect()
        }
    }

    private func scheduleReconnect() {
        guard shouldReconnect else { return }
        reconnectWorkItem?.cancel()
        let intervals: [TimeInterval] = [1, 2, 5, 10, 30]
        let delay = intervals[min(retryCount, intervals.count - 1)]
        retryCount += 1

        logger.info("Scheduling SignalR reconnect in \(delay)s (attempt \(self.retryCount))...")
        let workItem = DispatchWorkItem { [weak self] in
            guard let self = self, self.shouldReconnect else { return }
            self.connect()
        }
        reconnectWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    private func scheduleHandshakeTimeout(generation: UInt64) {
        handshakeTimeoutWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self = self,
                  self.connectionGeneration == generation,
                  self.isConnecting,
                  !self.isConnected else { return }
            self.handleDisconnect(reason: "SignalR handshake timed out", generation: generation)
        }
        handshakeTimeoutWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + handshakeTimeout, execute: workItem)
    }

    private func scheduleServerTimeout(generation: UInt64) {
        serverTimeoutWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self = self,
                  self.connectionGeneration == generation,
                  self.isConnected else { return }
            self.handleDisconnect(reason: "SignalR server timeout", generation: generation)
        }
        serverTimeoutWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + serverTimeout, execute: workItem)
    }

    private func noteServerActivity(generation: UInt64) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self,
                  self.connectionGeneration == generation,
                  self.isConnected else { return }
            self.scheduleServerTimeout(generation: generation)
        }
    }

    private func cancelConnectionTimeouts() {
        handshakeTimeoutWorkItem?.cancel()
        handshakeTimeoutWorkItem = nil
        serverTimeoutWorkItem?.cancel()
        serverTimeoutWorkItem = nil
    }
}
