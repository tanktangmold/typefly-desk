import AppKit
import ApplicationServices
import Carbon.HIToolbox

// MARK: - 不动你的鼠标：叫控件自己做（辅助功能）
//
// 点按钮、链接、菜单，选左边栏的一行，打勾，选下拉菜单里的一项，填字，滚动：都是叫那个控件自己做，光标一直是你的；
// 那个窗口在后面、被别的窗口挡住也照样做。
// 控件不接受的（很多网页的「按钮」只是一块有点击事件的地方），而且那个位置上没有危险的按钮、没有开关，
// 才往那个 App 送一下点击（CGEvent.postToPid：只送给它，光标不动）。和 Windows 版 UiaActions.cs 同一套做法。

/// 系统私有的函数：辅助功能里的窗口 → 窗口号（CGWindowID）。窗口管理工具都用它
@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError

/// 要帮你做事的窗口：你提问时在最前面的那个
struct TaskWindow: Equatable {
    let id: CGWindowID
    let pid: pid_t

    var appName: String { NSRunningApplication(processIdentifier: pid)?.localizedName ?? "?" }
}

// MARK: - 窗口列表

/// 窗口在哪、谁的、哪个在上面（CGWindowList）：不要权限；窗口标题要录屏权限（向导有）
enum WindowList {
    static var mainHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    static func info(_ id: CGWindowID) -> [String: Any]? {
        (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?.first
    }

    /// AppKit 全局坐标（左下角原点）
    static func frame(of w: [String: Any]) -> NSRect? {
        guard let b = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b) else { return nil }
        return NSRect(x: r.minX, y: mainHeight - r.maxY, width: r.width, height: r.height)
    }

    static func frame(_ id: CGWindowID) -> NSRect? { info(id).flatMap(frame(of:)) }
    static func exists(_ id: CGWindowID) -> Bool { info(id) != nil }
    static func isOnScreen(_ id: CGWindowID) -> Bool { (info(id)?[kCGWindowIsOnscreen as String] as? Bool) ?? false }
    static func title(_ id: CGWindowID) -> String { info(id)?[kCGWindowName as String] as? String ?? "" }
    static func pid(of id: CGWindowID) -> pid_t? { info(id).flatMap(pid) }

    /// Read one live record instead of querying a potentially different window for
    /// each field. Missing, hidden and mismatching windows never pass this check.
    static func postedClickTarget(_ window: CGWindowID) -> PostedClickTarget? {
        guard let row = Self.info(window), let liveID = Self.id(row), let owner = Self.pid(row),
              let bounds = Self.frame(of: row) else { return nil }
        return PostedClickTarget(windowID: liveID, owner: owner,
                                 onScreen: (row[kCGWindowIsOnscreen as String] as? Bool) ?? false, frame: bounds)
    }

    private static func onScreen() -> [[String: Any]] {
        CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    }

    private static func pid(_ w: [String: Any]) -> pid_t? { (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value }
    private static func id(_ w: [String: Any]) -> CGWindowID? { (w[kCGWindowNumber as String] as? NSNumber)?.uint32Value }

    /// App 的普通窗口：第 0 层、看得见、不太小，不是向导自己的
    private static func isAppWindow(_ w: [String: Any]) -> Bool {
        guard (w[kCGWindowLayer as String] as? Int) == 0, pid(w) != getpid(),
              ((w[kCGWindowAlpha as String] as? Double) ?? 1) > 0.1, let f = frame(of: w) else { return false }
        return f.width > 80 && f.height > 60
    }

    /// 窗口 id 在 p（左上角原点）这一点上有没有被别的普通窗口挡住
    static func hiddenAt(_ p: CGPoint, of id: CGWindowID) -> Bool {
        for w in onScreen() where isAppWindow(w) {
            guard let i = Self.id(w), let f = frame(of: w) else { continue }
            if i == id { return false }
            if f.contains(NSPoint(x: p.x, y: mainHeight - p.y)) { return true }
        }
        return true
    }

    /// 某个 App 最上面的那个窗口
    static func top(of pid: pid_t) -> CGWindowID? {
        onScreen().first { isAppWindow($0) && Self.pid($0) == pid }.flatMap(id)
    }

    /// 现在开着的 App 窗口（从最上面往下），不含向导自己的
    static func appWindows() -> [TaskWindow] {
        onScreen().filter(isAppWindow).compactMap { w in
            guard let i = id(w), let p = pid(w) else { return nil }
            return TaskWindow(id: i, pid: p)
        }
    }

    /// 某个 App 现在开着的窗口
    static func ids(of pid: pid_t) -> Set<CGWindowID> {
        Set(onScreen().filter { isAppWindow($0) && Self.pid($0) == pid }.compactMap(id))
    }

    /// 前台 App 最上面的窗口；向导自己在前台时，是除了向导以外最上面的那个窗口
    static func front() -> TaskWindow? {
        if let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid() {
            return top(of: app.processIdentifier).map { TaskWindow(id: $0, pid: app.processIdentifier) }
        }
        guard let w = onScreen().first(where: isAppWindow), let i = id(w), let p = pid(w) else { return nil }
        return TaskWindow(id: i, pid: p)
    }

    /// id 是不是盖在 owner 上面的小窗口（表单、对话框、弹出来的面板）：同一个 App，大半落在 owner 里面，又比它小。
    /// 这种窗口算 owner 的一部分：截图一起截、在里面点，任务窗口不换成它
    static func sitsOn(_ id: CGWindowID, _ owner: CGWindowID) -> Bool {
        guard id != owner, let a = info(id), let b = info(owner), let p = pid(a), p == pid(b),
              let r = frame(of: a), let f = frame(of: b) else { return false }
        let inside = r.intersection(f)
        return inside.width * inside.height >= 0.8 * r.width * r.height && r.width * r.height < 0.9 * f.width * f.height
    }

    /// w 要是盖在同一个 App 下面某个窗口上的表单、对话框，换成下面那个窗口
    static func owner(of w: TaskWindow) -> TaskWindow {
        var below = false
        for x in onScreen() where isAppWindow(x) && pid(x) == w.pid {
            guard let i = id(x) else { continue }
            if i == w.id { below = true; continue }
            if below && sitsOn(w.id, i) { return TaskWindow(id: i, pid: w.pid) }
        }
        return w
    }

    /// p 上面最上层的窗口：不算向导自己的，也不算程序坞、菜单栏这些
    static func top(at p: NSPoint) -> (id: CGWindowID, pid: pid_t, frame: NSRect)? {
        let dock = Int(CGWindowLevelForKey(.dockWindow))
        for w in onScreen() {
            guard let layer = w[kCGWindowLayer as String] as? Int, layer >= 0, layer < dock, pid(w) != getpid(),
                  ((w[kCGWindowAlpha as String] as? Double) ?? 1) > 0.1, let f = frame(of: w), f.width > 80, f.height > 80,
                  f.contains(p), let i = id(w), let o = pid(w) else { continue }
            return (i, o, f)
        }
        return nil
    }

    /// 同一个 App 盖在这个窗口上面的窗口（对话框、表单、弹出来的菜单）：后台截图时一起截进来
    static func sameAppAbove(_ id: CGWindowID) -> [CGWindowID] {
        guard let me = info(id), let pid = pid(me), let f = frame(of: me) else { return [] }
        let above = CGWindowListCopyWindowInfo([.optionOnScreenAboveWindow], id) as? [[String: Any]] ?? []
        return above.filter { w in
            guard Self.pid(w) == pid, let r = frame(of: w), ((w[kCGWindowAlpha as String] as? Double) ?? 1) > 0.1 else { return false }
            return r.intersects(f)
        }.compactMap(Self.id)
    }

    /// 画网页的 App（浏览器、用网页做的 App）：窗口整个被挡住时不再重画，截到的可能是挡住之前的样子
    static func drawsWeb(_ pid: pid_t) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
        let browsers: Set<String> = ["com.apple.Safari", "com.apple.SafariTechnologyPreview", "com.google.Chrome", "com.google.Chrome.canary",
                                     "com.microsoft.edgemac", "company.thebrowser.Browser", "com.brave.Browser", "org.mozilla.firefox",
                                     "com.operasoftware.Opera", "com.vivaldi.Vivaldi", "org.chromium.Chromium"]
        if let id = app.bundleIdentifier, browsers.contains(id) { return true }
        guard let url = app.bundleURL else { return false }
        // 用 Chromium、Electron 做的（换了名字的浏览器也算）：有一个画网页的「… Helper (Renderer).app」，
        // Electron 的在 Contents/Frameworks 里，浏览器的在「… Framework.framework/Versions/Current/Helpers」里
        let fm = FileManager.default
        let frameworks = url.appendingPathComponent("Contents/Frameworks")
        let names = (try? fm.contentsOfDirectory(atPath: frameworks.path)) ?? []
        if names.contains("Electron Framework.framework") || names.contains(where: { $0.hasSuffix(" Helper (Renderer).app") }) { return true }
        for f in names where f.hasSuffix(" Framework.framework") {
            let helpers = frameworks.appendingPathComponent(f).appendingPathComponent("Versions/Current/Helpers").path
            if ((try? fm.contentsOfDirectory(atPath: helpers)) ?? []).contains(where: { $0.hasSuffix("Renderer).app") }) { return true }
        }
        return false
    }

    /// 某个 App 开着的弹出菜单窗口（下拉框、网页下拉框点开的那种）：全局坐标，左上角原点
    static func popupMenus(of pid: pid_t) -> [CGRect] {
        let level = Int(CGWindowLevelForKey(.popUpMenuWindow))
        return onScreen().compactMap { w in
            guard Self.pid(w) == pid, (w[kCGWindowLayer as String] as? Int) == level,
                  let b = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b) else { return nil }
            return r
        }
    }

    /// 整个被别的窗口挡住了：窗口上 5×5 个点，每个点上面都是别的窗口
    static func fullyCovered(_ id: CGWindowID) -> Bool {
        guard let f = frame(id) else { return false }
        for i in 0..<5 {
            for j in 0..<5 {
                let p = NSPoint(x: f.minX + f.width * (CGFloat(i) + 0.5) / 5, y: f.minY + f.height * (CGFloat(j) + 0.5) / 5)
                if top(at: p)?.id == id { return false }
            }
        }
        return true
    }
}

// MARK: - 做了没有

/// 自动做一步的结果：done 做到了；noWay 这个控件不接受这种做法（就圈出来让你点）；
/// gone 那个位置上没东西了、页面变了；refused 不该替你做（看起来要删东西、要发出去、是密码框）。how 是写日志用的几个英文词。
/// canPost：叫不动，但那个位置上看过了（没有危险的按钮、没有开关），可以往那个 App 送一下点击
enum Did: String { case done, noWay, gone, refused }

struct Acted {
    var did: Did
    var how: String
    var canPost = false
    /// 要送点击的话送给哪个窗口（那个位置上的东西所在的窗口）
    var postTo: TaskWindow?
    /// 下拉菜单里没找到要选的那一项时：菜单里其实有哪几项（交给 AI 重新挑）
    var items: [String] = []
    /// 点击送到这里（AppKit 全局坐标），不送到那一项的正中（一块地方里那段字的正中）
    var at: NSPoint? = nil
    var ok: Bool { did == .done }
}

/// 窗口里的一个输入框和它的名字（框自己的名字、提示字、旁边的说明字）
struct FieldInfo {
    var element: AXUIElement
    var frame: CGRect          // CG 坐标
    var labels: [String]
}

/// 按名字找到的输入框
struct FieldMatch {
    var element: AXUIElement
    var frame: CGRect          // CG 坐标
    var label: String          // 按哪段字对上的
}

/// 要填字的那个框：找到没有、光标放进去没有
struct FieldFound {
    var did: Did
    var how: String
    var element: AXUIElement? = nil
    var focused = false
}

enum AX {
    /// 辅助功能的调用要等别的 App 回话：放在另一条线上做，提问框和圈不会卡住
    private static let queue = DispatchQueue(label: "com.tank.Typefly.Guide.ax", qos: .userInitiated)

    static func run<T>(_ work: @escaping () -> T) async -> T {
        await withCheckedContinuation { (cont: CheckedContinuation<T, Never>) in
            queue.async { cont.resume(returning: work()) }
        }
    }

    /// 等别的 App 回话最多等多久（秒）：点开一个对话框时，那个 App 常常一会儿才回话
    private static let wait: Float = 1.5

    // MARK: 读

    static func attr(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }

    static func string(_ e: AXUIElement, _ name: String) -> String? { attr(e, name) as? String }
    static func bool(_ e: AXUIElement, _ name: String) -> Bool? { (attr(e, name) as? NSNumber)?.boolValue }
    static func number(_ e: AXUIElement, _ name: String) -> Double? { (attr(e, name) as? NSNumber)?.doubleValue }

    static func element(_ e: AXUIElement, _ name: String) -> AXUIElement? {
        guard let v = attr(e, name), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    static func elements(_ e: AXUIElement, _ name: String) -> [AXUIElement] {
        guard let list = attr(e, name) as? [AnyObject] else { return [] }
        return list.compactMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? ($0 as! AXUIElement) : nil }
    }

    static func children(_ e: AXUIElement) -> [AXUIElement] { elements(e, kAXChildrenAttribute) }
    static func parent(_ e: AXUIElement) -> AXUIElement? { element(e, kAXParentAttribute) }
    static func role(_ e: AXUIElement) -> String { string(e, kAXRoleAttribute) ?? "" }
    static func subrole(_ e: AXUIElement) -> String { string(e, kAXSubroleAttribute) ?? "" }

    /// 位置和大小：CG 坐标（主屏左上角原点）
    static func frame(_ e: AXUIElement) -> CGRect? {
        guard let p = attr(e, kAXPositionAttribute), let s = attr(e, kAXSizeAttribute),
              CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &origin), AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    static func actions(_ e: AXUIElement) -> [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(e, &names) == .success, let list = names as? [String] else { return [] }
        return list
    }

    static func settable(_ e: AXUIElement, _ name: String) -> Bool {
        var s: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(e, name as CFString, &s) == .success && s.boolValue
    }

    static func pid(_ e: AXUIElement) -> pid_t? {
        var p: pid_t = 0
        return AXUIElementGetPid(e, &p) == .success ? p : nil
    }

    static func windowID(_ w: AXUIElement) -> CGWindowID? {
        var id: CGWindowID = 0
        return _AXUIElementGetWindow(w, &id) == .success && id != 0 ? id : nil
    }

    /// 这一项在哪个窗口里；菜单里的东西没有窗口，是 nil
    static func windowOf(_ e: AXUIElement) -> CGWindowID? {
        if role(e) == kAXWindowRole { return windowID(e) }
        return element(e, kAXWindowAttribute).flatMap(windowID)
    }

    /// 任务窗口在辅助功能里的那一项
    static func window(_ task: TaskWindow) -> AXUIElement? {
        let app = AXUIElementCreateApplication(task.pid)
        AXUIElementSetMessagingTimeout(app, wait)
        let all = elements(app, kAXWindowsAttribute)
        return all.first { windowID($0) == task.id } ?? all.first { isTask($0, task) }
    }

    /// 是不是任务窗口：窗口号对得上；读不出窗口号时（比如屏幕锁着），位置、大小和任务窗口一样也算
    static func isTask(_ w: AXUIElement, _ task: TaskWindow) -> Bool {
        if let id = windowID(w) { return id == task.id }
        guard let f = WindowList.frame(task.id), let r = frame(w) else { return false }
        let cgf = CGRect(x: f.minX, y: WindowList.mainHeight - f.maxY, width: f.width, height: f.height)
        return abs(r.minX - cgf.minX) < 2 && abs(r.minY - cgf.minY) < 2 && abs(r.width - cgf.width) < 2 && abs(r.height - cgf.height) < 2
    }

    /// 最小化到程序坞里了（没有辅助功能权限时读不出来，当成没有）
    /// 收进程序坞的任务窗口放回来
    static func unminimize(_ task: TaskWindow) {
        guard AXIsProcessTrusted(), let w = window(task) else { return }
        _ = AXUIElementSetAttributeValue(w, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
    }

    static func isMinimized(_ task: TaskWindow) -> Bool {
        guard AXIsProcessTrusted(), let w = window(task) else { return false }
        return bool(w, kAXMinimizedAttribute) ?? false
    }

    static func plain(_ s: String) -> String {
        String(s.lowercased().filter { !"✓✔ \u{00A0}\n\t…".contains($0) })
    }

    /// 去掉空格、换行（比字的时候不管排版）
    static func squash(_ s: String) -> String { String(s.filter { !$0.isWhitespace }) }

    /// 宽松地比字：不管大小写、空格、连字符、标点、冒号、星号（One-way = One way = oneway；「库存：」=「库存」）
    static func loose(_ s: String) -> String {
        let drop = Set(" \u{00A0}\n\t-–—_·.,，。、:：;；*＊()（）[]【】「」『』“”\"'’‘/\\|▾▼▿⌄›>…✓✔")
        return String(s.lowercased().filter { !drop.contains($0) })
    }

    /// 两段字对不对得上：3 一样，2 一头对上（「库存数量」和「库存」），1 包含（至少两个字），0 对不上
    static func likeness(_ a: String, _ b: String) -> Int {
        let x = loose(a), y = loose(b)
        guard !x.isEmpty, !y.isEmpty else { return 0 }
        if x == y { return 3 }
        let (long, short) = x.count >= y.count ? (x, y) : (y, x)
        guard short.count >= 2 else { return 0 }
        if long.hasPrefix(short) || long.hasSuffix(short) { return 2 }
        return long.contains(short) ? 1 : 0
    }

    static func cg(_ p: NSPoint) -> CGPoint { CGPoint(x: p.x, y: WindowList.mainHeight - p.y) }

    // MARK: 叫什么

    private static let namedByContent: Set<String> = [
        kAXButtonRole, "AXLink", kAXMenuItemRole, kAXRowRole, kAXCellRole, kAXRadioButtonRole, kAXCheckBoxRole, kAXMenuButtonRole,
    ]

    /// 它叫什么（看名字里有没有危险的词用）：标题、说明；字就是它的字；网页的链接、按钮没有标题时，用里面的字
    static func name(_ e: AXUIElement) -> String {
        var parts: [String] = []
        func add(_ s: String?) {
            guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty, !parts.contains(t) else { return }
            parts.append(String(t.prefix(200)))
        }
        let r = role(e)
        add(string(e, kAXTitleAttribute))
        add(string(e, kAXDescriptionAttribute))
        if r == kAXStaticTextRole { add(string(e, kAXValueAttribute)) }
        if parts.isEmpty && namedByContent.contains(r) { texts(under: e, limit: 4).forEach(add) }
        return parts.joined(separator: " ")
    }

    private static func texts(under e: AXUIElement, limit: Int) -> [String] {
        var out: [String] = []
        var queue = children(e).prefix(12).map { ($0, 0) }
        while !queue.isEmpty && out.count < limit {
            let (x, depth) = queue.removeFirst()
            if role(x) == kAXStaticTextRole, let v = string(x, kAXValueAttribute), !v.isEmpty { out.append(v); continue }
            if depth < 2 { queue += children(x).prefix(12).map { ($0, depth + 1) } }
        }
        return out
    }

    /// 那个位置上的字（和 AI 看到的字比一比，页面变了没有）：最里面有字的那一层
    static func label(_ e: AXUIElement) -> String {
        var el: AXUIElement? = e
        for _ in 0..<3 {
            guard let x = el, !stopRoles.contains(role(x)) else { break }
            var parts: [String] = []
            for a in [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXPlaceholderValueAttribute] {
                if let s = string(x, a)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty, !parts.contains(s) {
                    parts.append(String(s.prefix(200)))
                }
            }
            if !parts.isEmpty { return parts.joined(separator: " ") }
            el = parent(x)
        }
        return ""
    }

    /// 那个位置上的字和 AI 看到的对得上（读不出字的不算对不上）
    static func matches(_ e: AXUIElement, _ text: String) -> Bool {
        let here = plain(label(e)), want = plain(text)
        return here.isEmpty || want.isEmpty || here.contains(want) || want.contains(here)
    }

    // MARK: 危险的、开关、输入框

    /// 点了就会做事的东西，名字里有「删除」「付款」「发送」这类词：不替你点。
    /// 链接、菜单项名字很长时是一段内容（一条消息、一个标题），里面有「购买」也只是打开它；字、图片只看短的（画出来的按钮）
    static func risky(role r: String, name: String) -> Bool {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        switch r {
        case kAXButtonRole, kAXCheckBoxRole, kAXRadioButtonRole, kAXPopUpButtonRole, kAXMenuButtonRole, kAXDisclosureTriangleRole, "AXSwitch":
            return GuideStep.isRisky(n)
        case "AXLink", kAXMenuItemRole, kAXMenuBarItemRole:
            return n.count <= 24 && GuideStep.isRisky(n)
        case kAXStaticTextRole, kAXImageRole:
            return n.count <= 16 && GuideStep.isRisky(n)
        default:
            return false
        }
    }

    static func risky(_ e: AXUIElement) -> Bool { risky(role: role(e), name: name(e)) }

    /// 开关、勾选框、单选、滑块：点了就是改设置（标签页虽然也是单选按钮，点它只是换一页）
    static func isToggle(_ r: String, _ sr: String) -> Bool {
        r == kAXCheckBoxRole || r == "AXSwitch" || sr == "AXSwitch" || sr == "AXToggle" || r == kAXSliderRole
            || (r == kAXRadioButtonRole && sr != "AXTabButton")
    }

    /// 能打字的框：单行、多行、搜索框、组合框，网页里能编辑的一块（contenteditable 也报成多行框）。
    /// 没有名字的也算（网页里的框常常没名字，名字写在旁边的字里）。
    /// 网页里的数字框（Chrome 把 <input type="number"> 报成 AXIncrementor）也算；原生的上下小箭头（NSStepper）不算：它旁边那个框才是填数的
    static func isField(_ e: AXUIElement, _ r: String) -> Bool {
        if r == kAXIncrementorRole {
            guard isInWeb(e), settable(e, kAXValueAttribute) else { return false }
            return bool(e, kAXEnabledAttribute) != false
        }
        guard [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole, "AXSearchField"].contains(r) else { return false }
        return bool(e, kAXEnabledAttribute) != false
    }

    /// 往外找时到这些就停：再往外就是整个窗口、整页、整个列表了
    static let stopRoles: Set<String> = [
        kAXWindowRole, kAXSheetRole, kAXDrawerRole, kAXApplicationRole, kAXScrollAreaRole, "AXWebArea", kAXToolbarRole,
        kAXMenuBarRole, kAXListRole, kAXOutlineRole, kAXTableRole, kAXBrowserRole, kAXSplitGroupRole, kAXTabGroupRole,
        kAXMenuRole, kAXGridRole, kAXLayoutAreaRole,
    ]

    private static let menuRoles: Set<String> = [kAXMenuButtonRole, kAXPopUpButtonRole, kAXMenuBarItemRole]

    // MARK: 找到那个位置上的东西

    /// 那个位置上（AppKit 全局坐标）最里面的那一项。
    /// front：任务窗口在最前面，你看到什么就是什么（菜单栏、程序坞、弹出来的菜单都算）；
    /// 不然只在任务窗口里找（挡在前面的是你正在用的窗口，不碰）
    static func resolve(_ p: NSPoint, in task: TaskWindow?, front: Bool) -> AXUIElement? {
        let q = cg(p)
        if front || task == nil {
            let system = AXUIElementCreateSystemWide()
            AXUIElementSetMessagingTimeout(system, wait)
            var hit: AXUIElement?
            if AXUIElementCopyElementAtPosition(system, Float(q.x), Float(q.y), &hit) == .success, let e = hit, pid(e) != getpid() {
                return e
            }
        }
        guard let task, let f = WindowList.frame(task.id), f.contains(p) else { return nil }
        let app = AXUIElementCreateApplication(task.pid)
        AXUIElementSetMessagingTimeout(app, wait)
        var hit: AXUIElement?
        if AXUIElementCopyElementAtPosition(app, Float(q.x), Float(q.y), &hit) == .success, let e = hit, pid(e) == task.pid {
            // 在任务窗口里，或者在它上面的对话框、表单、弹出来的菜单里；是这个 App 别的普通窗口（另一个文稿）就不算
            let w = element(e, kAXWindowAttribute)
            if w == nil || isTask(w!, task) || subrole(w!) != kAXStandardWindowSubrole { return e }
        }
        // 同一个 App 的别的窗口挡着，或者它不肯按位置找：从任务窗口往里，一层层找包住这一点的那一项
        guard let w = window(task) else { return nil }
        return deepest(in: w, at: q)
    }

    /// 从 root 往里，每一层挑包住 q 的最小那一项
    static func deepest(in root: AXUIElement, at q: CGPoint) -> AXUIElement? {
        var el = root
        var found = false
        for _ in 0..<40 {
            var best: AXUIElement?
            var bestArea = CGFloat.infinity
            for k in children(el) {
                guard let f = frame(k), f.width > 0, f.height > 0, f.contains(q) else { continue }
                let a = f.width * f.height
                if a < bestArea { best = k; bestArea = a }
            }
            guard let b = best else { break }
            el = b
            found = true
        }
        return found ? el : nil
    }

    /// 往外最多 levels 层，找这几种之一
    static func upTo(_ e: AXUIElement, _ roles: Set<String>, levels: Int = 5) -> AXUIElement? {
        var el: AXUIElement? = e
        for _ in 0...levels {
            guard let x = el else { return nil }
            if roles.contains(role(x)) { return x }
            el = parent(x)
        }
        return nil
    }

    /// 那一项所在窗口的面积（往外找时不找到占半个窗口的大块）
    private static let bigBlockRoles: Set<String> = [kAXGroupRole, kAXUnknownRole, "AXWebArea"]

    private static func windowArea(of e: AXUIElement) -> CGFloat {
        guard let w = element(e, kAXWindowAttribute), let f = frame(w) else { return 0 }
        return f.width * f.height
    }

    // MARK: 怎么叫它做

    enum Way: String { case focus, ready, press, pick, select, showMenu, toggle }

    private static func way(_ e: AXUIElement, role r: String, subrole sr: String, change: Bool, canFocus: Bool) -> Way? {
        if !change && isField(e, r) {
            // 只读的框（点一下弹出日历、列表来选的那种）：按它，让它弹出来
            if r != kAXIncrementorRole && !settable(e, kAXValueAttribute) && actions(e).contains(kAXPressAction) { return .press }
            return canFocus ? .focus : .ready
        }
        let acts = actions(e)
        if isToggle(r, sr) { return change && acts.contains(kAXPressAction) ? .toggle : nil }
        if acts.contains(kAXPressAction) { return .press }
        if acts.contains(kAXPickAction) { return .pick }
        // 左边栏、列表里的一行：选中它
        if (r == kAXRowRole || r == kAXCellRole) && settable(e, kAXSelectedAttribute) { return .select }
        if !change && menuRoles.contains(r) && acts.contains(kAXShowMenuAction) { return .showMenu }
        return nil
    }

    /// 叫它做；做到了（或者那个 App 太久没回话，多半已经做了）返回说法，不然 nil
    private static func perform(_ e: AXUIElement, _ way: Way) -> String? {
        AXUIElementSetMessagingTimeout(e, wait)
        let err: AXError
        switch way {
        case .focus: err = AXUIElementSetAttributeValue(e, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        case .ready: return "ready"
        case .press, .toggle: err = AXUIElementPerformAction(e, kAXPressAction as CFString)
        case .pick: err = AXUIElementPerformAction(e, kAXPickAction as CFString)
        case .select: err = AXUIElementSetAttributeValue(e, kAXSelectedAttribute as CFString, kCFBooleanTrue)
        case .showMenu: err = AXUIElementPerformAction(e, kAXShowMenuAction as CFString)
        }
        switch err {
        case .success: return way.rawValue
        case .cannotComplete: return way.rawValue + " (slow)"   // 点开了对话框、菜单，那个 App 一时没回话
        default: return nil
        }
    }

    /// 字、图标本身做不了什么：往外找能做的那一层（链接、按钮、一行），最多往外 4 层，不到整个窗口、整个列表。
    /// 也不到占了半个窗口的一大块：很多网页把点击挂在最外面那一层，叫它「点」，点到的是整页，不是你要的那一项
    private static func actionable(_ start: AXUIElement, change: Bool, canFocus: Bool) -> (AXUIElement, Way)? {
        let startFrame = frame(start) ?? .zero
        let startArea = max(1, startFrame.width * startFrame.height)
        let winArea = windowArea(of: start)
        var el: AXUIElement? = start
        for depth in 0..<5 {
            guard let e = el else { break }
            let r = role(e), sr = subrole(e)
            if depth > 0 && stopRoles.contains(r) { return nil }
            if depth > 0 && winArea > 0, let f = frame(e) {
                let area = f.width * f.height
                if area * 2 > winArea && area > startArea * 4 { return nil }
            }
            if bool(e, kAXEnabledAttribute) == false { return nil }
            // 比窗口四分之一还大的普通一大块（React 那类网页把点击挂在最外层，一行行的 div 在辅助功能树里被省掉了，
            // 取那个位置的元素拿到的是整个页面那一块）：按它等于按它正中间，会误报「点好了」。不按，改成往那个位置送一次点击
            if winArea > 0, bigBlockRoles.contains(r), let f = frame(e), f.width * f.height * 4 > winArea { return nil }
            if let w = way(e, role: r, subrole: sr, change: change, canFocus: canFocus) { return (e, w) }
            // 「打开」这一步点到了开关、单选：那是改设置，要先问你
            if !change && isToggle(r, sr) { return nil }
            el = parent(e)
        }
        return nil
    }

    // MARK: 打开、改设置

    /// 「打开」这一步：按钮、链接、菜单、标签页、左边栏的一行……叫它自己做。
    /// 输入框：在前面时把光标放进去；在后台时什么都不做（下一步填字时直接填）。
    /// label：AI 看到的那段字；那个位置上的字对不上，就是页面变了（gone）
    /// inner：上一下点这一块屏幕没变（或者 AI 又让点同一块）：这次点里面真正能点的链接、按钮，没有就点里面的字
    static func open(at p: NSPoint, in task: TaskWindow?, front: Bool, canFocus: Bool, label: String?, element: AXUIElement? = nil,
                     inner: Bool = false) -> Acted {
        twice({ $0.did == .noWay ? $0.how : nil }) {
            act(at: p, in: task, front: front, change: false, canFocus: canFocus, label: label, element: element, inner: inner)
        }
    }

    /// 「改设置」这一步（你说了「改」以后）：开关、勾选、单选，「应用」「保存」这类按钮
    static func change(at p: NSPoint, in task: TaskWindow?, front: Bool, label: String?, element: AXUIElement? = nil) -> Acted {
        twice({ $0.did == .noWay ? $0.how : nil }) {
            act(at: p, in: task, front: front, change: true, canFocus: false, label: label, element: element)
        }
    }

    /// 网页（WebKit、Chrome、用网页做的 App）第一次被问到时，辅助功能那棵树还没长全：那个位置上只问得到外面一层
    /// （实测：刚打开的网页，头一次问「这里能滚吗」「这个链接能按吗」都说不能，再问就能）。头一次没找到能做的，等 0.3 秒再问一次
    private static let notReadyYet: Set<String> = ["no action", "no action, no window", "no scroll area", "no scroll bar", "no text box", "no menu"]

    private static func twice<T>(_ how: (T) -> String?, _ work: () -> T) -> T {
        let first = work()
        guard let h = how(first), notReadyYet.contains(h) else { return first }
        usleep(300_000)
        return work()
    }

    /// element：AI 从控件单子里选的那一项（动手前已经核对过还在原处）：直接从它开始，不按位置再找
    private static func act(at p: NSPoint, in task: TaskWindow?, front: Bool, change: Bool, canFocus: Bool, label: String?,
                            element: AXUIElement? = nil, inner: Bool = false) -> Acted {
        guard let e = element ?? resolve(p, in: task, front: front) else { return Acted(did: .gone, how: "nothing there") }
        if let label, !matches(e, label) { return Acted(did: .gone, how: "label changed") }
        if risky(e) { return Acted(did: .refused, how: "risky label") }
        // 只在网页里（Safari、Chrome、ego、用网页做的 App）：原生 App 的一行、一格「选中」就有反应，里面的按钮（比如「详细信息…」）不是你要点的
        let web = !change && (role(e) == "AXWebArea" || isInWeb(e))
        let q = cg(p)
        // 上一下点这一块屏幕没变（点在了空白处）：这次点里面真正能点的链接、按钮（点的位置上的，没有就第一个链接、再没有第一个按钮）；
        // 一个都没有就往里面那段字的正中送一下点击，不再点正中的空白（和 Windows 0.7.1 一样；送点击只在窗口在前面时，在后面就告诉 AI）
        if inner && web && blockRoles.contains(role(e)) {
            let big = isBigBlock(e)
            if let ic = retryClickable(e, at: q, onlyAtPoint: big), let done = pressInside(ic, of: e, retry: true) { return done }
            // 上一下点的是一整块（点在了它正中）：这次往里面那段字上点；点的本来就是一段字、一个标题（上一下已经点在字上了）就不再点同一处
            if front, !big, role(e) != kAXStaticTextRole, role(e) != "AXHeading",
               let t = innerText(e), let owner = pid(e), owner != getpid(), let wid = windowOf(e) {
                return Acted(did: .noWay, how: "retry on the text", canPost: true, postTo: TaskWindow(id: wid, pid: owner),
                             at: NSPoint(x: t.x, y: WindowList.mainHeight - t.y))
            }
            // 里面没有能点的：不再点同一处，告诉 AI 去点那个链接、按钮
            return Acted(did: .noWay, how: Self.nothingInside)
        }
        if let (el, way) = actionable(e, change: change, canFocus: canFocus) {
            if risky(el) { return Acted(did: .refused, how: "risky label") }
            // 一大块（列表里的一张卡片、一行、一组、一段字）自己只有「按」「选中」：网页里那等于点在它正中间，常常是空白处，点了没反应。
            // 点的位置上有链接、按钮，或者这一块里只有一个能点的，就点那个（和 Windows 0.7.1 一样；几个的时候先照旧按这一块，
            // 没反应再在重试时挑：Gmail 那种一行里有星标、附件，按一行本身就能打开它，先挑里面的就点错了）
            // 按得动的是外面很大的一块（整个列表）：只认点的位置上的
            if web && (way == .press || way == .select) && blockRoles.contains(role(el)),
               let ic = firstClickable(el, at: q, onlyAtPoint: isBigBlock(el)), let done = pressInside(ic, of: el, retry: false) {
                return done
            }
            guard let how = perform(el, way) else { return Acted(did: .noWay, how: "\(way.rawValue) failed") }
            return Acted(did: .done, how: how)
        }
        // 它自己、外面几层都叫不动：看过那个位置上没有危险的、没有开关，才可以送一下点击
        var el: AXUIElement? = e
        for _ in 0..<5 {
            guard let x = el else { break }
            let r = role(x), sr = subrole(x)
            if stopRoles.contains(r) { break }
            if risky(role: r, name: name(x)) { return Acted(did: .refused, how: "risky label around") }
            if !change && isToggle(r, sr) { return Acted(did: .noWay, how: "toggle there") }
            el = parent(x)
        }
        // 网页里点的是一块地方、一段字，自己和外面几层都按不动：点的位置上有链接、按钮，或者里面只有一个能点的，就按那个（和上面一样）。
        // 窗口在后面（向导不往后面的窗口送点击）又没有，就告诉 AI 去点那个链接、按钮，不马上交给你点；在前面照旧送一下点击
        if web && blockRoles.contains(role(e)) {
            if let ic = firstClickable(e, at: q, onlyAtPoint: isBigBlock(e)), let done = pressInside(ic, of: e, retry: false) { return done }
            if !front { return Acted(did: .noWay, how: Self.nothingInside) }
        }
        // 往外再找远一点（网页里图片常常包了好几层）：外面有链接、按钮就按它
        if web, let outer = pressAround(web: e) { return outer }
        // 送给那个东西所在的窗口（菜单栏、程序坞这类没有窗口的不送）。日志只写种类
        guideLog.notice("act: nothing to press on \(role(e), privacy: .public)\(web ? " in a web page" : "", privacy: .public)")
        guard let owner = pid(e), owner != getpid(), let wid = windowOf(e) else { return Acted(did: .noWay, how: "no action, no window") }
        return Acted(did: .noWay, how: "no action", canPost: true, postTo: TaskWindow(id: wid, pid: owner))
    }

    /// 网页里点的一段字、一块地方自己按不动，里面也没有能按的（重试时，或者窗口在后面时）
    static let nothingInside = "nothing inside to press"

    // MARK: 一块地方里真正能点的（和 Windows 0.7.1 一样）

    /// 一块地方（不是按钮、链接本身）：组、自定义的一块、表格的行和格子、一段字、图、标题。
    /// 网页本身也算（Safari 不把卡片报出来，点卡片的空白处就是点在网页上）
    static let blockRoles: Set<String> = [kAXGroupRole, kAXUnknownRole, kAXRowRole, kAXCellRole, kAXStaticTextRole, kAXImageRole, "AXHeading", "AXWebArea"]

    /// 真正能点的：链接、按钮、菜单项
    private static let innerRoles: Set<String> = ["AXLink", kAXButtonRole, kAXMenuItemRole]

    /// 一块地方里看得见、没灰掉的链接、按钮、菜单项（最多看 200 项），和点的那个位置上的那一个。q：CG 坐标
    private static func inside(_ e: AXUIElement, at q: CGPoint?) -> (atPoint: AXUIElement?, links: [AXUIElement], buttons: [AXUIElement]) {
        let box = frame(e)
        var atPoint: AXUIElement?
        var links: [AXUIElement] = [], buttons: [AXUIElement] = []
        var queue = children(e).prefix(40).map { ($0, 1) }
        var seen = 0
        while !queue.isEmpty && seen < 200 {
            let (x, depth) = queue.removeFirst()
            seen += 1
            if innerRoles.contains(role(x)) {
                if bool(x, kAXEnabledAttribute) != false, let f = frame(x), f.width > 1, f.height > 1, box.map({ $0.intersects(f) }) ?? true {
                    if let q, atPoint == nil, f.contains(q) { atPoint = x }
                    if role(x) == "AXLink" { links.append(x) } else { buttons.append(x) }
                }
                continue
            }
            if depth < 8 { queue += children(x).prefix(40).map { ($0, depth + 1) } }
        }
        return (atPoint, links, buttons)
    }

    /// 第一下：点的那个位置上的链接、按钮；不然这一块里只有一个能点的（没有危险字样），就是它；几个就不挑（照旧按这一块）
    static func firstClickable(_ e: AXUIElement, at q: CGPoint?, onlyAtPoint: Bool) -> AXUIElement? {
        let s = inside(e, at: q)
        if let hit = s.atPoint { return hit }
        if onlyAtPoint { return nil }
        let all = s.links + s.buttons
        return all.count == 1 && !risky(all[0]) ? all[0] : nil
    }

    /// 重试（上一下点这一块屏幕没变）：点的那个位置上的；不然第一个链接，再没有第一个按钮（有危险字样的不挑）。
    /// onlyAtPoint：很大的一块（比窗口四分之一还大：整个列表）只认点的位置上的
    static func retryClickable(_ e: AXUIElement, at q: CGPoint?, onlyAtPoint: Bool) -> AXUIElement? {
        let s = inside(e, at: q)
        if let hit = s.atPoint { return hit }
        if onlyAtPoint { return nil }
        return s.links.first(where: { !risky($0) }) ?? s.buttons.first(where: { !risky($0) })
    }

    /// 比窗口的四分之一还大
    private static func isBigBlock(_ e: AXUIElement) -> Bool {
        let winArea = windowArea(of: e)
        guard winArea > 0, let f = frame(e) else { return false }
        return f.width * f.height * 4 > winArea
    }

    /// 一块地方里第一段有字的正中（CG 坐标）：没有能点的链接、按钮时往字上送点击，不往空白处送
    static func innerText(_ e: AXUIElement) -> CGPoint? {
        var queue = [(e, 0)]
        var seen = 0
        while !queue.isEmpty && seen < 120 {
            let (x, depth) = queue.removeFirst()
            seen += 1
            if role(x) == kAXStaticTextRole, let v = string(x, kAXValueAttribute), !v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let f = frame(x), f.width > 1, f.height > 1 {
                return CGPoint(x: f.midX, y: f.midY)
            }
            if depth < 8 { queue += children(x).prefix(40).map { ($0, depth + 1) } }
        }
        return nil
    }

    /// 网页里的图片、一块地方、一段字（不是链接、按钮、开关、框）
    static func isWebBlock(_ e: AXUIElement) -> Bool { role(e) != "AXWebArea" && blockRoles.contains(role(e)) && isInWeb(e) }

    /// 要送点击的话送给哪个窗口
    static func postTarget(_ e: AXUIElement) -> TaskWindow? {
        guard let owner = pid(e), owner != getpid(), let wid = windowOf(e) else { return nil }
        return TaskWindow(id: wid, pid: owner)
    }

    /// 按它外面最近的那层链接、按钮（最多往外 12 层，不出网页、不按比窗口四分之一还大的一块）；没有、按不动是 nil
    static func pressAround(web e: AXUIElement) -> Acted? {
        var el = parent(e)
        for _ in 0..<12 {
            guard let x = el else { return nil }
            let r = role(x)
            if r == "AXWebArea" || stopRoles.contains(r) { return nil }
            if innerRoles.contains(r) {
                if bool(x, kAXEnabledAttribute) == false || isBigBlock(x) { return nil }
                if risky(x) { return Acted(did: .refused, how: "risky label around") }
                guard actions(x).contains(kAXPressAction), let how = perform(x, .press) else { return nil }
                return Acted(did: .done, how: "\(how) (\(r) around \(role(e)))")
            }
            el = parent(x)
        }
        return nil
    }

    /// 按一块地方里的链接、按钮（日志只写种类，不写名字）；按不动返回 nil（照旧按那一块）
    private static func pressInside(_ ic: AXUIElement, of block: AXUIElement, retry: Bool) -> Acted? {
        let tag = "\(role(ic)) inside \(role(block))\(retry ? ", retry" : "")"
        if risky(ic) { return Acted(did: .refused, how: "risky label inside (\(tag))") }
        guard actions(ic).contains(kAXPressAction), let how = perform(ic, .press) else { return nil }
        return Acted(did: .done, how: "\(how) (\(tag))")
    }

    // MARK: 下拉菜单：选一项

    private static let popupRoles: Set<String> = [kAXPopUpButtonRole, kAXComboBoxRole, kAXMenuButtonRole]

    /// 改下拉菜单：已经是这一项就不动；菜单项一直在里面的（网页的下拉框）直接按那一项；
    /// 不在的先打开菜单，在菜单里找到那一项按下去；找不到就把菜单关上
    static func pick(at p: NSPoint, in task: TaskWindow?, front: Bool, choose: String, element: AXUIElement? = nil) -> Acted {
        twice({ $0.did == .noWay ? $0.how : nil }) { pickOnce(at: p, in: task, front: front, choose: choose, element: element) }
    }

    private static func pickOnce(at p: NSPoint, in task: TaskWindow?, front: Bool, choose: String, element: AXUIElement? = nil) -> Acted {
        guard let e = element ?? resolve(p, in: task, front: front) else { return Acted(did: .gone, how: "nothing there") }
        let popup = upTo(e, popupRoles) ?? e
        guard !loose(choose).isEmpty else { return Acted(did: .noWay, how: "no choice") }
        if risky(popup) { return Acted(did: .refused, how: "risky label") }
        if showsNow(popup, choose) { return Acted(did: .done, how: "already") }
        if let item = menuItem(in: popup, choose) {
            return press(item) ? Acted(did: .done, how: "pick inside") : Acted(did: .noWay, how: "item did not press")
        }
        let acts = actions(popup)
        guard let open = [kAXPressAction, kAXShowMenuAction].first(where: { acts.contains($0) }) else {
            return Acted(did: .noWay, how: "no menu")
        }
        // 网页里的下拉框：先记下它附近原来有哪些字，点开以后新出来的才是选项（不会点到页面上别处同名的字）
        let inWeb = task != nil && isInWeb(popup)
        let beforeList = inWeb ? webCandidates(near: popup, in: task!) : []
        let before = Set(beforeList.map(\.key)), beforeTexts = Set(beforeList.map(\.textKey))
        AXUIElementSetMessagingTimeout(popup, 1)
        _ = AXUIElementPerformAction(popup, open as CFString)
        // 菜单出来要一会儿（网页里的下拉菜单更慢）：每 0.1 秒找一次，最多 1.5 秒；菜单出来了、里面没有这一项，就不用再等
        let owner = pid(popup)
        var menuSeen = 0
        var lastMenu: AXUIElement?
        for _ in 0..<15 {
            usleep(100_000)
            let menu = owner.flatMap(openMenu(of:))
            if menu != nil { lastMenu = menu }
            if let item = menuItem(in: popup, choose) ?? menu.flatMap({ menuItem(in: $0, choose) }) {
                let ok = press(item)
                usleep(200_000)
                return ok ? Acted(did: .done, how: "open and pick") : Acted(did: .noWay, how: "item did not press")
            }
            if menu != nil { menuSeen += 1; if menuSeen >= 3 { break } }
        }
        // 网页自己画的下拉菜单（不是系统的菜单）：点开以后选项是页面里新出来的一行行字，在里面找那一项按下去
        var fresh: [WebOption] = []
        if lastMenu == nil, inWeb, let task {
            // 选项的字点开前页面上没有（点开后被挤下去的字、位置变了，不算）；新字里没有这一项，再看位置变了的
            var after: [WebOption] = []
            for i in 0..<5 {
                after = webCandidates(near: popup, in: task)
                if after.contains(where: { !beforeTexts.contains($0.textKey) }) || i == 4 { break }
                usleep(150_000)
            }
            let newText = after.filter { !beforeTexts.contains($0.textKey) }
            let moved = after.filter { !before.contains($0.key) && beforeTexts.contains($0.textKey) }
            fresh = newText.contains(where: { likeness($0.text, choose) >= 2 }) || moved.isEmpty ? newText : newText + moved
            let scored = fresh.map { ($0, likeness($0.text, choose)) }.filter { $0.1 >= 2 }
            let top = scored.map(\.1).max() ?? 0
            let best = scored.filter { $0.1 == top }
            if top == 3 || best.count == 1, let option = best.min(by: { $0.0.distance < $1.0.distance })?.0 {
                let ok = pressAround(option.element)
                usleep(250_000)
                if ok { return Acted(did: .done, how: "open and pick (page list)") }
            }
        }
        // 没找到：记下菜单里其实有哪几项（交给 AI 重新挑），再把菜单关上
        var items = lastMenu.map(menuTitles) ?? []
        if items.isEmpty { items = menuTitles(popup) }
        if items.isEmpty {
            // 交给 AI 的：点开后新出来的那几项（被挤下去的页面上的字不算）
            let listed = fresh.filter { !beforeTexts.contains($0.textKey) }
            for o in (listed.isEmpty ? fresh : listed).sorted(by: { $0.distance < $1.distance }) where !items.contains(o.text) && items.count < 20 {
                items.append(o.text)
            }
        }
        closeMenus(popup)
        return Acted(did: .noWay, how: "choice not found", items: items)
    }

    /// 菜单里的每一项（最多 30 项）
    private static func menuTitles(_ root: AXUIElement) -> [String] {
        var out: [String] = []
        var queue = children(root).map { ($0, 0) }
        var seen = 0
        while !queue.isEmpty && seen < 400 && out.count < 30 {
            let (x, depth) = queue.removeFirst()
            seen += 1
            if role(x) == kAXMenuItemRole {
                let t = (string(x, kAXTitleAttribute) ?? name(x)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty && !out.contains(t) { out.append(t) }
                continue
            }
            if depth < 4 { queue += children(x).map { ($0, depth + 1) } }
        }
        return out
    }

    /// 网页里下拉框附近的一项（选项、列表项、一行字）
    struct WebOption {
        var element: AXUIElement
        var text: String
        var distance: CGFloat
        /// 哪一种、什么字、在哪（点开前后比：新出来的）
        var key: String
        /// 哪一种、什么字（不管在哪：点开后被挤下去的字不算新出来的）
        var textKey: String
    }

    /// 网页里点开下拉框后出来的那一列选项（选项、列表项、一行字），只看下拉框附近 600 点以内的
    private static let optionRoles: Set<String> = [kAXMenuItemRole, kAXStaticTextRole, kAXButtonRole, "AXLink", kAXCellRole, kAXRowRole,
                                                   kAXRadioButtonRole, kAXGroupRole, kAXCheckBoxRole]

    private static func webCandidates(near popup: AXUIElement, in task: TaskWindow) -> [WebOption] {
        guard let w = window(task), let pf = frame(popup) else { return [] }
        var out: [WebOption] = []
        var queue: [(AXUIElement, Int)] = [(w, 0)]
        var seen = 0
        let deadline = Date().addingTimeInterval(1.5)
        while !queue.isEmpty && seen < 3000 && Date() < deadline {
            let (x, depth) = queue.removeFirst()
            seen += 1
            if CFEqual(x, popup) { continue }        // 下拉框自己（显示着现在选的那项）不算
            let r = role(x)
            if optionRoles.contains(r), let f = frame(x), f.width > 2, f.height > 2 {
                // 网页里的选项（role="option"）值是空的，字在标题里：值是空的就用名字
                let v = r == kAXStaticTextRole ? string(x, kAXValueAttribute)?.trimmingCharacters(in: .whitespacesAndNewlines) : nil
                let t = (v?.isEmpty == false ? v : nil) ?? name(x)
                let text = t.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty && text.count <= 60 {
                    let dx = max(0, max(pf.minX - f.maxX, f.minX - pf.maxX)), dy = max(0, max(pf.minY - f.maxY, f.minY - pf.maxY))
                    let d = (dx * dx + dy * dy).squareRoot()
                    if d < 600 {
                        out.append(WebOption(element: x, text: text, distance: d,
                                             key: "\(r)|\(text)|\(Int(f.minX.rounded())),\(Int(f.minY.rounded()))", textKey: "\(r)|\(text)"))
                    }
                }
            }
            if depth < 40 { queue += children(x).map { ($0, depth + 1) } }
        }
        return out
    }

    /// 在网页里（往外找得到 AXWebArea）
    private static func isInWeb(_ e: AXUIElement) -> Bool {
        var el = parent(e)
        for _ in 0..<40 {
            guard let x = el else { return false }
            let r = role(x)
            if r == "AXWebArea" { return true }
            if r == kAXWindowRole || r == kAXApplicationRole { return false }
            el = parent(x)
        }
        return false
    }

    /// 选项自己按不动（一行字）：往外最多 3 层找按得动的
    private static func pressAround(_ e: AXUIElement) -> Bool {
        var el: AXUIElement? = e
        for _ in 0..<4 {
            guard let x = el else { break }
            if actions(x).contains(kAXPressAction) { return press(x) }
            if settable(x, kAXSelectedAttribute) {
                return AXUIElementSetAttributeValue(x, kAXSelectedAttribute as CFString, kCFBooleanTrue) == .success
            }
            el = parent(x)
        }
        return false
    }

    /// 下拉菜单现在显示的是不是 choose（菜单已经收起来）
    static func shows(_ choose: String, at p: NSPoint, in task: TaskWindow?, front: Bool) -> Bool {
        // 网页里的下拉框选好以后，要过一会儿才显示新的那一项：最多等 1.2 秒
        for i in 0..<8 {
            if let e = resolve(p, in: task, front: front), showsNow(upTo(e, popupRoles) ?? e, choose) { return true }
            if i < 7 { usleep(150_000) }
        }
        return false
    }

    /// 下拉框现在显示的是不是 choose：它的值、标题，或者（网页自己画的下拉框）它上面的字
    private static func showsNow(_ popup: AXUIElement, _ choose: String) -> Bool {
        for v in [string(popup, kAXValueAttribute), string(popup, kAXTitleAttribute)] {
            if let v, likeness(v, choose) == 3 { return true }
        }
        let r = role(popup)
        guard !popupRoles.contains(r) else { return false }
        return likeness(label(popup), choose) == 3 || likeness(name(popup), choose) == 3
    }

    /// 菜单里的那一项：先找一模一样的（不管大小写、空格、连字符），再找只有一项包含它的
    private static func menuItem(in root: AXUIElement, _ choose: String) -> AXUIElement? {
        var queue = children(root).map { ($0, 0) }
        var seen = 0
        var partial: [AXUIElement] = []
        while !queue.isEmpty && seen < 400 {
            let (x, depth) = queue.removeFirst()
            seen += 1
            let r = role(x)
            if r == kAXMenuItemRole, bool(x, kAXEnabledAttribute) != false {
                let score = likeness(string(x, kAXTitleAttribute) ?? name(x), choose)
                if score == 3 { return x }
                if score == 2 { partial.append(x) }
            }
            if depth < 4 && r != kAXMenuBarRole { queue += children(x).map { ($0, depth + 1) } }
        }
        return partial.count == 1 ? partial[0] : nil
    }

    /// 那个 App 开着的弹出菜单（菜单不一定挂在下拉框下面）：先看 App 下面有没有菜单；
    /// 网页里的下拉菜单是单独一个弹出菜单窗口、不挂在 App 下面，就问那个窗口中间是什么，往上找到菜单
    private static func openMenu(of pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, wait)
        if let m = children(app).first(where: { role($0) == kAXMenuRole }) { return m }
        for f in WindowList.popupMenus(of: pid) {
            for k in [0.5, 0.2, 0.8] as [CGFloat] {
                var hit: AXUIElement?
                if AXUIElementCopyElementAtPosition(app, Float(f.midX), Float(f.minY + f.height * k), &hit) == .success,
                   let e = hit, let m = upTo(e, [kAXMenuRole], levels: 3) { return m }
            }
        }
        return nil
    }

    private static func press(_ item: AXUIElement) -> Bool {
        AXUIElementSetMessagingTimeout(item, wait)
        let err = AXUIElementPerformAction(item, kAXPressAction as CFString)
        return err == .success || err == .cannotComplete
    }

    /// 没找到要选的那一项：把打开的菜单收起来（叫不动就给那个 App 按一下 Esc），不让它一直开在你屏幕上
    private static func closeMenus(_ popup: AXUIElement) {
        var menus = children(popup).filter { role($0) == kAXMenuRole }
        guard let p = pid(popup) else { return }
        if let m = openMenu(of: p) { menus.append(m) }
        for m in menus { _ = AXUIElementPerformAction(m, kAXCancelAction as CFString) }
        usleep(200_000)
        if !WindowList.popupMenus(of: p).isEmpty { postKey(CGKeyCode(kVK_Escape), to: p) }
    }

    /// 只送给那个 App（光标不动）；它的焦点在系统的打开、存储面板里时，送给替它画面板的服务（FilePanel）
    static func postKey(_ key: CGKeyCode, flags: CGEventFlags = [], to pid: pid_t) {
        let to = FilePanel.keyTarget(pid)
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down) else { continue }
            e.flags = flags
            e.setIntegerValueField(.eventSourceUserData, value: AutoClick.marker)
            e.postToPid(to)
            usleep(40_000)
        }
    }

    // MARK: 填字

    /// 填字之前：找到那个框（AI 指的可能是框里的提示字、框外面那一层）；canFocus 时把光标放进去（粘贴要用）
    static func field(at p: NSPoint, in task: TaskWindow?, front: Bool, canFocus: Bool) -> FieldFound {
        twice({ $0.did == .noWay ? $0.how : nil }) { fieldOnce(at: p, in: task, front: front, canFocus: canFocus) }
    }

    private static func fieldOnce(at p: NSPoint, in task: TaskWindow?, front: Bool, canFocus: Bool) -> FieldFound {
        guard let e = resolve(p, in: task, front: front) else { return FieldFound(did: .gone, how: "nothing there") }
        guard let f = fieldFrom(e) else { return FieldFound(did: .noWay, how: "no text box") }
        if subrole(f) == kAXSecureTextFieldSubrole { return FieldFound(did: .refused, how: "password box") }
        var focused = false
        if canFocus && bool(f, kAXFocusedAttribute) == true && !strayed(f) {
            // 已经在焦点上（网页里点一下才冒出来的框）：不再设一次，设了它会被收起来
            focused = true
        } else if canFocus {
            AXUIElementSetMessagingTimeout(f, wait)
            _ = AXUIElementSetAttributeValue(f, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            usleep(150_000)
            focused = focusIsIn(f)
        }
        return FieldFound(did: .done, how: focused ? "focused" : "found", element: f, focused: focused)
    }

    private static func fieldFrom(_ e: AXUIElement) -> AXUIElement? {
        if isField(e, role(e)) { return e }
        var up: AXUIElement? = e
        for _ in 0..<3 {
            up = up.flatMap(parent)
            guard let x = up else { break }
            let r = role(x)
            if isField(x, r) { return x }
            if stopRoles.contains(r) { break }
        }
        var queue = children(e).map { ($0, 0) }
        var seen = 0
        while !queue.isEmpty && seen < 200 {
            let (x, depth) = queue.removeFirst()
            seen += 1
            if isField(x, role(x)) { return x }
            if depth < 6 { queue += children(x).map { ($0, depth + 1) } }
        }
        return nil
    }

    /// e 在网页里，真正收键的却是浏览器自己的框（地址栏）
    static func strayed(_ e: AXUIElement) -> Bool {
        guard let p = pid(e), let f = element(AXUIElementCreateApplication(p), kAXFocusedUIElementAttribute), !CFEqual(e, f) else { return false }
        return !inPage(f) && inPage(e)
    }
    /// 刚才动的是网页里的 e，光标却在地址栏里：放回网页
    static func intoPage(_ e: AXUIElement) {
        guard strayed(e) else { return }
        // 它自己收不了键（一段字）：往上找，最后是整个网页
        var x: AXUIElement? = e
        for _ in 0..<60 {
            guard let y = x else { return }
            if role(y) == "AXWebArea" || settable(y, kAXFocusedAttribute) {
                AXUIElementSetAttributeValue(y, kAXFocusedAttribute as CFString, kCFBooleanTrue)
                usleep(120_000)
                return
            }
            x = parent(y)
        }
    }
    static func inPage(_ e: AXUIElement) -> Bool {
        var x: AXUIElement? = e
        for _ in 0..<60 { guard let y = x else { return false }; if role(y) == "AXWebArea" { return true }; x = parent(y) }
        return false
    }

    private static func focusIsIn(_ f: AXUIElement) -> Bool {
        guard let p = pid(f) else { return false }
        let app = AXUIElementCreateApplication(p)
        var focused = element(app, kAXFocusedUIElementAttribute)
        for _ in 0..<4 {
            guard let x = focused else { return false }
            if CFEqual(x, f) { return true }
            focused = parent(x)
        }
        return false
    }

    /// 窗口里所有能打字的框（密码框不算）和它们的名字：框自己的名字、提示字、挂着的说明，
    /// 或者紧挨在它左边（同一行）、上面的那段字。最多看 5000 项、2.5 秒
    static func allFields(in task: TaskWindow) -> [FieldInfo] {
        guard let w = FilePanel.layer(task)?.root ?? window(task) else { return [] }
        var found = collectFields(in: w)
        // 网页刚打开时第一次问，网页那一块常常还是空的（它的辅助功能树还没建好）：等一下再找一次
        if found.webEmpty {
            usleep(400_000)
            found = collectFields(in: w)
        }
        return found.fields
    }

    /// 窗口里所有能打字的框（密码框不算），每个框配上它的名字。webEmpty：有网页，却一个网页里的框都没找到
    private static func collectFields(in w: AXUIElement) -> (fields: [FieldInfo], webEmpty: Bool) {
        var boxes: [(element: AXUIElement, frame: CGRect, web: Bool)] = []
        var texts: [(text: String, frame: CGRect, web: Bool)] = []
        var queue: [(AXUIElement, Int, Bool)] = [(w, 0, false)]
        var seen = 0
        var webAreas = 0
        let deadline = Date().addingTimeInterval(2.5)
        while !queue.isEmpty && seen < 5000 && Date() < deadline {
            let (x, depth, parentWeb) = queue.removeFirst()
            seen += 1
            let r = role(x)
            let web = parentWeb || r == "AXWebArea"
            if r == "AXWebArea" { webAreas += 1 }
            if isField(x, r) {
                if subrole(x) != kAXSecureTextFieldSubrole, let f = frame(x), f.width > 4, f.height > 4 { boxes.append((x, f, web)) }
                continue
            }
            if r == kAXStaticTextRole, let v = string(x, kAXValueAttribute)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !v.isEmpty, v.count <= 60, let f = frame(x), f.width > 0 {
                texts.append((v, f, web))
            }
            if depth < 40 { queue += children(x).map { ($0, depth + 1, web) } }
        }
        let near = nearLabels(boxes: boxes.map { ($0.frame, $0.web) }, texts: texts)
        let fields = boxes.enumerated().map { i, b -> FieldInfo in
            var labels: [String] = []
            for a in [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute] {
                if let t = string(b.element, a)?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { labels.append(t) }
            }
            if let title = element(b.element, kAXTitleUIElementAttribute),
               let t = (string(title, kAXValueAttribute) ?? string(title, kAXTitleAttribute))?.trimmingCharacters(in: .whitespacesAndNewlines),
               !t.isEmpty {
                labels.append(t)
            }
            labels += near[i]
            return FieldInfo(element: b.element, frame: b.frame, labels: labels)
        }
        return (fields, webAreas > 0 && !boxes.contains { $0.web })
    }

    /// 框旁边的说明字算给哪个框（给回每个框的那几段字）：只算给离它最近的那一个框——同一行、在它右边最近的，或者就在它下面的那个。
    /// 网页里的字只给网页里的框，窗口自己的字只给窗口自己的框（测试台、浏览器的工具栏旁边就是网页）。坐标：左上角原点
    static func nearLabels(boxes: [(frame: CGRect, web: Bool)], texts: [(text: String, frame: CGRect, web: Bool)]) -> [[String]] {
        var near = Array(repeating: [String](), count: boxes.count)
        for t in texts {
            var best: (index: Int, distance: CGFloat)?
            for (i, b) in boxes.enumerated() where b.web == t.web {
                let f = b.frame, r = t.frame
                // 多行的框（说明、备注）：只拿它第一行比，不然它旁边一大片的字都成了它的名字
                let lineHeight = min(f.height, 32)
                let lineMid = f.minY + lineHeight / 2
                let sameLine = abs(r.midY - lineMid) < max(lineHeight, r.height) * 0.6 && r.maxX <= f.minX + 4 && f.minX - r.maxX < 260
                let above = r.maxY <= f.minY + 4 && f.minY - r.maxY < 40 && r.minX < f.maxX && r.maxX > f.minX - 20
                guard sameLine || above else { continue }
                let d = sameLine ? max(0, f.minX - r.maxX) : max(0, f.minY - r.maxY) * 1.5
                if best == nil || d < best!.distance { best = (i, d) }
            }
            if let best { near[best.index].append(t.text) }
        }
        return near
    }

    /// 名字和 want 对得最好的那几个框（一个都没有是空的），从上到下、从左到右排好
    static func best(_ fields: [FieldInfo], labeled want: String) -> [FieldMatch] {
        guard !loose(want).isEmpty else { return [] }
        var scored: [(FieldMatch, Int)] = []
        for f in fields {
            var top = 0
            var by = ""
            for l in f.labels {
                let score = likeness(l, want)
                if score > top { top = score; by = l }
            }
            if top > 0 { scored.append((FieldMatch(element: f.element, frame: f.frame, label: by), top)) }
        }
        let top = scored.map(\.1).max() ?? 0
        return scored.filter { $0.1 == top }.map(\.0)
            .sorted { abs($0.frame.minY - $1.frame.minY) > 4 ? $0.frame.minY < $1.frame.minY : $0.frame.minX < $1.frame.minX }
    }

    static func fields(labeled want: String, in task: TaskWindow) -> [FieldMatch] { best(allFields(in: task), labeled: want) }

    /// 把光标放进这个框（粘贴要用）
    static func focus(_ f: AXUIElement) -> Bool {
        // 网页里的框自己说选中了不算数：浏览器的光标可能还在地址栏里，按的键会进地址栏（回车就成了刷新网页）
        if bool(f, kAXFocusedAttribute) == true, !strayed(f) { return true }
        AXUIElementSetMessagingTimeout(f, wait)
        _ = AXUIElementSetAttributeValue(f, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        usleep(150_000)
        return focusIsIn(f)
    }

    /// 改值的框读回来要一模一样（不管空格；数字 25 和 25.00 算一样），不能只是「包含」：25 改成 125 不算改好
    static func valueIs(_ field: AXUIElement, _ text: String) -> Bool {
        // 日期、时间框：一格一格比（「下午3点30」和 15:30、「2027年2月1日」和 2027-02-01 算一样）
        if let ok = dateIs(field, text) { return ok }
        return sameValue(value(field), text)
    }

    /// 框里现在的字 now 是不是就是 text：不管空格；数字 25 和 25.00、1,000 和 1000 算一样；
    /// 很长的一段（30 个字以上）只要都在里面就算（网页编辑器常在后面多一个换行）
    static func sameValue(_ now: String, _ text: String) -> Bool {
        let a = squash(now), b = squash(text)
        if a == b { return true }
        let num: (String) -> Double? = { Double($0.filter { !",，".contains($0) }) }
        if let x = num(a), let y = num(b) { return x == y }
        // 日期、时间：2027-02-01、2027/2/1、2027年2月1日 算一样（按数字一段段比）
        let groups: (String) -> [Int] = { s in s.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) } }
        if b.contains(where: { "-/年月日:".contains($0) }), groups(b).count >= 2, groups(a) == groups(b) { return true }
        return b.count > 30 && a.contains(b)
    }

    static func waitForValue(_ field: AXUIElement, _ text: String) -> Bool {
        for i in 0..<10 {
            if valueIs(field, text) { return true }
            if i < 9 { usleep(150_000) }
        }
        return false
    }

    /// 填字之前记下窗口里其他框的字（最多 300 个，密码框不看）：填完核对一遍，字跑进了别的框就改回去。和 Windows 版一样
    static func snapshotFields(in task: TaskWindow, except box: AXUIElement) -> [(element: AXUIElement, value: String)] {
        guard let w = window(task) else { return [] }
        var out: [(element: AXUIElement, value: String)] = []
        var queue: [(AXUIElement, Int)] = [(w, 0)]
        var seen = 0
        let deadline = Date().addingTimeInterval(0.8)
        while !queue.isEmpty && seen < 3000 && out.count < 300 && Date() < deadline {
            let (x, depth) = queue.removeFirst()
            seen += 1
            let r = role(x)
            if isField(x, r) {
                if !CFEqual(x, box) && subrole(x) != kAXSecureTextFieldSubrole { out.append((x, value(x))) }
                continue
            }
            if depth < 40 { queue += children(x).map { ($0, depth + 1) } }
        }
        return out
    }

    /// 填完以后：别的框里冒出了要填的字（填错了地方）→ 改回原来的字。返回改回去了几个
    static func undoStray(_ before: [(element: AXUIElement, value: String)], text: String) -> Int {
        func squash(_ s: String) -> String { s.filter { !$0.isWhitespace } }
        let want = squash(text)
        guard !want.isEmpty else { return 0 }
        var fixed = 0
        for (e, old) in before {
            let now = value(e)
            guard now != old, squash(now).contains(want), !squash(old).contains(want) else { continue }
            if setText(e, old) { fixed += 1 }
        }
        return fixed
    }

    /// 框里现在的字。数字框（网页里的 <input type="number">）的值是个数：写成 50、2.5 这样
    static func value(_ field: AXUIElement) -> String {
        let v = attr(field, kAXValueAttribute)
        if let s = v as? String { return s }
        // 网页的日期、时间框：值是一个日子（空着也给今天），按格子读（「2027-02-01」「15:00」，空的是 ""）
        if let v, CFGetTypeID(v) == CFDateGetTypeID(), let d = dateValue(field) { return d }
        if let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { return numberText(n.doubleValue) }
        return ""
    }

    static func numberText(_ d: Double) -> String {
        d == d.rounded() && abs(d) < 1e15 ? String(Int64(d)) : String(d)
    }

    /// 框里的字 value 里 find 那一段在哪（好几处就都给）：先按原样找；找不到就不管空格、换行再找；
    /// 还找不到就连全角半角、大小写也不管（「：」和「:」、「２」和「2」）。给回原文里的位置，换的时候其余的字原样不动
    static func locate(_ find: String, in value: String) -> [Range<String.Index>] {
        let f = find.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !f.isEmpty, !value.isEmpty else { return [] }
        var out: [Range<String.Index>] = []
        var from = value.startIndex
        while from < value.endIndex, let r = value.range(of: f, options: .literal, range: from..<value.endIndex) {
            out.append(r)
            from = r.upperBound
        }
        if !out.isEmpty { return out }
        for fold in [false, true] {
            // 一个一个字摊开（空格、换行不要），每个字记着它在原文里是哪个字
            var chars: [Character] = []
            var at: [String.Index] = []
            var i = value.startIndex
            while i < value.endIndex {
                for k in plain(value[i], fold: fold) { chars.append(k); at.append(i) }
                i = value.index(after: i)
            }
            let want = f.flatMap { plain($0, fold: fold) }
            guard !want.isEmpty, want.count <= chars.count else { continue }
            var j = 0
            while j + want.count <= chars.count {
                if chars[j] == want[0] && chars[j..<(j + want.count)].elementsEqual(want) {
                    out.append(at[j]..<value.index(after: at[j + want.count - 1]))
                    j += want.count
                } else {
                    j += 1
                }
            }
            if !out.isEmpty { return out }
        }
        return []
    }

    private static func plain(_ c: Character, fold: Bool) -> [Character] {
        if c.isWhitespace { return [] }
        guard fold else { return [c] }
        return Array(String(c).precomposedStringWithCompatibilityMapping.lowercased()).filter { !$0.isWhitespace }
    }

    /// 选中框里的一段字（range 按 UTF-16 数），读回来选中的就是 want 才算（网页、原生的框都认 AXSelectedTextRange）
    static func select(_ field: AXUIElement, _ range: NSRange, expect want: String) -> Bool {
        guard settable(field, kAXSelectedTextRangeAttribute) else { return false }
        var cf = CFRange(location: range.location, length: range.length)
        guard let v = AXValueCreate(.cfRange, &cf) else { return false }
        AXUIElementSetMessagingTimeout(field, wait)
        guard AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, v) == .success else { return false }
        for i in 0..<4 {
            if let got = string(field, kAXSelectedTextAttribute), squash(got) == squash(want) { return true }
            if i < 3 { usleep(80_000) }
        }
        return false
    }

    /// 只粘贴（⌘V）：选中的那一段换成剪贴板里的字
    static func paste(pid: pid_t) {
        postKey(CGKeyCode(kVK_ANSI_V), flags: .maskCommand, to: pid)
    }

    /// 直接把框里的字换成 text（不用光标、不用剪贴板；窗口在后面也行）
    static func setText(_ field: AXUIElement, _ text: String) -> Bool {
        if isDateField(field) { return setDate(field, text) }
        guard settable(field, kAXValueAttribute) else { return false }
        AXUIElementSetMessagingTimeout(field, wait)
        if AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, text as CFString) == .success { return true }
        // 网页里的数字框：有的只收数
        if role(field) == kAXIncrementorRole, let d = Double(text.filter { !",，".contains($0) }) {
            return AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, NSNumber(value: d)) == .success
        }
        return false
    }

    /// 框里现在有没有 text（不管空格、换行）
    /// 填完以后核对：网页里设了值，Chromium 的辅助功能树要过一会儿才更新，最多等 1.5 秒再说没填进去
    static func waitForText(_ field: AXUIElement, _ text: String) -> Bool {
        for i in 0..<10 {
            if hasText(field, text) { return true }
            if i < 9 { usleep(150_000) }
        }
        return false
    }

    static func hasText(_ field: AXUIElement, _ text: String) -> Bool {
        let now = value(field)
        let want = squash(text)
        return !want.isEmpty && squash(now).contains(want)
    }

    /// 全选、粘贴（⌘A ⌘V）：只送给那个 App，不按回车、不按发送
    static func selectAllAndPaste(pid: pid_t) {
        postKey(CGKeyCode(kVK_ANSI_A), flags: .maskCommand, to: pid)
        usleep(80_000)
        postKey(CGKeyCode(kVK_ANSI_V), flags: .maskCommand, to: pid)
    }

    // MARK: 滚动

    /// 滚一页：找到那个位置上能往这个方向滚的那一块（网页、列表、左边栏），直接拨它的滚动条（不用滚轮，光标不动）。
    /// 回来滚之前、之后滚动条的位置（0…1，读不出来是 -1）
    static func scroll(at p: NSPoint, in task: TaskWindow?, front: Bool, _ dir: ScrollDirection) -> (Acted, Double, Double) {
        twice({ $0.0.did == .noWay ? $0.0.how : nil }) { scrollOnce(at: p, in: task, front: front, dir) }
    }

    private static func scrollOnce(at p: NSPoint, in task: TaskWindow?, front: Bool, _ dir: ScrollDirection) -> (Acted, Double, Double) {
        let horizontal = dir == .left || dir == .right
        let barName = horizontal ? kAXHorizontalScrollBarAttribute : kAXVerticalScrollBarAttribute
        let e = resolve(p, in: task, front: front)
        guard let area = e.flatMap({ scrollArea(from: $0, barName) }) ?? task.flatMap({ scrollArea(at: p, in: $0, barName) }) else {
            return (Acted(did: .noWay, how: "no scroll area"), -1, -1)
        }
        guard let bar = element(area, barName), settable(bar, kAXValueAttribute), let before = number(bar, kAXValueAttribute) else {
            return (Acted(did: .noWay, how: "no scroll bar"), -1, -1)
        }
        let step = pageStep(area, horizontal: horizontal)
        let forward = dir == .down || dir == .right
        let target = min(1, max(0, before + (forward ? step : -step)))
        if abs(target - before) < 0.0005 { return (Acted(did: .done, how: "at the end"), before, before) }
        AXUIElementSetMessagingTimeout(bar, wait)
        guard AXUIElementSetAttributeValue(bar, kAXValueAttribute as CFString, NSNumber(value: target)) == .success else {
            return (Acted(did: .noWay, how: "scroll bar did not move"), -1, -1)
        }
        // 网页滚完，滚动条的位置过一会儿才更新：最多等 1 秒
        var after = before
        for _ in 0..<7 {
            usleep(150_000)
            after = number(bar, kAXValueAttribute) ?? after
            if abs(after - before) > 0.0005 { break }
        }
        return (Acted(did: .done, how: "scroll bar"), before, after)
    }

    private static func scrollArea(from e: AXUIElement, _ barName: String) -> AXUIElement? {
        var el: AXUIElement? = e
        for _ in 0..<25 {
            guard let x = el else { return nil }
            if role(x) == kAXScrollAreaRole, element(x, barName) != nil { return x }
            el = parent(x)
        }
        return nil
    }

    /// 任务窗口里包住这一点、能往这个方向滚的最小那一块（那个位置上找不到时用）
    private static func scrollArea(at p: NSPoint, in task: TaskWindow, _ barName: String) -> AXUIElement? {
        guard let w = window(task) else { return nil }
        let q = cg(p)
        var best: AXUIElement?
        var bestArea = CGFloat.infinity
        var queue = [(w, 0)]
        var seen = 0
        while !queue.isEmpty && seen < 600 {
            let (x, depth) = queue.removeFirst()
            seen += 1
            guard let f = frame(x), f.contains(q) || depth == 0 else { continue }
            if role(x) == kAXScrollAreaRole, element(x, barName) != nil, f.width * f.height < bestArea { best = x; bestArea = f.width * f.height }
            if depth < 12 { queue += children(x).map { ($0, depth + 1) } }
        }
        return best
    }

    /// 一页是滚动条的多少：看得见的那一截 ÷ 能滚的那一截，取八成五（上一页的最后几行还留在眼前）
    private static func pageStep(_ area: AXUIElement, horizontal: Bool) -> Double {
        guard let f = frame(area) else { return 0.2 }
        let visible = horizontal ? f.width : f.height
        var contents = elements(area, kAXContentsAttribute)
        if contents.isEmpty { contents = children(area).filter { role($0) != kAXScrollBarRole } }
        let content = contents.compactMap(frame).map { horizontal ? $0.width : $0.height }.max() ?? 0
        guard content > visible + 1 else { return 0.2 }
        return min(1, 0.85 * Double(visible) / Double(content - visible))
    }

    // MARK: 送事件给那个 App（光标不动）

    /// macOS 27 起，送给别的 App 的鼠标事件要自己写上「在窗口里的哪一点」，不写的话 Chrome 这类当成点在别处，一点反应都没有（12-25 实测）。
    /// 系统里没有这个函数就算了（照旧送）
    private static let setWindowLocation: (@convention(c) (CGEvent, CGPoint) -> Void)? =
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGEventSetWindowLocation").map { unsafeBitCast($0, to: (@convention(c) (CGEvent, CGPoint) -> Void).self) }

    /// 往那个 App 送一下点击（按下、松开）：只送给它，光标不动，别的窗口收不到
    static func postClick(at p: NSPoint, window: TaskWindow, checking: () -> Bool = { true }) async -> Bool {
        guard p.x.isFinite, p.y.isFinite else { return false }
        let q = cg(p)
        guard let f = WindowList.frame(window.id) else { return false }
        func event(_ type: NSEvent.EventType) -> CGEvent? {
            // 用 NSEvent 造：带着窗口号，后台的网页也收（直接造的 CGEvent 网页不理）
            guard let e = NSEvent.mouseEvent(with: type, location: NSPoint(x: p.x - f.minX, y: p.y - f.minY), modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: Int(window.id), context: nil,
                                             eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)?.cgEvent else { return nil }
            e.location = q
            setWindowLocation?(e, CGPoint(x: p.x - f.minX, y: f.maxY - p.y))
            e.setIntegerValueField(.mouseEventClickState, value: 1)
            e.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.id))
            e.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.id))
            e.setIntegerValueField(.eventSourceUserData, value: AutoClick.marker)
            return e
        }
        return await ScopedClickPair.send(down: event(.leftMouseDown), up: event(.leftMouseUp), isCurrent: {
            AutoClick.allowed && window.pid != getpid()
                && WindowList.postedClickTarget(window.id)?.accepts(p, window: window.id, owner: window.pid) == true
                && checking()
        }, hold: {
            try? await Task.sleep(nanoseconds: 70_000_000)
        }, post: { event in
            // The pair is allocated before down; stamp each at dispatch so apps see
            // the real hold interval rather than two nearly simultaneous timestamps.
            event.timestamp = DispatchTime.now().uptimeNanoseconds
            event.postToPid(window.pid)
        })
    }

    /// 往那个 App 送滚轮（平滑地滚一段，约 480 点）：只送给它，光标不动
    static func postWheel(_ dir: ScrollDirection, at p: NSPoint, window: TaskWindow) async {
        let (v, h) = dir.wheel
        for d: Int32 in [30, 50, 70, 80, 80, 70, 60, 40] {
            guard let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: v * d, wheel2: h * d, wheel3: 0)
            else { continue }
            e.location = cg(p)
            if let f = WindowList.frame(window.id) { setWindowLocation?(e, CGPoint(x: p.x - f.minX, y: f.maxY - p.y)) }
            e.flags = []
            e.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.id))
            e.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.id))
            e.setIntegerValueField(.eventSourceUserData, value: AutoClick.marker)
            e.postToPid(window.pid)
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
    }

    // MARK: 开发用：说出那个位置上是什么

    static func describe(at p: NSPoint, in task: TaskWindow?, front: Bool) -> String {
        guard let e = resolve(p, in: task, front: front) else { return "nothing there" }
        var lines: [String] = []
        var el: AXUIElement? = e
        for depth in 0..<6 {
            guard let x = el else { break }
            let f = frame(x).map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))×\(Int($0.height))" } ?? "?"
            lines.append("\(depth): \(role(x))/\(subrole(x)) \"\(name(x).prefix(40))\" [\(f)] actions \(actions(x).joined(separator: ","))")
            el = parent(x)
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - 剪贴板

/// 借用剪贴板（粘贴进去要用）：先存下你原来的，填好了放回去
enum Clipboard {
    /// 测试开始时存下的你的剪贴板：测试被叫停（你一动，测试脚本就停掉它）时放回去再退出
    static var keptForKill: [[NSPasteboard.PasteboardType: Data]]?

    static func save() -> [[NSPasteboard.PasteboardType: Data]] {
        (NSPasteboard.general.pasteboardItems ?? []).map { item in
            var d: [NSPasteboard.PasteboardType: Data] = [:]
            for t in item.types { if let data = item.data(forType: t) { d[t] = data } }
            return d
        }
    }

    static func restore(_ saved: [[NSPasteboard.PasteboardType: Data]]) {
        let pb = NSPasteboard.general
        pb.clearContents()
        let items = saved.map { d -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (t, data) in d { item.setData(data, forType: t) }
            return item
        }
        if !items.isEmpty { pb.writeObjects(items) }
    }
}
