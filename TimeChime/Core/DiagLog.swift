import Foundation

/// 诊断日志环形缓冲（对应 Android `DiagLog.kt`）：内存 + UserDefaults 持久化，最多 500 条。
enum DiagLog {
    private static let maxEntries = 500
    private static var cache: [String]?

    private static let lock = NSLock()

    static func log(_ message: String) {
        let line = "\(DateFormatter.timestamp.string(from: Date())) \(message)"
        lock.lock()
        defer { lock.unlock() }
        if cache == nil {
            cache = ChimeSettings.defaults.stringArray(forKey: "diag_log_v1") ?? []
        }
        cache!.append(line)
        if cache!.count > maxEntries {
            cache!.removeFirst(cache!.count - maxEntries)
        }
        ChimeSettings.defaults.set(cache!, forKey: "diag_log_v1")
    }

    static func entries() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        if cache == nil {
            cache = ChimeSettings.defaults.stringArray(forKey: "diag_log_v1") ?? []
        }
        return cache!
    }

    static func clear() {
        lock.lock()
        defer { lock.unlock() }
        cache = []
        ChimeSettings.defaults.set([], forKey: "diag_log_v1")
    }
}

private extension DateFormatter {
    static let timestamp: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm:ss"
        return f
    }()
}
