import SwiftUI

// MARK: - 配色

enum Palette {
    static let brand = Color(red: 0.976, green: 0.129, blue: 0.235)      // #F9213C
    static let brandSoft = Color(red: 0.992, green: 0.373, blue: 0.463)  // #FD5F76

    static var gradient: LinearGradient {
        LinearGradient(colors: [brandSoft, brand], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

// MARK: - 面板的临时界面状态
// 说明：本机 SDK 的 @State 依赖 Xcode 自带的宏插件，用纯命令行工具链编译时不可用，
// 因此这里把界面状态统一放进一个 ObservableObject 管理。

final class PanelState: ObservableObject {
    @Published var dragScrub: Double?
    @Published var hoverScrub = false
    @Published var dragVolume: Double?
    @Published var hoverVolume = false
    /// 只有手势进行中才使用 dragVolume；否则始终显示模型里的真实音量。
    @Published var draggingVolume = false
    @Published var hoveredControl: String?

    @Published var showMenuBarTitle: Bool
    @Published var showMenuBarNote: Bool
    @Published var showArtist: Bool
    @Published var showMenuBarControls: Bool
    @Published var closeAnimation: Bool
    @Published var hotKeysEnabled: Bool
    @Published var launchAtLogin: Bool

    /// 全局快捷键的实际注册状态（由 AppDelegate 更新，仅用于菜单展示）
    @Published var hotKeyStatus = "未启用"
    /// 设置项操作失败时的提示
    @Published var notice = ""

    /// 面板是否可见。隐藏时暂停进度条定时器与封面拉取，降低耗电。
    @Published var panelVisible = false
    /// 面板正在播放退出动画
    @Published var isClosing = false

    init() {
        let defaults = UserDefaults.standard
        showMenuBarTitle = defaults.object(forKey: "showMenuBarTitle") as? Bool ?? true
        showMenuBarNote = defaults.object(forKey: "showMenuBarNote") as? Bool ?? true
        showArtist = defaults.object(forKey: "showArtist") as? Bool ?? false
        showMenuBarControls = defaults.object(forKey: "showMenuBarControls") as? Bool ?? true
        closeAnimation = defaults.object(forKey: "closeAnimation") as? Bool ?? true
        hotKeysEnabled = defaults.object(forKey: "hotKeysEnabled") as? Bool ?? true
        launchAtLogin = LaunchAtLogin.isEnabled
    }

    var hotKeysBinding: Binding<Bool> {
        Binding(get: { self.hotKeysEnabled },
                set: { self.set(\.hotKeysEnabled, $0, key: "hotKeysEnabled") })
    }

    var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { self.launchAtLogin },
            set: { newValue in
                if let error = LaunchAtLogin.set(newValue) {
                    // 注册失败（多为签名/权限限制）时回退开关，并给出提示
                    self.notice = "登录项设置失败：\(error)"
                    self.launchAtLogin = LaunchAtLogin.isEnabled
                } else {
                    self.notice = ""
                    self.launchAtLogin = newValue
                }
            }
        )
    }

    var titleBinding: Binding<Bool> {
        Binding(get: { self.showMenuBarTitle }, set: { self.set(\.showMenuBarTitle, $0, key: "showMenuBarTitle") })
    }

    var noteBinding: Binding<Bool> {
        Binding(get: { self.showMenuBarNote }, set: { self.set(\.showMenuBarNote, $0, key: "showMenuBarNote") })
    }

    var artistBinding: Binding<Bool> {
        Binding(get: { self.showArtist }, set: { self.set(\.showArtist, $0, key: "showArtist") })
    }

    var controlsBinding: Binding<Bool> {
        Binding(get: { self.showMenuBarControls },
                set: { self.set(\.showMenuBarControls, $0, key: "showMenuBarControls") })
    }

    var animationBinding: Binding<Bool> {
        Binding(get: { self.closeAnimation }, set: { self.set(\.closeAnimation, $0, key: "closeAnimation") })
    }

    private func set(_ keyPath: ReferenceWritableKeyPath<PanelState, Bool>, _ value: Bool, key: String) {
        self[keyPath: keyPath] = value
        UserDefaults.standard.set(value, forKey: key)
    }
}

// MARK: - 封面

struct ArtworkView: View {
    var image: NSImage?
    var size: CGFloat

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    Palette.gradient
                    Image(systemName: "music.note")
                        .font(.system(size: size * 0.34, weight: .medium))
                        .foregroundStyle(.white.opacity(0.92))
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: size * 0.16, style: .continuous)
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.75)
        }
        .shadow(color: .black.opacity(0.25), radius: 9, x: 0, y: 4)
    }
}

// MARK: - 进度条

struct ScrubBar: View {
    @ObservedObject var state: PanelState
    var fraction: Double
    var enabled: Bool
    var onCommit: (Double) -> Void

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let value = min(1, max(0, state.dragScrub ?? fraction))
            let active = (state.hoverScrub || state.dragScrub != nil) && enabled
            let barHeight: CGFloat = active ? 5 : 3.5

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.14))
                    .frame(height: barHeight)

                Capsule()
                    .fill(Palette.gradient)
                    .frame(width: max(0, width * value), height: barHeight)

                Circle()
                    .fill(Color.white)
                    .frame(width: 10, height: 10)
                    .shadow(color: .black.opacity(0.3), radius: 2, y: 0.5)
                    .offset(x: max(0, width * value) - 5)
                    .opacity(active ? 1 : 0)
            }
            .frame(height: 14)
            .contentShape(Rectangle())
            .onHover { inside in
                state.hoverScrub = inside
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        guard enabled else { return }
                        state.dragScrub = min(1, max(0, gesture.location.x / width))
                    }
                    .onEnded { gesture in
                        guard enabled else { return }
                        let target = min(1, max(0, gesture.location.x / width))
                        state.dragScrub = nil
                        onCommit(target)
                    }
            )
        }
        .frame(height: 14)
        .opacity(enabled ? 1 : 0.4)
    }
}

// MARK: - 音量条

struct VolumeBar: View {
    @ObservedObject var state: PanelState
    var fraction: Double
    var onCommit: (Double) -> Void

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let value = min(1, max(0, state.draggingVolume ? (state.dragVolume ?? fraction) : fraction))
            let emphasized = state.hoverVolume || state.draggingVolume

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.13))
                    .frame(height: 3.5)
                Capsule()
                    .fill(Color.primary.opacity(emphasized ? 0.55 : 0.38))
                    .frame(width: max(0, width * value), height: 3.5)
            }
            .frame(height: 12)
            .contentShape(Rectangle())
            .onHover { inside in
                state.hoverVolume = inside
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        if !state.draggingVolume { state.draggingVolume = true }
                        state.dragVolume = min(1, max(0, gesture.location.x / width))
                    }
                    .onEnded { gesture in
                        let target = min(1, max(0, gesture.location.x / width))
                        state.dragVolume = nil
                        state.draggingVolume = false
                        onCommit(target)
                    }
            )
        }
        .frame(height: 12)
    }
}

// MARK: - 小图标按钮

struct IconButton: View {
    @ObservedObject var state: PanelState
    var id: String
    var systemName: String
    var size: CGFloat = 13
    var active = false
    var help: String = ""
    var action: () -> Void

    private var hovering: Bool { state.hoveredControl == id }

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(active ? Palette.brand : Color.secondary)
                .frame(width: 30, height: 24)
                .background {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.primary.opacity(hovering ? 0.07 : 0))
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside {
                state.hoveredControl = id
            } else if state.hoveredControl == id {
                state.hoveredControl = nil
            }
        }
        .help(help)
    }
}
