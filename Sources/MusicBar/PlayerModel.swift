import AppKit
import Combine
import Foundation

// MARK: - 数据模型

enum PlayState: String {
    case playing, paused, stopped

    var isPlaying: Bool { self == .playing }
}

enum RepeatMode: String {
    case off, all, one
}

struct NowPlaying: Equatable {
    var isRunning = false
    var state: PlayState = .stopped
    var title = ""
    var artist = ""
    var album = ""
    var duration: Double = 0
    var position: Double = 0
    var volume: Int = 0
    var shuffle = false
    var repeatMode: RepeatMode = .off
    var loved = false
    var trackID: Int = 0
    var hasArtwork = false

    var hasTrack: Bool { !title.isEmpty }
}

enum AccessState: Equatable {
    case ok
    case denied          // 没有自动化权限
    case unavailable     // 无法执行脚本

    var isDenied: Bool { self == .denied }
}

// MARK: - PlayerModel

@MainActor
final class PlayerModel: ObservableObject {

    @Published private(set) var now = NowPlaying()
    @Published private(set) var artwork: NSImage?
    @Published private(set) var access: AccessState = .ok
    /// 最近一次成功刷新的时间，用于在两次轮询之间插值进度。
    @Published private(set) var lastUpdate = Date()

    /// 每次状态刷新后的回调（用于更新状态栏标题）。
    var onUpdate: (() -> Void)?

    private let bridge = ScriptBridge()
    private var timer: Timer?
    /// 面板可见性由 AppDelegate 同步。隐藏时不拉封面、放慢轮询。
    var panelVisible = false
    /// 1 秒定时器只做时间判断，真正发 AppleScript 的间隔随状态自适应。
    private var nextPollAt: Date = .distantPast
    private var playerObservers: [Any] = []
    /// Music 退出后置为 true：任何延迟刷新都不得再发 AppleScript，否则会把刚退出的 Music 拉起。
    private var scriptsSuspended = false
    /// 收到 Stopped 通知后的短暂静默期，给 didTerminate 留出到达时间，避免退出竞态。
    private var scriptsPausedUntil: Date = .distantPast
    private var inFlight = false
    private var lastArtworkKey = ""
    private var artworkCache: [String: NSImage] = [:]
    /// 同一曲目可能同时触发多次请求（轮询 / 手动刷新 / 重试），用 key 去重
    private var artworkInFlight: Set<String> = []
    /// 失败后的退避时间，避免每次轮询都打一次 AppleScript
    private var artworkNextRetry: [String: Date] = [:]
    private var artworkAttempts: [String: Int] = [:]

    private var cacheDirectory: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("MusicBar", isDirectory: true)
    }

    // MARK: 生命周期

    /// 自适应刷新间隔：面板可见时跟手，隐藏时尽量少唤醒 Music。
    private var pollInterval: TimeInterval {
        if panelVisible { return now.state.isPlaying ? 1.0 : 2.0 }
        return now.state.isPlaying ? 3.0 : 6.0
    }

    /// 真正允许发 AppleScript 的条件：未挂起、不在停止静默期、且 Music 进程实时存在。
    private var canSendScripts: Bool {
        !scriptsSuspended
            && Date() >= scriptsPausedUntil
            && HotKeyManager.queryMusicRunning()
    }

    func start() {
        guard timer == nil else { return }
        scriptsSuspended = false
        scriptsPausedUntil = .distantPast
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        refresh()
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, Date() >= self.nextPollAt else { return }
                self.nextPollAt = Date().addingTimeInterval(self.pollInterval)
                self.refresh()
            }
        }
        timer.tolerance = 0.3
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer

        // Music 切歌 / 播放状态变化时主动通知，避免只能靠轮询发现。
        guard playerObservers.isEmpty else { return }
        for name in ["com.apple.Music.playerInfo", "com.apple.iTunes.playerInfo"] {
            let observer = DistributedNotificationCenter.default().addObserver(
                forName: NSNotification.Name(name), object: nil, queue: .main
            ) { [weak self] note in
                // Music 退出时会发 Player State = Stopped。此时若立即刷新，
                // 进程缓存可能还是 true，AppleScript 会把刚退出的 Music 重新拉起。
                let playerState = (note.userInfo?["Player State"] as? String)?.lowercased()
                if playerState == "stopped" {
                    Task { @MainActor in
                        self?.scriptsPausedUntil = Date().addingTimeInterval(2.0)
                        Diagnostics.log("playerInfo stopped -> pause scripts 2s")
                    }
                    return
                }
                Task { @MainActor in self?.scheduleRefresh(after: 0.15) }
            }
            playerObservers.append(observer)
        }
    }

    func stop() {
        scriptsSuspended = true
        timer?.invalidate()
        timer = nil
        for observer in playerObservers {
            DistributedNotificationCenter.default().removeObserver(observer)
        }
        playerObservers.removeAll()
    }

    /// Music 重新打开时恢复轮询（start 内部会防止重复创建 timer）
    func resume() { start() }

    /// 强制刷新（弹出面板时调用）。同时清掉封面的退避，让打开面板立刻重试一次。
    func refreshNow() {
        inFlight = false
        if !lastArtworkKey.isEmpty {
            artworkNextRetry[lastArtworkKey] = nil
            artworkAttempts[lastArtworkKey] = 0     // 打开面板时重新给满重试机会
        }
        refresh()
        nextPollAt = Date().addingTimeInterval(pollInterval)
    }

    // MARK: 轮询

    func refresh() {
        guard !scriptsSuspended, Date() >= scriptsPausedUntil, !inFlight else { return }
        // Music 退出后绝不执行任何 AppleScript：部分 AppleScript 会为发送事件而把目标 App 拉起。
        // 这里用实时进程查询而不是缓存，避免退出竞态。
        guard HotKeyManager.queryMusicRunning() else {
            if now.isRunning || artwork != nil { apply("OFF") }
            return
        }
        inFlight = true
        bridge.fetchState { [weak self] value, code in
            guard let self else { return }
            self.inFlight = false

            if code != 0 {
                self.access = (code == -1743 || code == -10004 || code == -1719) ? .denied : .unavailable
                self.onUpdate?()
                return
            }
            self.access = .ok
            guard let value, !value.isEmpty else { return }
            self.apply(value)
        }
    }

    private func apply(_ raw: String) {
        if raw == "OFF" {
            now = NowPlaying()
            artwork = nil
            lastArtworkKey = ""
            artworkInFlight.removeAll()
            artworkNextRetry.removeAll()
            artworkAttempts.removeAll()
            lastUpdate = Date()
            onUpdate?()
            return
        }

        let parts = raw.components(separatedBy: ScriptBridge.separator)
        guard parts.count >= 12 else { return }

        var fresh = NowPlaying()
        fresh.isRunning = true
        fresh.state = PlayState(rawValue: parts[0]) ?? .stopped
        fresh.position = Double(parts[1]) ?? 0
        fresh.volume = Int(parts[2]) ?? 0
        fresh.shuffle = parts[3] == "true"
        fresh.repeatMode = RepeatMode(rawValue: parts[4]) ?? .off
        fresh.title = parts[5]
        fresh.artist = parts[6]
        fresh.album = parts[7]
        fresh.duration = Double(parts[8]) ?? 0
        fresh.trackID = Int(parts[9]) ?? 0
        fresh.loved = parts[10] == "true"
        fresh.hasArtwork = (Int(parts[11]) ?? 0) > 0

        if now.volume != fresh.volume {
            Diagnostics.log("volume \(now.volume) -> \(fresh.volume)")
        }
        now = fresh
        lastUpdate = Date()

        let key = artworkKey(for: fresh)
        if key != lastArtworkKey {
            // 换歌：先给缓存里已有的图，否则清空再拉取
            lastArtworkKey = key
            artworkNextRetry.removeAll()
            artworkAttempts.removeAll()
            artwork = key.isEmpty ? nil : artworkCache[key]
            Diagnostics.log("track changed key=\(key) count=\(fresh.hasArtwork ? 1 : 0)")
            if artwork == nil { requestArtwork(for: key) }
        } else if artwork == nil {
            // 不依赖 count of artworks：流媒体曲目常短暂返回 0，持续按退避尝试
            requestArtwork(for: key)
        }

        onUpdate?()
    }

    private func artworkKey(for track: NowPlaying) -> String {
        if track.trackID != 0 { return "id-\(track.trackID)" }
        if track.hasTrack { return "name-\(track.title)|\(track.artist)|\(track.album)" }
        return ""
    }

    /// 用稳定哈希做文件名，避免歌名里的路径分隔符 / 引号 / 换行破坏脚本。
    private func artworkFile(for key: String) -> URL {
        let name = String(UInt(bitPattern: key.hashValue), radix: 16)
        return cacheDirectory.appendingPathComponent("art-\(name).art")
    }

    /// 只要「当前曲目的封面还没显示」，就持续尝试；单次失败按退避重试，不会永久空白。
    private func requestArtwork(for key: String) {
        guard !key.isEmpty else { return }
        // 封面只显示在面板里；面板没打开时拉取纯属浪费电量。
        guard panelVisible else { return }
        // Music 退出窗口内不拉封面，避免 AppleScript 把 Music 拉起。
        guard canSendScripts else { return }
        guard !artworkInFlight.contains(key) else { return }        // 去重，不丢弃新 key
        if let next = artworkNextRetry[key], Date() < next { return } // 失败退避中
        guard lastArtworkKey == key, artwork == nil else { return }
        guard (artworkAttempts[key] ?? 0) < 4 else { return }         // 单曲最多尝试 4 次

        artworkInFlight.insert(key)
        let attempt = artworkAttempts[key] ?? 0
        artworkAttempts[key] = attempt + 1

        let file = artworkFile(for: key)
        try? FileManager.default.removeItem(at: file)
        Diagnostics.log("artwork request \(key) attempt \(attempt + 1)")

        bridge.fetchArtwork(to: file.path, preferRaw: attempt % 2 == 0) { [weak self] status in
            guard let self else { return }
            self.artworkInFlight.remove(key)

            // 直接读字节，绕开 NSImage(contentsOf:) 对同名文件的缓存
            var loaded: NSImage?
            if let data = try? Data(contentsOf: file), data.count > 128,
               let image = NSImage(data: data), image.isValid,
               image.size.width > 1, image.size.height > 1 {
                loaded = image
            }

            if let image = loaded {
                if self.artworkCache.count > 40 { self.artworkCache.removeAll() }
                self.artworkCache[key] = image
                self.artworkNextRetry[key] = nil
                self.artworkAttempts[key] = nil
                if self.lastArtworkKey == key { self.artwork = image }
                Diagnostics.log("artwork ok \(key)")
                return
            }

            Diagnostics.log("artwork fail \(key) #\(attempt + 1) status=\(status)")
            guard self.lastArtworkKey == key else { return }  // 曲目已切走，丢弃过期结果
            let delay = min(0.6 + 0.5 * Double(attempt), 4.0)
            self.artworkNextRetry[key] = Date().addingTimeInterval(delay)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                Task { @MainActor in
                    guard let self, self.panelVisible, self.lastArtworkKey == key,
                          self.artwork == nil else { return }
                    self.requestArtwork(for: key)
                }
            }
        }
    }

    // MARK: 进度插值

    var progress: Double {
        progress(at: Date())
    }

    func progress(at date: Date) -> Double {
        guard now.duration > 0 else { return 0 }
        return min(1, max(0, position(at: date) / now.duration))
    }

    func position(at date: Date) -> Double {
        guard now.duration > 0 else { return 0 }
        var value = now.position
        if now.state.isPlaying {
            value += max(0, date.timeIntervalSince(lastUpdate))
        }
        return min(now.duration, max(0, value))
    }

    // MARK: 控制

    func togglePlayPause() {
        guard canSendScripts else { return }
        Diagnostics.log("action playPause")
        now.state = now.state.isPlaying ? .paused : .playing
        lastUpdate = Date()
        onUpdate?()                       // 让菜单栏播放键立刻换图标
        bridge.send(Scripts.playPause)
        scheduleRefresh(after: 0.15)
    }

    func next() {
        guard canSendScripts else { return }
        Diagnostics.log("action next")
        bridge.send(Scripts.next)
        refreshAfterTrackChange()
    }

    func previous() {
        guard canSendScripts else { return }
        Diagnostics.log("action previous")
        bridge.send(Scripts.previous)
        refreshAfterTrackChange()
    }

    /// 切歌后先快速刷新一次，再兜底刷新一次，避免 Music 响应慢时歌名不更新。
    /// 这里不再用 now.isRunning 做前置拦截：状态读取一旦因授权/时序失败，
    /// 切歌键就会静默无反应；改由脚本自身判断 Music 是否运行。
    private func refreshAfterTrackChange() {
        scheduleRefresh(after: 0.3)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            Task { @MainActor in self?.refreshNow() }
        }
    }

    func seek(toFraction fraction: Double) {
        guard canSendScripts else { return }
        guard now.duration > 0 else { return }
        let target = min(max(0, fraction), 1) * now.duration
        now.position = target
        lastUpdate = Date()
        bridge.send(Scripts.seek(to: target))
        scheduleRefresh(after: 0.4)
    }

    func toggleShuffle() {
        guard canSendScripts else { return }
        now.shuffle.toggle()
        bridge.send(Scripts.shuffle(now.shuffle))
        scheduleRefresh(after: 0.3)
    }

    func cycleRepeat() {
        guard canSendScripts else { return }
        switch now.repeatMode {
        case .off: now.repeatMode = .all
        case .all: now.repeatMode = .one
        case .one: now.repeatMode = .off
        }
        bridge.send(Scripts.repeatMode(now.repeatMode.rawValue))
        scheduleRefresh(after: 0.3)
    }

    func toggleLove() {
        guard canSendScripts else { return }
        guard now.hasTrack else { return }
        now.loved.toggle()
        bridge.send(Scripts.loved(now.loved))
        scheduleRefresh(after: 0.3)
    }

    func setVolume(_ value: Int) {
        guard canSendScripts else { return }
        let clamped = min(100, max(0, value))
        now.volume = clamped
        bridge.send(Scripts.volume(clamped))
    }

    private var refreshWorkItem: DispatchWorkItem?

    private func scheduleRefresh(after delay: TimeInterval) {
        refreshWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor in self?.refresh() }
        }
        refreshWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    // MARK: 预览（离屏渲染 / 调试用）

    func setPreview(_ preview: NowPlaying, artwork art: NSImage?) {
        now = preview
        artwork = art
        lastUpdate = Date()
    }

    // MARK: 外部动作

    func openMusicApp() {
        let url = URL(fileURLWithPath: "/System/Applications/Music.app")
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
    }

    func openAutomationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
            NSWorkspace.shared.open(url)
        }
    }
}
