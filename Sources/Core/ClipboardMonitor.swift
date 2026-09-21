import Foundation
import AppKit
import OSLog

public final class ClipboardMonitor: @unchecked Sendable {
    public static let shared = ClipboardMonitor()
    private let logger = Logger(subsystem: "xyz.jericx.syncclipboard.mac", category: "ClipboardMonitor")

    private var timer: Timer?
    private var lastChangeCount: Int
    private var ignoredChangeCount: Int?
    private var debounceWorkItem: DispatchWorkItem?
    private let pasteboard = NSPasteboard.general

    private init() {
        self.lastChangeCount = pasteboard.changeCount
    }

    public func start() {
        stop()
        lastChangeCount = pasteboard.changeCount
        logger.info("ClipboardMonitor started. Initial changeCount: \(self.lastChangeCount)")

        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.checkChange()
        }
        RunLoop.main.add(t, forMode: .common)
        self.timer = t
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
        debounceWorkItem?.cancel()
        debounceWorkItem = nil
    }

    /// Ignores the exact pasteboard mutation performed by this application.
    /// This is more reliable than comparing profile hashes because image profile
    /// hashes include a generated file name which changes on every local read.
    public func ignoreChangeCount(_ changeCount: Int) {
        precondition(Thread.isMainThread)
        ignoredChangeCount = changeCount
    }

    private func checkChange() {
        let currentCount = pasteboard.changeCount
        guard currentCount != lastChangeCount else { return }
        lastChangeCount = currentCount

        if let ignored = ignoredChangeCount {
            ignoredChangeCount = nil
            if currentCount == ignored {
                logger.debug("Ignoring pasteboard change written by SyncClipboard itself.")
                return
            }
        }

        // 100ms debounce to allow apps to complete multi-representation pasteboard writes
        debounceWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            autoreleasepool {
                SyncCoordinator.shared.handleLocalPasteboardChange(pasteboard: self.pasteboard)
            }
        }
        debounceWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: workItem)
    }
}
