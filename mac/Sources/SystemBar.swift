import AppKit
import ApplicationServices

// MARK: - 窗口外面的东西：右上角那排图标、点开以后弹出来的（控制中心、Wi-Fi 列表、别的 App 的小面板）、程序坞
//
// 任务窗口的单子（ScreenItems.swift）只有那个窗口里的；你说「点右上角日期左边那个按钮，把声音调小」，要靠这里。
// 全部用辅助功能读、用辅助功能按，不动鼠标。

extension AX {
    static let barKind = "menu bar icon", dockKind = "Dock icon"

    /// 窗口外面的东西：弹出来的面板在最前（开着时），然后右上角的图标；你说到程序坞、最下面那排时再加程序坞
    static func outsideItems(goal: String, task: pid_t?) -> [ScreenItem] {
        var out = SystemBar.popup(besides: task).map { SystemBar.items(in: $0) } ?? []
        out += SystemBar.icons()
        if SystemBar.saysDock(goal) { out += SystemBar.dock() }
        return out
    }
}

extension AX {
    static func windows(_ pid: pid_t) -> [AXUIElement] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        return elements(app, kAXWindowsAttribute)
    }
}

enum SystemBar {
    /// 开发用（--talk-test … --bar）：只给一个窗口看的测试里，也看右上角和弹出来的面板
    static var inTest = false

    static func saysDock(_ q: String) -> Bool {
        q.range(of: #"程序坞|坞|最?(下面|底下|底部|下方|下边)[^，。]{0,8}(图标|那排|一排|那一排|App|应用)|\bdock\b|ドック|독"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    // MARK: 右上角的图标

    /// 哪些 App 在右上角有图标：全部问一遍要 3 秒多，所以在后台先问好记着（App 开关时再问）
    private static let lock = NSLock()
    private static var owners: [(pid: pid_t, name: String)] = []
    private static var scanning = false
    private static var observers: [NSObjectProtocol] = []

    static func warmUp() {
        guard AXIsProcessTrusted() else { return }
        if observers.isEmpty {
            for n in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
                observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: n, object: nil, queue: .main) { _ in
                    DispatchQueue.main.asyncAfter(deadline: .now() + 4) { scan() }
                })
            }
        }
        scan()
    }
    private static func scan() {
        lock.lock(); let busy = scanning; scanning = true; lock.unlock()
        guard !busy else { return }
        let apps = NSWorkspace.shared.runningApplications.filter { $0.processIdentifier != getpid() && $0.activationPolicy != .prohibited || $0.bundleIdentifier?.hasPrefix("com.apple.") == true }
            .map { ($0.processIdentifier, $0.localizedName ?? "") }
        DispatchQueue.global(qos: .utility).async {
            let found = apps.filter { pid, _ in
                let e = AXUIElementCreateApplication(pid)
                AXUIElementSetMessagingTimeout(e, 0.15)
                return AX.element(e, "AXExtrasMenuBar") != nil
            }
            lock.lock(); owners = found.map { (pid: $0.0, name: $0.1) }; scanning = false; lock.unlock()
        }
    }

    static func icons() -> [ScreenItem] {
        lock.lock(); let who = owners; lock.unlock()
        var out: [ScreenItem] = []
        for o in who {
            let app = AXUIElementCreateApplication(o.pid)
            AXUIElementSetMessagingTimeout(app, 0.3)
            guard let bar = AX.element(app, "AXExtrasMenuBar") else { continue }
            let system = NSRunningApplication(processIdentifier: o.pid)?.bundleIdentifier?.hasPrefix("com.apple.") == true
            var all: [AXUIElement] = []
            if let agent = agentBar(o.pid) { gather(agent, 0, &all) } else { gather(bar, 0, &all) }
            for e in all {
                guard let f = AX.frame(e), f.width >= 6, f.height >= 6 else { continue }
                var n = AX.clean(AX.name(e))
                if n.isEmpty { n = system ? "" : o.name }
                guard !n.isEmpty else { continue }
                let v = AX.clean(AX.value(e))
                out.append(ScreenItem(kind: AX.barKind, name: n, frame: f, state: v.isEmpty || v == n ? "" : "value: \"\(v)\"", element: e, role: AX.role(e)))
            }
        }
        // 同一个图标两处都读得到：留一个
        var kept: [ScreenItem] = []
        for i in out.sorted(by: { $0.frame.minX < $1.frame.minX }) where !kept.contains(where: { abs($0.center.x - i.center.x) < 6 }) { kept.append(i) }
        return kept
    }
    /// 新系统把控制中心、Wi-Fi、时钟这些放在 MenuBarAgent 的窗口里：从那个窗口拿的按得动（从 AXExtrasMenuBar 拿的会报失败）
    private static func agentBar(_ pid: pid_t) -> AXUIElement? {
        guard NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.apple.MenuBarAgent" else { return nil }
        return AX.windows(pid).first { (AX.frame($0)?.height ?? 99) < 60 }
    }
    private static func gather(_ e: AXUIElement, _ depth: Int, _ out: inout [AXUIElement]) {
        guard depth < 6 else { return }
        for c in AX.children(e) {
            // 别的 App 的图标在 MenuBarAgent 里只是个没名字的按钮：从那个 App 自己那里拿
            if AX.role(c) == kAXMenuBarItemRole { out.append(c) } else if AX.role(c) != kAXButtonRole { gather(c, depth + 1, &out) }
        }
    }

    // MARK: 弹出来的面板

    /// 右上角图标点开的面板（控制中心、Wi-Fi、别的 App 的小面板）：在普通窗口上面、从屏幕最上边挂下来的那个窗口
    static func popup(besides task: pid_t?) -> TaskWindow? {
        lock.lock(); let who = Set(owners.map(\.pid)); lock.unlock()
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for w in list {
            guard let layer = w[kCGWindowLayer as String] as? Int, layer > 0, layer < 1000, layer != 24,
                  let pid = (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, pid != getpid(), pid != task,
                  let id = (w[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  ((w[kCGWindowAlpha as String] as? Double) ?? 1) > 0.1,
                  let f = WindowList.frame(of: w), f.width > 100, f.height > 80, WindowList.mainHeight - f.maxY < 60 else { continue }
            let bundle = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
            if bundle == "com.apple.dock" || bundle == "com.apple.notificationcenterui" || bundle.isEmpty { continue }
            guard bundle == "com.apple.controlcenter" || who.contains(pid) else { continue }
            return TaskWindow(id: id, pid: pid)
        }
        return nil
    }

    static func items(in p: TaskWindow) -> [ScreenItem] {
        guard let f = WindowList.frame(p.id) else { return [] }
        let want = CGRect(x: f.minX, y: WindowList.mainHeight - f.maxY, width: f.width, height: f.height)
        if let w = AX.windows(p.pid).first(where: { abs((AX.frame($0)?.midX ?? -999) - want.midX) < 12 }) {
            return AX.collect(in: w, frame: want)
        }
        // 图标下面的菜单（不是窗口）：菜单挂在那个图标下面
        let app = AXUIElementCreateApplication(p.pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        guard let bar = AX.element(app, "AXExtrasMenuBar") else { return [] }
        for i in AX.children(bar) { for m in AX.children(i) where AX.role(m) == kAXMenuRole { return AX.collect(in: m, frame: want) } }
        return []
    }

    // MARK: 程序坞

    static func dock() -> [ScreenItem] {
        guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.processIdentifier else { return [] }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        return AX.children(app).flatMap { AX.children($0) }.compactMap { e in
            let n = AX.clean(AX.name(e))
            guard !n.isEmpty, let f = AX.frame(e), f.width > 8 else { return nil }
            return ScreenItem(kind: AX.dockKind, name: n, frame: f, element: e, role: AX.role(e))
        }
    }

    // MARK: 滑块

    /// 滑块拨到 text（「30%」「0.3」「加 10」不认，要最后的值）。回来拨到了哪里（百分之几），拨不动是 nil
    static func slide(_ e: AXUIElement, to text: String) -> Int? {
        let lo = AX.number(e, kAXMinValueAttribute) ?? 0, hi = AX.number(e, kAXMaxValueAttribute) ?? 100
        guard hi > lo, let want = target(text, lo: lo, hi: hi) else { return nil }
        AXUIElementSetMessagingTimeout(e, 1)
        let now0 = AX.number(e, kAXValueAttribute)
        _ = AXUIElementSetAttributeValue(e, kAXValueAttribute as CFString, NSNumber(value: want))
        usleep(150_000)
        func near() -> Bool { abs((AX.number(e, kAXValueAttribute) ?? lo) - want) <= (hi - lo) * 0.04 }
        // 直接写值不认的：一格一格拨
        if !near(), AX.number(e, kAXValueAttribute) == now0 {
            for _ in 0..<60 {
                guard let v = AX.number(e, kAXValueAttribute), !near() else { break }
                AXUIElementPerformAction(e, (v < want ? kAXIncrementAction : kAXDecrementAction) as CFString)
                usleep(40_000)
                if let n = AX.number(e, kAXValueAttribute), n == v || (n - want) * (v - want) < 0 { break }
            }
        }
        guard let v = AX.number(e, kAXValueAttribute), abs(v - want) <= (hi - lo) * 0.12 else { return nil }
        return Int(((v - lo) / (hi - lo) * 100).rounded())
    }
    static func target(_ text: String, lo: Double, hi: Double) -> Double? {
        let digits = text.replacingOccurrences(of: "％", with: "%").filter { "0123456789.-%".contains($0) }
        guard let v = Double(digits.filter { $0 != "%" }) else { return nil }
        // 最大是 1 的滑块（音量、亮度）：30 就是 30%
        let share = digits.contains("%") || (hi <= 1 && v > 1)
        return min(hi, max(lo, share ? lo + (hi - lo) * v / 100 : v))
    }
    static func percent(_ e: AXUIElement) -> String? {
        guard let v = AX.number(e, kAXValueAttribute) else { return nil }
        let lo = AX.number(e, kAXMinValueAttribute) ?? 0, hi = AX.number(e, kAXMaxValueAttribute) ?? 100
        return hi > lo ? "\(Int(((v - lo) / (hi - lo) * 100).rounded()))%" : nil
    }
}

// MARK: - 说了「做」就做，不只是指

enum Spoken {
    /// 问「在哪」「怎么弄」「教我」：要你指给他看；别的话都是叫你去做
    static func wantsPointing(_ q: String) -> Bool {
        q.range(of: #"在哪|哪里|哪儿|怎么[^，。]{0,8}(弄|做|点|用|设|改|开|关|找|办|操作)|教我|教教|指给我|指一下|告诉我怎么|\b(where|how do i|how to|show me (where|how))\b|どこ|やり方|教えて|어디|어떻게"#,
                options: [.regularExpression, .caseInsensitive]) != nil
    }
}
