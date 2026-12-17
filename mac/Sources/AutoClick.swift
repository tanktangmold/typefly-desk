import AppKit
import ApplicationServices

// MARK: - 自动帮你做（要「辅助功能」权限，只给这个扩展）
//
// 0.2 起不再动你的鼠标：叫控件自己做（AXActions.swift），光标一直是你的，那个窗口在后台也照样做。
// 光标旁的小圆点飞过去「点」一下给你看（任务窗口在前面时）。
// 向导往别的 App 送的事件（点击、滚轮、⌘A ⌘V）都带记号，向导的监视器认得出来，不会当成你做的。

enum AutoClick {
    /// 'TYGD'：向导自己发出的事件带这个记号
    static let marker: Int64 = 0x5459_4744

    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!

    /// 你在 系统设置 › 隐私与安全性 › 辅助功能 里打开了「Typefly Desk」
    static var allowed: Bool { !pretendNotAllowed && AXIsProcessTrusted() }

    /// 开发用（--live-test … --manual）：当成没有辅助功能权限，走「圈出来、你自己做」那条路
    static var pretendNotAllowed = false

    /// 弹出系统的「辅助功能」授权提示
    static func askPermission() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    static func isOurs(_ event: NSEvent) -> Bool {
        event.cgEvent?.getIntegerValueField(.eventSourceUserData) == marker
    }

    static func cg(_ p: NSPoint) -> CGPoint { AX.cg(p) }

    /// 别的 App 开着的弹出菜单在哪（AppKit 全局坐标）；没开着是 nil。只看窗口的层级和位置，不要录屏权限
    static func openMenuFrame() -> NSRect? {
        let level = Int(CGWindowLevelForKey(.popUpMenuWindow))
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for w in list where (w[kCGWindowLayer as String] as? Int) == level && (w[kCGWindowOwnerPID as String] as? Int32) != getpid() {
            guard let f = WindowList.frame(of: w), f.width > 20, f.height > 20 else { continue }
            return f
        }
        return nil
    }

    /// 你最后一次碰键盘、鼠标、触控板是什么时候（向导送给别的 App 的事件不算：它们不经过这里）
    /// 你最后一次点鼠标、按键是什么时候（真的手按的，不算向导送给 App 的）。只挪鼠标不算：
    /// 向导点出来的新窗口，你只是动了动鼠标，照样跟过去；你点了、按了，才算你自己换了窗口。和 Windows 版一样
    static var lastUserInput: Date {
        let kinds: [CGEventType] = [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]
        let ago = kinds.map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min() ?? .infinity
        return Date().addingTimeInterval(-ago)
    }
}
