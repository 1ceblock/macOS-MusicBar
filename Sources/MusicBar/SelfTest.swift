import Foundation

/// 不需要真实鼠标事件，验证「单组件」控制条的点击分区与动作分发。
enum SelfTest {
    @MainActor
    static func run() {
        let controller = StatusBarController()
        var ok = controller.isButtonBound
        print("single status item, button action = \(ok ? "OK" : "FAIL")")

        var now = NowPlaying()
        now.isRunning = true
        now.state = .playing
        now.title = "测试歌曲名称"
        controller.update(now: now, showTitle: true, showArtist: false,
                          showControls: true, panelShown: false)

        var hits: [String] = []
        controller.onTogglePanel = { hits.append("main") }
        controller.onPrevious = { hits.append("previous") }
        controller.onPlayPause = { hits.append("play") }
        controller.onNext = { hits.append("next") }

        for (expected, x) in controller.probeRegions {
            hits.removeAll()
            controller.simulateClick(atLocalX: x)
            let actual = hits.first ?? "NONE"
            let direct = controller.hitTestReachesButton(at: x)
            let pass = actual == expected && direct
            ok = ok && pass
            print("\(expected) (x=\(Int(x))) -> \(actual), hitTest=button \(direct ? "OK" : "FAIL") \(pass ? "OK" : "FAIL")")
        }

        controller.update(now: now, showTitle: true, showArtist: false,
                          showControls: false, panelShown: false)
        let hiddenOK = controller.region(at: 120) == .main
        ok = ok && hiddenOK
        print("controls hidden -> main \(hiddenOK ? "OK" : "FAIL")")

        // 动态调节：短歌名更窄、长歌名更宽，但两种情况下都紧凑无留白、行框对齐
        var short = now
        short.title = "A"
        controller.update(now: short, showTitle: true, showArtist: false,
                          showControls: true, panelShown: false)
        let shortLength = controller.statusItemLength
        let shortCompact = controller.layoutIsCompact
        let shortAligned = controller.rowsAligned

        var long = now
        long.title = "The Less I Know The Better (Live at Some Very Long Venue Name)"
        controller.update(now: long, showTitle: true, showArtist: true,
                          showControls: true, panelShown: false)
        let longLength = controller.statusItemLength
        let longCompact = controller.layoutIsCompact
        let longAligned = controller.rowsAligned

        let dynamic = longLength > shortLength + 20
        ok = ok && dynamic
        print("dynamic width short \(Int(shortLength)) -> long \(Int(longLength)) "
              + "\(dynamic ? "OK" : "FAIL")")

        let compact = shortCompact && longCompact
        let aligned = shortAligned && longAligned
        ok = ok && compact && aligned
        print("compact (short \(shortCompact ? "OK" : "FAIL"), long \(longCompact ? "OK" : "FAIL")) "
              + "rows aligned (short \(shortAligned ? "OK" : "FAIL"), long \(longAligned ? "OK" : "FAIL"))")

        // 动态布局下点击分区要跟着移动
        controller.update(now: short, showTitle: true, showArtist: false,
                          showControls: true, panelShown: false)
        hits.removeAll()
        controller.simulateClick(atLocalX: controller.probeRegions[3].1)
        let afterResize = hits.first == "next"
        ok = ok && afterResize
        print("hit region follows dynamic layout \(afterResize ? "OK" : "FAIL")")

        // 隐藏音符：整条变窄（少 17pt），歌名从 x=0 起，控制键仍紧凑对齐且可点
        controller.update(now: short, showTitle: true, showArtist: false,
                          showControls: true, panelShown: false, showNote: false)
        let noNoteLength = controller.statusItemLength
        let noNoteCompact = controller.layoutIsCompact
        let noNoteAligned = controller.rowsAligned
        hits.removeAll()
        controller.simulateClick(atLocalX: controller.probeRegions[3].1)
        let noNoteClickOK = hits.first == "next"
        let noNoteOK = noNoteLength < shortLength - 10 && noNoteCompact && noNoteAligned && noNoteClickOK
        ok = ok && noNoteOK
        print("note hidden: width \(Int(shortLength)) -> \(Int(noNoteLength)) "
              + "compact \(noNoteCompact ? "OK" : "FAIL") aligned \(noNoteAligned ? "OK" : "FAIL") "
              + "click \(noNoteClickOK ? "OK" : "FAIL") \(noNoteOK ? "OK" : "FAIL")")

        // 全局热键：组合定义、注册 / 注销必须可逆，且退出时全部释放
        let hotKeys = HotKeyManager.shared
        let combosOK = hotKeys.comboSummary == ["⌥⌘←#1", "⌥⌘→#2", "⌥⌘P#3"]
        hotKeys.activate()
        let activeOK = hotKeys.isActive && hotKeys.statusLines.count == 3
        hotKeys.deactivate()
        let releasedOK = !hotKeys.isActive && hotKeys.statusLines.isEmpty
        let hotKeyOK = combosOK && activeOK && releasedOK
        ok = ok && hotKeyOK
        print("hotkeys \(combosOK ? "combos OK" : "combos FAIL"), "
              + "activate \(activeOK ? "OK" : "FAIL"), deactivate \(releasedOK ? "OK" : "FAIL")")

        print(ok ? "SELFTEST PASS" : "SELFTEST FAIL")
    }
}
