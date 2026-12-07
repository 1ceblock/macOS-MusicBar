import AppKit
import Combine
import QuartzCore
import SwiftUI

@main
struct MusicBarMain {
    static func main() {
        if let index = CommandLine.arguments.firstIndex(of: "--snapshot") {
            let path = CommandLine.arguments.count > index + 1
                ? CommandLine.arguments[index + 1]
                : "/tmp/musicbar-snap"
            NSApplication.shared.setActivationPolicy(.prohibited)
            MainActor.assumeIsolated { Snapshot.run(outputDirectory: path) }
            exit(0)
        }

        if CommandLine.arguments.contains("--selftest") {
            MainActor.assumeIsolated { SelfTest.run() }
            exit(0)
        }


        let app = NSApplication.shared
        let delegate = AppDelegate()
        delegate.showPanelOnLaunch = CommandLine.arguments.contains("--showpanel")
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {

    private let model = PlayerModel()
    private let panelState = PanelState()
    /// Music 未运行时为 nil —— 状态栏项被系统移除，界面完全不显示
    private var statusController: StatusBarController?
    private var popover: NSPopover!

    private var globalClickMonitor: Any?
    private var localClickMonitor: Any?
    private var keyMonitor: Any?
    private var stateSink: AnyCancellable?
    private var workspaceObservers: [Any] = []
    private var isClosing = false

    /// 「打开后短暂屏蔽自动关闭」的截止时间。
    /// 同一次点击会先产生 mousedown（全局监听）再产生 mouseUp（打开面板），
    /// 若 mousedown 的关闭请求晚到，就会把刚打开的面板立刻收走。
    private var closeGuardUntil: Date = .distantPast

    var showPanelOnLaunch = false

    private let panelWidth: CGFloat = 336

    // MARK: - 生命周期

    func applicationDidFinishLaunching(_ notification: Notification) {
        Diagnostics.log("MusicBar launched, log at \(Diagnostics.path), showPanel=\(showPanelOnLaunch)")
        setupPopover()
        setupEventMonitors()
        bindCallbacks()
        observeWorkspace()

        model.onUpdate = { [weak self] in
            self?.updateStatusBar()
            self?.resizePopoverIfNeeded()
        }
        model.start()

        stateSink = panelState.objectWillChange.sink { [weak self] _ in
            Task { @MainActor in
                self?.updateStatusBar()
                self?.syncHotKeys()
            }
        }

        NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.updateStatusBar() }
        }

        // 不用 didResignActive 关闭面板：打开面板时 NSApp.activate 会让前后台来回切换，
        // 部分 App 还会抢回焦点，实测会出现「展开 1.6 秒后自己关掉」。
        // 点到别处由 global / local 点击监听负责，Esc 由按键监听负责，足够覆盖。
        syncWithMusic()

        // 调试：自动展开面板，便于用 screencapture 验证真实材质
        if showPanelOnLaunch {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                MainActor.assumeIsolated { self?.togglePopover() }
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        HotKeyManager.shared.deactivate()
        model.stop()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    // MARK: - 回调绑定

    private func bindCallbacks() {
        HotKeyManager.shared.onPrevious = { [weak self] in self?.model.previous() }
        HotKeyManager.shared.onNext = { [weak self] in self?.model.next() }
        HotKeyManager.shared.onPlayPause = { [weak self] in self?.model.togglePlayPause() }
    }

    /// 面板显隐同步给模型与 SwiftUI：隐藏时停掉进度定时器与封面拉取。
    private func setPanelVisible(_ visible: Bool) {
        guard panelState.panelVisible != visible else { return }
        // 面板开合时清掉拖拽残留，避免音量条/进度条停在最后一次手势值。
        panelState.dragVolume = nil
        panelState.draggingVolume = false
        panelState.dragScrub = nil
        panelState.panelVisible = visible
        model.panelVisible = visible
    }

    // MARK: - 随 Apple Music 自动显隐

    private func observeWorkspace() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification,
                     NSWorkspace.didTerminateApplicationNotification] {
            let observer = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.syncWithMusic() }
            }
            workspaceObservers.append(observer)
        }
    }

    private func syncWithMusic() {
        HotKeyManager.refreshMusicRunning()
        let running = HotKeyManager.musicIsRunning
        Diagnostics.log("sync with Music: running=\(running)")

        if running || showPanelOnLaunch {
            model.resume()
            if statusController == nil { setupStatusItem() }
            updateStatusBar()
        } else {
            // 停掉轮询：Music 已退出时不再发任何 AppleScript，杜绝被脚本重新拉起
            setPanelVisible(false)
            model.stop()
            if statusController != nil {
                closePopover(reason: "musicQuit")
                statusController = nil        // deinit 会移除 NSStatusItem
                Diagnostics.log("Music quit -> status bar hidden")
            }
        }
        syncHotKeys()
    }

    private func syncHotKeys() {
        let shouldEnable = HotKeyManager.musicIsRunning && panelState.hotKeysEnabled
        let status: String
        if shouldEnable {
            HotKeyManager.shared.activate()
            let lines = HotKeyManager.shared.statusLines
            status = lines.isEmpty ? "无可用的快捷键" : lines.joined(separator: " · ")
        } else {
            HotKeyManager.shared.deactivate()
            status = panelState.hotKeysEnabled
                ? "Music 未运行，已停用"
                : "已在设置中关闭"
        }
        // @Published 即使赋相同值也会发 objectWillChange，而 stateSink 又会回到这里。
        // 不加这道判断会形成主线程自激循环，持续触发 LaunchServices 查询并耗电。
        if panelState.hotKeyStatus != status { panelState.hotKeyStatus = status }
    }

    // MARK: - 状态栏

    private func setupStatusItem() {
        let controller = StatusBarController()
        controller.onTogglePanel = { [weak self] in self?.togglePopover() }
        controller.onPrevious = { [weak self] in self?.model.previous() }
        controller.onPlayPause = { [weak self] in self?.model.togglePlayPause() }
        controller.onNext = { [weak self] in self?.model.next() }
        controller.onSecondaryClick = { [weak self] in self?.showContextMenu() }
        statusController = controller
    }

    private func updateStatusBar() {
        statusController?.update(
            now: model.now,
            showTitle: panelState.showMenuBarTitle,
            showArtist: panelState.showArtist,
            showControls: panelState.showMenuBarControls,
            panelShown: popover?.isShown ?? false,
            showNote: panelState.showMenuBarNote
        )
    }

    private func showContextMenu() {
        guard let button = statusController?.anchorButton else { return }
        let menu = NSMenu()

        let open = NSMenuItem(title: "打开 Apple Music", action: #selector(openMusicApp), keyEquivalent: "")
        open.target = self
        menu.addItem(open)

        let refresh = NSMenuItem(title: "立即刷新", action: #selector(refreshNow), keyEquivalent: "r")
        refresh.target = self
        menu.addItem(refresh)

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: panelState.hotKeyStatus, action: nil, keyEquivalent: ""))
        menu.addItem(.separator())

        let quit = NSMenuItem(title: "退出 MusicBar", action: #selector(quitApp), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        if let event = NSApp.currentEvent {
            NSMenu.popUpContextMenu(menu, with: event, for: button)
        } else {
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: 0), in: button)
        }
    }

    // MARK: - 弹出面板

    private func setupPopover() {
        let host = NSHostingController(
            rootView: PlayerPanelView(model: model, state: panelState)
        )
        host.sizingOptions = .preferredContentSize
        // 内容视图本身必须透明，否则会盖住系统 popover 的液态玻璃
        host.view.wantsLayer = true
        host.view.layer?.backgroundColor = NSColor.clear.cgColor

        popover = NSPopover()
        popover.contentViewController = host
        popover.behavior = .applicationDefined
        popover.animates = true
        popover.contentSize = NSSize(width: panelWidth, height: 320)
    }

    private func togglePopover() {
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?"
        Diagnostics.log("togglePopover shown=\(popover.isShown) closing=\(isClosing) front=\(front)")

        // 退出动画期间，isClosing 会让所有关闭请求静默返回，用户这一下点击就「没反应」。
        // 先把动画取消掉，再按本次点击的真实意图处理。
        if isClosing { cancelCloseAnimation() }

        if popover.isShown {
            closePopover(reason: "toggle")
            return
        }
        guard let button = statusController?.anchorButton else {
            Diagnostics.log("togglePopover aborted: no status button")
            return
        }

        isClosing = false
        panelState.isClosing = false
        closeGuardUntil = Date().addingTimeInterval(0.55)
        setPanelVisible(true)
        model.refreshNow()
        // 已经处于激活态就别再重复 activate，避免前后台来回切换触发 didResignActive
        if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
        applyContentSize()
        let anchor = statusController?.mainButtonFrame ?? button.bounds
        popover.show(relativeTo: anchor, of: button, preferredEdge: .minY)
        configurePopoverWindow()
        updateStatusBar()
        Diagnostics.log("popover shown window=\(popover.contentViewController?.view.window != nil)")
    }

    /// NSPopover 自带不透明白色窗口，必须清掉才能透出液态玻璃。
    /// makeKey 在下一个 runloop 再兜一次，避免某些 App 抢回激活后键盘事件（Esc）收不到。
    private func configurePopoverWindow() {
        guard let window = popover.contentViewController?.view.window else {
            Diagnostics.log("popover window missing after show")
            return
        }
        window.isOpaque = false
        window.backgroundColor = NSColor.clear
        window.hasShadow = true
        window.alphaValue = 1
        window.makeKey()
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.popover.isShown, !self.isClosing else { return }
                self.popover.contentViewController?.view.window?.makeKey()
            }
        }
    }

    private func cancelCloseAnimation() {
        Diagnostics.log("cancel close animation")
        isClosing = false
        panelState.isClosing = false
        popover.contentViewController?.view.window?.alphaValue = 1
    }

    private func applyContentSize() {
        guard let view = popover.contentViewController?.view else { return }
        let height = view.fittingSize.height
        guard height > 40 else { return }
        if abs(popover.contentSize.height - height) > 1 {
            popover.contentSize = NSSize(width: panelWidth, height: height)
        }
    }

    private func resizePopoverIfNeeded() {
        guard popover.isShown, !isClosing else { return }
        applyContentSize()
    }

    // MARK: - 关闭动画

    private func closePopover(reason: String = "unknown") {
        // --showpanel 是调试/截图模式，保持面板常显
        guard !showPanelOnLaunch else { return }
        guard popover.isShown, !isClosing else {
            Diagnostics.log("close skipped reason=\(reason) shown=\(popover.isShown) closing=\(isClosing)")
            return
        }
        // 打开瞬间迟到的全局 mousedown 属于同一次点击的余波，忽略掉，
        // 否则某些前台 App 下会表现为「点一下闪一下就没了」。
        if reason == "global", Date() < closeGuardUntil {
            Diagnostics.log("close ignored (guard) reason=\(reason)")
            return
        }
        Diagnostics.log("closePopover reason=\(reason)")

        guard panelState.closeAnimation else {
            setPanelVisible(false)
            popover.performClose(nil)
            updateStatusBar()
            return
        }

        isClosing = true
        panelState.isClosing = true
        let window = popover.contentViewController?.view.window

        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            window?.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor in self?.finishClose(window: window) }
        })

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.24) { [weak self] in
            Task { @MainActor in self?.finishClose(window: window) }
        }
    }

    private func finishClose(window: NSWindow?) {
        guard isClosing else { return }
        panelState.isClosing = false
        setPanelVisible(false)
        popover.performClose(nil)
        window?.alphaValue = 1
        isClosing = false
        updateStatusBar()
    }

    // MARK: - 外部点击 / Esc 关闭

    /// 鼠标是否落在自己的状态栏按钮上。
    /// 菜单栏窗口由系统统一管理，MusicBar 非激活时这些点击会以 global 事件出现，
    /// 不能当成「点击外部」抢在 statusItem action 之前把面板关掉。
    private func isClickOnStatusBar() -> Bool {
        guard let button = statusController?.anchorButton,
              let window = button.window else { return false }
        let rect = window.convertToScreen(button.convert(button.bounds, to: nil))
        return rect.insetBy(dx: -4, dy: -10).contains(NSEvent.mouseLocation)
    }

    private func setupEventMonitors() {
        // 同步派发：异步 Task 可能排在 mouseUp（打开面板）之后才执行，把面板立刻关掉。
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] _ in
            let work = {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if self.isClickOnStatusBar() {
                        Diagnostics.log("global click on own status bar -> ignored")
                        return
                    }
                    self.closePopover(reason: "global")
                }
            }
            if Thread.isMainThread { work() }
            else { DispatchQueue.main.async { work() } }
        }

        localClickMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return }
                // 菜单栏区域（含副屏）的点击不算「点击外部」
                let mouse = NSEvent.mouseLocation
                let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
                if mouse.y > (screen?.frame.maxY ?? 900) - 34 { return }
                if let window = event.window,
                   window === self.popover.contentViewController?.view.window { return }
                self.closePopover(reason: "local")
            }
            return event
        }

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            if event.keyCode == 53 {
                MainActor.assumeIsolated { self?.closePopover(reason: "esc") }
                return nil
            }
            return event
        }
    }

    // MARK: - 菜单动作

    @objc private func openMusicApp() {
        model.openMusicApp()
    }

    @objc private func refreshNow() {
        model.refreshNow()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}
