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

        NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.closePopover() }
        }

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
        let running = HotKeyManager.musicIsRunning
        Diagnostics.log("sync with Music: running=\(running)")

        if running || showPanelOnLaunch {
            if statusController == nil { setupStatusItem() }
            updateStatusBar()
        } else {
            if statusController != nil {
                closePopover()
                statusController = nil        // deinit 会移除 NSStatusItem
                Diagnostics.log("Music quit -> status bar hidden")
            }
        }
        syncHotKeys()
    }

    private func syncHotKeys() {
        let shouldEnable = HotKeyManager.musicIsRunning && panelState.hotKeysEnabled
        if shouldEnable {
            HotKeyManager.shared.activate()
            let lines = HotKeyManager.shared.statusLines
            panelState.hotKeyStatus = lines.isEmpty ? "无可用的快捷键" : lines.joined(separator: " · ")
        } else {
            HotKeyManager.shared.deactivate()
            panelState.hotKeyStatus = panelState.hotKeysEnabled
                ? "Music 未运行，已停用"
                : "已在设置中关闭"
        }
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
            panelShown: popover?.isShown ?? false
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
        Diagnostics.log("togglePopover called, shown=\(popover.isShown)")
        if popover.isShown {
            closePopover()
            return
        }
        guard let button = statusController?.anchorButton else { return }

        isClosing = false
        panelState.isClosing = false
        model.refreshNow()
        NSApp.activate(ignoringOtherApps: true)
        applyContentSize()
        let anchor = statusController?.mainButtonFrame ?? button.bounds
        popover.show(relativeTo: anchor, of: button, preferredEdge: .minY)

        // NSPopover 默认带不透明窗口背景，会挡住后面的页面。
        // 清掉它，让 SwiftUI 的 .clear 玻璃 / 系统材质透出下层窗口内容。
        if let window = popover.contentViewController?.view.window {
            window.isOpaque = false
            window.backgroundColor = NSColor.clear
            window.hasShadow = true
        }
        popover.contentViewController?.view.window?.makeKey()
        updateStatusBar()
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

    private func closePopover() {
        // --showpanel 是调试/截图模式，保持面板常显
        guard !showPanelOnLaunch else { return }
        guard popover.isShown, !isClosing else { return }
        Diagnostics.log("closePopover called")

        guard panelState.closeAnimation else {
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
        popover.performClose(nil)
        window?.alphaValue = 1
        isClosing = false
        updateStatusBar()
    }

    // MARK: - 外部点击 / Esc 关闭

    private func setupEventMonitors() {
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] _ in
            Task { @MainActor in self?.closePopover() }
        }

        localClickMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return }
                let screenHeight = NSScreen.main?.frame.height ?? 900
                if NSEvent.mouseLocation.y > screenHeight - 34 { return }
                if let window = event.window, window === self.popover.contentViewController?.view.window { return }
                self.closePopover()
            }
            return event
        }

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            if event.keyCode == 53 {
                MainActor.assumeIsolated { self?.closePopover() }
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
