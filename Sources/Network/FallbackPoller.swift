import Foundation
import OSLog

public final class FallbackPoller: @unchecked Sendable {
    public static let shared = FallbackPoller()
    private let logger = Logger(subsystem: "xyz.jericx.syncclipboard.mac", category: "FallbackPoller")

    public var onRemoteProfileDetected: ((ProfileDto) -> Void)?
    private var timer: Timer?
    private var isPolling = false
    private var isRequestInFlight = false

    private init() {}

    public func start() {
        guard !isPolling else { return }
        isPolling = true
        let interval = Preferences.shared.pollIntervalSeconds
        logger.info("Starting fallback 3s polling on GET /SyncClipboard.json...")

        // Initial poll immediately
        pollOnce()

        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            self?.pollOnce()
        }
        RunLoop.main.add(t, forMode: .common)
        self.timer = t
    }

    public func stop() {
        guard isPolling else { return }
        isPolling = false
        timer?.invalidate()
        timer = nil
        logger.info("Stopped fallback polling (SignalR restored).")
    }

    public func pollOnce() {
        guard !isRequestInFlight else { return }
        isRequestInFlight = true
        Task {
            do {
                guard let profile = try await SyncHTTPClient.shared.getCurrentProfile() else {
                    await MainActor.run { self.isRequestInFlight = false }
                    return
                }

                await MainActor.run {
                    self.isRequestInFlight = false
                    // SyncCoordinator owns de-duplication and only commits a hash
                    // after a successful pasteboard write. Always forwarding here
                    // allows transient download/write failures to be retried.
                    self.onRemoteProfileDetected?(profile)
                }
            } catch {
                await MainActor.run { self.isRequestInFlight = false }
                // Silently ignore transient network errors during fallback polling
            }
        }
    }
}
