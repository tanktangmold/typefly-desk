import AppKit

// MARK: - 收起来的向导：一根浅色的小条（和 Windows 0.6.4–0.6.6 的 Notch.cs 一样）
//
// 默认贴着屏幕下边（程序坞上面），不挡浏览器的标签栏、窗口的标题栏；可以拖，放在屏幕上半边就贴着上边（菜单栏下面），
// 横着的位置记下来。贴着的那条边是直的，另一边两个圆角。左边一个蓝色小点（向导在做的时候是转圈；暂停着、要你看一眼时是橙色的，
// 要你看一眼时一闪一闪），一行字说向导在做什么，右边是「暂停 / 继续」「结束」和「随时按 Esc 结束」。
// 点它（不是按钮的地方）放下面板；右键：展开 / 收成小条、隐藏、放回屏幕顶上、做事的时候面板默认。
// 不进截图（截图不拍向导自己的窗口），点它不抢前台。

/// 小条上的按钮：向导在操作时「暂停」「结束」，暂停了「继续」「结束」，别的时候在做任务就只有「结束」
enum BarControls { case none, pause, resume, endOnly }

/// 「暂停」「继续」「结束」前面的小图标：自己画（两条竖杠、三角、圆角小方块），哪台 Mac 上都一样
enum ControlGlyph {
    case pause, play, stop, none

    func draw(in r: NSRect, color: NSColor) {
        color.setFill()
        switch self {
        case .pause:
            let bw = r.width * 0.3
            NSBezierPath(roundedRect: NSRect(x: r.minX + r.width * 0.12, y: r.minY + r.height * 0.08, width: bw, height: r.height * 0.84),
                         xRadius: 0.8, yRadius: 0.8).fill()
            NSBezierPath(roundedRect: NSRect(x: r.maxX - r.width * 0.12 - bw, y: r.minY + r.height * 0.08, width: bw, height: r.height * 0.84),
                         xRadius: 0.8, yRadius: 0.8).fill()
        case .play:
            let p = NSBezierPath()
            p.move(to: NSPoint(x: r.minX + r.width * 0.15, y: r.maxY - r.height * 0.05))
            p.line(to: NSPoint(x: r.maxX - r.width * 0.05, y: r.midY))
            p.line(to: NSPoint(x: r.minX + r.width * 0.15, y: r.minY + r.height * 0.05))
            p.close()
            p.fill()
        case .stop:
            let m = r.width * 0.08
            let box = r.insetBy(dx: m, dy: m)
            NSBezierPath(roundedRect: box, xRadius: r.width * 0.18, yRadius: r.width * 0.18).fill()
        case .none:
            break
        }
    }

    /// 一个圆角小按钮：底色、前面是小图标（可以没有）、后面是字。glyphInk：小图标的颜色（nil 和字一样）
    static func drawButton(_ box: NSRect, title: String, font: NSFont, fill: NSColor, ink: NSColor, glyph: ControlGlyph, size: CGFloat,
                           pad: CGFloat, gap: CGFloat = 5, radius: CGFloat? = nil, glyphInk: NSColor? = nil, highlighted: Bool = false) {
        let rr = radius ?? min(8, box.height * 0.3)
        let path = NSBezierPath(roundedRect: box, xRadius: rr, yRadius: rr)
        if fill.alphaComponent > 0 {
            fill.setFill()
            path.fill()
        }
        if highlighted {
            NSColor.black.withAlphaComponent(0.13).setFill()
            path.fill()
        }
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink]
        let ts = (title as NSString).size(withAttributes: attrs)
        let total = (glyph == .none ? 0 : size + gap) + ts.width
        var x = box.midX - total / 2
        if glyph != .none {
            glyph.draw(in: NSRect(x: x, y: box.midY - size / 2, width: size, height: size), color: glyphInk ?? ink)
            x += size + gap
        }
        (title as NSString).draw(at: NSPoint(x: x, y: box.midY - ts.height / 2), withAttributes: attrs)
    }

    /// 按钮要多宽：两边各 pad，小图标、gap、字
    static func buttonWidth(_ title: String, font: NSFont, glyph: ControlGlyph, size: CGFloat, pad: CGFloat, gap: CGFloat = 5) -> CGFloat {
        ceil(pad + (glyph == .none ? 0 : size + gap) + (title as NSString).size(withAttributes: [.font: font]).width + pad)
    }
}

final class GuideNotch: NSPanel {
    // 不占屏幕的自测（--long-test）：窗口不摆出来（照样排版、能画成图）
    override func orderFrontRegardless() { if !GuidePanel.invisibleForTest { super.orderFrontRegardless() } }
    override func makeKeyAndOrderFront(_ sender: Any?) { if !GuidePanel.invisibleForTest { super.makeKeyAndOrderFront(sender) } }
    override func orderFront(_ sender: Any?) { if !GuidePanel.invisibleForTest { super.orderFront(sender) } }

    var onClick: (() -> Void)?
    /// 小条上的「暂停 / 继续」「结束」
    var onToggle: (() -> Void)?
    var onEnd: (() -> Void)?
    /// 右键小条
    var onMenu: ((NSEvent) -> Void)?
    /// 拖完了：贴着下边还是上边、离屏幕左边多远、哪块屏幕
    var onMoved: ((Bool, CGFloat, NSScreen) -> Void)?
    private let view = NotchView()

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 200, height: 30), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        // 在别的窗口（连「浮在最上面」的小窗口）上面，但在程序坞下面一层：程序坞自动隐藏、放大图标时盖在小条上，
        // 小条不挡程序坞的图标（小条贴着可用区域的边，平时碰不到菜单栏、程序坞）
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) - 1)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isMovable = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        view.onClick = { [weak self] in self?.onClick?() }
        view.onToggle = { [weak self] in self?.onToggle?() }
        view.onEnd = { [weak self] in self?.onEnd?() }
        view.onMenu = { [weak self] e in self?.onMenu?(e) }
        view.onDrop = { [weak self] p in self?.dropped(at: p) }
        contentView = view
        setAccessibilityLabel(String(localized: "Typefly Desk"))
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// 写着 text 的小条放在哪（屏幕坐标），不摆出来：贴着这块屏幕可用区域的下边（默认）或上边，横着按记下的位置（没记就正中间）
    func frame(on screen: NSScreen, text: String, busy: Bool, controls: BarControls = .none, attention: Bool = false) -> NSRect {
        view.text = text
        view.busy = busy
        view.controls = controls
        view.attention = attention
        let spot = PanelPrefs.pillSpot(on: screen)
        view.atBottom = spot.bottom
        let size = view.size
        let v = screen.visibleFrame
        let x = spot.x.map { min(max(v.minX + $0, v.minX), max(v.minX, v.maxX - size.width)) } ?? round(v.midX - size.width / 2)
        let y = spot.bottom ? v.minY : v.maxY - size.height
        return NSRect(x: x, y: y, width: size.width, height: size.height)
    }

    func show(on screen: NSScreen, text: String, busy: Bool, controls: BarControls = .none, attention: Bool = false) {
        let r = frame(on: screen, text: text, busy: busy, controls: controls, attention: attention)
        shownOn = screen
        if frame != r { setFrame(r, display: false) }
        view.frame = NSRect(origin: .zero, size: r.size)
        view.refresh()
        orderFrontRegardless()
    }
    private weak var shownOn: NSScreen?

    func hide() {
        view.stopMoving()
        orderOut(nil)
    }

    /// 拖完松手（和 Windows 一样）：光标在屏幕下半边就贴着下边，上半边就贴着上边；横着的位置拉回屏幕里，记下来
    private func dropped(at c: NSPoint) {
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(c, $0.frame, false) }) ?? shownOn ?? NSScreen.main else { return }
        let v = screen.visibleFrame
        let bottom = c.y < v.midY
        let x = min(max(frame.minX, v.minX), max(v.minX, v.maxX - frame.width)) - v.minX
        guideLog.notice("pill: moved to the \(bottom ? "bottom" : "top", privacy: .public) edge")
        onMoved?(bottom, x, screen)
    }

    /// 测试用：小条上写的字、有哪几个按钮、按钮在屏幕上的哪里（屏幕坐标；测试真的去点它）、点在不在闪、贴着下边没有
    var text: String { view.text }
    var controls: BarControls { isVisible ? view.controls : .none }
    var attention: Bool { isVisible && view.attention }
    var atBottom: Bool { view.atBottom }
    var toggleOnScreen: NSRect? { isVisible && (view.controls == .pause || view.controls == .resume) ? convertToScreen(view.toggleRect) : nil }
    var endOnScreen: NSRect? { isVisible && view.controls != .none ? convertToScreen(view.endRect) : nil }
    /// 测试用：小条最左边（点在那里也是放下面板；和 Windows 0.6.5 的自测一样点 x+4、宽 20）
    var leftEdgeOnScreen: NSRect? { isVisible ? convertToScreen(NSRect(x: 4, y: 2, width: 20, height: view.size.height - 4)) : nil }

    /// 开发用（--notch-demo notch）：以前当成这块屏幕有刘海；小条不贴刘海了，留着不用
    static var fakeNotch: CGSize?
}

/// 画出来的样子（和 Windows 0.6.5 一样）：浅色、细边；贴着屏幕的那条边是直的
final class NotchView: NSView {
    var onClick: (() -> Void)?
    var onToggle: (() -> Void)?
    var onEnd: (() -> Void)?
    var onMenu: ((NSEvent) -> Void)?
    var onDrop: ((NSPoint) -> Void)?
    var text = ""
    var busy = false
    var controls = BarControls.none
    /// 要你看一眼（你收起来了、向导停下来等你）：点是橙色的，一闪一闪
    var attention = false
    var atBottom = true

    private let spinner = CAShapeLayer()
    private var bar: Bool { controls != .none }
    private var hasToggle: Bool { controls == .pause || controls == .resume }
    private var toggleTitle: String { controls == .resume ? String(localized: "继续") : String(localized: "暂停") }
    private var endTitle: String { String(localized: "结束") }
    private var hint: String { String(localized: "随时按 Esc 结束") }
    private var pressed: Int?    // 按着哪个按钮（1 暂停 / 继续，2 结束）：画深一点
    private var blinkTimer: Timer?
    private var blinkStart = Date()

    // 尺寸（和 Windows 一样，1 像素 = 1 点）：有按钮的高 44、圆角 22，只有字的高 30、圆角 15
    private var height: CGFloat { bar ? 44 : 30 }
    private var radius: CGFloat { min(height / 2, 22) }
    /// 在听你说话的时候，最左边是会动的声波（要你看一眼、暂停着：还是橙色的点）
    private var voice: Bool { VoiceLight.shared.listening && !attention && controls != .resume }
    private var icon: CGFloat { voice ? 34 : 14 }
    private var wave = VoiceWave()
    private lazy var ticker = VoiceTicker { [weak self] in
        guard let self else { return }
        self.wave.step(VoiceLight.shared.look, level: VoiceLight.shared.level, still: VoiceTicker.still)
        self.setNeedsDisplay(NSRect(x: 0, y: 0, width: self.padL + self.icon + 4, height: self.height))
    }
    private var padL: CGFloat { bar ? 16 : 14 }
    private let padR: CGFloat = 18, iconGap: CGFloat = 8
    private var font: NSFont { .systemFont(ofSize: bar ? 13.5 : 12.5) }
    private static let buttonFont = NSFont.systemFont(ofSize: 13.5, weight: .bold)
    private static let hintFont = NSFont.systemFont(ofSize: 11.5)
    private static let buttonHeight: CGFloat = 30, glyph: CGFloat = 12, buttonPad: CGFloat = 12, glyphGap: CGFloat = 6

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        spinner.fillColor = nil
        spinner.lineWidth = 2.2
        spinner.lineCap = .round
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = 0
        spin.toValue = -2 * Double.pi
        spin.duration = 0.8
        spin.repeatCount = .infinity
        spinner.add(spin, forKey: "spin")
        layer?.addSublayer(spinner)
        toolTip = String(localized: "点一下放下面板；按住可以拖；右键有更多选项")
    }

    required init?(coder: NSCoder) { fatalError() }

    private var textWidth: CGFloat { ceil(min((text as NSString).size(withAttributes: [.font: font]).width, 420)) }
    private var toggleWidth: CGFloat {
        ControlGlyph.buttonWidth(toggleTitle, font: Self.buttonFont, glyph: .pause, size: Self.glyph, pad: Self.buttonPad, gap: Self.glyphGap)
    }
    private var endWidth: CGFloat {
        ControlGlyph.buttonWidth(endTitle, font: Self.buttonFont, glyph: .stop, size: Self.glyph, pad: Self.buttonPad, gap: Self.glyphGap)
    }
    private var hintWidth: CGFloat { ceil((hint as NSString).size(withAttributes: [.font: Self.hintFont]).width) }

    var size: CGSize {
        var w = padL + icon + iconGap + textWidth
        if bar { w += 14 + (hasToggle ? toggleWidth + 8 : 0) + endWidth + 12 + hintWidth }
        return CGSize(width: ceil(w + padR), height: height)
    }

    /// 「暂停 / 继续」「结束」在小条上的位置（这个 view 的坐标）
    var endRect: NSRect {
        guard bar else { return .zero }
        let x = padL + icon + iconGap + textWidth + 14 + (hasToggle ? toggleWidth + 8 : 0)
        return NSRect(x: x, y: (height - Self.buttonHeight) / 2, width: endWidth, height: Self.buttonHeight)
    }
    var toggleRect: NSRect {
        guard hasToggle else { return .zero }
        return NSRect(x: padL + icon + iconGap + textWidth + 14, y: (height - Self.buttonHeight) / 2, width: toggleWidth, height: Self.buttonHeight)
    }

    /// 字、点的样子变了：转圈的那一层挪过去；要你看一眼时点开始闪
    func refresh() {
        let c = iconCenter
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let r: CGFloat = 14 / 2 - 1.2
        spinner.bounds = CGRect(x: 0, y: 0, width: 2 * r, height: 2 * r)
        spinner.position = c
        spinner.path = CGPath(ellipseIn: spinner.bounds, transform: nil)
        spinner.strokeEnd = 0.75
        spinner.strokeColor = GuideTheme.cg(GuideTheme.accent, in: self)
        spinner.isHidden = !busy || voice
        CATransaction.commit()
        ticker.run(voice && window != nil)
        if attention && !busy { startBlinking() } else { stopBlinking() }
        needsDisplay = true
    }

    func startBlinking() {
        guard blinkTimer == nil else { return }
        blinkStart = Date()
        let t = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in self?.needsDisplay = true }
        RunLoop.main.add(t, forMode: .common)
        blinkTimer = t
    }

    func stopMoving() { stopBlinking(); ticker.run(false) }

    func stopBlinking() {
        blinkTimer?.invalidate()
        blinkTimer = nil
    }

    /// 闪的时候：每 1 秒里 650 毫秒橙色、350 毫秒蓝色（和 Windows 一样，不是一亮一灭）
    private var blinkOff: Bool {
        guard attention && !busy, blinkTimer != nil else { return false }
        return Date().timeIntervalSince(blinkStart).truncatingRemainder(dividingBy: 1) >= 0.65
    }

    private var iconCenter: CGPoint { CGPoint(x: padL + icon / 2, y: height / 2) }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func rightMouseDown(with event: NSEvent) { onMenu?(event) }

    /// 点在「暂停 / 继续」「结束」上：按下去变深，松开时还在上面才算（和系统的按钮一样）；
    /// 点别的地方（连最左边的点）：松手时没挪（不到 6 点）就是放下面板，挪了就是拖着小条走
    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { onMenu?(event); return }
        let p = convert(event.locationInWindow, from: nil)
        let hit = bar ? (hasToggle && toggleRect.contains(p) ? 1 : endRect.contains(p) ? 2 : nil) : nil
        guard let hit else { dragOrClick(event); return }
        pressed = hit
        needsDisplay = true
        let box = hit == 1 ? toggleRect : endRect
        var inside = true
        while let e = window?.nextEvent(matching: [.leftMouseUp, .leftMouseDragged], until: .distantFuture, inMode: .eventTracking, dequeue: true) {
            inside = box.contains(convert(e.locationInWindow, from: nil))
            let now = inside ? hit : nil
            if now != pressed { pressed = now; needsDisplay = true }
            if e.type == .leftMouseUp { break }
        }
        pressed = nil
        needsDisplay = true
        guard inside else { return }
        if hit == 1 { onToggle?() } else { onEnd?() }
    }

    private func dragOrClick(_ down: NSEvent) {
        guard let w = window else { onClick?(); return }
        let start = GuidePanel.pointForTest?(down) ?? NSEvent.mouseLocation
        let origin = w.frame.origin
        var moved = false
        var last = start
        while let e = w.nextEvent(matching: [.leftMouseUp, .leftMouseDragged], until: .distantFuture, inMode: .eventTracking, dequeue: true) {
            let p = GuidePanel.pointForTest?(e) ?? NSEvent.mouseLocation
            last = p
            if !moved && abs(p.x - start.x) + abs(p.y - start.y) > 6 { moved = true }
            if moved { w.setFrameOrigin(NSPoint(x: origin.x + p.x - start.x, y: origin.y + p.y - start.y)) }
            if e.type == .leftMouseUp { break }
        }
        if moved { onDrop?(last) } else { onClick?() }
    }

    /// 贴着屏幕的那条边是直的，另一边两个圆角
    private func shape(in r: NSRect) -> NSBezierPath {
        let rr = min(radius, r.height / 2, r.width / 2)
        let p = NSBezierPath()
        if atBottom {
            // 下边直的、上面两个圆角
            p.move(to: NSPoint(x: r.minX, y: r.minY))
            p.line(to: NSPoint(x: r.maxX, y: r.minY))
            p.line(to: NSPoint(x: r.maxX, y: r.maxY - rr))
            p.appendArc(withCenter: NSPoint(x: r.maxX - rr, y: r.maxY - rr), radius: rr, startAngle: 0, endAngle: 90)
            p.line(to: NSPoint(x: r.minX + rr, y: r.maxY))
            p.appendArc(withCenter: NSPoint(x: r.minX + rr, y: r.maxY - rr), radius: rr, startAngle: 90, endAngle: 180)
        } else {
            // 上边直的、下面两个圆角
            p.move(to: NSPoint(x: r.minX, y: r.maxY))
            p.line(to: NSPoint(x: r.maxX, y: r.maxY))
            p.line(to: NSPoint(x: r.maxX, y: r.minY + rr))
            p.appendArc(withCenter: NSPoint(x: r.maxX - rr, y: r.minY + rr), radius: rr, startAngle: 0, endAngle: -90, clockwise: true)
            p.line(to: NSPoint(x: r.minX + rr, y: r.minY))
            p.appendArc(withCenter: NSPoint(x: r.minX + rr, y: r.minY + rr), radius: rr, startAngle: -90, endAngle: -180, clockwise: true)
        }
        p.close()
        return p
    }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let outline = shape(in: bounds.insetBy(dx: 0.5, dy: 0.5))
        GuideTheme.card.withAlphaComponent(250 / 255).setFill()
        outline.fill()
        GuideTheme.border.withAlphaComponent(dark ? 1 : 200 / 255).setStroke()
        outline.lineWidth = 1
        outline.stroke()

        let c = iconCenter
        if voice {
            let h: CGFloat = bar ? 24 : 20
            VoicePaint.draw(VoiceLight.shared.look, wave, in: NSRect(x: c.x - icon / 2, y: c.y - h / 2, width: icon, height: h))
        } else if !busy {
            // 平时是蓝色的点（外面一圈淡淡的光）；暂停着、要你看一眼时是橙色的（要你看一眼时一闪一闪）
            let warm = (controls == .resume || attention) && !blinkOff
            let color = warm ? GuideTheme.amber : GuideTheme.accent
            let rr = icon * 0.32
            color.withAlphaComponent(70 / 255).setFill()
            NSBezierPath(ovalIn: NSRect(x: c.x - rr * 1.6, y: c.y - rr * 1.6, width: rr * 3.2, height: rr * 3.2)).fill()
            color.setFill()
            NSBezierPath(ovalIn: NSRect(x: c.x - rr, y: c.y - rr, width: 2 * rr, height: 2 * rr)).fill()
        }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: GuideTheme.text, .paragraphStyle: style]
        let th = (text as NSString).size(withAttributes: [.font: font]).height
        let tx = padL + icon + iconGap
        (text as NSString).draw(in: NSRect(x: tx, y: (height - th) / 2, width: textWidth + 1, height: th), withAttributes: attrs)
        guard bar else { return }
        // 「暂停」灰底、两条竖杠；「继续」蓝底白字、三角；「结束」浅红底、红字、圆角小方块
        if hasToggle {
            let resume = controls == .resume
            ControlGlyph.drawButton(toggleRect, title: toggleTitle, font: Self.buttonFont, fill: resume ? GuideTheme.accent : GuideTheme.button,
                                    ink: resume ? .white : GuideTheme.text, glyph: resume ? .play : .pause, size: Self.glyph,
                                    pad: Self.buttonPad, gap: Self.glyphGap, radius: 8, highlighted: pressed == 1)
        }
        ControlGlyph.drawButton(endRect, title: endTitle, font: Self.buttonFont, fill: GuideTheme.redTint, ink: GuideTheme.red,
                                glyph: .stop, size: Self.glyph, pad: Self.buttonPad, gap: Self.glyphGap, radius: 8, highlighted: pressed == 2)
        let hs = (hint as NSString).size(withAttributes: [.font: Self.hintFont])
        (hint as NSString).draw(at: NSPoint(x: endRect.maxX + 12, y: (height - hs.height) / 2),
                                withAttributes: [.font: Self.hintFont, .foregroundColor: GuideTheme.secondary])
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refresh()
    }

    // 读屏：小条上的按钮也念得出来、按得动
    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? {
        var list: [Any] = []
        if hasToggle { list.append(barButton(toggleTitle, toggleRect) { [weak self] in self?.onToggle?() }) }
        if bar { list.append(barButton(endTitle, endRect) { [weak self] in self?.onEnd?() }) }
        let textRect = NSRect(x: 0, y: 0, width: padL + icon + iconGap + textWidth, height: height)
        list.append(barButton(text, textRect) { [weak self] in self?.onClick?() })
        return list
    }

    private func barButton(_ title: String, _ r: NSRect, press: @escaping () -> Void) -> NSAccessibilityElement {
        let e = BarButtonElement(press: press)
        e.setAccessibilityRole(.button)
        e.setAccessibilityLabel(title)
        e.setAccessibilityParent(self)
        e.setAccessibilityFrameInParentSpace(r)
        return e
    }
}

/// 小条上画出来的按钮给读屏用的样子：按一下就是点它
private final class BarButtonElement: NSAccessibilityElement {
    private let press: () -> Void
    init(press: @escaping () -> Void) { self.press = press; super.init() }
    override func accessibilityPerformPress() -> Bool { press(); return true }
}
