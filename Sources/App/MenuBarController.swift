import Foundation
import AppKit
import ServiceManagement
import OSLog

@MainActor
public final class MenuBarController: NSObject, NSMenuDelegate {
    public static let shared = MenuBarController()
    private let logger = Logger(subsystem: "xyz.jericx.syncclipboard.mac", category: "MenuBarController")

    private var statusItem: NSStatusItem?
    private let menu = NSMenu()

    private let statusMenuItem = NSMenuItem(title: "正在连接...", action: nil, keyEquivalent: "")
    private let lastSyncedMenuItem = NSMenuItem(title: "最近同步: 无", action: nil, keyEquivalent: "")
    private let pauseMenuItem = NSMenuItem(title: "暂停同步", action: #selector(togglePause), keyEquivalent: "")
    private let rimeStatusMenuItem = NSMenuItem(title: "Rime 词库: 未同步", action: nil, keyEquivalent: "")
    private let rimeSyncNowMenuItem = NSMenuItem(title: "立即同步 Rime 词库", action: #selector(syncRimeNow), keyEquivalent: "r")
    private let launchAtLoginMenuItem = NSMenuItem(title: "开机自动启动", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")

    public func setup() {
        guard statusItem == nil else { return }
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        guard statusItem?.button != nil else { return }
        updateStatusIcon(status: .syncing)

        buildMenu()
        statusItem?.menu = menu

        // Bind SyncCoordinator events
        SyncCoordinator.shared.onStatusChanged = { [weak self] status in
            DispatchQueue.main.async {
                self?.handleStatusChange(status)
            }
        }

        SyncCoordinator.shared.onLastSyncedChanged = { [weak self] info in
            DispatchQueue.main.async {
                self?.lastSyncedMenuItem.title = info
            }
        }

        RimeSyncManager.shared.onStatusChanged = { [weak self] summary, isSyncing in
            DispatchQueue.main.async {
                self?.rimeStatusMenuItem.title = "Rime 词库: \(summary)"
                self?.rimeSyncNowMenuItem.isEnabled = !isSyncing
            }
        }
    }

    private func buildMenu() {
        menu.delegate = self
        menu.removeAllItems()

        statusMenuItem.isEnabled = false
        lastSyncedMenuItem.isEnabled = false

        menu.addItem(statusMenuItem)
        menu.addItem(lastSyncedMenuItem)
        menu.addItem(NSMenuItem.separator())

        let pullItem = NSMenuItem(title: "立即拉取 (Pull)", action: #selector(forcePull), keyEquivalent: "p")
        pullItem.target = self
        menu.addItem(pullItem)

        pauseMenuItem.target = self
        menu.addItem(pauseMenuItem)

        menu.addItem(NSMenuItem.separator())

        rimeStatusMenuItem.isEnabled = false
        rimeStatusMenuItem.title = "Rime 词库: \(Preferences.shared.rimeLastSyncSummary)"
        menu.addItem(rimeStatusMenuItem)

        rimeSyncNowMenuItem.target = self
        menu.addItem(rimeSyncNowMenuItem)

        let rimeSettingsItem = NSMenuItem(title: "Rime 词库同步设置...", action: #selector(openRimeSettings), keyEquivalent: "")
        rimeSettingsItem.target = self
        menu.addItem(rimeSettingsItem)

        menu.addItem(NSMenuItem.separator())

        launchAtLoginMenuItem.target = self
        updateLaunchAtLoginState()
        menu.addItem(launchAtLoginMenuItem)

        let settingsItem = NSMenuItem(title: "设置与凭据...", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(NSMenuItem.separator())

        let quitItem = NSMenuItem(title: "退出 SyncClipboard", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    private func handleStatusChange(_ status: SyncStatus) {
        updateStatusIcon(status: status)
        switch status {
        case .connected:
            statusMenuItem.title = "● 已连接 (\(Preferences.shared.maskedServerUrl))"
            pauseMenuItem.state = .off
        case .syncing:
            statusMenuItem.title = "● 正在同步..."
        case .disconnected(let reason):
            statusMenuItem.title = "● 离线 (3秒轮询重连中)"
            logger.warning("Status changed to disconnected: \(reason)")
        case .paused:
            statusMenuItem.title = "⏸ 已暂停同步"
            pauseMenuItem.state = .on
        }
    }

    private func updateStatusIcon(status: SyncStatus) {
        guard let button = statusItem?.button else { return }

        // Use standard SF Symbol or system image
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
        var symbol = "doc.on.clipboard"
        switch status {
        case .connected:
            symbol = "doc.on.clipboard.fill"
        case .syncing:
            symbol = "arrow.triangle.2.circlepath"
        case .disconnected:
            symbol = "exclamationmark.triangle"
        case .paused:
            symbol = "pause.circle"
        }

        if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: "SyncClipboard")?.withSymbolConfiguration(config) {
            button.image = img
        } else {
            button.title = "📋"
        }
    }

    // MARK: - Actions

    @objc private func forcePull() {
        SyncCoordinator.shared.forcePull()
    }

    @objc private func syncRimeNow() {
        RimeSyncManager.shared.syncNow(manual: true)
    }

    @objc private func openRimeSettings() {
        let enabledCheckbox = NSButton(checkboxWithTitle: "启用 Rime 词库 WebDAV 自动同步", target: nil, action: nil)
        enabledCheckbox.state = Preferences.shared.rimeSyncEnabled ? .on : .off

        let urlField = NSTextField(string: Preferences.shared.rimeWebDavUrl)
        urlField.placeholderString = "https://nas.example.com:5006/RimeSync"
        urlField.frame.size.width = 300

        let usernameField = NSTextField(string: Preferences.shared.rimeWebDavUsername)
        let passwordField = NSSecureTextField(string: Preferences.shared.rimeWebDavPassword)

        let intervalOptions: [(title: String, hours: Int)] = [
            ("仅手动同步", 0),
            ("每 6 小时", 6),
            ("每 12 小时", 12),
            ("每天一次（默认）", 24),
            ("每 3 天", 72),
            ("每周一次", 168),
        ]
        let intervalPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        for opt in intervalOptions {
            intervalPopup.addItem(withTitle: opt.title)
        }
        let currentHours = Preferences.shared.rimeSyncIntervalHours
        if let idx = intervalOptions.firstIndex(where: { $0.hours == currentHours }) {
            intervalPopup.selectItem(at: idx)
        } else if let defaultIdx = intervalOptions.firstIndex(where: { $0.hours == 24 }) {
            intervalPopup.selectItem(at: defaultIdx)
        }

        let grid = NSGridView(views: [
            [NSTextField(labelWithString: "自动同步"), enabledCheckbox],
            [NSTextField(labelWithString: "WebDAV 地址"), urlField],
            [NSTextField(labelWithString: "用户名"), usernameField],
            [NSTextField(labelWithString: "密码"), passwordField],
            [NSTextField(labelWithString: "同步频率"), intervalPopup],
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.column(at: 1).width = 300
        grid.rowSpacing = 8
        grid.columnSpacing = 10
        grid.frame = NSRect(x: 0, y: 0, width: 410, height: 155)

        let alert = NSAlert()
        alert.messageText = "Rime 词库 WebDAV 同步设置"
        alert.informativeText = "密码保存在 macOS 钥匙串中。建议填写 NAS WebDAV 专用目录，如 https://地址/RimeSync。"
        alert.alertStyle = .informational
        alert.accessoryView = grid
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")

        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let enabled = (enabledCheckbox.state == .on)
        let urlString = urlField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let username = usernameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let password = passwordField.stringValue
        let selectedIdx = max(0, intervalPopup.indexOfSelectedItem)
        let selectedHours = intervalOptions[selectedIdx].hours

        if enabled || !urlString.isEmpty {
            guard let components = URLComponents(string: urlString),
                  let scheme = components.scheme?.lowercased(),
                  (scheme == "http" || scheme == "https"),
                  components.host != nil,
                  !username.isEmpty,
                  !password.isEmpty else {
                let errorAlert = NSAlert()
                errorAlert.messageText = "设置无效"
                errorAlert.informativeText = "请填写有效的 HTTP(S) WebDAV 地址、用户名和密码。"
                errorAlert.alertStyle = .warning
                errorAlert.runModal()
                return
            }
        }

        Preferences.shared.rimeSyncEnabled = enabled
        Preferences.shared.rimeWebDavUrl = urlString
        Preferences.shared.rimeWebDavUsername = username
        if !username.isEmpty && !password.isEmpty {
            Preferences.shared.rimeWebDavPassword = password
        }
        Preferences.shared.rimeSyncIntervalHours = selectedHours
        RimeSyncManager.shared.reschedule()
    }

    @objc private func togglePause() {
        if Preferences.shared.isSyncEnabled {
            SyncCoordinator.shared.pause()
        } else {
            SyncCoordinator.shared.resume()
        }
    }

    @objc private func toggleLaunchAtLogin() {
        if #available(macOS 13.0, *) {
            do {
                if SMAppService.mainApp.status == .enabled {
                    try SMAppService.mainApp.unregister()
                } else {
                    try SMAppService.mainApp.register()
                }
            } catch {
                logger.error("Failed to toggle launch at login: \(error.localizedDescription)")
            }
            updateLaunchAtLoginState()
        }
    }

    private func updateLaunchAtLoginState() {
        if #available(macOS 13.0, *) {
            launchAtLoginMenuItem.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
        }
    }

    @objc private func openSettings() {
        let wasSyncEnabled = Preferences.shared.isSyncEnabled
        let serverField = NSTextField(string: Preferences.shared.serverUrl)
        serverField.placeholderString = "https://nas.example.com:5033"
        serverField.frame.size.width = 300

        let usernameField = NSTextField(string: Preferences.shared.username)
        let passwordField = NSSecureTextField(string: Preferences.shared.password)
        let maxSizeField = NSTextField(string: String(Preferences.shared.maxFileSizeBytes / 1024 / 1024))

        let grid = NSGridView(views: [
            [NSTextField(labelWithString: "服务端"), serverField],
            [NSTextField(labelWithString: "用户名"), usernameField],
            [NSTextField(labelWithString: "密码"), passwordField],
            [NSTextField(labelWithString: "图片上限 (MB)"), maxSizeField]
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.column(at: 1).width = 300
        grid.rowSpacing = 8
        grid.columnSpacing = 10
        grid.frame = NSRect(x: 0, y: 0, width: 390, height: 120)

        let alert = NSAlert()
        alert.messageText = "SyncClipboard 设置"
        alert.informativeText = "密码保存在 macOS 钥匙串中。保存后会重新连接服务端。"
        alert.alertStyle = .informational
        alert.accessoryView = grid
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")

        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let server = serverField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let username = usernameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let password = passwordField.stringValue
        let maxSizeMB = maxSizeField.integerValue
        guard let components = URLComponents(string: server),
              let scheme = components.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              components.host != nil,
              !username.isEmpty,
              !password.isEmpty,
              (1...1024).contains(maxSizeMB) else {
            let errorAlert = NSAlert()
            errorAlert.messageText = "设置无效"
            errorAlert.informativeText = "请填写有效的 HTTP(S) 地址、用户名、密码，以及 1–1024 MB 的图片上限。"
            errorAlert.alertStyle = .warning
            errorAlert.runModal()
            return
        }

        SignalRService.shared.stop()
        FallbackPoller.shared.stop()
        Preferences.shared.serverUrl = server
        Preferences.shared.username = username
        Preferences.shared.password = password
        Preferences.shared.maxFileSizeBytes = Int64(maxSizeMB) * 1024 * 1024
        if wasSyncEnabled {
            SyncCoordinator.shared.resume()
        } else {
            SyncCoordinator.shared.pause()
        }
    }

    @objc private func quitApp() {
        RimeSyncManager.shared.stop()
        ClipboardMonitor.shared.stop()
        SignalRService.shared.stop()
        FallbackPoller.shared.stop()
        ImageProcessor.cleanupTempFiles()
        NSApplication.shared.terminate(nil)
    }
}
