import AppKit

// MARK: - 在真实屏幕上画圈：鼠标直接穿过去，点的还是下面的 App

final class GuideOverlay: NSWindow {
    private let canvas = OverlayView()
    private var pulse: CAShapeLayer?
    /// 滚动那一步圈里的大箭头：朝要滚的方向一下一下地推
    private var arrow: CAShapeLayer?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.borderless], backing: .buffered, defer: true)
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.cursorWindow)) - 2)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        canvas.wantsLayer = true
        contentView = canvas
    }

    /// scroll：滚动那一步，圈出要滚的那块地方，里面画往那边推的大箭头（number 是 0：滚动不编号）
    func point(at target: NSRect, label: String, number: Int, done: Bool, on screenFrame: NSRect, scroll: ScrollDirection? = nil) {
        setFrame(screenFrame, display: false)
        let local = target.offsetBy(dx: -screenFrame.minX, dy: -screenFrame.minY)
        let color = done ? NSColor.systemGreen : guidePurple
        let art = GuideArt.layout(target: local, label: label, number: number, in: CGRect(origin: .zero, size: screenFrame.size),
                                  scroll: scroll)
        canvas.art = art
        canvas.color = color
        canvas.needsDisplay = true

        // 一圈一圈往外扩，眼睛容易找到
        pulse?.removeFromSuperlayer()
        let p = CAShapeLayer()
        p.frame = art.ring
        p.path = CGPath(roundedRect: CGRect(origin: .zero, size: art.ring.size), cornerWidth: 10, cornerHeight: 10, transform: nil)
        p.fillColor = nil
        p.strokeColor = color.cgColor
        p.lineWidth = 3
        let grow = CABasicAnimation(keyPath: "transform.scale")
        grow.fromValue = 1
        grow.toValue = 1.45
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.9
        fade.toValue = 0
        let group = CAAnimationGroup()
        group.animations = [grow, fade]
        group.duration = 1.2
        group.repeatCount = .infinity
        p.add(group, forKey: "pulse")
        canvas.layer?.addSublayer(p)
        pulse = p

        arrow?.removeFromSuperlayer()
        arrow = nil
        if let dir = scroll {
            let a = CAShapeLayer()
            a.frame = canvas.bounds
            a.path = GuideArt.scrollArrow(in: art.ring, dir)
            GuideArt.style(arrow: a, color: color)
            let push = CABasicAnimation(keyPath: dir == .down || dir == .up ? "transform.translation.y" : "transform.translation.x")
            push.fromValue = 0
            push.toValue = 14 * (dir == .down || dir == .left ? -1 : 1)
            push.duration = 0.5
            push.autoreverses = true
            push.repeatCount = .infinity
            push.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            a.add(push, forKey: "push")
            canvas.layer?.addSublayer(a)
            arrow = a
        }

        alphaValue = 0
        orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.18; animator().alphaValue = 1 }
    }

    func hide() {
        pulse?.removeFromSuperlayer()
        pulse = nil
        arrow?.removeFromSuperlayer()
        arrow = nil
        canvas.art = nil
        orderOut(nil)
    }
}

final class OverlayView: NSView {
    var art: GuideArt.Layout?
    var color = guidePurple

    override func draw(_ dirtyRect: NSRect) {
        guard let art, let ctx = NSGraphicsContext.current?.cgContext else { return }
        // 滚动的大箭头是会动的那一层（GuideOverlay.arrow），这里不画
        GuideArt.draw(art, color: color, in: ctx, scrollArrow: false)
    }
}

// MARK: - 画法：屏幕上的圈和 --guide-test 的图用同一套

enum GuideArt {
    struct Layout {
        var ring: CGRect
        var callout: CGRect
        var arrowFrom: CGPoint
        var arrowTo: CGPoint
        var text: NSAttributedString
        var scroll: ScrollDirection?
    }

    static func text(_ s: String) -> NSAttributedString {
        NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: 15, weight: .semibold), .foregroundColor: NSColor.white])
    }

    static func calloutSize(_ text: NSAttributedString) -> CGSize {
        let r = text.boundingRect(with: CGSize(width: 300, height: 1000), options: [.usesLineFragmentOrigin, .usesFontLeading])
        return CGSize(width: ceil(r.width) + 24, height: ceil(r.height) + 16)
    }

    /// 圈套住目标；说明放在圈的右边，放不下就下边、上边，最后才左边：
    /// 设置里一行的说明文字在左、开关和下拉菜单在右，说明放左边会挡住这一行在说什么
    /// scroll：滚动那一步，AI 给的只是那块地方里的一个点，圈一个固定大小的方框，里面放大箭头；滚动不编号（number 是 0）
    static func layout(target: CGRect, label: String, number: Int, in bounds: CGRect, scroll: ScrollDirection? = nil) -> Layout {
        enum Side { case right, left, below, above }
        let ring = scroll == nil ? target.insetBy(dx: -10, dy: -7) : scrollRing(around: CGPoint(x: target.midX, y: target.midY), in: bounds)
        let t = text(number > 0 ? "\(number). \(label)" : label)
        let size = calloutSize(t)
        let b = bounds.insetBy(dx: 12, dy: 12)
        let gap: CGFloat = 64, vgap: CGFloat = 40
        let side: Side
        var origin: CGPoint
        if ring.maxX + gap + size.width < b.maxX {
            side = .right; origin = CGPoint(x: ring.maxX + gap, y: ring.midY - size.height / 2)
        } else if ring.minY - vgap - size.height > b.minY {
            side = .below; origin = CGPoint(x: ring.midX - size.width / 2, y: ring.minY - vgap - size.height)
        } else if ring.maxY + vgap + size.height < b.maxY {
            side = .above; origin = CGPoint(x: ring.midX - size.width / 2, y: ring.maxY + vgap)
        } else {
            side = .left; origin = CGPoint(x: ring.minX - gap - size.width, y: ring.midY - size.height / 2)
        }
        origin.x = min(max(origin.x, b.minX), b.maxX - size.width)
        origin.y = min(max(origin.y, b.minY), b.maxY - size.height)
        let box = CGRect(origin: origin, size: size)
        let from: CGPoint, to: CGPoint
        switch side {
        case .right:
            from = CGPoint(x: box.minX, y: min(max(ring.midY, box.minY + 8), box.maxY - 8)); to = CGPoint(x: ring.maxX + 4, y: ring.midY)
        case .left:
            from = CGPoint(x: box.maxX, y: min(max(ring.midY, box.minY + 8), box.maxY - 8)); to = CGPoint(x: ring.minX - 4, y: ring.midY)
        case .below:
            from = CGPoint(x: min(max(ring.midX, box.minX + 12), box.maxX - 12), y: box.maxY); to = CGPoint(x: ring.midX, y: ring.minY - 4)
        case .above:
            from = CGPoint(x: min(max(ring.midX, box.minX + 12), box.maxX - 12), y: box.minY); to = CGPoint(x: ring.midX, y: ring.maxY + 4)
        }
        return Layout(ring: ring, callout: box, arrowFrom: from, arrowTo: to, text: t, scroll: scroll)
    }

    /// 滚动那一步的方框：以那个点为中心，150 点见方，挪进屏幕里
    static func scrollRing(around c: CGPoint, in bounds: CGRect) -> CGRect {
        let side: CGFloat = 150
        let b = bounds.insetBy(dx: 12, dy: 12)
        let x = min(max(c.x - side / 2, b.minX), b.maxX - side)
        let y = min(max(c.y - side / 2, b.minY), b.maxY - side)
        return CGRect(x: x, y: y, width: side, height: side)
    }

    /// 方框里的大箭头：先朝右画好，绕方框中心转到要滚的方向
    static func scrollArrow(in ring: CGRect, _ dir: ScrollDirection) -> CGPath {
        let len = min(ring.width, ring.height) * 0.6
        let shaft = len * 0.28, headWidth = len * 0.7, headLength = len * 0.45
        let x0 = -len / 2, x1 = len / 2 - headLength, x2 = len / 2
        let p = CGMutablePath()
        p.addLines(between: [CGPoint(x: x0, y: -shaft / 2), CGPoint(x: x1, y: -shaft / 2), CGPoint(x: x1, y: -headWidth / 2),
                             CGPoint(x: x2, y: 0), CGPoint(x: x1, y: headWidth / 2), CGPoint(x: x1, y: shaft / 2),
                             CGPoint(x: x0, y: shaft / 2)])
        p.closeSubpath()
        var t = CGAffineTransform(translationX: ring.midX, y: ring.midY).rotated(by: dir.angle)
        return p.copy(using: &t) ?? p
    }

    /// 大箭头的样子：紫色、白边、一点影子（屏幕上那一层和 --guide-test 的图一样）
    static func style(arrow a: CAShapeLayer, color: NSColor) {
        a.fillColor = color.withAlphaComponent(0.92).cgColor
        a.strokeColor = NSColor.white.cgColor
        a.lineWidth = 3
        a.lineJoin = .round
        a.shadowColor = NSColor.black.cgColor
        a.shadowOpacity = 0.3
        a.shadowRadius = 3
        a.shadowOffset = CGSize(width: 0, height: -1)
    }

    static func draw(_ l: Layout, color: NSColor, in ctx: CGContext, scrollArrow drawsArrow: Bool = true) {
        // 圈：浅色填充、粗边、光晕
        let ring = CGPath(roundedRect: l.ring, cornerWidth: 10, cornerHeight: 10, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 10, color: color.withAlphaComponent(0.9).cgColor)
        ctx.addPath(ring)
        ctx.setFillColor(color.withAlphaComponent(0.12).cgColor)
        ctx.fillPath()
        ctx.addPath(ring)
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(4)
        ctx.strokePath()
        ctx.restoreGState()

        // 箭头
        let a = l.arrowFrom, b = l.arrowTo
        let angle = atan2(b.y - a.y, b.x - a.x)
        let head: CGFloat = 12
        let path = CGMutablePath()
        path.move(to: a)
        path.addLine(to: b)
        path.move(to: CGPoint(x: b.x - head * cos(angle - .pi / 7), y: b.y - head * sin(angle - .pi / 7)))
        path.addLine(to: b)
        path.addLine(to: CGPoint(x: b.x - head * cos(angle + .pi / 7), y: b.y - head * sin(angle + .pi / 7)))
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -1), blur: 2, color: NSColor.black.withAlphaComponent(0.25).cgColor)
        ctx.addPath(path)
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(3.5)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
        ctx.restoreGState()

        if drawsArrow, let dir = l.scroll {
            let big = scrollArrow(in: l.ring, dir)
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -1), blur: 3, color: NSColor.black.withAlphaComponent(0.3).cgColor)
            ctx.addPath(big)
            ctx.setFillColor(color.withAlphaComponent(0.92).cgColor)
            ctx.fillPath()
            ctx.restoreGState()
            ctx.addPath(big)
            ctx.setStrokeColor(NSColor.white.cgColor)
            ctx.setLineWidth(3)
            ctx.setLineJoin(.round)
            ctx.strokePath()
        }

        drawCallout(l.text, in: l.callout, color: color, ctx: ctx)
    }

    /// 圈旁边那句话：紫底白字
    static func drawCallout(_ text: NSAttributedString, in box: CGRect, color: NSColor, ctx: CGContext) {
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -2), blur: 6, color: NSColor.black.withAlphaComponent(0.3).cgColor)
        ctx.addPath(CGPath(roundedRect: box, cornerWidth: 10, cornerHeight: 10, transform: nil))
        ctx.setFillColor(color.cgColor)
        ctx.fillPath()
        ctx.restoreGState()
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        text.draw(in: box.insetBy(dx: 12, dy: 8))
        NSGraphicsContext.restoreGraphicsState()
    }

    /// 鼠标箭头（只画在 --guide-test 的图里；真屏幕上是系统自己的光标）
    static func drawPointer(in ctx: CGContext, tip: CGPoint) {
        let shape: [(CGFloat, CGFloat)] = [(0, 0), (0, -17), (4, -13), (7, -20), (9.5, -19), (6.5, -12.5), (12, -12.5)]
        let p = CGMutablePath()
        p.addLines(between: shape.map { CGPoint(x: tip.x + $0.0, y: tip.y + $0.1) })
        p.closeSubpath()
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -1), blur: 2, color: NSColor.black.withAlphaComponent(0.3).cgColor)
        ctx.addPath(p)
        ctx.setFillColor(NSColor.black.cgColor)
        ctx.fillPath()
        ctx.restoreGState()
        ctx.addPath(p)
        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(1.2)
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }
}
