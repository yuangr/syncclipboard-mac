# SyncClipboard-macOS (Native Swift Lite)

极简、低内存的 macOS 原生菜单栏文字/图片剪贴板同步客户端。

兼容 SyncClipboard 官方服务端（v3.1+ / v3.2.0）的文字与图片 Profile。当前不处理 File、Group 和历史记录。

## 特性

* **低资源开销**：基于纯原生 Swift + AppKit，不加载 .NET CLR 与 Avalonia；实际占用受剪贴板图片尺寸和接收应用请求的图片格式影响。
* **零依赖一键构建**：无需安装数十 GB 的 Xcode.app，仅凭系统自带的 CommandLineTools 即可在 2 秒内极速编译生成独立的 `.app` 应用。
* **双模高可用连接**：
  * SignalR WebSocket 实时事件驱动；
  * 断线/弱网自动秒切 3 秒 REST 轮询兜底，重连后自动停止轮询；
* **图片防爆内存**：
  * PNG 不主动解码，直接传递压缩数据；
  * TIFF 基于 `ImageIO` 单次转换，并限制最大解码内存；
  * 接收远程 PNG 时按需生成 TIFF，避免每次同步都产生大块未压缩数据；
  * 大图落地磁盘临时文件，采用 `uploadTask(fromFile:)` 流式传输，不占用常驻堆内存；
* **防循环同步**：
  * 使用 pasteboard `changeCount`、内容 Hash 和单次消费 Token 抑制回环；
* **安全凭据管理**：
  * 密码安全保存在 macOS 系统钥匙串（Keychain）中，首次启动自动无感迁移原官方客户端配置。

## 项目结构

```text
syncclipboard-mac/
├── Sources/
│   ├── App/
│   │   ├── main.swift               # 入口与 Accessory 激活模式
│   │   ├── AppDelegate.swift        # 生命周期管理
│   │   └── MenuBarController.swift  # 纯 AppKit 菜单栏（状态显示、快捷操作）
│   ├── Core/
│   │   ├── ClipboardMonitor.swift   # 500ms changeCount 监听 + 100ms 写入防抖
│   │   ├── SyncCoordinator.swift    # 串行状态机（防回环、冲突裁决）
│   │   └── Models.swift             # ProfileDto 官方协议模型
│   ├── Media/
│   │   ├── ImageProcessor.swift     # ImageIO 零解码流式转换
│   │   └── HashHelper.swift         # docs/Hash.md 规范双阶段哈希算法
│   ├── Network/
│   │   ├── SignalRService.swift     # SignalR 长连接管理与心跳
│   │   ├── FallbackPoller.swift     # 3 秒断网轮询兜底器
│   │   └── SyncHTTPClient.swift     # 基于 URLSession 的流式上传/下载
│   └── Storage/
│       ├── AppLogger.swift          # 控制台与系统统一日志
│       ├── KeychainHelper.swift     # 密码安全存取
│       └── Preferences.swift        # 配置管理
├── scripts/
│   └── build_app.sh                 # 一键编译并打包生成 SyncClipboardMac.app
└── Tests/
    └── ProtocolTests.swift          # 协议哈希与服务端联调测试
```

## 构建与运行

```bash
# 1. 一键编译与打包
./scripts/build_app.sh

# 可选：先运行离线协议测试
./scripts/run_tests.sh

# 2. 部署到系统应用程序目录
cp -R build/SyncClipboardMac.app /Applications/SyncClipboard.app

# 3. 启动运行
open /Applications/SyncClipboard.app
```

构建脚本默认使用 ad-hoc 签名，适合本机使用。如需分发，可指定 Developer ID：

```bash
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./scripts/build_app.sh
```

Developer ID 分发仍需按 Apple 要求完成 notarization。首次启动若没有可迁移的官方客户端配置，可从菜单栏的“设置与凭据…”填写 NAS 地址、用户名和密码。
