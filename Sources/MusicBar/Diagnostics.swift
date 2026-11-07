import Foundation

/// 轻量诊断日志：~/Library/Caches/MusicBar/events.log
/// 只记录状态栏点击、控制命令结果与脚本错误，不记录每秒轮询，重复消息 2 秒内折叠。
enum Diagnostics {
    private static let queue = DispatchQueue(label: "com.musicbar.diagnostics")

    private static let logURL: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let dir = base.appendingPathComponent("MusicBar", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("events.log")
    }()

    private static var lastWritten: [String: Date] = [:]

    static var path: String { logURL.path }

    static func log(_ message: String) {
        queue.async {
            let now = Date()
            if let last = lastWritten[message], now.timeIntervalSince(last) < 2 { return }
            lastWritten[message] = now
            if lastWritten.count > 200 { lastWritten.removeAll() }

            let formatter = DateFormatter()
            formatter.dateFormat = "HH:mm:ss.SSS"
            let line = "[\(formatter.string(from: now))] \(message)\n"

            if let attrs = try? FileManager.default.attributesOfItem(atPath: logURL.path),
               let size = attrs[.size] as? NSNumber, size.intValue > 256_000 {
                try? Data().write(to: logURL)
            }

            if let handle = try? FileHandle(forWritingTo: logURL) {
                defer { try? handle.close() }
                handle.seekToEndOfFile()
                try? handle.write(contentsOf: Data(line.utf8))
            } else {
                try? Data(line.utf8).write(to: logURL)
            }
        }
    }
}
