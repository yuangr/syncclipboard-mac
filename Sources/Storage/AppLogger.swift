import Foundation
import OSLog

public enum AppLogger {
    private static let osLogger = Logger(subsystem: "xyz.jericx.syncclipboard.mac", category: "App")

    public static func info(_ message: String) {
        let ts = ISO8601DateFormatter().string(from: Date())
        print("[\(ts)] [INFO] \(message)")
        fflush(stdout)
        osLogger.info("\(message, privacy: .private)")
    }

    public static func warning(_ message: String) {
        let ts = ISO8601DateFormatter().string(from: Date())
        print("[\(ts)] [WARN] \(message)")
        fflush(stdout)
        osLogger.warning("\(message, privacy: .private)")
    }

    public static func error(_ message: String) {
        let ts = ISO8601DateFormatter().string(from: Date())
        print("[\(ts)] [ERROR] \(message)")
        fflush(stdout)
        osLogger.error("\(message, privacy: .private)")
    }
}
