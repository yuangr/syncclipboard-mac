import Foundation

public final class RimeSyncManager: @unchecked Sendable {
    public static let shared = RimeSyncManager()

    public var onStatusChanged: ((String, Bool) -> Void)?

    private let stateLock = NSLock()
    private var isSyncing = false
    private var schedulerTimer: Timer?
    private var initialCheckWorkItem: DispatchWorkItem?

    private static let squirrelExecutablePath = "/Library/Input Methods/Squirrel.app/Contents/MacOS/Squirrel"
    private static let checkIntervalSeconds: TimeInterval = 30 * 60

    private init() {}

    public func start() {
        DispatchQueue.main.async {
            self.notifyStatus(Preferences.shared.rimeLastSyncSummary, syncing: false)
            self.reschedule()
        }
    }

    public func stop() {
        DispatchQueue.main.async {
            self.schedulerTimer?.invalidate()
            self.schedulerTimer = nil
            self.initialCheckWorkItem?.cancel()
            self.initialCheckWorkItem = nil
        }
    }

    public func reschedule() {
        DispatchQueue.main.async {
            self.schedulerTimer?.invalidate()
            self.schedulerTimer = nil
            self.initialCheckWorkItem?.cancel()
            self.initialCheckWorkItem = nil

            guard Preferences.shared.rimeSyncEnabled,
                  Preferences.shared.rimeSyncIntervalHours > 0 else {
                return
            }

            let initialItem = DispatchWorkItem { [weak self] in
                self?.triggerAutoSyncIfDue()
            }
            self.initialCheckWorkItem = initialItem
            DispatchQueue.main.asyncAfter(deadline: .now() + 15.0, execute: initialItem)

            let timer = Timer(timeInterval: Self.checkIntervalSeconds, repeats: true) { [weak self] _ in
                self?.triggerAutoSyncIfDue()
            }
            RunLoop.main.add(timer, forMode: .common)
            self.schedulerTimer = timer
        }
    }

    private func triggerAutoSyncIfDue() {
        let prefs = Preferences.shared
        guard prefs.rimeSyncEnabled, prefs.rimeSyncIntervalHours > 0 else { return }
        let intervalSeconds = TimeInterval(prefs.rimeSyncIntervalHours) * 3600.0
        let elapsed = Date().timeIntervalSince1970 - prefs.rimeLastSyncTimestamp
        if elapsed >= intervalSeconds {
            syncNow(manual: false)
        }
    }

    public func syncNow(manual: Bool) {
        let canStart: Bool = stateLock.withLock {
            if isSyncing { return false }
            isSyncing = true
            return true
        }
        guard canStart else {
            if manual {
                notifyStatus("正在同步 Rime 词库...", syncing: true)
            }
            return
        }

        notifyStatus("正在同步 Rime 词库...", syncing: true)

        Task.detached(priority: .utility) { [weak self] in
            guard let self = self else { return }
            defer {
                self.stateLock.withLock {
                    self.isSyncing = false
                }
            }
            await self.performSync(manual: manual)
        }
    }

    private func performSync(manual: Bool) async {
        let prefs = Preferences.shared
        let webDavUrlString = prefs.rimeWebDavUrl
        let username = prefs.rimeWebDavUsername
        let password = prefs.rimeWebDavPassword

        guard let baseURL = URL(string: webDavUrlString),
              let scheme = baseURL.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              baseURL.host != nil else {
            let msg = "未配置有效的 WebDAV 地址"
            prefs.rimeLastSyncSummary = msg
            notifyStatus(msg, syncing: false)
            AppLogger.warning("Rime WebDAV sync skipped: invalid URL.")
            return
        }

        guard !username.isEmpty, !password.isEmpty else {
            let msg = "未配置 WebDAV 凭据"
            prefs.rimeLastSyncSummary = msg
            notifyStatus(msg, syncing: false)
            AppLogger.warning("Rime WebDAV sync skipped: missing credentials.")
            return
        }

        let rimeDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Rime", isDirectory: true)
        let installationURL = rimeDir.appendingPathComponent("installation.yaml")
        guard let installationYAML = try? String(contentsOf: installationURL, encoding: .utf8),
              let installConfig = RimeInstallationConfig.parse(installationYAML) else {
            let msg = "未找到 Rime installation.yaml"
            prefs.rimeLastSyncSummary = msg
            notifyStatus(msg, syncing: false)
            AppLogger.error("Rime WebDAV sync failed: cannot parse \(installationURL.path)")
            return
        }

        let selfId = installConfig.installationId
        let syncDir: URL
        if let configuredSyncDir = installConfig.syncDir, !configuredSyncDir.isEmpty {
            let expanded = (configuredSyncDir as NSString).expandingTildeInPath
            syncDir = URL(fileURLWithPath: expanded, isDirectory: true)
        } else {
            syncDir = rimeDir.appendingPathComponent("sync", isDirectory: true)
        }

        let selfSyncDir = syncDir.appendingPathComponent(selfId, isDirectory: true)
        try? FileManager.default.createDirectory(at: syncDir, withIntermediateDirectories: true)

        let client = WebDAVClient(baseURL: baseURL, username: username, password: password)

        do {
            AppLogger.info("Starting Rime WebDAV sync (selfId=\(selfId), manual=\(manual), server=\(prefs.maskedRimeWebDavUrl))")

            var remoteCache = prefs.rimeRemoteCache
            var uploadedHashes = prefs.rimeUploadedHashes
            var downloadedCount = 0
            var uploadedCount = 0
            var skippedCount = 0
            var blockedWarnings: [String] = []
            var remoteSelfFiles: [String: WebDAVResource] = [:]

            // Step 1: Pre-pull other devices + recovery check for self
            let rootItems: [WebDAVResource]
            do {
                rootItems = try await client.propfind(path: "")
            } catch WebDAVError.notFound {
                try await client.ensureCollection(path: "")
                rootItems = []
            }

            let deviceDirs = rootItems.filter {
                $0.isDirectory &&
                    $0.name != selfId &&
                    !$0.name.hasPrefix("_") &&
                    !$0.name.hasPrefix(".")
            }
            for deviceDir in deviceDirs {
                let deviceFiles = (try? await client.propfind(path: deviceDir.name)) ?? []
                let userDbFiles = deviceFiles.filter { !$0.isDirectory && $0.name.hasSuffix(".userdb.txt") }
                guard !userDbFiles.isEmpty else { continue }

                let localDeviceDir = syncDir.appendingPathComponent(deviceDir.name, isDirectory: true)
                try FileManager.default.createDirectory(at: localDeviceDir, withIntermediateDirectories: true)

                for file in userDbFiles {
                    let cacheKey = "\(deviceDir.name)/\(file.name)"
                    let fingerprint = "\(file.etag ?? "")|\(file.contentLength ?? -1)|\(file.lastModified ?? "")"
                    let localFile = localDeviceDir.appendingPathComponent(file.name)

                    if remoteCache[cacheKey] == fingerprint && FileManager.default.fileExists(atPath: localFile.path) {
                        continue
                    }

                    let tempFile = localDeviceDir.appendingPathComponent(".\(file.name).tmp")
                    try await client.download(path: "\(deviceDir.name)/\(file.name)", to: tempFile)
                    guard RimeSyncSafety.isValidUserDbFile(at: tempFile) else {
                        try? FileManager.default.removeItem(at: tempFile)
                        AppLogger.warning("Rejected invalid userdb file downloaded from \(cacheKey)")
                        continue
                    }

                    try? FileManager.default.removeItem(at: localFile)
                    try FileManager.default.moveItem(at: tempFile, to: localFile)
                    remoteCache[cacheKey] = fingerprint
                    downloadedCount += 1
                }
            }

            // Inspect self directory on remote for recovery guard & later regression check
            do {
                let selfItems = try await client.propfind(path: selfId)
                for item in selfItems where !item.isDirectory && item.name.hasSuffix(".userdb.txt") {
                    remoteSelfFiles[item.name] = item
                }
            } catch WebDAVError.notFound {
                remoteSelfFiles = [:]
            }

            let recoveryDir = syncDir.appendingPathComponent("\(selfId)_remote_recovery", isDirectory: true)
            var stagedRecovery = false
            for (fileName, remoteItem) in remoteSelfFiles {
                guard let remoteSize = remoteItem.contentLength else { continue }
                let localSelfFile = selfSyncDir.appendingPathComponent(fileName)
                let localSize = fileSizeIfExists(at: localSelfFile)
                let hasBaseline = uploadedHashes["\(selfId)/\(fileName)"] != nil

                if RimeSyncSafety.shouldRecoverRemoteSelfFile(
                    localSize: localSize,
                    remoteSize: remoteSize,
                    hasUploadedBaseline: hasBaseline
                ) {
                    try FileManager.default.createDirectory(at: recoveryDir, withIntermediateDirectories: true)
                    let tempRecovery = recoveryDir.appendingPathComponent(".\(fileName).tmp")
                    try await client.download(path: "\(selfId)/\(fileName)", to: tempRecovery)
                    if RimeSyncSafety.isValidUserDbFile(at: tempRecovery) {
                        let targetRecovery = recoveryDir.appendingPathComponent(fileName)
                        try? FileManager.default.removeItem(at: targetRecovery)
                        try FileManager.default.moveItem(at: tempRecovery, to: targetRecovery)
                        stagedRecovery = true
                        AppLogger.info("Staged remote recovery snapshot for \(fileName) before local Rime sync.")
                    } else {
                        try? FileManager.default.removeItem(at: tempRecovery)
                    }
                }
            }

            // Step 2: Run native Squirrel --sync and wait for stabilization
            try await runNativeSquirrelSyncAndWait(selfSyncDir: selfSyncDir)
            if stagedRecovery {
                try? FileManager.default.removeItem(at: recoveryDir)
            }

            // Refresh remote metadata after Squirrel sync in case remote was empty before
            try await client.ensureCollection(path: selfId)

            // Step 3: Validate, deduplicate, guard against shrinkage, and upload atomically
            let localFiles = (try? FileManager.default.contentsOfDirectory(at: selfSyncDir, includingPropertiesForKeys: nil)) ?? []
            let localUserDbs = localFiles.filter { $0.lastPathComponent.hasSuffix(".userdb.txt") }

            for localFile in localUserDbs {
                let fileName = localFile.lastPathComponent
                guard RimeSyncSafety.isValidUserDbFile(at: localFile),
                      let localSize = fileSizeIfExists(at: localFile) else {
                    AppLogger.warning("Skipping invalid or empty local userdb: \(fileName)")
                    continue
                }

                let localHash = try HashHelper.sha256(fileURL: localFile)
                let hashKey = "\(selfId)/\(fileName)"
                let remoteItem = remoteSelfFiles[fileName]

                if uploadedHashes[hashKey] == localHash && remoteItem?.contentLength == localSize {
                    skippedCount += 1
                    continue
                }

                if RimeSyncSafety.shouldBlockRegressionUpload(localSize: localSize, remoteSize: remoteItem?.contentLength) {
                    let remoteSize = remoteItem?.contentLength ?? 0
                    let warning = "\(fileName) 本地异常变小(\(localSize)B < 远端\(remoteSize)B)，已拒绝覆盖"
                    blockedWarnings.append(warning)
                    AppLogger.warning("Blocked regression upload: \(warning)")
                    continue
                }

                let remoteTargetPath = "\(selfId)/\(fileName)"
                let remoteTempPath = "\(selfId)/.\(fileName).tmp"
                try await client.putFile(from: localFile, path: remoteTempPath)
                let moveStatus = try await client.move(from: remoteTempPath, to: remoteTargetPath)
                if !(200...299).contains(moveStatus) {
                    if [400, 403, 405, 501, 502].contains(moveStatus) {
                        try await client.putFile(from: localFile, path: remoteTargetPath)
                        await client.delete(path: remoteTempPath)
                    } else {
                        await client.delete(path: remoteTempPath)
                        throw WebDAVError.httpError(moveStatus, "MOVE \(remoteTempPath)")
                    }
                }

                uploadedHashes[hashKey] = localHash
                uploadedCount += 1
            }

            prefs.rimeRemoteCache = remoteCache
            prefs.rimeUploadedHashes = uploadedHashes

            // Step 4: Pull & deploy static dictionaries if a newer manifest exists under _dicts/
            let dictUpdated = try await syncStaticDictionariesIfAvailable(client: client, rimeDir: rimeDir)

            prefs.rimeLastSyncTimestamp = Date().timeIntervalSince1970

            let dictTag = dictUpdated ? " · 词库已更新" : ""
            let summary: String
            if !blockedWarnings.isEmpty {
                summary = "部分拦截: ↓\(downloadedCount) ↑\(uploadedCount) (\(blockedWarnings.first ?? ""))\(dictTag)"
            } else {
                let timeText = Self.shortTimeString(Date())
                summary = "上次 \(timeText) (↓\(downloadedCount) ↑\(uploadedCount) 跳过\(skippedCount))\(dictTag)"
            }
            prefs.rimeLastSyncSummary = summary
            notifyStatus(summary, syncing: false)
            AppLogger.info("Rime WebDAV sync completed: \(summary)")
        } catch {
            let msg = "同步失败: \(error.localizedDescription)"
            prefs.rimeLastSyncSummary = msg
            notifyStatus(msg, syncing: false)
            AppLogger.error("Rime WebDAV sync failed: \(error.localizedDescription)")
        }
    }

    private func syncStaticDictionariesIfAvailable(client: WebDAVClient, rimeDir: URL) async throws -> Bool {
        let manifestData: Data
        do {
            manifestData = try await client.downloadData(path: "_dicts/manifest.json")
        } catch WebDAVError.notFound {
            return false
        }
        guard !manifestData.isEmpty else { return false }

        let manifest = try JSONDecoder().decode(RimeDictManifest.self, from: manifestData)
        guard !manifest.version.isEmpty, !manifest.sha256.isEmpty else {
            AppLogger.warning("Ignoring invalid static dict manifest")
            return false
        }
        if Preferences.shared.rimeAppliedDictVersion == manifest.version {
            return false
        }

        let rawFileName = (manifest.fileName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let candidateName = URL(fileURLWithPath: rawFileName).lastPathComponent
        let safeFileName = (!candidateName.isEmpty && candidateName != "." && candidateName != ".." && candidateName != "/")
            ? candidateName
            : "rime-dicts.zip"

        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rime_dicts_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workDir) }

        let tempZip = workDir.appendingPathComponent("rime-dicts.zip")
        try await client.download(path: "_dicts/\(safeFileName)", to: tempZip)

        let actualHash = try HashHelper.sha256(fileURL: tempZip)
        guard HashHelper.areEqual(actualHash, manifest.sha256) else {
            throw NSError(
                domain: "RimeSyncManager",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Static dict SHA-256 mismatch (expected \(manifest.sha256), got \(actualHash))"]
            )
        }

        let stagingDir = workDir.appendingPathComponent("stage", isDirectory: true)
        try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        try await runProcess(executablePath: "/usr/bin/unzip", arguments: ["-qq", "-o", tempZip.path, "-d", stagingDir.path])

        let extractedCount = try copySafeStaticFiles(from: stagingDir, to: rimeDir)
        AppLogger.info("Updated macOS Rime static dictionaries to \(manifest.version) (\(extractedCount) files)")

        if FileManager.default.isExecutableFile(atPath: Self.squirrelExecutablePath) {
            try await runProcess(executablePath: Self.squirrelExecutablePath, arguments: ["--reload"])
        } else {
            AppLogger.warning("Squirrel executable not found at \(Self.squirrelExecutablePath); skipping --reload")
        }

        Preferences.shared.rimeAppliedDictVersion = manifest.version
        return true
    }

    private func copySafeStaticFiles(from stagingDir: URL, to rimeDir: URL) throws -> Int {
        let fm = FileManager.default
        let baseStagePath = stagingDir.standardizedFileURL.path
        let baseRimePath = rimeDir.standardizedFileURL.path
        guard let enumerator = fm.enumerator(
            at: stagingDir,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: []
        ) else {
            return 0
        }

        var count = 0
        for case let fileURL as URL in enumerator {
            let vals = try fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            if vals.isSymbolicLink == true || vals.isRegularFile != true {
                continue
            }

            let fullPath = fileURL.standardizedFileURL.path
            guard fullPath.hasPrefix(baseStagePath + "/") else { continue }
            let relPath = String(fullPath.dropFirst(baseStagePath.count + 1))

            guard RimeStaticDictSafety.isSafeArchiveEntryPath(relPath),
                  !RimeStaticDictSafety.isProtectedPath(relPath) else {
                continue
            }

            let destURL = rimeDir.appendingPathComponent(relPath).standardizedFileURL
            guard destURL.path.hasPrefix(baseRimePath + "/") else {
                throw NSError(
                    domain: "RimeSyncManager",
                    code: 3,
                    userInfo: [NSLocalizedDescriptionKey: "Blocked unsafe static dict path: \(relPath)"]
                )
            }

            try fm.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: destURL.path) {
                try fm.removeItem(at: destURL)
            }
            try fm.copyItem(at: fileURL, to: destURL)
            count += 1
        }
        return count
    }

    private func runProcess(executablePath: String, arguments: [String]) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executablePath)
            process.arguments = arguments
            process.terminationHandler = { proc in
                if proc.terminationStatus == 0 {
                    continuation.resume()
                } else {
                    continuation.resume(
                        throwing: NSError(
                            domain: "RimeSyncManager",
                            code: Int(proc.terminationStatus),
                            userInfo: [NSLocalizedDescriptionKey: "\(executablePath) \(arguments.joined(separator: " ")) exited with status \(proc.terminationStatus)"]
                        )
                    )
                }
            }
            do {
                try process.run()
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }

    private func runNativeSquirrelSyncAndWait(selfSyncDir: URL) async throws {
        guard FileManager.default.isExecutableFile(atPath: Self.squirrelExecutablePath) else {
            AppLogger.warning("Squirrel executable not found at \(Self.squirrelExecutablePath); skipping native Rime sync step.")
            return
        }

        let beforeSnapshot = snapshotUserDbs(in: selfSyncDir)

        try await runProcess(executablePath: Self.squirrelExecutablePath, arguments: ["--sync"])

        // Wait for async librime background sync flush to stabilize on disk (max 15s)
        var previousSnapshot = beforeSnapshot
        var stablePolls = 0
        for _ in 0..<30 {
            try await Task.sleep(nanoseconds: 500_000_000)
            let currentSnapshot = snapshotUserDbs(in: selfSyncDir)
            if currentSnapshot == previousSnapshot && !currentSnapshot.isEmpty {
                stablePolls += 1
                if stablePolls >= 2 {
                    break
                }
            } else {
                stablePolls = 0
                previousSnapshot = currentSnapshot
            }
        }
    }

    private func snapshotUserDbs(in dir: URL) -> [String: String] {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]
        ) else {
            return [:]
        }
        var result: [String: String] = [:]
        for file in files where file.lastPathComponent.hasSuffix(".userdb.txt") {
            let vals = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let size = vals?.fileSize ?? 0
            let mtime = vals?.contentModificationDate?.timeIntervalSince1970 ?? 0
            result[file.lastPathComponent] = "\(size)|\(mtime)"
        }
        return result
    }

    private func fileSizeIfExists(at url: URL) -> Int64? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? Int64 else {
            return nil
        }
        return size
    }

    private func notifyStatus(_ text: String, syncing: Bool) {
        DispatchQueue.main.async {
            self.onStatusChanged?(text, syncing)
        }
    }

    private static func shortTimeString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter.string(from: date)
    }
}
