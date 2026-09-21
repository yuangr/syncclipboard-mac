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
        ClipboardMonitor.shared.stop()
        SignalRService.shared.stop()
        FallbackPoller.shared.stop()
        ImageProcessor.cleanupTempFiles()
        NSApplication.shared.terminate(nil)
    }
}
