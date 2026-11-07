import Foundation
import ServiceManagement

/// 「登录时自动启动」：用系统原生的 SMAppService，不手写 LaunchAgent。
/// 开启后 MusicBar 会常驻后台，于是「打开 Apple Music → 状态栏自动出现」才成立。
enum LaunchAtLogin {

    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    /// 返回 nil 表示成功，否则返回错误描述
    static func set(_ enabled: Bool) -> String? {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            Diagnostics.log("launch at login -> \(enabled ? "on" : "off")")
            return nil
        } catch {
            let message = error.localizedDescription
            Diagnostics.log("launch at login FAILED: \(message)")
            return message
        }
    }
}
