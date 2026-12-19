import AppKit

// MARK: - 画画（0.12.0）：「帮我画一只鸭子」
//
// 桌面上铺一张画纸，AI 一行写一笔（SVG 的路径），写完一行小飞就拿着笔画一笔，不等它全写完。画完存到桌面（PNG）。
// 画纸是向导自己的窗口，不碰你别的画图软件。画完接着说「加一顶帽子」「换成蓝色」「擦掉太阳」就在这张上改。

struct DrawShape {
    var n: Int
    var path: CGPath            // 画纸的坐标：1000 × 750，左上角是原点
    var stroke: NSColor?
    var fill: NSColor?
    var width: CGFloat
    var line: String            // AI 写的那一行：接着改的时候给它看
}

enum DrawLine {
    case title(String, String)
    case shape(DrawShape)
    case remove(Int)
    case clear
    /// 这句话不是要画画
    case other
    /// 要收起画板
    case close
    case done(String)

    static func parse(_ line: String) -> DrawLine? {
        let s = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.hasPrefix("{"), let o = (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any] else { return nil }
        func num(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue ?? (v as? String).flatMap(Double.init) }
        if o["other"] != nil { return .other }
        if o["close"] != nil { return .close }
        if o["clear"] != nil { return .clear }
        if let t = o["title"] as? String { return .title(t, o["say"] as? String ?? "") }
        if let d = o["done"] as? String { return .done(d) }
        if let r = num(o["remove"]) { return .remove(Int(r)) }
        let path: CGPath
        if let d = o["d"] as? String, let p = SVGPath.parse(d) { path = p }
        else if let c = (o["circle"] as? [Any])?.compactMap(num), c.count == 3, c[2] > 0 {
            path = CGPath(ellipseIn: CGRect(x: c[0] - c[2], y: c[1] - c[2], width: 2 * c[2], height: 2 * c[2]), transform: nil)
        } else if let e = (o["ellipse"] as? [Any])?.compactMap(num), e.count == 4, e[2] > 0, e[3] > 0 {
            path = CGPath(ellipseIn: CGRect(x: e[0] - e[2], y: e[1] - e[3], width: 2 * e[2], height: 2 * e[3]), transform: nil)
        } else { return nil }
        let stroke = color(o["stroke"] as? String), fill = color(o["fill"] as? String)
        guard stroke != nil || fill != nil else { return nil }
        return .shape(DrawShape(n: Int(num(o["n"]) ?? 0), path: path, stroke: stroke, fill: fill,
                                width: CGFloat(min(60, max(1, num(o["width"]) ?? 5))), line: s))
    }

    static func color(_ s: String?) -> NSColor? {
        guard var h = s?.trimmingCharacters(in: .whitespaces), h.hasPrefix("#") else { return nil }
        h.removeFirst()
        if h.count == 3 { h = h.map { "\($0)\($0)" }.joined() }
        guard h.count == 6 || h.count == 8, let v = UInt64(h, radix: 16) else { return nil }
        let rgb = h.count == 8 ? v >> 8 : v
        return NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255, blue: CGFloat(rgb & 255) / 255,
                       alpha: h.count == 8 ? CGFloat(v & 255) / 255 : 1)
    }
}

/// SVG 路径（M L H V C S Q T A Z，大小写都认）→ CGPath
enum SVGPath {
    static func parse(_ d: String) -> CGPath? {
        let u = Array(d.unicodeScalars)
        var i = 0
        func skip() { while i < u.count, u[i] == " " || u[i] == "," || u[i] == "\n" || u[i] == "\t" { i += 1 } }
        func number() -> CGFloat? {
            skip()
            let start = i
            var dot = false, digits = false
            if i < u.count, u[i] == "-" || u[i] == "+" { i += 1 }
            while i < u.count {
                if ("0"..."9").contains(u[i]) { digits = true } else if u[i] == "." && !dot { dot = true } else { break }
                i += 1
            }
            guard digits else { i = start; return nil }
            if i < u.count, u[i] == "e" || u[i] == "E" {
                let e = i
                i += 1
                if i < u.count, u[i] == "-" || u[i] == "+" { i += 1 }
                let from = i
                while i < u.count, ("0"..."9").contains(u[i]) { i += 1 }
                if from == i { i = e }
            }
            return Double(String(String.UnicodeScalarView(u[start..<i]))).map { CGFloat($0) }
        }
        /// 圆弧的两个开关：可以连着写（「01」）
        func flag() -> Bool? {
            skip()
            guard i < u.count, u[i] == "0" || u[i] == "1" else { return nil }
            i += 1
            return u[i - 1] == "1"
        }
        let p = CGMutablePath()
        var at = CGPoint.zero, start = CGPoint.zero
        var lastC: CGPoint?, lastQ: CGPoint?
        var cmd: Unicode.Scalar = "M"
        while true {
            skip()
            guard i < u.count else { break }
            if CharacterSet.letters.contains(u[i]) { cmd = u[i]; i += 1 } else if p.isEmpty && cmd != "M" && cmd != "m" { return nil }
            let rel = CharacterSet.lowercaseLetters.contains(cmd)
            func point() -> CGPoint? {
                guard let x = number(), let y = number() else { return nil }
                return rel ? CGPoint(x: at.x + x, y: at.y + y) : CGPoint(x: x, y: y)
            }
            let c = Character(cmd).uppercased()
            if p.isEmpty && c != "M" { return nil }
            var keepC = false, keepQ = false
            switch c {
            case "M":
                guard let q = point() else { return nil }
                p.move(to: q); at = q; start = q
                cmd = rel ? "l" : "L"      // 后面接着的数字当成连线
            case "L":
                guard let q = point() else { return nil }
                p.addLine(to: q); at = q
            case "H":
                guard let x = number() else { return nil }
                at = CGPoint(x: rel ? at.x + x : x, y: at.y); p.addLine(to: at)
            case "V":
                guard let y = number() else { return nil }
                at = CGPoint(x: at.x, y: rel ? at.y + y : y); p.addLine(to: at)
            case "C":
                guard let a = point(), let b = point(), let q = point() else { return nil }
                p.addCurve(to: q, control1: a, control2: b); at = q; lastC = b; keepC = true
            case "S":
                guard let b = point(), let q = point() else { return nil }
                let a = lastC.map { CGPoint(x: 2 * at.x - $0.x, y: 2 * at.y - $0.y) } ?? at
                p.addCurve(to: q, control1: a, control2: b); at = q; lastC = b; keepC = true
            case "Q":
                guard let a = point(), let q = point() else { return nil }
                p.addQuadCurve(to: q, control: a); at = q; lastQ = a; keepQ = true
            case "T":
                guard let q = point() else { return nil }
                let a = lastQ.map { CGPoint(x: 2 * at.x - $0.x, y: 2 * at.y - $0.y) } ?? at
                p.addQuadCurve(to: q, control: a); at = q; lastQ = a; keepQ = true
            case "A":
                guard let rx = number(), let ry = number(), let turn = number(), let large = flag(), let sweep = flag(), let q = point() else { return nil }
                arc(p, from: at, to: q, rx: abs(rx), ry: abs(ry), turn: turn * .pi / 180, large: large, sweep: sweep); at = q
            case "Z":
                p.closeSubpath(); at = start
                skip()
                if i < u.count, !CharacterSet.letters.contains(u[i]) { return nil }
            default: return nil
            }
            if !keepC { lastC = nil }
            if !keepQ { lastQ = nil }
        }
        let b = p.boundingBoxOfPath
        guard !p.isEmpty, !b.isNull, b.width.isFinite, b.height.isFinite, max(b.width, b.height) > 0.5 else { return nil }
        return p
    }

    private static func arc(_ p: CGMutablePath, from a: CGPoint, to b: CGPoint, rx rx0: CGFloat, ry ry0: CGFloat, turn: CGFloat, large: Bool, sweep: Bool) {
        guard rx0 > 0, ry0 > 0, a != b else { p.addLine(to: b); return }
        let dx = (a.x - b.x) / 2, dy = (a.y - b.y) / 2
        let x1 = cos(turn) * dx + sin(turn) * dy, y1 = -sin(turn) * dx + cos(turn) * dy
        let grow = max(1, sqrt(x1 * x1 / (rx0 * rx0) + y1 * y1 / (ry0 * ry0)))
        let rx = rx0 * grow, ry = ry0 * grow
        let top = max(0, rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1)
        let k = sqrt(top / (rx * rx * y1 * y1 + ry * ry * x1 * x1)) * (large == sweep ? -1 : 1)
        let cx1 = k * rx * y1 / ry, cy1 = -k * ry * x1 / rx
        let c = CGPoint(x: cos(turn) * cx1 - sin(turn) * cy1 + (a.x + b.x) / 2, y: sin(turn) * cx1 + cos(turn) * cy1 + (a.y + b.y) / 2)
        let t1 = atan2((y1 - cy1) / ry, (x1 - cx1) / rx)
        var d = atan2((-y1 - cy1) / ry, (-x1 - cx1) / rx) - t1
        if sweep && d < 0 { d += 2 * .pi } else if !sweep && d > 0 { d -= 2 * .pi }
        let m = CGAffineTransform(translationX: c.x, y: c.y).rotated(by: turn).scaledBy(x: rx, y: ry)
        p.addRelativeArc(center: .zero, radius: 1, startAngle: t1, delta: d, transform: m)
    }
}

extension CGPath {
    /// 沿着线走的点：笔尖跟着它（曲线拆成小段）
    func walk(_ count: Int) -> [CGPoint] {
        var pts: [CGPoint] = [], at = CGPoint.zero, start = CGPoint.zero
        func add(_ n: Int, _ f: (CGFloat) -> CGPoint) { for k in 1...n { pts.append(f(CGFloat(k) / CGFloat(n))) } }
        applyWithBlock { e in
            let p = e.pointee.points
            let a = at
            switch e.pointee.type {
            case .moveToPoint: at = p[0]; start = at; pts.append(at)
            case .addLineToPoint: let b = p[0]; add(8) { CGPoint(x: a.x + (b.x - a.x) * $0, y: a.y + (b.y - a.y) * $0) }; at = b
            case .addQuadCurveToPoint:
                let c = p[0], b = p[1]
                add(12) { t in let u = 1 - t; return CGPoint(x: u * u * a.x + 2 * u * t * c.x + t * t * b.x, y: u * u * a.y + 2 * u * t * c.y + t * t * b.y) }
                at = b
            case .addCurveToPoint:
                let c = p[0], d = p[1], b = p[2]
                add(16) { t in
                    let u = 1 - t
                    return CGPoint(x: u * u * u * a.x + 3 * u * u * t * c.x + 3 * u * t * t * d.x + t * t * t * b.x,
                                   y: u * u * u * a.y + 3 * u * u * t * c.y + 3 * u * t * t * d.y + t * t * t * b.y)
                }
                at = b
            case .closeSubpath: let b = start; add(6) { CGPoint(x: a.x + (b.x - a.x) * $0, y: a.y + (b.y - a.y) * $0) }; at = b
            @unknown default: break
            }
        }
        // 按长度均匀取 count 个点：笔走得匀
        guard pts.count > 1 else { return pts }
        var sum: [CGFloat] = [0]
        for k in 1..<pts.count { sum.append(sum[k - 1] + hypot(pts[k].x - pts[k - 1].x, pts[k].y - pts[k - 1].y)) }
        guard let total = sum.last, total > 0 else { return pts }
        var out: [CGPoint] = [], k = 1
        for n in 0...count {
            let want = total * CGFloat(n) / CGFloat(count)
            while k < sum.count - 1 && sum[k] < want { k += 1 }
            let span = sum[k] - sum[k - 1], f = span > 0 ? (want - sum[k - 1]) / span : 0
            out.append(CGPoint(x: pts[k - 1].x + (pts[k].x - pts[k - 1].x) * f, y: pts[k - 1].y + (pts[k].y - pts[k - 1].y) * f))
        }
        return out
    }
    var roughLength: CGFloat {
        let p = walk(40)
        guard p.count > 1 else { return 0 }
        var length: CGFloat = 0
        for i in 1..<p.count {
            let dx: CGFloat = p[i].x - p[i - 1].x
            let dy: CGFloat = p[i].y - p[i - 1].y
            length += hypot(dx, dy)
        }
        return length
    }
}

/// 桌面上的那张画纸
final class DrawBoard: NSPanel {
    static let shared = DrawBoard()
    static let paper = CGSize(width: 1000, height: 750)

    private(set) var shapes: [DrawShape] = []
    private let paperLayer = CALayer()
    private let canvas = NSView()
    private let label = NSTextField(labelWithString: "")
    private let closeButton = NSButton()
    private var scale: CGFloat = 0.72
    private static let bar: CGFloat = 34
    /// 这张画存在哪（接着改的时候还存这一份）
    var file: URL?
    var name = "" { didSet { label.stringValue = name } }
    var onClosed: (() -> Void)?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 720, height: 574), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.white.cgColor
        root.layer?.cornerRadius = 16
        root.layer?.masksToBounds = true
        root.layer?.borderWidth = 1
        root.layer?.borderColor = NSColor(white: 0, alpha: 0.12).cgColor
        contentView = root
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.textColor = NSColor(white: 0.25, alpha: 1)
        label.alignment = .center
        closeButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: String(localized: "收起画纸"))
        closeButton.isBordered = false
        closeButton.contentTintColor = NSColor(white: 0.72, alpha: 1)
        closeButton.target = self
        closeButton.action = #selector(closeTapped)
        closeButton.toolTip = String(localized: "收起画纸（画已经存在桌面上）")
        canvas.wantsLayer = true
        paperLayer.isGeometryFlipped = true
        paperLayer.anchorPoint = .zero
        paperLayer.bounds = CGRect(origin: .zero, size: Self.paper)
        canvas.layer?.addSublayer(paperLayer)
        root.addSubview(canvas)
        root.addSubview(label)
        root.addSubview(closeButton)
    }
    override var canBecomeKey: Bool { false }

    var isOpen: Bool { isVisible && !shapes.isEmpty }

    /// 铺开一张画纸：屏幕正中偏上，占到屏幕六成
    func open(on screen: NSScreen) {
        guard !isVisible else { return }
        let v = screen.visibleFrame
        let w = min(900, v.width * 0.6, (v.height * 0.72 - Self.bar) / 0.75).rounded()
        scale = w / Self.paper.width
        let size = NSSize(width: w, height: (w * 0.75).rounded() + Self.bar)
        setFrame(NSRect(x: (v.midX - w / 2).rounded(), y: (v.midY - size.height / 2 + v.height * 0.04).rounded(), width: size.width, height: size.height), display: true)
        canvas.frame = NSRect(x: 0, y: 0, width: w, height: size.height - Self.bar)
        label.frame = NSRect(x: 40, y: size.height - 26, width: w - 80, height: 18)
        closeButton.frame = NSRect(x: 10, y: size.height - 27, width: 20, height: 20)
        paperLayer.position = .zero
        paperLayer.setAffineTransform(CGAffineTransform(scaleX: scale, y: scale))
        alphaValue = 0
        orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.25; animator().alphaValue = 1 }
    }

    /// 向导结束了：画已经存好，画纸收起来
    func putAway() { if isVisible { orderOut(nil); clear() } }

    @objc private func closeTapped() { orderOut(nil); clear(); onClosed?() }

    func clear() {
        shapes = []
        file = nil
        name = ""
        paperLayer.sublayers?.forEach { $0.removeFromSuperlayer() }
    }

    /// 画纸上的一点在屏幕上哪里
    func onScreen(_ p: CGPoint) -> NSPoint {
        NSPoint(x: frame.minX + p.x * scale, y: frame.minY + (Self.paper.height - p.y) * scale)
    }

    func remove(_ n: Int) {
        shapes.removeAll { $0.n == n }
        paperLayer.sublayers?.filter { $0.name == "\(n)" }.forEach { $0.removeFromSuperlayer() }
    }

    /// 画一笔：线一点点长出来，笔尖跟着走；封口的再把颜色涂上
    @MainActor func draw(_ s: DrawShape, pen: @escaping (NSPoint) -> Void) async {
        let holder = CALayer()
        holder.name = "\(s.n)"
        holder.frame = paperLayer.bounds
        // 同一个编号的：换掉原来那一笔，还放在原来那一层
        var at: UInt32?
        if let old = paperLayer.sublayers?.firstIndex(where: { $0.name == "\(s.n)" }), let k = shapes.firstIndex(where: { $0.n == s.n }) {
            paperLayer.sublayers?[old].removeFromSuperlayer()
            at = UInt32(old)
            shapes[k] = s
        } else { shapes.append(s) }
        if let at { paperLayer.insertSublayer(holder, at: at) } else { paperLayer.addSublayer(holder) }
        let seconds = min(0.75, max(0.16, Double(s.path.roughLength) / 2200))
        let line = CAShapeLayer()
        line.path = s.path
        line.fillColor = nil
        line.strokeColor = (s.stroke ?? s.fill)?.cgColor
        line.lineWidth = s.stroke == nil ? 3 : s.width
        line.lineCap = .round
        line.lineJoin = .round
        line.contentsScale = 2 * max(1, scale)
        let paint = CAShapeLayer()
        paint.path = s.path
        paint.fillColor = s.fill?.cgColor
        paint.strokeColor = nil
        paint.opacity = 0
        paint.contentsScale = line.contentsScale
        holder.addSublayer(paint)
        holder.addSublayer(line)
        let grow = CABasicAnimation(keyPath: "strokeEnd")
        grow.fromValue = 0
        grow.toValue = 1
        grow.duration = seconds
        line.add(grow, forKey: "grow")
        let steps = max(8, Int(seconds * 60))
        let way = s.path.walk(steps)
        let t0 = Date()
        while !Task.isCancelled {
            let k = Date().timeIntervalSince(t0) / seconds
            if k >= 1 { break }
            pen(onScreen(way[min(way.count - 1, Int(k * Double(way.count)))]))
            try? await Task.sleep(nanoseconds: 16_000_000)
        }
        if s.fill != nil {
            let show = CABasicAnimation(keyPath: "opacity")
            show.fromValue = 0
            show.toValue = 1
            show.duration = 0.18
            paint.add(show, forKey: "show")
        }
        paint.opacity = 1
        if s.stroke == nil { line.isHidden = true }
    }

    /// 整张画（PNG 用 2 倍大，给 AI 看的小一点）
    static func image(_ shapes: [DrawShape], scale k: CGFloat) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: Int(paper.width * k), height: Int(paper.height * k), bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(.white)
        ctx.fill(CGRect(x: 0, y: 0, width: paper.width * k, height: paper.height * k))
        ctx.translateBy(x: 0, y: paper.height * k)
        ctx.scaleBy(x: k, y: -k)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        for s in shapes {
            if let f = s.fill { ctx.addPath(s.path); ctx.setFillColor(f.cgColor); ctx.fillPath() }
            if let c = s.stroke { ctx.addPath(s.path); ctx.setStrokeColor(c.cgColor); ctx.setLineWidth(s.width); ctx.strokePath() }
        }
        return ctx.makeImage()
    }

    /// 存到桌面：「鸭子.png」，有同名的就叫「鸭子 2.png」；接着改的还存同一份。第一次会弹系统的提示问能不能放到桌面
    @MainActor func save() async -> URL? {
        guard let image = Self.image(shapes, scale: 2) else { return nil }
        let name = self.name, old = file
        let url: URL? = await Task.detached {
            guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return nil }
            if let old, FileManager.default.fileExists(atPath: old.path), (try? png.write(to: old)) != nil { return old }
            var base = name.components(separatedBy: CharacterSet(charactersIn: "/:\\\n")).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            base = base.isEmpty || base.hasPrefix(".") ? String(localized: "我的画") : String(base.prefix(40))
            let dirs = [FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first, FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first]
            for dir in dirs.compactMap({ $0 }) {
                for k in 1...99 {
                    let to = dir.appendingPathComponent(k == 1 ? "\(base).png" : "\(base) \(k).png")
                    if FileManager.default.fileExists(atPath: to.path) { continue }
                    do { try png.write(to: to, options: .withoutOverwriting); return to } catch { break }
                }
            }
            return nil
        }.value
        file = url
        return url
    }
}

/// 一次画画：问 AI、一笔一笔画、插话接着改、喊停
final class Drawing {
    static let system = """
    You draw pictures for the user, stroke by stroke, like a warm children's-book illustrator. The paper is 1000 wide and 750 high, (0,0) is the top left corner, white.
    Output only JSON objects, ONE PER LINE, no other text. Each line is drawn the moment it arrives, later lines on top of earlier ones.
    First line: {"title":"<short name of the picture>","say":"<one short spoken sentence in the user's language: what you will draw>"}
    Then one line per shape: {"n":1,"d":"M100 200 C … Z","stroke":"#3A2E2A","width":6,"fill":"#FFD34D"}
    n = its number, counting up from 1. d = an SVG path with absolute M L C Q Z. Or instead of d: "circle":[cx,cy,r] or "ellipse":[cx,cy,rx,ry].
    stroke and fill are #RRGGBB; leave out fill for a line only, leave out stroke for a colour patch without an outline.
    Last line: {"done":"<one short spoken sentence in the user's language: what you drew>"}
    Draw well: first plan the proportions silently. The subject must be recognisable at once, big (about 60-70% of the paper) and centred, seen from its most typical side, \
    with smooth closed curves (C), parts that touch or overlap their neighbours with no gaps, the right number of legs, eyes, wings. Back parts first (ground or background, \
    far limbs, tail), then the body, then the head, then face and details, last small highlights. One outline colour, 2-4 harmonious colours. 14 to 26 shapes; a simple background of 1-3 shapes only if it helps.
    When there is already a picture, the user wants it changed: keep everything else as it is. Write a shape with the same n to replace that shape in place, a new n to add one on top, \
    {"remove":7} to take one away, {"clear":true} to start a new picture. Begin with the title line as usual (the name of the whole picture).
    If they want the paper itself closed, put away or out of the way, or want to see what is under it, output only {"close":true} (closing the paper is not changing the picture).
    If the words are clearly not about drawing a picture or about this picture, output only {"other":true}.
    The words come from speech recognition: read past wrong characters that sound alike.
    """

    /// 这句话是要画一张画（不是「画面」「动画」「计划」「流程图」，也不是在别的设计软件里画）
    static func wanted(_ q: String) -> Bool {
        if q.range(of: #"流程图|图表|图纸|幻灯片|思维导图|架构图|photoshop|illustrator|figma|canva|sketch ?up|ppt|excel|word|keynote|numbers|\bchart\b|diagram"#, options: [.regularExpression, .caseInsensitive]) != nil { return false }
        return q.range(of: #"(?<![计规漫动油绘字版])画(画|一|个|只|张|幅|条|朵|辆|座|出|头|匹|棵|点|些|上|下|了?(几|两|三))|简笔画|涂鸦|帮我画|给我画|を描いて|を描く|絵を|(?<!\w)(draw|sketch|doodle|paint)( me)? (a|an|some|my|the|two|three)\b|그려"#,
                       options: [.regularExpression, .caseInsensitive]) != nil
            && q.range(of: #"画(面|中画|质|册|廊|展)"#, options: .regularExpression) == nil
    }

    /// 画板铺着时说「关掉最上面这个画板」「收起来」「让我看下面的机票」：是要收起画板，不是改画。
    /// 回来后面还要做的事（「关掉画板，然后查明天的天气」→「查明天的天气」）；nil：不是要收起画板
    static func closes(_ q: String) -> String? {
        func has(_ p: String, _ t: String) -> Bool { t.range(of: p, options: [.regularExpression, .caseInsensitive]) != nil }
        let verb = #"关掉|关闭|关上|关了|关一下|收起|收掉|收走|收了|撤掉|撤走|退出|隐藏|移开|挪开|拿开|拿走|让开|最小化|\b(close|hide|dismiss|put away|get rid of)\b|閉じ|しまって|どけて|隠して|닫아|치워"#
        let thing = #"画[板布纸框面]|画图|图画|这[个张幅]?画|[最在]?[上顶前]面?[一这那]?(一|个|层)+|窗口|页面|\b(board|paper|canvas|drawing|picture|window)\b|絵|キャンバス|ウィンドウ|그림|창"#
        let under = #"(看|显示|露出|回到|切到|切换到)[^，。]{0,6}(下面|下一层|底下|后面|下层|背后)"#
        let core = TalkWords.core(q)
        guard !has(#"别关|不要关|不用关|don'?t close"#, q) else { return nil }
        guard has(verb, q) && (has(thing, q) || core.count <= 6) || has(under, q) && !has(#"画一|加一|添"#, q) else { return nil }
        // 后面接着的事：「显示下面那个」收起来就看见了，不算
        guard let cut = q.range(of: #"(然后|接着|再|顺便|并且|\bthen\b|\band then\b|それから|그리고)"#, options: [.regularExpression, .caseInsensitive]) else { return "" }
        let rest = String(q[cut.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: "，。, ."))
        return rest.count < 3 || has(verb, rest) || has(#"显示|看|露出|回到|切到|show|see"#, rest) && !has(#"查|搜|打开|填|改|写|发|买|订|search|open|find"#, rest) ? "" : rest
    }

    let board = DrawBoard.shared
    private var words: [String]
    private var reader: Task<Void, Never>?
    private var painter: Task<Void, Never>?
    private var queue: [DrawLine] = []
    private var reading = false
    private var held = false
    private var summary = ""
    private var drew = 0
    private let buddy: CursorBuddy
    /// 说一句、做完了（存在哪；nil 是没画成）、这不是要画画
    var onSay: ((String) -> Void)?
    var onDone: ((String, URL?) -> Void)?
    var onOther: (() -> Void)?
    /// 是要收起画板
    var onClose: (() -> Void)?
    /// 测试用：假的几行
    static var fakeLines: [String]?

    init(_ words: String, buddy: CursorBuddy) {
        self.words = [words]
        self.buddy = buddy
    }

    func start(on screen: NSScreen) {
        read()
        painter = Task { @MainActor [weak self] in await self?.paint(on: screen) }
    }
    func pause() { held = true; buddy.pen = nil }
    func goOn() { held = false }
    /// 画的时候你又说了话：这一轮写完接着按新的改
    func add(_ t: String) { held = false; words.append(t) }
    func stop() {
        reader?.cancel()
        painter?.cancel()
        buddy.pen = nil
        buddy.state = .idle
    }

    private func read() {
        reading = true
        let said = words.joined(separator: "\n")
        words = []
        let old = board.shapes
        var user = "The user says: \(said)"
        user += old.isEmpty ? "\nThe paper is empty." : "\nOn the paper now (picture \"\(board.name)\", also in the image):\n" + old.map(\.line).joined(separator: "\n")
        guideLog.notice("drawing: asking AI, \(old.count) shapes on the paper")
        let t0 = Date()
        reader = Task { @MainActor [weak self] in
            for round in 0..<2 {
                var got = 0
                do {
                    guard let self else { return }
                    let stream: AsyncThrowingStream<String, Error>
                    if let fake = Self.fakeLines { stream = AsyncThrowingStream { k in fake.forEach { k.yield($0) }; k.finish() } } else {
                        guard let img = DrawBoard.image(old, scale: 0.5), let jpeg = NSBitmapImageRep(cgImage: img).representation(using: .jpeg, properties: [.compressionFactor: 0.6]) else { break }
                        stream = HostAI.lines(system: Self.system, user: user, image: jpeg, model: UserDefaults.standard.string(forKey: "liveModel") ?? "",
                                              imageSize: CGSize(width: 500, height: 375), items: old.count)
                    }
                    for try await l in stream {
                        guard let o = DrawLine.parse(l) else { continue }
                        got += 1
                        if got == 1 { guideLog.notice("drawing: first line after \(Date().timeIntervalSince(t0), format: .fixed(precision: 1)) s") }
                        self.queue.append(o)
                    }
                } catch {
                    guideLog.error("drawing: \(error.localizedDescription, privacy: .public)")
                }
                // 一笔都没来：再问一次；画到一半断了：有多少算多少
                if got > 0 || Task.isCancelled || round == 1 { break }
            }
            guideLog.notice("drawing: all lines after \(Date().timeIntervalSince(t0), format: .fixed(precision: 1)) s")
            if !Task.isCancelled { self?.reading = false }
        }
    }

    @MainActor private func paint(on screen: NSScreen) async {
        buddy.state = .thinking
        while !Task.isCancelled {
            if held || queue.isEmpty {
                if !held && !reading {
                    if words.isEmpty { break }
                    read()
                }
                try? await Task.sleep(nanoseconds: 40_000_000)
                continue
            }
            switch queue.removeFirst() {
            case .other:
                if drew == 0 { stop(); onOther?(); return }
            case .close:
                if drew == 0 { stop(); onClose?(); return }
            case .title(let t, let say):
                board.open(on: screen)
                board.name = t
                if !say.isEmpty { onSay?(say) }
            case .clear: board.clear()
            case .remove(let n): board.remove(n); drew += 1
            case .shape(let s):
                board.open(on: screen)
                buddy.state = .idle
                if buddy.pen == nil, let p = s.path.walk(8).first { await buddy.fly(to: board.onScreen(p), tap: false) }
                await board.draw(s) { [weak self] p in self?.buddy.pen = p }
                drew += 1
            case .done(let s): summary = s
            }
        }
        guard !Task.isCancelled else { return }
        buddy.pen = nil
        buddy.state = .idle
        guard drew > 0, !board.shapes.isEmpty else { onDone?("", nil); return }
        onDone?(summary, await board.save())
    }
}
