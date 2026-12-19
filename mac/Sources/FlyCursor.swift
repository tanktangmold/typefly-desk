import AppKit

// MARK: - 向导自己的鼠标「小飞」（0.12.0）：带一对小翅膀的小指针，代替原来的小圆点
//
// 越小越好，不碍着你的鼠标：比系统的箭头还小；你一动鼠标它就隐身，停下来才回来；没事做时自己消失。
// 只在听到你说话、想事情、干活时出来。要点哪里就飞过去用尖头「点」一下（你的鼠标不动）；画画时由它拿着笔走。
// 形状都朝上画好（尖头在上），再转到要的方向；平时朝左上，和系统的鼠标箭头一样。

enum FlyArt {
    static let top = NSColor(srgbRed: 0.55, green: 0.45, blue: 1, alpha: 1).cgColor
    static let low = NSColor(srgbRed: 0.36, green: 0.22, blue: 0.9, alpha: 1).cgColor
    static let wingFill = NSColor(srgbRed: 0.74, green: 0.67, blue: 1, alpha: 1).cgColor
    /// 平时朝左上（和鼠标箭头一样）
    static let home: CGFloat = .pi / 5.2
    /// 尖头离中心多远
    static let nose: CGFloat = 8

    /// 身子：细长的小指针
    static let body: CGPath = {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 0, y: 8))
        p.addCurve(to: CGPoint(x: 4.2, y: -4.6), control1: CGPoint(x: 1.2, y: 5), control2: CGPoint(x: 4.2, y: -1.5))
        p.addQuadCurve(to: CGPoint(x: 0, y: -3), control: CGPoint(x: 2.3, y: -4.4))
        p.addQuadCurve(to: CGPoint(x: -4.2, y: -4.6), control: CGPoint(x: -2.3, y: -4.4))
        p.addCurve(to: CGPoint(x: 0, y: 8), control1: CGPoint(x: -4.2, y: -1.5), control2: CGPoint(x: -1.2, y: 5))
        p.closeSubpath()
        return p
    }()

    /// 右边的小翅膀：贴着身子往后收；左边的照镜子
    static let wing: CGPath = {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 1.8, y: 2))
        p.addCurve(to: CGPoint(x: 7.2, y: -1.4), control1: CGPoint(x: 4, y: 3.5), control2: CGPoint(x: 6.6, y: 2.3))
        p.addCurve(to: CGPoint(x: 2.6, y: -1.4), control1: CGPoint(x: 5.6, y: -1.1), control2: CGPoint(x: 4.4, y: -0.4))
        p.closeSubpath()
        return p
    }()

    /// 一帧画（--guide-test 的图、样子单子用）：flap 0 收着 … 1 张开
    static func draw(in ctx: CGContext, center c: CGPoint, angle: CGFloat = home, flap: CGFloat = 1, scale: CGFloat = 1, thinking: Bool = false) {
        ctx.saveGState()
        ctx.translateBy(x: c.x, y: c.y)
        ctx.scaleBy(x: scale, y: scale)
        ctx.rotate(by: angle)
        ctx.setLineJoin(.round)
        for side in [CGFloat(1), -1] {
            ctx.saveGState()
            ctx.scaleBy(x: side * spread(flap), y: 1)
            ctx.addPath(wing)
            ctx.setFillColor(wingFill)
            ctx.setStrokeColor(.white)
            ctx.setLineWidth(0.7)
            ctx.drawPath(using: .fillStroke)
            ctx.restoreGState()
        }
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -0.6 * scale), blur: 1.5 * scale, color: NSColor.black.withAlphaComponent(0.4).cgColor)
        ctx.addPath(body)
        ctx.setStrokeColor(.white)
        ctx.setLineWidth(1.6)
        ctx.strokePath()
        ctx.restoreGState()
        ctx.addPath(body)
        ctx.clip()
        if let g = CGGradient(colorsSpace: nil, colors: [low, top] as CFArray, locations: [0, 1]) {
            ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: -5), end: CGPoint(x: 0, y: 8), options: [])
        }
        ctx.restoreGState()
    }
    static func spread(_ flap: CGFloat) -> CGFloat { 0.6 + 0.4 * flap }
}

/// 会动的小飞：身子和翅膀是几个图层，每一帧只改翅膀的张合、朝向
final class FlyView: NSView {
    static let side: CGFloat = 26
    private let bug = CALayer()
    private var wings: [CAShapeLayer] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        let off = ["transform": NSNull(), "position": NSNull(), "bounds": NSNull()] as [String: CAAction]
        bug.bounds = CGRect(x: 0, y: 0, width: 1, height: 1)
        bug.anchorPoint = .zero
        bug.position = CGPoint(x: Self.side / 2, y: Self.side / 2)
        bug.actions = off
        layer?.addSublayer(bug)
        func shape(_ path: CGPath, _ fill: CGColor?, _ width: CGFloat) -> CAShapeLayer {
            let l = CAShapeLayer()
            l.path = path
            l.fillColor = fill
            l.strokeColor = .white
            l.lineWidth = width
            l.lineJoin = .round
            l.actions = off
            l.contentsScale = 3
            return l
        }
        for _ in 0..<2 {
            let w = shape(FlyArt.wing, FlyArt.wingFill, 0.7)
            bug.addSublayer(w)
            wings.append(w)
        }
        let edge = shape(FlyArt.body, .white, 1.6)
        edge.shadowOpacity = 0.4
        edge.shadowRadius = 0.9
        edge.shadowOffset = CGSize(width: 0, height: -0.6)
        bug.addSublayer(edge)
        let paint = CAGradientLayer()
        paint.frame = CGRect(x: -5, y: -5, width: 10, height: 13)
        paint.colors = [FlyArt.low, FlyArt.top]
        paint.startPoint = CGPoint(x: 0.5, y: 0)
        paint.endPoint = CGPoint(x: 0.5, y: 1)
        paint.contentsScale = 3
        let mask = CAShapeLayer()
        var move = CGAffineTransform(translationX: 5, y: 5)
        mask.path = FlyArt.body.copy(using: &move)
        mask.contentsScale = 3
        paint.mask = mask
        bug.addSublayer(paint)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// 这一帧的样子：朝向、翅膀张开多少（0…1）、挪一点
    func pose(angle: CGFloat, flap: CGFloat, shift: CGPoint) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bug.position = CGPoint(x: Self.side / 2 + shift.x, y: Self.side / 2 + shift.y)
        bug.setAffineTransform(CGAffineTransform(rotationAngle: angle))
        for (i, w) in wings.enumerated() { w.setAffineTransform(CGAffineTransform(scaleX: (i == 0 ? 1 : -1) * FlyArt.spread(flap), y: 1)) }
        CATransaction.commit()
    }
}

/// 小飞住的那一小块窗口：跟着鼠标走，飞去「点」，画画时拿笔
final class CursorBuddy: NSWindow {
    // 不占屏幕的自测（--long-test）：窗口不摆出来（照样排版、能画成图）
    override func orderFrontRegardless() { if !GuidePanel.invisibleForTest { super.orderFrontRegardless() } }
    override func makeKeyAndOrderFront(_ sender: Any?) { if !GuidePanel.invisibleForTest { super.makeKeyAndOrderFront(sender) } }
    override func orderFront(_ sender: Any?) { if !GuidePanel.invisibleForTest { super.orderFront(sender) } }

    enum State { case idle, thinking, listening }

    var state: State = .idle
    var target: NSPoint?
    /// 在听时的声音大小 0…1：翅膀跟着扇
    var voiceLevel: CGFloat = 0
    /// 画画时：尖头一直在这里（笔尖）
    var pen: NSPoint?

    /// 你在用别的窗口（向导在后台做）：不跟着你的鼠标
    var hidden = false {
        didSet {
            guard hidden != oldValue else { return }
            if hidden { orderOut(nil) } else if timer != nil { place = nil; tick(); orderFrontRegardless() }
        }
    }

    private let view = FlyView(frame: NSRect(x: 0, y: 0, width: FlyView.side, height: FlyView.side))
    private var timer: Timer?
    /// 正飞去的地方（尖头要到的，全局坐标）和起飞的时候
    private var flyTo: NSPoint?
    private var flyFrom = NSPoint.zero
    private var flyStart: TimeInterval = 0
    private var flightDuration = CursorPace.standard.duration
    private var flightID: UInt64 = 0
    /// 飞过去、停一下（秒）；停完自己飞回鼠标旁边
    private static let stay = 0.35

    /// 窗口中心现在在哪；nil：下一帧直接放到鼠标旁边
    private var place: NSPoint?
    private var angle = FlyArt.home
    private var phase: CGFloat = 0
    private var last = Date()
    /// 看得见多少（0…1）：你的鼠标在动、没事做时是 0
    private var shown: CGFloat = 0
    private var mouse = NSPoint.zero
    private var mouseMovedAt = Date.distantPast
    private var neededAt = Date()

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: FlyView.side, height: FlyView.side), styleMask: [.borderless], backing: .buffered, defer: true)
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.cursorWindow)) - 1)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        contentView = view
    }

    func start() {
        guard timer == nil else { return }
        place = nil
        shown = 0
        neededAt = Date()
        tick()
        if !hidden { orderFrontRegardless() }
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        flightID &+= 1
        timer?.invalidate()
        timer = nil
        flyTo = nil
        pen = nil
        orderOut(nil)
    }

    /// 向导「点」那一下给你看（你的鼠标不动）：小飞按所选速度飞到 p，尖头停在 p 右下方；等它到了再做那一步，它停一下自己飞回来。
    /// 不盖住 p 本身：辅助功能按位置找东西时找到的是那个按钮，不是小飞
    func fly(to p: NSPoint, tap: Bool = true) async {
        guard timer != nil, !hidden, !Task.isCancelled else { return }
        // Snapshot the timing for this flight: a settings change applies on the next one.
        let duration = CursorPace.read().duration
        flightDuration = duration
        flightID &+= 1
        let id = flightID
        flyFrom = place ?? Self.spot(for: NSEvent.mouseLocation)
        flyTo = p
        flyStart = ProcessInfo.processInfo.systemUptime
        try? await Task.sleep(nanoseconds: UInt64((duration + 0.05) * 1_000_000_000))
        if tap && id == flightID && !hidden && !Task.isCancelled { Ripple.show(at: p) }
    }

    /// 尖头靠着 tip 的右下方时，窗口中心在哪（窗口在 tip 的右下方，不盖住它，也不碰系统的箭头）
    private static func spot(for tip: NSPoint) -> NSPoint { NSPoint(x: tip.x + FlyView.side / 2 + 5, y: tip.y - FlyView.side / 2 - 7) }
    /// 画画时笔尖正好是尖头
    private static func penSpot(for tip: NSPoint) -> NSPoint {
        NSPoint(x: tip.x + FlyArt.nose * sin(FlyArt.home), y: tip.y - FlyArt.nose * cos(FlyArt.home))
    }

    private func tick() {
        guard !hidden else { return }
        let now = Date()
        let dt = min(0.05, max(0.001, now.timeIntervalSince(last)))
        last = now
        let before = place ?? Self.spot(for: NSEvent.mouseLocation)
        var dest = before
        var aim = FlyArt.home
        var busy = false
        if let p = pen {
            dest = Self.penSpot(for: p)
            busy = true
        } else if let f = flyTo {
            let t = ProcessInfo.processInfo.systemUptime - flyStart
            let end = Self.spot(for: f)
            if t < flightDuration {
                // 走一条往上拱的弧线，像飞
                let k = t / flightDuration, e = k < 0.5 ? 2 * k * k : 1 - pow(-2 * k + 2, 2) / 2
                let far = hypot(end.x - flyFrom.x, end.y - flyFrom.y)
                dest = NSPoint(x: flyFrom.x + (end.x - flyFrom.x) * e, y: flyFrom.y + (end.y - flyFrom.y) * e + sin(.pi * e) * min(60, far * 0.18))
                if far > 60 { aim = atan2(end.y - flyFrom.y, end.x - flyFrom.x) - .pi / 2 }
                busy = true
            } else {
                dest = end
                if t > flightDuration + Self.stay { flyTo = nil }
            }
        } else {
            // 跟着鼠标：慢半拍，像有一根线牵着
            let home = Self.spot(for: NSEvent.mouseLocation)
            let k = place == nil ? 1 : 1 - exp(-14 * dt)
            dest = NSPoint(x: before.x + (home.x - before.x) * k, y: before.y + (home.y - before.y) * k)
            // 有要你点的地方：头转过去看着它
            if let t = target, hypot(t.x - dest.x, t.y - dest.y) > 70 { aim = atan2(t.y - dest.y, t.x - dest.x) - .pi / 2 }
        }
        let speed = hypot(dest.x - before.x, dest.y - before.y) / dt
        place = dest
        // 转头走近路
        var turn = (aim - angle).truncatingRemainder(dividingBy: 2 * .pi)
        if turn > .pi { turn -= 2 * .pi } else if turn < -.pi { turn += 2 * .pi }
        angle += turn * (1 - exp(-18 * dt))
        // 翅膀：停着慢慢扇，飞着、想事情时快扇，在听时跟着声音
        let hz: CGFloat = busy || speed > 120 ? 11 : state == .thinking ? 8 : state == .listening ? 3 + 9 * min(1, voiceLevel) : 1.6
        phase += 2 * .pi * hz * dt
        let wide = 0.5 + 0.5 * cos(phase)
        let t = now.timeIntervalSinceReferenceDate
        var shift = CGPoint(x: 0, y: pen == nil ? 0.8 * sin(t * 2.4) : 0)
        if state == .thinking && !busy { shift = CGPoint(x: 1.8 * cos(t * 6), y: 1.8 * sin(t * 6)) }
        // 不碍着你：你的鼠标一动就隐身，停 0.4 秒才回来；没在听你说、没在想、没有要点的地方，过 1 秒就消失。飞去点、画画时一直看得见
        let m = NSEvent.mouseLocation
        if hypot(m.x - mouse.x, m.y - mouse.y) > 1 { mouse = m; mouseMovedAt = now }
        let working = busy || flyTo != nil
        if working || state == .thinking || target != nil || state == .listening && voiceLevel > 0.15 { neededAt = now }
        let want: CGFloat = working ? 1 : now.timeIntervalSince(mouseMovedAt) < 0.4 || now.timeIntervalSince(neededAt) > 1 ? 0 : 0.9
        shown += (want - shown) * (1 - exp(-(want < shown ? 30 : 12) * dt))
        alphaValue = shown < 0.02 ? 0 : shown
        setFrameOrigin(NSPoint(x: dest.x - FlyView.side / 2, y: dest.y - FlyView.side / 2))
        view.pose(angle: angle, flap: hz < 3 ? 0.55 + 0.45 * wide : wide, shift: shift)
    }
}

// MARK: - 点击的水波纹：点在哪里，哪里散开一圈一圈的波纹

/// 一小块透明的窗口，鼠标穿得过去，读屏、按位置找东西都当它不存在；放完自己消失
final class Ripple: NSWindow {
    // 不占屏幕的自测（--long-test）：窗口不摆出来（照样排版、能画成图）
    override func orderFrontRegardless() { if !GuidePanel.invisibleForTest { super.orderFrontRegardless() } }
    override func makeKeyAndOrderFront(_ sender: Any?) { if !GuidePanel.invisibleForTest { super.makeKeyAndOrderFront(sender) } }
    override func orderFront(_ sender: Any?) { if !GuidePanel.invisibleForTest { super.orderFront(sender) } }

    nonisolated(unsafe) private static var showing: [Ripple] = []
    nonisolated(unsafe) static var shownForTest: [NSPoint] = []
    static var windowForTest: Int { showing.last?.windowNumber ?? 0 }
    private static let side: CGFloat = 132

    static func show(at p: NSPoint) {
        shownForTest.append(p)
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(p, $0.frame, false) }) else { return }
        let w = Ripple(contentRect: NSRect(x: p.x - side / 2, y: p.y - side / 2, width: side, height: side), styleMask: [.borderless],
                       backing: .buffered, defer: false)
        w.setUp()
        _ = screen
        w.orderFrontRegardless()
        w.play()
        showing.append(w)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) {
            w.orderOut(nil)
            showing.removeAll { $0 === w }
        }
    }

    private func setUp() {
        isReleasedWhenClosed = false
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.cursorWindow)) - 2)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        setAccessibilityElement(false)
        let v = NSView(frame: NSRect(x: 0, y: 0, width: Self.side, height: Self.side))
        v.wantsLayer = true
        contentView = v
    }

    private func play() {
        guard let root = contentView?.layer else { return }
        let c = CGPoint(x: Self.side / 2, y: Self.side / 2)
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        func circle(_ r: CGFloat) -> CAShapeLayer {
            let l = CAShapeLayer()
            l.path = CGPath(ellipseIn: CGRect(x: -r, y: -r, width: 2 * r, height: 2 * r), transform: nil)
            l.position = c
            l.contentsScale = 3
            l.opacity = 0
            root.addSublayer(l)
            return l
        }
        func run(_ l: CALayer, from: CGFloat, to: CGFloat, alpha: Float, delay: Double, time: Double) {
            let grow = CABasicAnimation(keyPath: "transform.scale")
            grow.fromValue = still ? to : from
            grow.toValue = to
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            // 前一大半都看得清，最后才淡掉
            fade.values = [alpha, alpha, 0]
            fade.keyTimes = [0, 0.6, 1]
            let g = CAAnimationGroup()
            g.animations = [grow, fade]
            g.duration = time
            g.beginTime = CACurrentMediaTime() + delay
            g.timingFunction = CAMediaTimingFunction(controlPoints: 0.15, 0.6, 0.35, 1)
            l.add(g, forKey: "ripple")
        }
        // 中间一下亮，外面三圈水波一圈接一圈散开；白色的底边让它在深色、浅色的网页上都看得见
        let dot = circle(11)
        dot.fillColor = GuideTheme.hex(0x7A5AF8).cgColor
        run(dot, from: 0.4, to: 1.15, alpha: 0.7, delay: 0, time: 0.55)
        // 一片淡淡的水面跟着铺开
        let water = circle(58)
        water.fillColor = GuideTheme.hex(0x7A5AF8).cgColor
        run(water, from: 0.12, to: 1, alpha: 0.2, delay: 0, time: 0.8)
        for i in 0..<(still ? 1 : 3) {
            let under = circle(58), ring = circle(58)
            for (l, color, width) in [(under, NSColor.white, 7.0), (ring, GuideTheme.hex(i == 1 ? 0x2F80F6 : 0x7A5AF8), 4.0)] {
                l.fillColor = nil
                l.strokeColor = color.cgColor
                l.lineWidth = width
                run(l, from: 0.12, to: 1 - 0.14 * CGFloat(i), alpha: l === under ? 0.75 : 1 - 0.15 * Float(i), delay: 0.14 * Double(i), time: 0.75)
            }
        }
    }
}
