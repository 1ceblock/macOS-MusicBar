# MusicBar

一个 macOS 菜单栏里的 Apple Music 控制器。不打开「音乐」App，就能在屏幕顶部直接切歌、暂停、看进度。

![菜单栏控制条](Preview/menubar.png)



![播放器面板](Preview/panel_glass.png)

纯 Swift + SwiftUI / AppKit，零第三方依赖，通过 AppleScript 与「音乐」App 通信。

## 下载

最新版本 **v1.0.4**（Apple Silicon / macOS 14+）：[下载 MusicBar.app.zip](https://github.com/1ceblock/macOS-MusicBar/releases/download/v1.0.4/MusicBar.app.zip)。历史版本见 [Releases](https://github.com/1ceblock/macOS-MusicBar/releases)。

## 功能

**菜单栏控制条** —— `♪ 歌名 ⏮ ⏸ ⏭` 一整条紧凑显示，宽度随歌名长度动态调节，长名自动截断。上一首 / 播放暂停 / 下一首直接可点，不用先展开面板；点左侧歌名区域打开完整面板，右键打开快捷菜单。

**播放器面板** —— 专辑封面、歌名 / 歌手 / 专辑、可拖拽进度条与剩余时间、随机 / 循环、喜欢、音量。macOS 26+ 下使用系统原生 `.glassEffect(.clear)` 液态玻璃：面板透明，能看见后面的窗口内容，而不是一块白色挡板。低版本自动降级。

**全局快捷键**（不需要辅助功能权限，基于 Carbon Event HotKey）：

| 组合    | 动作      |
| ----- | ------- |
| `⌥⌘←` | 上一首     |
| `⌥⌘→` | 下一首     |
| `⌥⌘P` | 播放 / 暂停 |

只在「音乐」App 运行时注册；退出「音乐」或退出 MusicBar 会注销全部热键，不再拦截任何按键。

**跟随 Music 生命周期** —— 打开「音乐」时状态栏自动出现，退出时状态栏项被移除、面板收起、热键注销，界面完全不显示。配合「登录时自动启动」开关（`SMAppService`），MusicBar 可后台常驻等待 Music 启动。

其他：浅色 / 深色模式自适应、封面缓存与失败重试、面板退出动画、状态栏歌名与歌手显示开关。

## 系统要求

- macOS 14.0 或更高，**Apple Silicon**（`build.sh` 编译目标为 `arm64`）
- 液态玻璃效果需要 macOS 26+；低版本仍可使用全部功能，只是面板为普通材质
- 构建需要 Xcode Command Line Tools（`swiftc`、`xcrun`、`iconutil`、`codesign`），不需要完整 Xcode

## 构建与安装

```bash
xcode-select --install   # 如尚未安装 Command Line Tools

git clone <本仓库地址>
cd macOS-MusicBar
./build.sh
open build/MusicBar.app
```

`build.sh` 会生成图标、编译全部 Swift 源码、打包并做 ad-hoc 签名，产物为 `build/MusicBar.app`。想长期使用，把它拖进「应用程序」即可。

## 首次使用

1. 第一次控制播放时，系统会弹出「MusicBar 想要控制『音乐』」，点**允许**。若误点拒绝，去「系统设置 › 隐私与安全性 › 自动化」里勾选 MusicBar。
2. 从网络下载的 `.app` 可能带隔离属性被 Gatekeeper 拦截，可执行 `xattr -cr MusicBar.app` 后重新打开。
3. 应用是 ad-hoc 签名，「登录时自动启动」有可能注册失败。失败时开关会自动回退并在菜单里显示原因，可改从「系统设置 › 通用 › 登录项与扩展」手动添加。

## 设置

面板右下角「⋯」菜单：在菜单栏显示音符图标 / 歌名 / 歌手、显示播放控制键、面板退出动画、全局快捷键开关与注册状态、登录时自动启动、退出。隐藏音符后歌名会从控制条最左侧开始，整条自动变窄。

## 调试参数

```bash
./build/MusicBar.app/Contents/MacOS/MusicBar --selftest                 # 布局 / 点击分区 / 热键自检
./build/MusicBar.app/Contents/MacOS/MusicBar --snapshot /tmp/mb-snap     # 离屏渲染面板与状态栏预览图
./build/MusicBar.app/Contents/MacOS/MusicBar --showpanel                 # 启动即展开面板（调试材质用）
```

运行日志（点击分发、AppleScript 结果、封面请求）写在 `~/Library/Caches/MusicBar/events.log`。

## 实现要点

- **状态栏只用单个 `NSStatusItem`**，由系统原生 `NSStatusBarButton` 承载点击；音符、歌名、三个图标都是 `hitTest` 返回 `nil` 的被动子视图，点击按鼠标相对 x 坐标分发。这样既是一个视觉整体，又避开了自定义 `NSStatusItem.view` 在新版 macOS 菜单栏收不到鼠标事件的问题。
- **AppleScript 桥**：编译后的脚本缓存在串行队列里执行，一次性取回播放状态与曲目信息；封面走 `raw data` / `data` 两种取法并带退避重试。
- **液态玻璃**：除了 SwiftUI 的 `.glassEffect`，还必须把 `NSHostingController.view.layer` 与 `NSPopover` 窗口背景设为透明，否则系统自带的不透明白色窗口会完全盖住玻璃。
- **生命周期**：`NSWorkspace` 的 didLaunch / didTerminate 通知驱动状态栏显隐与热键注册。
- **低功耗**：轮询间隔随面板可见性和播放状态自适应（隐藏且暂停时 6 秒一次），并监听 Music 的播放通知做即时刷新；面板隐藏时不拉封面、不跑进度条定时器。

## 已知限制

- 只编译 arm64；Intel Mac 需把 `build.sh` 里的 `-target` 改为对应架构或使用 universal 构建。
- 部分网络流媒体曲目没有 artwork 对象，AppleScript 会报 `-1728`，此时显示渐变占位图，属正常行为。
- 控制条宽度随歌名动态变化，切歌时整条会伸缩。这是「不留空白、动态调节」的取舍。
- 若 MusicBar 进程完全没运行，macOS 无法因「音乐」启动而把它拉起，所以「打开 Music 自动出现」以登录自启为前提。

## 版本记录

- **v1.0.4**：修复退出 Apple Music 后被自动重启——停止通知不再触发刷新、Music 退出后挂起全部脚本、所有控制方法与脚本执行前均做实时进程检查。
- **v1.0.3**：修复 macOS 27 上播放位置、音量、时长被 AppleScript `round` 静默吞掉而全部显示 0；修复音量条拖拽结束后卡在旧值；修复主线程 `syncHotKeys` 自激循环导致的持续高耗电。
- **v1.0.2**：大幅降低空闲耗电——自适应轮询、监听 Music 播放通知即时刷新、面板隐藏时不拉封面也不跑进度定时器、脚本队列降为 utility。
- **v1.0.1**：修复二级面板在部分 App 中无法展开；退出 Apple Music 时不再被意外重新打开；新增「在菜单栏显示音符图标」开关；状态栏元素按真实菜单栏重新垂直居中；预览截图去除元数据。
- **v1.0.0**：首个版本，菜单栏切歌 / 播放暂停、播放器面板、全局快捷键与跟随 Music 生命周期。

## 目录结构

| 路径                                                   | 内容                     |
| ---------------------------------------------------- | ---------------------- |
| `Sources/MusicBar/App.swift`                         | 应用入口、popover、事件监听、生命周期 |
| `Sources/MusicBar/StatusBarController.swift`         | 单组件菜单栏控制条与点击分发         |
| `Sources/MusicBar/PlayerPanelView.swift`             | 播放器面板与液态玻璃材质           |
| `Sources/MusicBar/PlayerModel.swift`                 | 播放状态、轮询、封面缓存与重试        |
| `Sources/MusicBar/ScriptBridge.swift`                | AppleScript 脚本与执行队列    |
| `Sources/MusicBar/HotKeyManager.swift`               | Carbon 全局热键            |
| `Sources/MusicBar/LaunchAtLogin.swift`               | 登录项                    |
| `Sources/MusicBar/SelfTest.swift` / `Snapshot.swift` | 自检与预览渲染                |
| `Scripts/gen_icon.swift`                             | 生成 App 图标              |
| `build.sh`                                           | 编译与打包                  |
| `Preview/`                                           | 界面预览截图                 |
