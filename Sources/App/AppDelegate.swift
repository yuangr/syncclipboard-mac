import Foundation
import AppKit
import OSLog

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    private let logger = Logger(subsystem: "xyz.jericx.syncclipboard.mac", category: "AppDelegate")

    nonisolated public override init() {
        super.init()
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        AppLogger.info("SyncClipboard macOS Native client starting...")

        // 1. Setup Status Item in macOS Menu Bar
        MenuBarController.shared.setup()

        // 2. Start Sync Coordinator and Network Services
        SyncCoordinator.shared.start()

        // 3. Start Local Clipboard Monitoring (500ms checkCount)
        ClipboardMonitor.shared.start()

        // 4. Start Rime WebDAV Sync Scheduler
        RimeSyncManager.shared.start()

        AppLogger.info("SyncClipboard macOS Native client initialized successfully.")
    }

    public func applicationWillTerminate(_ notification: Notification) {
        AppLogger.info("SyncClipboard macOS Native client terminating...")
        RimeSyncManager.shared.stop()
        ClipboardMonitor.shared.stop()
        SignalRService.shared.stop()
        FallbackPoller.shared.stop()
        ImageProcessor.cleanupTempFiles()
    }
}
