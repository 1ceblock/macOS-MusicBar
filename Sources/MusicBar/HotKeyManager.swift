import AppKit
import Carbon

/// 系统级全局快捷键（Carbon Event HotKey，不需要辅助功能权限）。
/// ⌥⌘← 上一首 / ⌥⌘→ 下一首 / ⌥⌘P 播放暂停。
/// 加 Option 是为了避开系统占用（Cmd+空格 属于 Spotlight / 输入法切换）。
///
/// 由 AppDelegate 按 Music.app 的运行状态调用 activate / deactivate：
/// Music 退出或 MusicBar 退出时全部注销，不再拦截任何按键。
final class HotKeyManager {

    static let shared = HotKeyManager()

    var onPrevious: (() -> Void)?
    var onNext: (() -> Void)?
    var onPlayPause: (() -> Void)?

    private static let signature: OSType = 0x4D424152   // "MBAR"

    private enum Action: UInt32 {
        case previous = 1
        case next = 2
        case playPause = 3
    }

    private struct Combo {
        let keyCode: UInt32
        let modifiers: UInt32
        let action: Action
        let label: String
    }

    private let combos: [Combo] = [
        Combo(keyCode: UInt32(kVK_LeftArrow),  modifiers: UInt32(cmdKey | optionKey), action: .previous,  label: "⌥⌘←"),
        Combo(keyCode: UInt32(kVK_RightArrow), modifiers: UInt32(cmdKey | optionKey), action: .next,      label: "⌥⌘→"),
        Combo(keyCode: UInt32(kVK_ANSI_P),     modifiers: UInt32(cmdKey | optionKey), action: .playPause, label: "⌥⌘P")
    ]

    private var eventHandler: EventHandlerRef?
    private var hotKeys: [EventHotKeyRef] = []
    private(set) var isActive = false

    /// 每个快捷键的注册结果，供菜单/诊断展示
    private(set) var statusLines: [String] = []

    private init() {}

    // MARK: - 生命周期

    func activate() {
        guard !isActive else { return }
        installEventHandler()
        isActive = true
        statusLines.removeAll()

        for combo in combos {
            var ref: EventHotKeyRef?
            let hotKeyID = EventHotKeyID(signature: Self.signature, id: combo.action.rawValue)
            let result = RegisterEventHotKey(
                combo.keyCode, combo.modifiers, hotKeyID,
                GetApplicationEventTarget(), 0, &ref
            )
            if result == noErr, let ref {
                hotKeys.append(ref)
                statusLines.append("\(combo.label): 已启用")
                Diagnostics.log("hotkey registered \(combo.label)")
            } else {
                // Cmd+空格 常被 Spotlight / 输入法切换占用
                statusLines.append("\(combo.label): 注册失败 (\(result))")
                Diagnostics.log("hotkey FAILED \(combo.label) code=\(result)")
            }
        }
    }

    func deactivate() {
        guard isActive else { return }
        for ref in hotKeys { UnregisterEventHotKey(ref) }
        hotKeys.removeAll()
        if let eventHandler {
            RemoveEventHandler(eventHandler)
            self.eventHandler = nil
        }
        isActive = false
        statusLines.removeAll()
        Diagnostics.log("hotkeys deactivated")
    }

    // MARK: - Carbon 事件

    private func installEventHandler() {
        guard eventHandler == nil else { return }
        var spec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let result = InstallEventHandler(
            GetApplicationEventTarget(), Self.callback, 1, &spec, selfPtr, &eventHandler
        )
        if result != noErr {
            Diagnostics.log("hotkey handler install failed \(result)")
        }
    }

    private static let callback: EventHandlerUPP = { _, event, userData in
        guard let event, let userData else { return OSStatus(eventNotHandledErr) }

        var hotKeyID = EventHotKeyID()
        let status = GetEventParameter(
            event,
            UInt32(kEventParamDirectObject),
            UInt32(typeEventHotKeyID),
            nil,
            MemoryLayout<EventHotKeyID>.size,
            nil,
            &hotKeyID
        )
        guard status == noErr else { return status }

        let manager = Unmanaged<HotKeyManager>.fromOpaque(userData).takeUnretainedValue()
        // Carbon 回调不在 Swift 并发隔离域里，动作统一派回主线程
        DispatchQueue.main.async { manager.handle(hotKeyID.id) }
        return noErr
    }

    private func handle(_ id: UInt32) {
        guard isActive else { return }
        // 双保险：热键是低频操作，这里用实时进程查询而不是缓存，
        // 避免 Music 正在退出、缓存尚未刷新时把按键事件发给已退出的 App。
        guard Self.queryMusicRunning() else { return }

        switch Action(rawValue: id) {
        case .previous:
            Diagnostics.log("hotkey previous")
            onPrevious?()
        case .next:
            Diagnostics.log("hotkey next")
            onNext?()
        case .playPause:
            Diagnostics.log("hotkey playPause")
            onPlayPause?()
        case nil:
            break
        }
    }

    /// Music 运行状态由 AppDelegate 在启动与 workspace 通知时刷新。
    /// 不能在这里实时遍历 runningApplications：读取每个 app 的 bundleIdentifier
    /// 会触发 LaunchServices 同步 XPC，在高频调用下会持续占用主线程。
    static private(set) var musicIsRunning = false

    /// 实时查询 Music 进程（低频路径用：热键、脚本真正执行前）。
    static func queryMusicRunning() -> Bool {
        NSRunningApplication
            .runningApplications(withBundleIdentifier: "com.apple.Music")
            .contains { !$0.isTerminated }
    }

    static func refreshMusicRunning() {
        musicIsRunning = queryMusicRunning()
    }

    /// 供自检用：确认组合定义与签名正确
    var comboSummary: [String] { combos.map { "\($0.label)#\($0.action.rawValue)" } }
}
