import Foundation
import AppKit
import OSLog

public final class SyncCoordinator: @unchecked Sendable {
    public static let shared = SyncCoordinator()

    public var onStatusChanged: ((SyncStatus) -> Void)?
    public var onLastSyncedChanged: ((String) -> Void)?

    // State machine variables (anti-loop state)
    private var lastObservedLocalHash: String?
    private var lastUploadedHash: String?
    private var lastAppliedRemoteHash: String?
    private var recentRemoteTokens = [String: Date]() // Hash -> Expire Date
    private var recentRemoteContentTokens = [String: Date]() // TransferDataHash -> Expire Date
    private var recentRemoteImageFingerprints = [String: Date]() // Fingerprint -> Expire Date
    private var pendingRemoteHashes = Set<String>()
    private var uploadingHashes = Set<String>()
    private let tokenTTL: TimeInterval = 10.0 // 10 seconds suppression TTL
    private let imageFingerprintTTL: TimeInterval = 120.0 // 2 minutes suppression for re-encoded echoes (e.g. Logi Flow)

    private let syncQueue = DispatchQueue(label: "xyz.jericx.syncclipboard.syncQueue", qos: .userInitiated)
    private var uploadTail: Task<Void, Never>?

    private init() {}

    public func start() {
        // Wire up SignalR callbacks
        SignalRService.shared.onConnected = { [weak self] in
            AppLogger.info("SignalR connected: stopping fallback poller and marking status as connected.")
            FallbackPoller.shared.stop()
            self?.onStatusChanged?(.connected)
        }

        SignalRService.shared.onDisconnected = { [weak self] reason in
            AppLogger.warning("SignalR disconnected (\(reason)): starting 3s fallback poller.")
            FallbackPoller.shared.start()
            self?.onStatusChanged?(.disconnected(reason: reason))
        }

        SignalRService.shared.onProfileChanged = { [weak self] profile in
            self?.handleRemoteProfile(profile)
        }

        // Wire up FallbackPoller callbacks
        FallbackPoller.shared.onRemoteProfileDetected = { [weak self] profile in
            self?.handleRemoteProfile(profile)
        }

        // Check server version first, then connect
        Task {
            do {
                let ver = try await SyncHTTPClient.shared.getVersion()
                AppLogger.info("Successfully verified NAS server version: \(ver)")
                await MainActor.run {
                    // Keep polling until the SignalR handshake is fully complete.
                    self.onStatusChanged?(.syncing)
                    FallbackPoller.shared.start()
                    SignalRService.shared.start()
                    // Fetch current profile immediately on launch
                    self.forcePull()
                }
            } catch {
                AppLogger.error("Initial server connection failed: \(error.localizedDescription)")
                await MainActor.run {
                    self.onStatusChanged?(.disconnected(reason: error.localizedDescription))
                    FallbackPoller.shared.start()
                    SignalRService.shared.start()
                }
            }
        }
    }

    public func pause() {
        Preferences.shared.isSyncEnabled = false
        SignalRService.shared.stop()
        FallbackPoller.shared.stop()
        onStatusChanged?(.paused)
        AppLogger.info("Clipboard synchronization paused by user.")
    }

    public func resume() {
        Preferences.shared.isSyncEnabled = true
        onStatusChanged?(.syncing)
        AppLogger.info("Clipboard synchronization resumed by user.")
        FallbackPoller.shared.start()
        SignalRService.shared.start()
        forcePull()
    }

    public func forcePull() {
        Task {
            do {
                if let profile = try await SyncHTTPClient.shared.getCurrentProfile() {
                    self.handleRemoteProfile(profile)
                }
            } catch {
                AppLogger.error("Force pull failed: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Local Pasteboard Event Handling

    public func handleLocalPasteboardChange(pasteboard: NSPasteboard) {
        guard Preferences.shared.isSyncEnabled else { return }

        let typeIdentifiers = pasteboard.types?.map(\.rawValue)
        if PasteboardFilter.containsFileReference(typeIdentifiers: typeIdentifiers) {
            AppLogger.info("Ignoring local file pasteboard change (file sync disabled).")
            return
        }

        // Snapshot AppKit pasteboard values on the calling (main) thread, then
        // perform hashing and image conversion on the serial worker queue.
        let pngData = pasteboard.data(forType: .png)
        let tiffData = pngData == nil ? pasteboard.data(forType: .tiff) : nil
        let text = pasteboard.string(forType: .string)

        syncQueue.async { [weak self] in
            guard let self = self else { return }
            self.cleanExpiredTokens()

            autoreleasepool {
                // 1. Check if it is an image first
                if let img = ImageProcessor.processClipboardImage(pngData: pngData, tiffData: tiffData) {
                    self.handleLocalImage(img)
                    return
                }

                // 2. Check if it is plain text
                if let text = text, !text.isEmpty {
                    self.handleLocalText(text)
                    return
                }
            }
        }
    }

    private func handleLocalText(_ text: String) {
        let hash = HashHelper.textHash(text: text)
        lastObservedLocalHash = hash

        // Check if this was written by remote sync (suppress loop)
        if HashHelper.areEqual(hash, lastAppliedRemoteHash) || isTokenSuppressed(hash) {
            AppLogger.info("Local text change matches last applied remote hash (\(hash.prefix(8))...), suppressing echo.")
            return
        }

        // Check if we already uploaded this exact hash
        if HashHelper.areEqual(hash, lastUploadedHash) || uploadingHashes.contains(hash.uppercased()) {
            return
        }

        AppLogger.info("Local text copied (\(text.utf8.count) bytes, hash: \(hash.prefix(8))...), uploading to NAS...")
        onStatusChanged?(.syncing)

        let dto = ProfileDto(
            type: .Text,
            hash: hash,
            text: text,
            hasData: false,
            dataName: nil,
            transferDataHash: nil,
            size: Int64(text.utf8.count)
        )

        enqueueUpload(hash: hash) {
            do {
                try await SyncHTTPClient.shared.putProfile(dto)
                self.finishUpload(hash: hash, succeeded: true)
                await MainActor.run {
                    self.onStatusChanged?(.connected)
                    self.onLastSyncedChanged?("已上传文本 (\(text.utf8.count) 字节)")
                }
            } catch {
                self.finishUpload(hash: hash, succeeded: false)
                AppLogger.error("Failed to upload local text: \(error.localizedDescription)")
                await MainActor.run {
                    self.onStatusChanged?(.connected)
                }
            }
        }
    }

    private func handleLocalImage(_ img: (url: URL, fileName: String, size: Int64, contentHash: String, profileHash: String)) {
        let hash = img.profileHash
        lastObservedLocalHash = hash

        let localFingerprint = ImageProcessor.imageFingerprint(fileURL: img.url)
        if HashHelper.areEqual(hash, lastAppliedRemoteHash) ||
            isTokenSuppressed(hash) ||
            isContentTokenSuppressed(img.contentHash) ||
            isImageFingerprintSuppressed(localFingerprint) {
            AppLogger.info("Local image change matches last applied remote hash, suppressing echo.")
            try? FileManager.default.removeItem(at: img.url)
            return
        }

        if HashHelper.areEqual(hash, lastUploadedHash) || uploadingHashes.contains(hash.uppercased()) {
            try? FileManager.default.removeItem(at: img.url)
            return
        }

        AppLogger.info("Local image copied: \(img.fileName) (\(img.size) bytes, hash: \(hash.prefix(8))...), uploading to NAS...")
        onStatusChanged?(.syncing)

        let dto = ProfileDto(
            type: .Image,
            hash: hash,
            text: img.fileName,
            hasData: true,
            dataName: img.fileName,
            transferDataHash: img.contentHash,
            size: img.size
        )

        enqueueUpload(hash: hash) {
            defer { try? FileManager.default.removeItem(at: img.url) }
            do {
                // Two-stage commit: upload file first, then PUT SyncClipboard.json
                try await SyncHTTPClient.shared.uploadFile(from: img.url, fileName: img.fileName)
                try await SyncHTTPClient.shared.putProfile(dto)
                self.finishUpload(hash: hash, succeeded: true)
                await MainActor.run {
                    self.onStatusChanged?(.connected)
                    self.onLastSyncedChanged?("已上传图片 (\(img.size / 1024) KB)")
                }
            } catch {
                self.finishUpload(hash: hash, succeeded: false)
                AppLogger.error("Failed to upload local image: \(error.localizedDescription)")
                await MainActor.run {
                    self.onStatusChanged?(.connected)
                }
            }
        }
    }

    // MARK: - Remote Profile Event Handling

    public func handleRemoteProfile(_ profile: ProfileDto) {
        guard Preferences.shared.isSyncEnabled else { return }

        syncQueue.async { [weak self] in
            guard let self = self else { return }

            // 1. Ignore if this is an echo of what we just uploaded
            if HashHelper.areEqual(profile.hash, self.lastUploadedHash) ||
                self.uploadingHashes.contains(profile.hash.uppercased()) {
                return
            }

            // 2. Ignore if local pasteboard already has this exact hash
            if HashHelper.areEqual(profile.hash, self.lastObservedLocalHash) {
                return
            }

            // 3. Ignore if we already applied this remote hash
            if HashHelper.areEqual(profile.hash, self.lastAppliedRemoteHash) {
                return
            }

            let normalizedHash = profile.hash.uppercased()
            if self.pendingRemoteHashes.contains(normalizedHash) {
                return
            }
            self.pendingRemoteHashes.insert(normalizedHash)

            AppLogger.info("Applying remote profile: \(profile.type.rawValue) hash=\(profile.hash.prefix(8))...")

            switch profile.type {
            case .Text:
                guard let text = profile.text else {
                    self.pendingRemoteHashes.remove(normalizedHash)
                    return
                }
                DispatchQueue.main.async {
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    if pasteboard.setString(text, forType: .string) {
                        ClipboardMonitor.shared.ignoreChangeCount(pasteboard.changeCount)
                        self.syncQueue.async {
                            self.finishRemoteApply(profileHash: profile.hash, contentHash: nil)
                        }
                        self.onLastSyncedChanged?("已同步文本")
                    } else {
                        self.syncQueue.async {
                            self.pendingRemoteHashes.remove(normalizedHash)
                        }
                        AppLogger.error("Failed to write remote text to the local pasteboard.")
                    }
                }

            case .Image:
                guard let dataName = profile.dataName,
                      let safeDataName = self.validatedFileName(dataName) else {
                    self.pendingRemoteHashes.remove(normalizedHash)
                    AppLogger.error("Rejected unsafe or missing remote image file name.")
                    return
                }
                let ext = (safeDataName as NSString).pathExtension
                let tempURL = ImageProcessor.makeTemporaryFileURL(fileExtension: ext)

                Task {
                    do {
                        try await SyncHTTPClient.shared.downloadFile(fileName: safeDataName, to: tempURL)
                        defer { try? FileManager.default.removeItem(at: tempURL) }

                        let actualContentHash = try HashHelper.sha256(fileURL: tempURL)
                        if let expectedHash = profile.transferDataHash,
                           !expectedHash.isEmpty,
                           !HashHelper.areEqual(expectedHash, actualContentHash) {
                            throw NSError(
                                domain: "SyncCoordinator",
                                code: 2,
                                userInfo: [NSLocalizedDescriptionKey: "Downloaded image hash does not match profile"]
                            )
                        }

                        let imageFingerprint = ImageProcessor.imageFingerprint(fileURL: tempURL)

                        let success = await MainActor.run { () -> Bool in
                            let pasteboard = NSPasteboard.general
                            let success = ImageProcessor.writeImageToPasteboard(fileURL: tempURL, pasteboard: pasteboard)
                            if success {
                                ClipboardMonitor.shared.ignoreChangeCount(pasteboard.changeCount)
                                self.onLastSyncedChanged?("已同步图片")
                            }
                            return success
                        }

                        self.syncQueue.async {
                            if success {
                                self.finishRemoteApply(
                                    profileHash: profile.hash,
                                    contentHash: actualContentHash,
                                    imageFingerprint: imageFingerprint
                                )
                            } else {
                                self.pendingRemoteHashes.remove(normalizedHash)
                                AppLogger.error("Failed to write remote image to the local pasteboard.")
                            }
                        }
                    } catch {
                        self.syncQueue.async {
                            self.pendingRemoteHashes.remove(normalizedHash)
                        }
                        AppLogger.error("Failed to download remote image: \(error.localizedDescription)")
                    }
                }

            default:
                self.pendingRemoteHashes.remove(normalizedHash)
                AppLogger.info("Ignoring unsupported profile type for now: \(profile.type.rawValue)")
            }
        }
    }

    // MARK: - Token Suppression Helpers

    private func isTokenSuppressed(_ hash: String) -> Bool {
        let key = hash.uppercased()
        if let expire = recentRemoteTokens[key], expire > Date() {
            recentRemoteTokens.removeValue(forKey: key) // Single-use consumption
            return true
        }
        return false
    }

    private func cleanExpiredTokens() {
        let now = Date()
        recentRemoteTokens = recentRemoteTokens.filter { $0.value > now }
        recentRemoteContentTokens = recentRemoteContentTokens.filter { $0.value > now }
        recentRemoteImageFingerprints = recentRemoteImageFingerprints.filter { $0.value > now }
    }

    private func isContentTokenSuppressed(_ contentHash: String) -> Bool {
        let key = contentHash.uppercased()
        if let expire = recentRemoteContentTokens[key], expire > Date() {
            recentRemoteContentTokens.removeValue(forKey: key)
            return true
        }
        return false
    }

    private func isImageFingerprintSuppressed(_ fingerprint: String?) -> Bool {
        guard let fingerprint = fingerprint, !fingerprint.isEmpty else { return false }
        if let expire = recentRemoteImageFingerprints[fingerprint], expire > Date() {
            return true
        }
        return false
    }

    /// Called only from syncQueue. Chaining tasks guarantees that profile PUTs
    /// complete in the same order as local clipboard observations.
    private func enqueueUpload(hash: String, operation: @escaping @Sendable () async -> Void) {
        let normalizedHash = hash.uppercased()
        uploadingHashes.insert(normalizedHash)
        let previous = uploadTail
        uploadTail = Task {
            await previous?.value
            await operation()
        }
    }

    /// Called from an upload task, never directly from syncQueue.
    private func finishUpload(hash: String, succeeded: Bool) {
        syncQueue.sync {
            uploadingHashes.remove(hash.uppercased())
            if succeeded {
                lastUploadedHash = hash
            }
        }
    }

    /// Called only from syncQueue after the pasteboard write succeeds.
    private func finishRemoteApply(profileHash: String, contentHash: String?, imageFingerprint: String? = nil) {
        let normalizedHash = profileHash.uppercased()
        pendingRemoteHashes.remove(normalizedHash)
        lastAppliedRemoteHash = profileHash
        lastObservedLocalHash = profileHash
        recentRemoteTokens[normalizedHash] = Date().addingTimeInterval(tokenTTL)
        if let contentHash = contentHash, !contentHash.isEmpty {
            recentRemoteContentTokens[contentHash.uppercased()] = Date().addingTimeInterval(tokenTTL)
        }
        if let imageFingerprint = imageFingerprint, !imageFingerprint.isEmpty {
            recentRemoteImageFingerprints[imageFingerprint] = Date().addingTimeInterval(imageFingerprintTTL)
        }
    }

    private func validatedFileName(_ value: String) -> String? {
        guard !value.isEmpty,
              value != ".",
              value != "..",
              !value.contains("/"),
              !value.contains("\\"),
              (value as NSString).lastPathComponent == value else {
            return nil
        }
        return value
    }
}
