import AppKit
import SwiftUI

/// 离屏渲染面板，用于在没有交互的情况下检查视觉效果。
/// 用法: MusicBar --snapshot <输出目录>
@MainActor
enum Snapshot {

    static func run(outputDirectory: String) {
        let dir = URL(fileURLWithPath: outputDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        render(name: "playing", model: makePlayingModel(), to: dir)
        render(name: "paused", model: makePausedModel(), to: dir)
        render(name: "idle", model: makeIdleModel(), to: dir)
        render(name: "notrunning", model: makeStoppedModel(), to: dir)
        renderStatusBar(to: dir)

        print("snapshots -> \(dir.path)")
    }

    // MARK: - 构造测试数据

    private static func sampleArtwork() -> NSImage {
        let size = NSSize(width: 600, height: 600)
        let image = NSImage(size: size)
        image.lockFocus()
        let gradient = NSGradient(colors: [
            NSColor(srgbRed: 0.98, green: 0.42, blue: 0.35, alpha: 1),
            NSColor(srgbRed: 0.55, green: 0.26, blue: 0.66, alpha: 1),
            NSColor(srgbRed: 0.16, green: 0.18, blue: 0.42, alpha: 1)
        ])
        gradient?.draw(in: NSRect(origin: .zero, size: size), angle: -55)

        let circle = NSBezierPath(ovalIn: NSRect(x: 300, y: 260, width: 240, height: 240))
        NSColor.white.withAlphaComponent(0.18).setFill()
        circle.fill()

        let inner = NSBezierPath(ovalIn: NSRect(x: 380, y: 340, width: 80, height: 80))
        NSColor.black.withAlphaComponent(0.35).setFill()
        inner.fill()

        image.unlockFocus()
        return image
    }

    private static func makePlayingModel() -> PlayerModel {
        let model = PlayerModel()
        var state = NowPlaying()
        state.isRunning = true
        state.state = .playing
        state.title = "夜航西飞"
        state.artist = "李健"
        state.album = "万物生长"
        state.duration = 254
        state.position = 87
        state.volume = 62
        state.shuffle = false
        state.repeatMode = .all
        state.loved = true
        state.hasArtwork = true
        model.setPreview(state, artwork: sampleArtwork())
        return model
    }

    private static func makePausedModel() -> PlayerModel {
        let model = PlayerModel()
        var state = NowPlaying()
        state.isRunning = true
        state.state = .paused
        state.title = "The Less I Know The Better"
        state.artist = "Tame Impala"
        state.album = "Currents"
        state.duration = 216
        state.position = 143
        state.volume = 40
        state.repeatMode = .one
        state.hasArtwork = false
        model.setPreview(state, artwork: nil)
        return model
    }

    private static func makeIdleModel() -> PlayerModel {
        let model = PlayerModel()
        var state = NowPlaying()
        state.isRunning = true
        state.state = .stopped
        model.setPreview(state, artwork: nil)
        return model
    }

    private static func makeStoppedModel() -> PlayerModel {
        let model = PlayerModel()
        model.setPreview(NowPlaying(), artwork: nil)
        return model
    }

    // MARK: - 状态栏预览（SwiftUI 模拟；运行时是原生 NSStatusBarButton）

    private static func renderStatusBar(to dir: URL) {
        renderMenuBar(name: "menubar", title: "夜航西飞", to: dir)
        renderMenuBar(name: "menubar_long",
                      title: "The Less I Know The Better (Live at Red Rocks)", to: dir)
        renderRealMenuBar(to: dir)
    }

    /// 用运行时的真实 NSStatusBarButton 布局验证居中与基线对齐（纯 AppKit 视图可离屏渲染）。
    private static func renderRealMenuBar(to dir: URL) {
        let controller = StatusBarController()
        var now = NowPlaying()
        now.isRunning = true
        now.state = .playing
        now.title = "Beat it Up"
        now.artist = "Michael Jackson"
        now.album = "Thriller"
        controller.update(now: now, showTitle: true, showArtist: false,
                          showControls: true, panelShown: false)
        guard let button = controller.anchorButton else { return }
        // 让 labelColor 在离屏渲染里解析成深色菜单栏下的白色
        button.appearance = NSAppearance(named: .darkAqua)
        button.layoutSubtreeIfNeeded()

        let bounds = button.bounds
        let scale: CGFloat = 3
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(bounds.width * scale), pixelsHigh: Int(bounds.height * scale),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        rep.size = bounds.size

        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = ctx
            NSColor(srgbRed: 0.086, green: 0.145, blue: 0.267, alpha: 1).setFill()
            NSRect(origin: .zero, size: bounds.size).fill()
            button.cacheDisplay(in: bounds, to: rep)
            ctx.flushGraphics()
        }
        NSGraphicsContext.restoreGraphicsState()

        if let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: dir.appendingPathComponent("menubar_real.png"))
        }
    }

    private static func renderMenuBar(name: String, title: String, to dir: URL) {
        let renderer = ImageRenderer(content: MenuBarPreview(title: title))
        renderer.scale = 3
        guard let image = renderer.nsImage,
              let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let data = rep.representation(using: .png, properties: [:]) else {
            print("render failed: \(name)")
            return
        }
        try? data.write(to: dir.appendingPathComponent("\(name).png"))
    }

    // MARK: - 渲染

    private static func render(name: String, model: PlayerModel, to dir: URL) {
        let state = PanelState()
        let view = PlayerPanelView(model: model, state: state, glassEnabled: false)
            .background(Color(nsColor: .windowBackgroundColor))

        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        renderer.proposedSize = ProposedViewSize(width: 336, height: nil)

        guard let image = renderer.nsImage,
              let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let data = rep.representation(using: .png, properties: [:]) else {
            print("render failed: \(name)")
            return
        }
        try? data.write(to: dir.appendingPathComponent("\(name).png"))
    }
}

private struct MenuBarPreview: View {
    var title: String

    var body: some View {
        HStack(spacing: 0) {
            // 与运行时一致：宽度由歌名决定，所有元素依次紧贴、无预留空白区
            Image(systemName: "music.note")
                .font(.system(size: 13, weight: .medium))
                .frame(width: 14)
            Spacer().frame(width: 3)

            Text(title)
                .font(.system(size: 13))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 150)

            // 与运行时一致：不再画竖线，歌名与控制键之间只留 6pt 间距
            Spacer().frame(width: 6)

            ForEach(["backward.fill", "pause.fill", "forward.fill"], id: \.self) { name in
                Image(systemName: name)
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 20)
                Spacer().frame(width: 1)
            }
        }
        .foregroundStyle(Color(nsColor: .labelColor))
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color(nsColor: NSColor(srgbRed: 0.96, green: 0.96, blue: 0.96, alpha: 1)))
    }
}
