import AppKit

// MARK: - 面板拖到哪、收成什么样（和 Windows 0.6.4 的 GuidePanelTuck.cs 一样）
//
// - 面板：按住标题那一行或者空白的地方拖；每块屏幕记一个位置（拖出屏幕的拉回来）。拖到屏幕最上边、最下边（光标离边 4 点以内）
//   松手，收成那条边上的小条
// - 小条：也能拖，放在屏幕下半边就贴着下边（程序坞上面），上半边就贴着上边（菜单栏下面）；横着的位置记下来
// - 「—」：收成小条（做事的时候默认也收成小条）。右键「—」或者小条：展开 / 收成小条、隐藏（按 ⌃⌥G 叫回来）、放回屏幕顶上、
//   做事的时候面板默认 展开 / 收成小条 / 隐藏
// - 你收起来、隐藏了：向导自己在做的时候不打扰你；要你看一眼、要你决定的时候，小条上的点变成橙色闪，隐藏着的在右下角冒一张小卡片
//   「向导：…」（看看 / 结束）

/// 面板现在收成什么样：没收（展开着）、收成小条、隐藏
enum PanelTuckState: Int {
    case none = 0, pill = 1, hidden = 2
    /// 右键菜单「做事的时候面板默认：」下面的三项
    static var names: [String] { [String(localized: "展开"), String(localized: "收成小条"), String(localized: "隐藏")] }
}

enum PanelPrefs {
    /// 测试用：设置只记在这里（不改你的设置）
    static var testStore: [String: Any]?

    private static func value(_ key: String) -> Any? { testStore != nil ? testStore?[key] : UserDefaults.standard.object(forKey: key) }
    private static func store(_ key: String, _ v: Any?) {
        if testStore != nil { testStore?[key] = v } else if let v { UserDefaults.standard.set(v, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
    }

    /// 做事的时候面板默认：0 展开、1 收成小条、2 隐藏
    static var look: PanelTuckState {
        get { PanelTuckState(rawValue: value("panelLook") as? Int ?? 0) ?? .none }
        set { store("panelLook", newValue.rawValue) }
    }

    /// 这块屏幕的名字（记位置用）
    static func key(_ screen: NSScreen) -> String {
        let n = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
        return "\(n)"
    }

    /// 面板拖到的位置：左上角（屏幕坐标）；没拖过是 nil（屏幕上方正中间）
    static func panelTopLeft(on screen: NSScreen) -> NSPoint? {
        guard let all = value("panelPos") as? [String: String], let s = all[key(screen)] else { return nil }
        let p = s.split(separator: ",").compactMap { Double($0) }
        return p.count == 2 ? NSPoint(x: p[0], y: p[1]) : nil
    }
    static func setPanelTopLeft(_ p: NSPoint?, on screen: NSScreen) {
        var all = value("panelPos") as? [String: String] ?? [:]
        all[key(screen)] = p.map { "\(Int($0.x.rounded())),\(Int($0.y.rounded()))" }
        store("panelPos", all)
    }

    /// 小条：贴着下边（默认，程序坞上面；和 Windows 0.6.6 一样）还是上边（菜单栏下面）；横着离屏幕左边多远（nil 是正中间）
    static func pillSpot(on screen: NSScreen) -> (bottom: Bool, x: CGFloat?) {
        guard let all = value("pillPos") as? [String: String], let s = all[key(screen)] else { return (true, nil) }
        let parts = s.split(separator: ",")
        let bottom = parts.first.map { $0 != "top" } ?? true
        let x = parts.count > 1 ? Double(parts[1]).flatMap { $0 >= 0 ? CGFloat($0) : nil } : nil
        return (bottom, x)
    }
    static func setPillSpot(bottom: Bool, x: CGFloat?, on screen: NSScreen) {
        var all = value("pillPos") as? [String: String] ?? [:]
        all[key(screen)] = (bottom ? "bottom" : "top") + (x.map { ",\(Int($0.rounded()))" } ?? "")
        store("pillPos", all)
    }
    /// 「放回屏幕顶上」：这块屏幕上记的面板位置不要了；小条贴着上边、正中间（Windows 是删掉，下次又回到下边；Mac 记住在上边）
    static func resetPlace(on screen: NSScreen) {
        setPanelTopLeft(nil, on: screen)
        setPillSpot(bottom: false, x: nil, on: screen)
    }
}

/// 隐藏着、向导要你看一眼的时候：右下角的小卡片（和 Windows 0.6.4 一样，340×108）：
/// 粗体一行「向导：…」，下面一行灰字（面板上那段话的第一行），右下「看看」「结束」（在做任务时才有「结束」）。
/// 点卡片上的字也是「看看」。不抢前台，不进截图（截图本来就不拍向导自己的窗口）
final class GuideToast: NSPanel {
    // 不占屏幕的自测（--long-test）：窗口不摆出来（照样排版、能画成图）
    override func orderFrontRegardless() { if !GuidePanel.invisibleForTest { super.orderFrontRegardless() } }
    override func makeKeyAndOrderFront(_ sender: Any?) { if !GuidePanel.invisibleForTest { super.makeKeyAndOrderFront(sender) } }
    override func orderFront(_ sender: Any?) { if !GuidePanel.invisibleForTest { super.orderFront(sender) } }

    var onLook: (() -> Void)?
    var onEnd: (() -> Void)?
    private let head = NSTextField(labelWithString: "")
    private let note = NSTextField(wrappingLabelWithString: "")
    private lazy var lookButton = PillButton(title: String(localized: "看看"), style: .primary, target: self, action: #selector(lookTapped))
    private lazy var endButton = PillButton(title: String(localized: "结束"), style: .danger, target: self, action: #selector(endTapped))
    private let body = ToastBody()
    static let size = NSSize(width: 340, height: 108)

    init() {
        super.init(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        isFloatingPanel = true
        // 和小条一样在程序坞下面一层（右下角的卡片不挡自动隐藏的程序坞）
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) - 1)
        becomesKeyOnlyIfNeeded = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isMovable = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        contentView = body
        body.radius = 12
        body.onClick = { [weak self] in self?.lookTapped() }
        head.font = .systemFont(ofSize: 13, weight: .semibold)
        head.textColor = GuideTheme.text
        head.lineBreakMode = .byTruncatingTail
        note.font = .systemFont(ofSize: 12)
        note.textColor = GuideTheme.secondary
        note.maximumNumberOfLines = 2
        note.lineBreakMode = .byTruncatingTail
        for b in [lookButton, endButton] {
            b.height = 28
            b.font = .systemFont(ofSize: 13, weight: .medium)
        }
        // 位置和 Windows 一样（从左上角量）：字 16,12 宽 308；灰字 16,36；「看看」166,72、「结束」254,72，80×28
        head.frame = NSRect(x: 16, y: 12, width: 308, height: 22)
        note.frame = NSRect(x: 16, y: 36, width: 308, height: 34)
        lookButton.frame = NSRect(x: 166, y: 72, width: 80, height: 28)
        endButton.frame = NSRect(x: 254, y: 72, width: 80, height: 28)
        for v in [head, note, lookButton, endButton] { body.addSubview(v) }
        setAccessibilityLabel(String(localized: "Typefly Desk"))
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// 摆在 screen 右下角（程序坞上面，离边 16 点）。title：「向导：…」；line：灰字那一行；canEnd：在做任务（有「结束」）。
    /// 右下角有时有别的 App 一直在最上面的小窗（输入法的状态条之类）：盖住了按钮或四个角就往上挪，40 点一挪，挪到露出来为止
    /// （和 Windows 0.6.6 一样；窗口在哪不要录屏权限）
    func show(title: String, line: String, canEnd: Bool, on screen: NSScreen) {
        head.stringValue = title
        note.stringValue = line
        endButton.isHidden = !canEnd
        let v = screen.visibleFrame
        let start = NSRect(x: v.maxX - Self.size.width - 16, y: v.minY + 16, width: Self.size.width, height: Self.size.height)
        setFrame(start, display: true)
        orderFrontRegardless()
        // 要露出来的点（离卡片左下角多远）：四个角往里 4 点、「看看」「结束」的中间
        var spots = [NSPoint(x: 4, y: 4), NSPoint(x: start.width - 4, y: 4), NSPoint(x: 4, y: start.height - 4),
                     NSPoint(x: start.width - 4, y: start.height - 4)]
        for b in [lookOnScreen, endOnScreen].compactMap({ $0 }) { spots.append(NSPoint(x: b.midX - start.minX, y: b.midY - start.minY)) }
        let covers = Self.coversForTest?() ?? Self.othersAbove(windowNumber)
        let moved = Self.clear(start, spots: spots, covers: covers, within: v)
        if moved != start {
            guideLog.notice("card: another app's window covers the corner; moved up \(Int(moved.minY - start.minY)) pt")
            setFrame(moved, display: true)
        }
    }

    /// 测试用：当成这些地方（屏幕坐标）盖着别的窗口
    static var coversForTest: (() -> [NSRect])?

    /// 在卡片上面的别的 App 的窗口（屏幕坐标，左下角起）
    static func othersAbove(_ number: Int) -> [NSRect] {
        guard number > 0, let list = CGWindowListCopyWindowInfo([.optionOnScreenAboveWindow, .excludeDesktopElements],
                                                                CGWindowID(number)) as? [[String: Any]] else { return [] }
        let me = getpid(), h = WindowList.mainHeight
        return list.compactMap { w in
            guard (w[kCGWindowOwnerPID as String] as? Int32) != me, (w[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
                  let b = w[kCGWindowBounds as String] as? [String: Any],
                  let r = CGRect(dictionaryRepresentation: b as CFDictionary), r.width > 0, r.height > 0 else { return nil }
            return NSRect(x: r.minX, y: h - r.maxY, width: r.width, height: r.height)
        }
    }

    /// frame 里的这些点（离左下角多远）有被 covers 盖住的：往上挪 40 点再看，挪到都露出来为止；挪到可用的地方的顶上还盖着：放回原处
    static func clear(_ frame: NSRect, spots: [NSPoint], covers: [NSRect], within v: NSRect) -> NSRect {
        func covered(_ f: NSRect) -> Bool {
            spots.contains { p in covers.contains { $0.contains(NSPoint(x: f.minX + p.x, y: f.minY + p.y)) } }
        }
        var f = frame
        while covered(f) && f.maxY + 40 <= v.maxY { f.origin.y += 40 }
        return covered(f) ? frame : f
    }

    var text: String { isVisible ? head.stringValue : "" }
    var lineText: String { isVisible ? note.stringValue : "" }
    var lookOnScreen: NSRect? { isVisible ? convertToScreen(lookButton.convert(lookButton.bounds, to: nil)) : nil }
    var endOnScreen: NSRect? { isVisible && !endButton.isHidden ? convertToScreen(endButton.convert(endButton.bounds, to: nil)) : nil }

    @objc private func lookTapped() {
        guideLog.notice("card: 看看")
        onLook?()
    }
    @objc private func endTapped() { onEnd?() }
}

/// 小卡片的底：和面板一样的浅色圆角、细边；字从上往下排；点在字上（不是按钮）就是「看看」
final class ToastBody: NSView {
    var radius: CGFloat = 12
    var onClick: (() -> Void)?
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let w = GuideTheme.borderWidth
        let r = bounds.insetBy(dx: w / 2, dy: w / 2)
        let path = NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius)
        GuideTheme.card.setFill()
        path.fill()
        GuideTheme.border.setStroke()
        path.lineWidth = w
        path.stroke()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) { onClick?() }
    override func hitTest(_ point: NSPoint) -> NSView? {
        // 字上也算点在卡片上（不是按钮的地方都是「看看」）
        let v = super.hitTest(point)
        return v is NSButton ? v : (v == nil ? nil : self)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
        window?.invalidateShadow()
    }
}
