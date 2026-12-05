import AppKit
import SwiftUI

struct PlayerPanelView: View {

    @ObservedObject var model: PlayerModel
    @ObservedObject var state: PanelState

    /// 离屏快照渲染时关掉玻璃（ImageRenderer 画不出系统材质）
    var glassEnabled: Bool = true

    private let panelWidth: CGFloat = 336

    var body: some View {
        VStack(spacing: 0) {
            topBar

            Group {
                if model.access.isDenied {
                    permissionState
                } else if !model.now.isRunning {
                    launchState
                } else if !model.now.hasTrack {
                    idleState
                } else {
                    trackSection
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)

            scrubSection
            controlsSection
            volumeSection
            footer
        }
        .frame(width: panelWidth)
        .background(backdrop)
        .modifier(GlassPanel(enabled: glassEnabled))
        .opacity(state.isClosing ? 0 : 1)
        .scaleEffect(state.isClosing ? 0.96 : 1, anchor: .top)
        .offset(y: state.isClosing ? -6 : 0)
        .animation(.easeIn(duration: 0.18), value: state.isClosing)
    }

    // MARK: - 背景

    /// 玻璃模式下背景必须是完全透明的：液态玻璃的重点是让后面的窗口内容透出来，
    /// 而不是用封面糊化/白色遮罩盖住别的页面。封面只作为面板内的一张缩略图显示。
    @ViewBuilder
    private var backdrop: some View {
        if glassEnabled {
            Color.clear
        } else {
            // 仅离屏快照 / 低版本降级时用，保证预览里文字仍可读
            ZStack(alignment: .top) {
                if let image = model.artwork {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: panelWidth, height: 300)
                        .blur(radius: 42, opaque: true)
                        .overlay {
                            Color(nsColor: .windowBackgroundColor).opacity(0.62)
                        }
                        .mask {
                            LinearGradient(
                                stops: [
                                    .init(color: .black, location: 0),
                                    .init(color: .black.opacity(0.45), location: 0.5),
                                    .init(color: .clear, location: 1)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        }
                        .allowsHitTesting(false)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    // MARK: - 顶栏

    private var topBar: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(Palette.brand)
                .frame(width: 5, height: 5)
                .opacity(model.now.state.isPlaying ? 1 : 0.28)

            Text(statusText)
                .font(.system(size: 11, weight: .semibold))
                .tracking(1.0)
                .foregroundStyle(Color(nsColor: .secondaryLabelColor))

            Spacer(minLength: 0)

            IconButton(
                state: state,
                id: "love",
                systemName: model.now.loved ? "heart.fill" : "heart",
                size: 13,
                active: model.now.loved,
                help: "喜欢"
            ) {
                model.toggleLove()
            }
            .disabled(!model.now.hasTrack)
            .opacity(model.now.hasTrack ? 1 : 0.35)
        }
        .padding(.horizontal, 16)
        .padding(.top, 11)
    }

    private var statusText: String {
        if model.access.isDenied { return "需要授权" }
        if !model.now.isRunning { return "MUSIC 未运行" }
        switch model.now.state {
        case .playing: return "正在播放"
        case .paused: return "已暂停"
        case .stopped: return "APPLE MUSIC"
        }
    }

    // MARK: - 曲目信息

    private var trackSection: some View {
        HStack(spacing: 13) {
            ArtworkView(image: model.artwork, size: 84)

            VStack(alignment: .leading, spacing: 2.5) {
                Text(model.now.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color(nsColor: .labelColor))
                    .lineLimit(1)
                    .truncationMode(.tail)

                Text(model.now.artist.isEmpty ? "未知艺人" : model.now.artist)
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                    .lineLimit(1)

                Text(model.now.album.isEmpty ? "—" : model.now.album)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color(nsColor: .tertiaryLabelColor))
                    .lineLimit(1)
            }

            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
    }

    // MARK: - 进度

    private var scrubSection: some View {
        Group {
            if state.panelVisible {
                TimelineView(.periodic(from: Date(), by: 1.0)) { context in
                    scrubContent(fraction: state.dragScrub ?? model.progress(at: context.date))
                }
            } else {
                // 面板隐藏时不再跑定时器，避免宿主编排持续唤醒
                scrubContent(fraction: state.dragScrub ?? model.progress(at: Date()))
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
    }

    @ViewBuilder
    private func scrubContent(fraction: Double) -> some View {
        VStack(spacing: 3) {
            ScrubBar(
                state: state,
                fraction: fraction,
                enabled: model.now.hasTrack && model.now.duration > 0
            ) { target in
                model.seek(toFraction: target)
            }

            HStack(spacing: 0) {
                Text(Self.timeString(fraction * model.now.duration))
                Spacer(minLength: 0)
                Text("-" + Self.timeString(max(0, model.now.duration - fraction * model.now.duration)))
            }
            .font(.system(size: 11, weight: .medium).monospacedDigit())
            .foregroundStyle(Color(nsColor: .tertiaryLabelColor))
        }
    }

    // MARK: - 控制按钮

    private var controlsSection: some View {
        HStack(spacing: 0) {
            IconButton(state: state, id: "shuffle", systemName: "shuffle", size: 12.5,
                       active: model.now.shuffle, help: "随机播放") {
                model.toggleShuffle()
            }
            Spacer(minLength: 0)
            IconButton(state: state, id: "prev", systemName: "backward.fill", size: 15, help: "上一首") {
                model.previous()
            }
            Spacer(minLength: 0)
            playButton
            Spacer(minLength: 0)
            IconButton(state: state, id: "next", systemName: "forward.fill", size: 15, help: "下一首") {
                model.next()
            }
            Spacer(minLength: 0)
            IconButton(
                state: state,
                id: "repeat",
                systemName: model.now.repeatMode == .one ? "repeat.1" : "repeat",
                size: 12.5,
                active: model.now.repeatMode != .off,
                help: "循环模式"
            ) {
                model.cycleRepeat()
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .opacity(model.now.hasTrack ? 1 : 0.4)
        .disabled(!model.now.hasTrack)
    }

    private var playButton: some View {
        Button {
            model.togglePlayPause()
        } label: {
            ZStack {
                Circle().fill(Palette.gradient.opacity(glassEnabled ? 0.62 : 1))
                Image(systemName: model.now.state.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
                    .offset(x: model.now.state.isPlaying ? 0 : 1.5)
            }
            .frame(width: 42, height: 42)
            .modifier(GlassCircle(enabled: glassEnabled))
            .shadow(color: Palette.brand.opacity(0.35), radius: 7, x: 0, y: 3)
        }
        .buttonStyle(.plain)
        .help(model.now.state.isPlaying ? "暂停" : "播放")
    }

    // MARK: - 音量

    private var volumeSection: some View {
        HStack(spacing: 9) {
            Image(systemName: "speaker.fill")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.tertiary)
            VolumeBar(state: state, fraction: Double(model.now.volume) / 100.0) { target in
                model.setVolume(Int((target * 100).rounded()))
            }
            Image(systemName: "speaker.wave.3.fill")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 17)
        .padding(.top, 10)
        .opacity(model.now.isRunning ? 1 : 0.4)
    }

    // MARK: - 底栏

    private var footer: some View {
        HStack(spacing: 8) {
            Button {
                model.openMusicApp()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "music.note")
                        .font(.system(size: 10, weight: .semibold))
                    Text("Apple Music")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Spacer(minLength: 0)

            Menu {
                Toggle("在菜单栏显示音符图标", isOn: state.noteBinding)
                Toggle("在菜单栏显示歌名", isOn: state.titleBinding)
                Toggle("在菜单栏显示歌手", isOn: state.artistBinding)
                    .disabled(!state.showMenuBarTitle)
                Divider()
                Toggle("菜单栏显示播放控制键", isOn: state.controlsBinding)
                Toggle("面板退出动画", isOn: state.animationBinding)
                Divider()
                Toggle("全局快捷键 ⌥⌘← / ⌥⌘→ / ⌥⌘P", isOn: state.hotKeysBinding)
                Text(state.hotKeyStatus)
                Divider()
                Toggle("登录时自动启动", isOn: state.launchAtLoginBinding)
                Text("Music 退出时自动隐藏状态栏")
                if !state.notice.isEmpty {
                    Text(state.notice)
                }
                Divider()
                Button("退出 MusicBar") {
                    NSApp.terminate(nil)
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                    .frame(width: 24, height: 20)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 11)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 1)
                .padding(.horizontal, 12)
        }
    }

    // MARK: - 空状态

    private var permissionState: some View {
        stateCard(
            systemName: "hand.raised.fill",
            title: "需要授权",
            message: "在「系统设置 › 隐私与安全性 › 自动化」中允许 MusicBar 控制「音乐」。",
            actionTitle: "打开系统设置"
        ) {
            model.openAutomationSettings()
        }
    }

    private var launchState: some View {
        stateCard(
            systemName: "music.note",
            title: "Apple Music 未运行",
            message: "启动「音乐」后即可在这里查看和控制播放。",
            actionTitle: "启动 Apple Music"
        ) {
            model.openMusicApp()
        }
    }

    private var idleState: some View {
        stateCard(
            systemName: "pause.circle",
            title: "当前没有播放内容",
            message: "在 Apple Music 里挑一首歌开始播放吧。",
            actionTitle: "打开 Apple Music"
        ) {
            model.openMusicApp()
        }
    }

    private func stateCard(
        systemName: String,
        title: String,
        message: String,
        actionTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        VStack(spacing: 9) {
            ZStack {
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .fill(Palette.gradient)
                    .frame(width: 56, height: 56)
                    .shadow(color: Palette.brand.opacity(0.28), radius: 8, y: 4)
                Image(systemName: systemName)
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(.white)
            }

            VStack(spacing: 3) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color(nsColor: .labelColor))
                Text(message)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button(action: action) {
                Text(actionTitle)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Palette.brand)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background {
                        Capsule().fill(Palette.brand.opacity(0.12))
                    }
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .padding(.horizontal, 12)
    }

    // MARK: - 工具

    static func timeString(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - 原生液态玻璃（macOS 26+）

/// 面板整体：用 .clear 透明玻璃，只提供折射高光与边缘，不遮挡后面的页面内容。
private struct GlassPanel: ViewModifier {
    let enabled: Bool

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *), enabled {
            content.glassEffect(
                .clear.interactive(),
                in: RoundedRectangle(cornerRadius: 22, style: .continuous)
            )
        } else {
            content
        }
    }
}

/// 播放键：玻璃圆底 + 品牌色渐变叠色
private struct GlassCircle: ViewModifier {
    let enabled: Bool

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *), enabled {
            content.glassEffect(.regular.tint(Color(red: 0.976, green: 0.129, blue: 0.235).opacity(0.22)).interactive(), in: .circle)
        } else {
            content
        }
    }
}
