import AppKit
import Foundation

/// 与 Apple Music 通信的 AppleScript 封装。
/// 所有脚本执行都在独立的串行队列上完成，避免阻塞主线程。
final class ScriptBridge {

    /// 脚本中用作字段分隔符的 ASCII 字符（US, unit separator）
    static let separator = "\u{1F}"

    private let queue = DispatchQueue(label: "com.musicbar.scriptbridge", qos: .utility)
    private var cache: [String: NSAppleScript] = [:]

    // MARK: - 对外接口

    /// 读取完整播放状态。completion 在主线程回调。
    func fetchState(completion: @escaping (String?, Int) -> Void) {
        execute(Scripts.state, label: "state") { value, code in
            DispatchQueue.main.async { completion(value, code) }
        }
    }

    /// 发送一条控制命令，忽略返回值。
    func send(_ source: String, completion: ((Bool) -> Void)? = nil) {
        let label = Scripts.name(of: source)
        Diagnostics.log("send \(label)")
        execute(source, label: label) { _, code in
            Diagnostics.log("send \(label) -> \(code == 0 ? "ok" : "error \(code)")")
            if let completion {
                DispatchQueue.main.async { completion(code == 0) }
            }
        }
    }

    /// 把当前曲目的封面导出到指定路径。回调返回脚本状态：OK / NOART / OFF / ERR / 错误码。
    /// preferRaw 让调用方在重试时切换取图方式（raw data / data）。
    func fetchArtwork(to path: String, preferRaw: Bool, completion: @escaping (String) -> Void) {
        execute(Scripts.artwork(path: path, preferRaw: preferRaw), label: "artwork") { value, code in
            let status = code == 0 ? (value ?? "EMPTY") : "ERR\(code)"
            DispatchQueue.main.async { completion(status) }
        }
    }

    // MARK: - 内部

    private func execute(_ source: String, label: String, completion: @escaping (String?, Int) -> Void) {
        queue.async {
            // Music 不在运行时一律跳过：AppleScript 的 tell 会把已退出的目标重新拉起。
            let skip: () -> Void = {
                Diagnostics.log("script \(label) skipped: Music not running")
                if label == "state" || label == "artwork" {
                    completion("OFF", 0)
                } else {
                    completion(nil, -2)
                }
            }

            // 第一道：排队中的脚本可能在 Music 退出后才轮到执行。
            guard HotKeyManager.queryMusicRunning() else { skip(); return }

            let script: NSAppleScript
            if let cached = self.cache[source] {
                script = cached
            } else {
                guard let compiled = NSAppleScript(source: source) else {
                    Diagnostics.log("script \(label) compile failed")
                    completion(nil, -1)
                    return
                }
                self.cache[source] = compiled
                script = compiled
            }

            // 第二道：编译期间 Music 可能刚好退出，执行前再确认一次。
            guard HotKeyManager.queryMusicRunning() else { skip(); return }

            var errorInfo: NSDictionary?
            let result = script.executeAndReturnError(&errorInfo)

            if let error = errorInfo {
                let code = (error[NSAppleScript.errorNumber] as? Int) ?? -1
                let message = (error[NSAppleScript.errorMessage] as? String) ?? ""
                Diagnostics.log("script \(label) failed \(code): \(message)")
                completion(nil, code)
                return
            }
            completion(result.stringValue, 0)
        }
    }
}

// MARK: - 脚本定义

enum Scripts {

    /// 给诊断日志用的可读命令名。
    static func name(of source: String) -> String {
        if source == playPause { return "playPause" }
        if source == next { return "next" }
        if source == previous { return "previous" }
        if source == play { return "play" }
        if source.contains("set player position") { return "seek" }
        if source.contains("set sound volume") { return "volume" }
        if source.contains("set shuffle") { return "shuffle" }
        if source.contains("set song repeat") { return "repeat" }
        if source.contains("favorited of current track") { return "love" }
        return "command"
    }

    /// 一次性取回播放状态 + 曲目信息，字段用 \u{1F} 分隔。
    /// 若 Music 未运行则返回 "OFF"（不会自动启动它）。
    ///
    /// 注意：不要用 AppleScript 的 `round`。macOS 27 上它会失败，而 `try` 会静默吞掉，
    /// 导致 position / volume / duration 全部变成 0（进度条和音量条都显示不出来）。
    static let state = """
    if application "Music" is not running then return "OFF"
    set US to (ASCII character 31)
    tell application "Music"
        set ps to "stopped"
        try
            set ps to (player state as text)
        end try
        set pp to 0
        try
            set pp to (player position) as integer
        end try
        set vol to 0
        try
            set vol to (sound volume) as integer
        end try
        set sh to false
        try
            set sh to shuffle enabled
        end try
        set rp to "off"
        try
            set rp to (song repeat as text)
        end try
        set nm to ""
        set ar to ""
        set al to ""
        set dur to 0
        set tid to 0
        set fav to false
        set nart to 0
        try
            set t to current track
            try
                set nm to (name of t)
            end try
            try
                set ar to (artist of t)
            end try
            try
                set al to (album of t)
            end try
            try
                set dur to (duration of t) as integer
            end try
            try
                set tid to (database ID of t) as integer
            end try
            try
                set fav to (favorited of t)
            end try
            try
                set nart to (count of artworks of t)
            end try
        end try
    end tell
    return (ps as text) & US & (pp as text) & US & (vol as text) & US & (sh as text) & US & (rp as text) & US & nm & US & ar & US & al & US & (dur as text) & US & (tid as text) & US & (fav as text) & US & (nart as text)
    """

    /// 把封面原始数据写到磁盘。返回 "OK" / "NOART" / "OFF" / "ERR"。
    /// raw data（原始 JPEG/PNG）与 data（picture/TIFF）两种取法互为兜底。
    static func artwork(path: String, preferRaw: Bool) -> String {
        let escaped = path.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let primary = preferRaw ? "raw data" : "data"
        let fallback = preferRaw ? "data" : "raw data"
        return """
        if application "Music" is not running then return "OFF"
        set why to ""
        try
            tell application "Music"
                set t to current track
                try
                    set d to (\(primary) of artwork 1 of t)
                on error m1 number n1
                    set why to "\(primary): " & m1 & " (" & (n1 as text) & "); "
                    try
                        set d to (\(fallback) of artwork 1 of t)
                    on error m2 number n2
                        return "NOART " & why & "\(fallback): " & m2 & " (" & (n2 as text) & ")"
                    end try
                end try
            end tell
        on error m3 number n3
            return "NOART outer: " & m3 & " (" & (n3 as text) & ")"
        end try
        try
            set f to open for access (POSIX file "\(escaped)") with write permission
            set eof f to 0
            write d to f
            close access f
        on error
            try
                close access (POSIX file "\(escaped)")
            end try
            return "ERR"
        end try
        return "OK"
        """
    }

    /// 关键：Music 未运行时绝不 activate / play。
    /// 之前的 else 分支会把刚退出的 Music 重新拉起来，用户要连关很多次。
    static let playPause = """
    if application "Music" is not running then return "OFF"
    tell application "Music" to playpause
    """

    static let play = """
    if application "Music" is not running then return "OFF"
    tell application "Music" to play
    """

    /// 未运行时不强行拉起「音乐」，但也不静默失败（脚本仍会执行，便于触发系统授权）。
    static let next = """
    if application "Music" is not running then return "OFF"
    tell application "Music" to next track
    """

    /// 直接跳上一首：不再做「播放超过 5 秒就回到本曲开头」的处理，
    /// 否则用户点了上一首却看不到换歌，会以为按钮没反应。
    static let previous = """
    if application "Music" is not running then return "OFF"
    tell application "Music" to previous track
    """

    private static let guardLine = "if application \"Music\" is not running then return \"OFF\"\n"

    static func seek(to seconds: Double) -> String {
        guardLine + "tell application \"Music\" to set player position to \(String(format: "%.2f", seconds))"
    }

    static func volume(_ value: Int) -> String {
        guardLine + "tell application \"Music\" to set sound volume to \(max(0, min(100, value)))"
    }

    static func shuffle(_ on: Bool) -> String {
        guardLine + "tell application \"Music\" to set shuffle enabled to \(on ? "true" : "false")"
    }

    static func repeatMode(_ mode: String) -> String {
        guardLine + "tell application \"Music\" to set song repeat to \(mode)"
    }

    static func loved(_ on: Bool) -> String {
        guardLine + """
        tell application "Music"
            try
                set favorited of current track to \(on ? "true" : "false")
            end try
        end tell
        """
    }
}
