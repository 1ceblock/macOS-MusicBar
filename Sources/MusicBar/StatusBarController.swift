import AppKit

// 只负责绘制、不参与事件命中的子视图。
// 事件一律落到原生 NSStatusBarButton，再由点击坐标分发到各个区域。
private class PassiveView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class PassiveImageView: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class PassiveTextField: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// 单个 NSStatusItem —— 整条控制条是一个组件：
///   ♪ 歌名 ⏮ ⏸ ⏭
///
/// 关键：用系统原生 NSStatusBarButton 承载（action 由系统可靠派发），
/// 所有可见元素都是它的被动子视图；点击时按鼠标的屏幕 x 坐标判断落在哪个区域。
///
/// 布局（动态紧凑）：
/// - 整条宽度按歌名实际长度实时计算，元素依次紧贴，不预留任何空白区；
/// - 歌名与控制键之间只留一个小间距，不再画竖线分隔符；
/// - 长歌名设上限并自动截断，避免撑爆菜单栏；
/// - 所有元素共用同一行框，垂直中心由真实屏幕像素测量标定后对齐。
final class StatusBarController: NSObject {

    enum Region: String {
        case main, previous, play, next
    }

    var onTogglePanel: (() -> Void)?
    var onPrevious: (() -> Void)?
    var onPlayPause: (() -> Void)?
    var onNext: (() -> Void)?
    var onSecondaryClick: (() -> Void)?

    // MARK: - 布局常量（间距全部收紧，不留空白区）

    private static let barHeight: CGFloat = 22
    private static let noteWidth: CGFloat = 14
    private static let noteGap: CGFloat = 3
    /// 由真实菜单栏截屏像素测量标定：让音符与文字视觉中心重合（flipped 坐标系，负=上移）
    private static let noteVerticalOffset: CGFloat = -2.25
    /// 三个播放按钮的 SF Symbol 与文字形状不同，单独标定。
    private static let controlVerticalOffset: CGFloat = -2.0
    /// 整条控制条在菜单栏内垂直居中。
    /// 真实截屏测量（2x）：菜单栏高 60px、中心 30px；系统菜单文字中心 30px，
    /// 原歌名中心 24.5px、图标中心 22px，故整体下移 2.75pt，图标再补 1pt。
    private static let verticalCenterOffset: CGFloat = 1.75

    private static let maxTextWidth: CGFloat = 150
    /// 歌名与控制键之间的间距（原来这里是一根竖线 + 左右各 5pt，现取消竖线并收紧）
    private static let controlGap: CGFloat = 6

    private static let controlWidth: CGFloat = 20
    private static let controlStep: CGFloat = 21
    private static let trailingPadding: CGFloat = 2

    private let item: NSStatusItem
    private let button: NSStatusBarButton

    private let mainHighlight = PassiveView()
    private let noteView = PassiveImageView()
    private let titleView = PassiveTextField()
    private let previousView = PassiveImageView()
    private let playView = PassiveImageView()
    private let nextView = PassiveImageView()

    /// 跟随系统的菜单栏字体（macOS 上是 13pt .AppleSystemUIFont）
    private var titleFont: NSFont = NSFont.menuBarFont(ofSize: 0)
    private var showsControls = true
    private var showsNote = true
    private var noteWidth: CGFloat = 0
    private var noteGap: CGFloat = 0
    private var lastSignature = ""

    // 动态尺寸：每次歌名变化时重新计算
    private var textWidth: CGFloat = 1
    private var mainWidth: CGFloat = 18
    private var controlStart: CGFloat = 29
    private var totalWidth: CGFloat = 94

    override init() {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        button = item.button!
        super.init()

        configureButton()
        buildViews()
    }

    deinit {
        NSStatusBar.system.removeStatusItem(item)
    }

    // MARK: - 构建

    private func configureButton() {
        button.image = nil
        button.title = ""
        button.attributedTitle = NSAttributedString(string: "")
        button.toolTip = "MusicBar — 点左侧打开面板，右键打开菜单"
        button.target = self
        button.action = #selector(buttonClicked(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }

    private func buildViews() {
        if let font = button.font { titleFont = font }

        mainHighlight.wantsLayer = true
        mainHighlight.layer?.cornerRadius = 4

        noteView.image = symbol("music.note", size: 13)
        titleView.isBezeled = false
        titleView.isBordered = false
        titleView.drawsBackground = false
        titleView.isEditable = false
        titleView.isSelectable = false
        titleView.usesSingleLineMode = true
        titleView.lineBreakMode = .byTruncatingTail
        titleView.alignment = .left
        titleView.font = titleFont

        previousView.image = symbol("backward.fill", size: 12)
        playView.image = symbol("play.fill", size: 12)
        nextView.image = symbol("forward.fill", size: 12)

        for view in [noteView, previousView, playView, nextView] {
            view.imageAlignment = .alignCenter
            view.imageScaling = .scaleProportionallyDown
        }

        for view in [mainHighlight, noteView, titleView, previousView, playView, nextView] {
            button.addSubview(view)
        }
    }

    private func symbol(_ name: String, size: CGFloat) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: size, weight: .medium)
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: name)?
            .withSymbolConfiguration(config) else { return nil }
        image.isTemplate = true
        return image
    }

    // MARK: - 状态更新

    var anchorButton: NSView? { button }

    /// 面板箭头只指向左侧「♪ + 歌名」区
    var mainButtonFrame: NSRect {
        NSRect(x: 0, y: 0, width: mainWidth, height: button.bounds.height)
    }

    func update(now: NowPlaying,
                showTitle: Bool,
                showArtist: Bool,
                showControls: Bool,
                panelShown: Bool,
                showNote: Bool = true) {

        var fullTitle = ""
        if showTitle, now.hasTrack {
            fullTitle = now.title
            if showArtist, !now.artist.isEmpty {
                fullTitle += " · " + now.artist
            }
        }

        // 相同状态不重绘，避免每秒轮询带来无谓跳动
        let signature = [
            fullTitle,
            showTitle ? "T" : "t",
            showArtist ? "A" : "a",
            now.state.isPlaying ? "P" : "p",
            showControls ? "C" : "c",
            panelShown ? "S" : "s",
            showNote ? "N" : "n"
        ].joined(separator: "|")
        guard signature != lastSignature else { return }
        lastSignature = signature

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let textColor: NSColor = now.state.isPlaying ? .labelColor : .secondaryLabelColor
        titleView.attributedStringValue = NSAttributedString(string: fullTitle, attributes: [
            .font: titleFont,
            .foregroundColor: textColor,
            .paragraphStyle: paragraph
        ])
        titleView.toolTip = fullTitle.isEmpty ? nil : fullTitle

        playView.image = symbol(now.state.isPlaying ? "pause.fill" : "play.fill", size: 12)
        previousView.toolTip = "上一首"
        playView.toolTip = now.state.isPlaying ? "暂停" : "播放"
        nextView.toolTip = "下一首"

        mainHighlight.layer?.backgroundColor = panelShown
            ? NSColor.controlAccentColor.withAlphaComponent(0.16).cgColor
            : nil

        // 动态：用控件自身的 fittingSize 取精确所需宽度（含内边距），
        // 既不会被 NSTextField 裁字，也不需要额外留白。
        let needed = ceil(titleView.fittingSize.width) + 1
        textWidth = min(max(1, needed), Self.maxTextWidth)
        showsNote = showNote
        noteWidth = showNote ? Self.noteWidth : 0
        noteGap = showNote ? Self.noteGap : 0
        mainWidth = noteWidth + noteGap + textWidth
        controlStart = mainWidth + Self.controlGap
        totalWidth = controlStart + Self.controlStep * 3 + Self.trailingPadding

        showsControls = showControls
        let length = showsControls ? totalWidth : mainWidth + Self.trailingPadding
        if abs(item.length - length) > 0.5 { item.length = length }
        layoutViews()
        Diagnostics.log("layout title=\(fullTitle) width=\(Int(textWidth)) total=\(Int(length))")
    }

    private func layoutViews() {
        let height = button.bounds.height > 4 ? button.bounds.height : Self.barHeight
        let iconY = (height - Self.barHeight) / 2 + Self.verticalCenterOffset

        mainHighlight.frame = NSRect(x: 0, y: 0, width: mainWidth, height: height)

        // 所有元素共用同一行框；音符另加已标定的垂直补偿
        noteView.isHidden = !showsNote
        noteView.frame = NSRect(x: 0, y: iconY + Self.noteVerticalOffset,
                                width: noteWidth, height: Self.barHeight)
        titleView.frame = NSRect(x: noteWidth + noteGap, y: iconY,
                                 width: textWidth, height: Self.barHeight)

        for view in [previousView, playView, nextView] { view.isHidden = !showsControls }

        if showsControls {
            let cy = iconY + Self.controlVerticalOffset
            previousView.frame = NSRect(x: controlStart, y: cy,
                                        width: Self.controlWidth, height: Self.barHeight)
            playView.frame = NSRect(x: controlStart + Self.controlStep, y: cy,
                                    width: Self.controlWidth, height: Self.barHeight)
            nextView.frame = NSRect(x: controlStart + Self.controlStep * 2, y: cy,
                                    width: Self.controlWidth, height: Self.barHeight)
        }
    }

    // MARK: - 点击分发

    @objc func buttonClicked(_ sender: NSStatusBarButton) {
        let type = NSApp.currentEvent?.type
        if type == .rightMouseUp || type == .rightMouseDown {
            Diagnostics.log("statusbar right click")
            onSecondaryClick?()
            return
        }
        fire(regionAtCurrentMouse())
    }

    private func regionAtCurrentMouse() -> Region {
        let width = button.bounds.width
        guard width > 0 else { return .main }
        var x: CGFloat?

        if let window = button.window {
            let rectInWindow = button.convert(button.bounds, to: nil)
            let screenRect = window.convertToScreen(rectInWindow)
            if screenRect.width > 0 {
                let candidate = NSEvent.mouseLocation.x - screenRect.origin.x
                if candidate >= -5, candidate <= screenRect.width + 5 { x = candidate }
            }
        }

        if x == nil, let event = NSApp.currentEvent, event.window === button.window {
            let local = button.convert(event.locationInWindow, from: nil)
            if local.x >= -5, local.x <= width + 5 { x = local.x }
        }

        guard let value = x else { return .main }
        return region(at: value)
    }

    func region(at x: CGFloat) -> Region {
        guard showsControls else { return .main }
        let w = Self.controlWidth
        let playStart = controlStart + Self.controlStep
        let nextStart = controlStart + Self.controlStep * 2

        if x >= controlStart - 1 && x < controlStart + w + 1 { return .previous }
        if x >= playStart - 1 && x < playStart + w + 1 { return .play }
        if x >= nextStart - 1 && x < nextStart + w + 1 { return .next }
        return .main
    }

    func fire(_ region: Region) {
        Diagnostics.log("statusbar click \(region.rawValue)")
        switch region {
        case .main:
            flash(showsNote ? noteView : titleView)
            onTogglePanel?()
        case .previous:
            flash(previousView)
            onPrevious?()
        case .play:
            flash(playView)
            onPlayPause?()
        case .next:
            flash(nextView)
            onNext?()
        }
    }

    private func flash(_ view: NSView) {
        view.alphaValue = 0.4
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            view.animator().alphaValue = 1
        }
    }

    // MARK: - 自检（--selftest 用）

    var probeRegions: [(String, CGFloat)] {
        [
            ("main", mainWidth / 2),
            ("previous", controlStart + Self.controlWidth / 2),
            ("play", controlStart + Self.controlStep + Self.controlWidth / 2),
            ("next", controlStart + Self.controlStep * 2 + Self.controlWidth / 2)
        ]
    }

    var statusItemLength: CGFloat { item.length }

    /// 元素依次紧贴、从 x=0 起排，没有任何预留空白区
    var layoutIsCompact: Bool {
        guard showsControls else { return abs(noteView.frame.minX) < 0.5 }
        let gaps = [
            titleView.frame.minX - noteView.frame.maxX,
            previousView.frame.minX - titleView.frame.maxX,
            playView.frame.minX - previousView.frame.maxX,
            nextView.frame.minX - playView.frame.maxX
        ]
        let expected = [noteGap, Self.controlGap,
                        Self.controlStep - Self.controlWidth, Self.controlStep - Self.controlWidth]
        return abs(noteView.frame.minX) < 0.5
            && zip(gaps, expected).allSatisfy { abs($0 - $1) < 0.5 }
            && abs(statusItemLength - totalWidth) < 0.5
    }

    /// 扣除各自标定过的垂直补偿后，所有元素共用同一水平中心线
    var rowsAligned: Bool {
        let base = titleView.frame.midY
        var corrected: [CGFloat] = [
            previousView.frame.midY - Self.controlVerticalOffset,
            playView.frame.midY - Self.controlVerticalOffset,
            nextView.frame.midY - Self.controlVerticalOffset
        ]
        if showsNote { corrected.insert(noteView.frame.midY - Self.noteVerticalOffset, at: 0) }
        return corrected.allSatisfy { abs($0 - base) < 0.5 }
    }

    var isButtonBound: Bool { button.target === self && button.action != nil }

    func hitTestReachesButton(at x: CGFloat) -> Bool {
        let point = NSPoint(x: x, y: button.bounds.height / 2)
        return button.hitTest(point) === button
    }

    func simulateClick(atLocalX x: CGFloat) {
        fire(region(at: x))
    }
}
