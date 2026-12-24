import AppKit
import CoreMedia
import CoreVideo
import ScreenCaptureKit

// MARK: - 盯着画面马上反应（0.19.23）：会动的东西，AI 只在开头定一次规则，之后这台 Mac 自己一帧一帧看、自己按
//
// 看一眼、问一次 AI 要 2–4 秒，飞过去的东西等不了那么久。所以 AI 只说：盯哪个颜色、看什么（环的缺口朝哪边 / 出来就点它）、
// 按哪几个键；这里每秒看约 60 帧，看准了就按，几十毫秒一次，不问 AI、不花额度。画面只在内存里看，不存、不传。
// 只送键、点击给这一个窗口；不认识的键不按，付款、删除、发送这类按钮不点。

struct ReflexRule: Equatable {
    enum See: String {
        case gap      // 一个有缺口的环：缺口朝上、右、下、左，按对应的键
        case touch    // 这个颜色的东西一出来（或者在动）就点它
    }
    var see: See
    /// 盯哪几种颜色（最多 6 种，大概就行）。带缺口的环可以不给：自己找（见 ReflexScout）
    var colors: [UInt32]
    /// 上、右、下、左各按哪个键
    var keys: [String] = ["Up", "Right", "Down", "Left"]
    /// 先按哪个控件开始（单子里的编号；没有是 -1）
    var start = -1
    /// 最多盯几秒
    var most: Double = 90

    static let word = "typefly-watch"
    /// 只认方向键、字母、数字、空格：别的（回车、⌘ 组合）不在这里按
    static func keyOK(_ k: String) -> Bool {
        ["up", "right", "down", "left", "space"].contains(k.lowercased()) || (k.count == 1 && k.first!.isASCII && (k.first!.isLetter || k.first!.isNumber))
    }

    init?(see: String, color: String, keys: String = "", start: Int = -1, most: Double = 90) {
        guard let s = See(rawValue: see.lowercased()) else { return nil }
        let hex = color.split(whereSeparator: { ", +;".contains($0) }).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "#")) }
        let cs = hex.compactMap { $0.count == 6 ? UInt32($0, radix: 16) : nil }
        if s == .gap && (hex.isEmpty || hex == ["any"]) { colors = [] } else {
            guard !cs.isEmpty, cs.count == hex.count, cs.count <= 6 else { return nil }
            colors = cs
        }
        self.see = s
        let ks = keys.split(whereSeparator: { ", ".contains($0) }).map(String.init)
        if !ks.isEmpty {
            guard ks.count == 4, ks.allSatisfy(Self.keyOK) else { return nil }
            self.keys = ks
        }
        self.start = start
        self.most = min(180, max(3, most))
    }

    /// 走命令那条路（和 wait 一样）：写成一行，跑的时候再读回来
    var line: String { "\(Self.word) \(see.rawValue) \(colors.isEmpty ? "any" : colors.map { String(format: "%06x", $0) }.joined(separator: "+")) \(keys.joined(separator: ",")) \(start) \(Int(most))" }
    init?(line: String) {
        let p = line.split(separator: " ").map(String.init)
        guard p.count == 6, p[0] == Self.word, let start = Int(p[4]), let most = Double(p[5]) else { return nil }
        self.init(see: p[1], color: p[2], keys: p[3], start: start, most: most)
    }
}

/// 一帧里连成一片的、颜色对得上的一块（坐标是窗口里的点）
struct ReflexBlob {
    var runs: [(y: Int32, a: Int32, b: Int32)] = []
    var count = 0
    var x0 = Int32.max, x1 = Int32.min, y0 = Int32.max, y1 = Int32.min
    var center: CGPoint { CGPoint(x: CGFloat(x0 + x1 + 1) / 2, y: CGFloat(y0 + y1 + 1) / 2) }
    var width: Int { Int(x1 - x0) + 1 }
    var height: Int { Int(y1 - y0) + 1 }

    /// 当成一个有缺口的环：缺口朝哪边（0 右、90 下、180 左、270 上）；不像环的是 nil
    struct Gap { var angle: Double, wide: Double, other: Double, center: CGPoint, radius: Double }
    func gap() -> Gap? {
        guard count >= 40, width >= 10, height >= 10, Double(width) / Double(height) < 1.45, Double(height) / Double(width) < 1.45 else { return nil }
        // 拿所有的点配一个圆（最小二乘）
        let mx = Double(x0 + x1) / 2, my = Double(y0 + y1) / 2
        var sx = 0.0, sy = 0.0, sxx = 0.0, syy = 0.0, sxy = 0.0, sxz = 0.0, syz = 0.0, sz = 0.0
        for r in runs {
            let y = Double(r.y) - my
            for xi in r.a...r.b {
                let x = Double(xi) - mx, z = x * x + y * y
                sx += x; sy += y; sxx += x * x; syy += y * y; sxy += x * y; sxz += x * z; syz += y * z; sz += z
            }
        }
        let n = Double(count)
        let a = sxx - sx * sx / n, b = sxy - sx * sy / n, d = syy - sy * sy / n
        let e = (sxz - sx * sz / n) / 2, f = (syz - sy * sz / n) / 2
        let det = a * d - b * b
        guard abs(det) > 1e-6 else { return nil }
        let cx = (e * d - b * f) / det, cy = (a * f - b * e) / det
        var bins = [Int](repeating: 0, count: 72)
        var sr = 0.0, srr = 0.0
        for r in runs {
            let y = Double(r.y) - my - cy
            for xi in r.a...r.b {
                let x = Double(xi) - mx - cx, q = (x * x + y * y).squareRoot()
                sr += q; srr += q * q
                var t = atan2(y, x) * 180 / .pi
                if t < 0 { t += 360 }
                bins[min(71, Int(t / 5))] += 1
            }
        }
        let mean = sr / n, spread = max(0, srr / n - mean * mean).squareRoot()
        // 实心的一块、别的形状：半径散得很开
        guard mean > 4, spread / mean < 0.24 else { return nil }
        let few = max(1, Int(n / 72 * 0.2))
        var best = (len: 0, start: 0), len = 0
        for i in 0..<144 {
            if bins[i % 72] <= few { len += 1; if len > best.len && len <= 72 { best = (len, i - len + 1) } } else { len = 0 }
        }
        let wide = Double(best.len) * 5
        guard (15...165).contains(wide) else { return nil }
        // 除了缺口，别处还空着多少：被边、别的东西挡住了一块的，会有第二处
        var other = 0
        len = 0
        for k in best.len..<72 {
            if bins[(best.start + k) % 72] <= few { len += 1; other = max(other, len) } else { len = 0 }
        }
        let mid = (Double(best.start) * 5 + wide / 2).truncatingRemainder(dividingBy: 360)
        return Gap(angle: mid, wide: wide, other: Double(other) * 5, center: CGPoint(x: mx + cx, y: my + cy), radius: mean)
    }
}

/// 找颜色对得上的一块块（每帧约 1 毫秒）
struct ReflexSight {
    private var table = [Bool](repeating: false, count: 32 * 32 * 32)

    init(_ colors: [UInt32]) { for c in colors { add(c) } }

    private mutating func add(_ color: UInt32) {
        func hsv(_ r: Double, _ g: Double, _ b: Double) -> (h: Double, s: Double, v: Double) {
            let hi = max(r, g, b), lo = min(r, g, b), d = hi - lo
            var h = 0.0
            if d > 0 {
                if hi == r { h = (g - b) / d } else if hi == g { h = 2 + (b - r) / d } else { h = 4 + (r - g) / d }
                h = (h * 60 + 360).truncatingRemainder(dividingBy: 360)
            }
            return (h, hi > 0 ? d / hi : 0, hi)
        }
        let tr = Double(color >> 16 & 255) / 255, tg = Double(color >> 8 & 255) / 255, tb = Double(color & 255) / 255
        let want = hsv(tr, tg, tb)
        for i in 0..<table.count {
            let r = (Double(i >> 10) + 0.5) / 32, g = (Double(i >> 5 & 31) + 0.5) / 32, b = (Double(i & 31) + 0.5) / 32
            if want.s < 0.25 {
                // 黑、白、灰：看深浅
                table[i] = table[i] || max(abs(r - tr), abs(g - tg), abs(b - tb)) < 0.14
            } else {
                // 有颜色的：主要看色相（AI 说的颜色只是大概），浅的影子、残影不算
                let c = hsv(r, g, b)
                let d = abs(c.h - want.h)
                table[i] = table[i] || min(d, 360 - d) <= 18 && c.s >= want.s * 0.6 && c.v >= want.v * 0.6
            }
        }
    }

    func blobs(_ base: UnsafeRawPointer, width: Int, height: Int, stride: Int) -> [ReflexBlob] {
        struct Run { var y: Int32; var a: Int32; var b: Int32 }
        var runs: [Run] = [], parent: [Int32] = []
        func root(_ i: Int32) -> Int32 {
            var i = i
            while parent[Int(i)] != i { parent[Int(i)] = parent[Int(parent[Int(i)])]; i = parent[Int(i)] }
            return i
        }
        var before = 0..<0
        table.withUnsafeBufferPointer { t in
            for y in 0..<height {
                let row = base.advanced(by: y * stride).assumingMemoryBound(to: UInt8.self)
                let first = runs.count
                var from = -1
                for x in 0...width {
                    var hit = false
                    if x < width {
                        let p = row + x * 4
                        hit = t[Int(p[2] >> 3) << 10 | Int(p[1] >> 3) << 5 | Int(p[0] >> 3)]
                    }
                    if hit { if from < 0 { from = x } } else if from >= 0 {
                        runs.append(Run(y: Int32(y), a: Int32(from), b: Int32(x - 1)))
                        parent.append(Int32(runs.count - 1))
                        from = -1
                    }
                }
                // 和上一行挨着的连起来
                var j = before.lowerBound
                for i in first..<runs.count {
                    while j < before.upperBound && runs[j].b < runs[i].a - 1 { j += 1 }
                    var k = j
                    while k < before.upperBound && runs[k].a <= runs[i].b + 1 {
                        let p = root(Int32(i)), q = root(Int32(k))
                        if p != q { parent[Int(p)] = q }
                        k += 1
                    }
                }
                before = first..<runs.count
                if runs.count > 60_000 { break }
            }
        }
        var at: [Int32: Int] = [:], out: [ReflexBlob] = []
        for i in runs.indices {
            let r = root(Int32(i)), u = runs[i]
            let n: Int
            if let have = at[r] { n = have } else { n = out.count; at[r] = n; out.append(ReflexBlob()) }
            out[n].runs.append((u.y, u.a, u.b))
            out[n].count += Int(u.b - u.a) + 1
            out[n].x0 = min(out[n].x0, u.a); out[n].x1 = max(out[n].x1, u.b)
            out[n].y0 = min(out[n].y0, u.y); out[n].y1 = max(out[n].y1, u.y)
        }
        return out.filter { $0.count >= 40 }
    }
}

/// 不知道环是什么颜色（开局前谁也没见过）：每种颜色都看一遍，会动的、带一个缺口的环就是它
struct ReflexScout {
    private let sights: [(color: UInt32, sight: ReflexSight)]
    private var last: [UInt32: (at: CGPoint, r: Double, t: Double)] = [:]

    init() {
        // 一圈 12 种颜色，加上黑
        let colors: [UInt32] = [0xf03030, 0xf09030, 0xf0f030, 0x90f030, 0x30f030, 0x30f090, 0x30f0f0, 0x3090f0, 0x3030f0, 0x9030f0, 0xf030f0, 0xf03090, 0x181818]
        sights = colors.map { ($0, ReflexSight([$0])) }
    }

    mutating func look(_ base: UnsafeRawPointer, width: Int, height: Int, stride: Int, at t: Double) -> (color: UInt32, sight: ReflexSight)? {
        for (color, sight) in sights {
            var best: ReflexBlob.Gap?
            for b in sight.blobs(base, width: width, height: height, stride: stride) {
                if let g = b.gap(), g.other <= 5, g.wide <= 120, g.radius >= 8, g.radius > (best?.radius ?? 0) { best = g }
            }
            guard let g = best else { continue }
            if let k = last[color], t - k.t < 0.3, abs(k.r - g.radius) < 3 {
                let d = hypot(k.at.x - g.center.x, k.at.y - g.center.y)
                if d > 5, d < 300 { return (color, sight) }
                if d <= 5 { continue }      // 还没怎么动：留着第一次看到的位置比
            }
            last[color] = (g.center, g.radius, t)
        }
        return nil
    }
}

/// 看准一个、做一下、等它走掉再看下一个。只算，不碰屏幕
struct ReflexMind {
    enum Act: Equatable { case key(Int), click(CGPoint) }
    let see: ReflexRule.See
    private(set) var seen = 0, acted = 0
    private(set) var lastSeen: Double?
    /// 一直不动的（界面上同样颜色的按钮、标志）：不理
    private var still: [(box: CGRect, since: Double, last: Double)] = []
    private var track: (center: CGPoint, size: Int, dir: Int, same: Int, t: Double)?
    private var done: (center: CGPoint, t: Double, tries: Int)?
    private var speed = CGVector.zero
    private var frameAt = 0.0
    /// 最近一次看到的缺口（写日志用）
    private(set) var last: ReflexBlob.Gap?

    init(_ see: ReflexRule.See) { self.see = see }

    /// 要点的东西（touch）：开局以前就有的是界面；每一个分开记，点过几次
    private var before: [CGRect] = []
    private var last2: [(center: CGPoint, size: Int)] = []
    private var tried: [(center: CGPoint, t: Double, tries: Int, near: Double)] = []

    /// 要按「开始」了：现在画面上的都是界面
    mutating func snapshot() { before = still.map(\.box) }

    /// 正式开始：之前只是看看，不算理过
    mutating func begin() { tried = []; track = nil; done = nil; speed = .zero; seen = 0; acted = 0; lastSeen = nil }

    /// free：手上没有正在按的一下（点击要一下一下来，叠在一起网页会当成拖）
    mutating func look(_ blobs: [ReflexBlob], at t: Double, free: Bool = true) -> Act? {
        if see == .touch { return touch(blobs, at: t, free: free) }
        // 记住没动的
        var kept: [(box: CGRect, since: Double, last: Double)] = still.filter { $0.last >= frameAt }
        var fresh: [ReflexBlob] = []
        for b in blobs {
            let box = CGRect(x: CGFloat(b.x0), y: CGFloat(b.y0), width: CGFloat(b.width), height: CGFloat(b.height))
            if let i = kept.firstIndex(where: { abs($0.box.minX - box.minX) < 2 && abs($0.box.minY - box.minY) < 2 && abs($0.box.maxX - box.maxX) < 2 && abs($0.box.maxY - box.maxY) < 2 }) {
                kept[i].last = t
                // 环在飞，停 0.15 秒以上的不是它
                if t - kept[i].since > 0.15 { continue }
            } else { kept.append((box, t, t)) }
            fresh.append(b)
        }
        still = kept
        frameAt = t
        var best: (gap: ReflexBlob.Gap, blob: ReflexBlob)?
        for b in fresh { if let g = b.gap(), g.radius > (best?.gap.radius ?? 0) { best = (g, b) } }
        guard let best else { gone(t); return nil }
        // 朝哪边：整个环都露出来了（只有一处空、不太宽）、和正方向差 20 度以内才算看清
        let g = best.gap, whole = g.other <= 5 && g.wide <= 120
        let dir = whole ? [270.0, 0, 90, 180].firstIndex { abs(remainder(g.angle - $0, 360)) <= 20 } ?? -1 : -1
        last = g
        return follow(best.gap.center, size: best.blob.count, dir: dir, need: 2, at: t).map { _ in .key(dir) }
    }

    /// 出来就点：同时有好几个也一个一个点。两帧都看到了才点；点过的半秒内不再点，点两次还在的就不理了
    private mutating func touch(_ blobs: [ReflexBlob], at t: Double, free: Bool) -> Act? {
        let dt = min(0.12, max(0.004, t - frameAt)), prev = last2
        frameAt = t
        last2 = blobs.map { ($0.center, $0.count) }
        still = blobs.map { (CGRect(x: CGFloat($0.x0), y: CGFloat($0.y0), width: CGFloat($0.width), height: CGFloat($0.height)), t, t) }
        var best: (at: CGPoint, center: CGPoint, tries: Int, size: Int)?
        for (n, b) in blobs.enumerated() {
            let box = still[n].box
            if before.contains(where: { abs($0.minX - box.minX) < 3 && abs($0.minY - box.minY) < 3 && abs($0.maxX - box.maxX) < 3 && abs($0.maxY - box.maxY) < 3 }) { continue }
            let c = b.center
            guard let p = prev.min(by: { hypot($0.center.x - c.x, $0.center.y - c.y) < hypot($1.center.x - c.x, $1.center.y - c.y) }),
                  hypot(p.center.x - c.x, p.center.y - c.y) < max(8, 1500 * dt), abs(p.size - b.count) * 100 <= 15 * max(p.size, b.count) else { seen += 1; lastSeen = t; continue }
            var tries = 0
            if let i = tried.firstIndex(where: { hypot($0.center.x - c.x, $0.center.y - c.y) < 8 }) {
                tried[i].near = t
                tries = tried[i].tries
                if tries >= 2 { continue }
                if t - tried[i].t < 0.5 { lastSeen = t; continue }
            }
            lastSeen = t
            // 没点过的先点，再点大的
            if let k = best, (k.tries, -k.size) <= (tries, -b.count) { continue }
            // 在动的：往前估一点（送到要约 50 毫秒）
            best = (CGPoint(x: c.x + (c.x - p.center.x) / dt * 0.05, y: c.y + (c.y - p.center.y) / dt * 0.05), c, tries, b.count)
        }
        // 那里已经没有东西了：忘掉，以后同一个地方再出来的是新的
        tried.removeAll { t - $0.near > 0.1 }
        guard free, let best else { return nil }
        tried.removeAll { hypot($0.center.x - best.center.x, $0.center.y - best.center.y) < 8 }
        tried.append((best.center, t, best.tries + 1, t))
        acted += 1
        return .click(best.at)
    }

    private mutating func gone(_ t: Double) {
        // 一两帧没看到就算走了
        if let k = track, t - k.t > 0.025 { track = nil; done = nil; speed = .zero }
    }

    /// 是不是同一个；看清了、还没理过它：返回它在哪
    private mutating func follow(_ c: CGPoint, size: Int, dir: Int, need: Int, at t: Double) -> CGPoint? {
        lastSeen = t
        var same = 0
        if let k = track, t - k.t < 0.12, hypot(c.x - k.center.x, c.y - k.center.y) < max(60, 3000 * (t - k.t)) {
            let dt = max(0.004, t - k.t)
            speed = CGVector(dx: (c.x - k.center.x) / dt, dy: (c.y - k.center.y) / dt)
            // 大小还在变：刚从边上进来、只露出一部分，切掉的那一边会被看成缺口
            same = dir == k.dir && dir >= 0 && abs(size - k.size) * 100 <= 3 * max(size, k.size) ? k.same + 1 : 0
        } else {
            seen += 1
            done = nil
            speed = .zero
        }
        track = (c, size, dir, same, t)
        guard dir >= 0, same >= need else { return nil }
        // 理过它了：半秒还在，说明没收到，再来一次（最多三次）
        if let d = done { guard t - d.t > 0.5, d.tries < 3 else { return nil } }
        done = (c, t, (done?.tries ?? 0) + 1)
        acted += 1
        return c
    }
}

/// 从一个窗口收画面（每秒约 60 帧），看准了就按
final class ReflexEye: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let rule: ReflexRule, window: TaskWindow, codes: [CGKeyCode]
    private var sight: ReflexSight
    private var scout: ReflexScout?, armedAt = 0.0, found: UInt32?
    private var mind: ReflexMind
    private let queue = DispatchQueue(label: "com.tank.Typefly.Guide.reflex", qos: .userInteractive)
    private let hands = DispatchQueue(label: "com.tank.Typefly.Guide.reflex.hands", qos: .userInteractive)
    private let lock = NSLock()
    private var stream: SCStream?
    private var armed = false, broken = false, clicking = false
    private var lastBlobs: [ReflexBlob] = []
    private(set) var frames = 0, slowest = 0.0, total = 0.0
    private var pressed = [0, 0, 0, 0], refused = 0

    init(_ rule: ReflexRule, _ window: TaskWindow, codes: [CGKeyCode]) {
        self.rule = rule; self.window = window; self.codes = codes
        sight = ReflexSight(rule.colors)
        mind = ReflexMind(rule.see)
    }

    func open() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard let w = content.windows.first(where: { $0.windowID == window.id && $0.owningApplication?.processID == window.pid }) else { throw GuideError.capture }
        let c = SCStreamConfiguration()
        c.width = Int(w.frame.width); c.height = Int(w.frame.height)      // 一个点一个像素：够看清，也快
        c.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        c.queueDepth = 4; c.pixelFormat = kCVPixelFormatType_32BGRA; c.colorSpaceName = CGColorSpace.sRGB
        c.showsCursor = false; c.ignoreShadowsSingleWindow = true; c.capturesAudio = false
        let s = SCStream(filter: SCContentFilter(desktopIndependentWindow: w), configuration: c, delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await s.startCapture()
        stream = s
    }
    func snapshot() { lock.withLock { mind.snapshot() } }
    func arm(_ on: Bool) { lock.withLock { if on { mind.begin(); armedAt = CACurrentMediaTime() }; armed = on } }
    func close() async { arm(false); try? await stream?.stopCapture(); stream = nil }

    struct Now { var seen: Int, acted: Int, lastSeen: Double?, broken: Bool, frames: Int, average: Double, slowest: Double, pressed: [Int], refused: Int }
    var now: Now { lock.withLock { Now(seen: mind.seen, acted: mind.acted, lastSeen: mind.lastSeen, broken: broken, frames: frames, average: total / Double(max(1, frames)), slowest: slowest, pressed: pressed, refused: refused) } }

    func stream(_ stream: SCStream, didStopWithError error: Error) { lock.withLock { broken = true } }
    func stream(_ stream: SCStream, didOutputSampleBuffer b: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, b.isValid else { return }
        // 画面没变的那一帧没有图：照上一帧的样子再看一次（停着不动的东西也要看两次才算看清）
        guard let px = CMSampleBufferGetImageBuffer(b) else {
            let t = CMSampleBufferGetPresentationTimeStamp(b).seconds
            if t.isFinite { react(lastBlobs, at: t, since: CACurrentMediaTime()) }
            return
        }
        guard CVPixelBufferLockBaseAddress(px, .readOnly) == kCVReturnSuccess else { return }
        defer { CVPixelBufferUnlockBaseAddress(px, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(px) else { return }
        let t0 = CACurrentMediaTime()
        let width = CVPixelBufferGetWidth(px), height = CVPixelBufferGetHeight(px), stride = CVPixelBufferGetBytesPerRow(px)
        // 没给颜色，或者给的颜色 1 秒了还没找到：自己找
        let lost = lock.withLock { rule.see == .gap && armed && found == nil && mind.acted == 0 && (rule.colors.isEmpty || t0 - armedAt > 1) }
        if lost {
            if scout == nil { scout = ReflexScout() }
            if let hit = scout?.look(base, width: width, height: height, stride: stride, at: CMSampleBufferGetPresentationTimeStamp(b).seconds) {
                sight = hit.sight
                scout = nil
                lock.withLock { found = hit.color; mind.begin() }
                guideLog.info("reflex: found the ring by itself, about \(String(format: "#%06x", hit.color), privacy: .public)")
            }
        }
        let blobs = sight.blobs(base, width: width, height: height, stride: stride)
        lastBlobs = blobs
        react(blobs, at: CMSampleBufferGetPresentationTimeStamp(b).seconds, since: t0)
    }

    private func react(_ blobs: [ReflexBlob], at t: Double, since t0: Double) {
        let act: ReflexMind.Act? = lock.withLock {
            // 还没开始的时候也看着：界面上本来就有的同色东西先记下来
            let a = mind.look(blobs, at: t, free: !clicking)
            let took = CACurrentMediaTime() - t0
            frames += 1; total += took; slowest = max(slowest, took)
            guard armed else { return nil }
            if case .click = a { clicking = true }
            if case .key(let i) = a {
                pressed[i] += 1
                if let g = mind.last {
                    guideLog.info("reflex: key \(i) angle \(Int(g.angle)) wide \(Int(g.wide)) other \(Int(g.other)) radius \(Int(g.radius)) at \(Int(g.center.x)),\(Int(g.center.y)) target \(self.mind.seen)")
                }
            }
            return a
        }
        switch act {
        case .key(let i): hands.async { [codes, window] in AX.postKey(codes[i], to: window.pid) }
        case .click(let p): Task { await self.click(p) }
        case nil: break
        }
    }

    private func click(_ p: CGPoint) async {
        defer { lock.withLock { clicking = false } }
        let t0 = CACurrentMediaTime()
        guard let f = WindowList.frame(window.id) else { return }
        let q = NSPoint(x: f.minX + p.x, y: f.maxY - p.y)
        // 付款、删除、发送这类不点；链接、写着字的按钮是界面，不是要点的东西（一局完了，结算页上的「再来一次」常常也是这个颜色）
        let w = window
        if await AX.run({ AX.resolve(q, in: w, front: true).map { e in
            AX.risky(e) || AX.role(e) == "AXLink" || ["AXButton", "AXMenuItem", "AXPopUpButton"].contains(AX.role(e)) && !AX.name(e).isEmpty } ?? false }) { lock.withLock { refused += 1 }; return }
        let looked = CACurrentMediaTime() - t0
        let ok = await AX.postClick(at: q, window: w)
        guideLog.info("reflex: click at \(Int(p.x)),\(Int(p.y)) sent \(ok) check \(Int(looked * 1000)) ms")
    }
}

@MainActor enum Reflex {
    /// 盯着做，直到：看不到要盯的东西几秒了（这一局完了）、到时间、你按了停。返回给 AI 看的一句话
    static func run(_ rule: ReflexRule, in w: TaskWindow, start: ScreenItem?, goOn: @MainActor () -> Bool) async -> (ok: Bool, line: String) {
        guard AutoClick.allowed else { return (false, "no Accessibility permission") }
        let specs = rule.keys.compactMap { KeyPress.parse($0, anyKey: true) }
        guard specs.count == 4 else { return (false, "unknown key") }
        // 整个被挡住的窗口，网页、游戏会停下不画：拿到前面来
        if SidePreview.covered(w.id) {
            NSRunningApplication(processIdentifier: w.pid)?.activate()
            await AX.run { LongPages.raise(w) }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        let eye = ReflexEye(rule, w, codes: specs.map(\.code))
        do { try await eye.open() } catch { return (false, "could not watch the window") }
        if let it = start {
            try? await Task.sleep(nanoseconds: 250_000_000)
            eye.snapshot()
            let p = NSPoint(x: it.appKitFrame.midX, y: it.appKitFrame.midY)
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier == w.pid
            // 光标可能还停在地址栏、别的框里：先放到「开始」上，不然按的键都进了那个框
            if rule.see == .gap, let e = it.element {
                await AX.run { _ = AXUIElementSetAttributeValue(e, kAXFocusedAttribute as CFString, kCFBooleanTrue) }
                try? await Task.sleep(nanoseconds: 80_000_000)
            }
            var acted = await AX.run { AX.open(at: p, in: w, front: front, canFocus: true, label: nil, element: it.element) }
            if !acted.ok, acted.canPost, let to = acted.postTo, await AX.postClick(at: acted.at ?? p, window: to) { acted = Acted(did: .done, how: "posted click") }
            guard acted.ok else { await eye.close(); return (false, "could not press the start control (\(acted.how))") }
        }
        eye.arm(true)
        let t0 = CACurrentMediaTime()
        var why = "time is up", checked = t0
        while CACurrentMediaTime() - t0 < rule.most {
            try? await Task.sleep(nanoseconds: 80_000_000)
            let now = CACurrentMediaTime()
            if Task.isCancelled || !goOn() { why = "the user stopped it"; break }
            let n = eye.now
            if n.broken || !WindowList.exists(w.id) { why = "the window is gone"; break }
            if let last = n.lastSeen, n.acted > 0 { if now - last > 3 { why = "nothing to react to for 3 seconds"; break } }
            else if now - t0 > 8 { why = "never saw such a thing clearly in 8 seconds"; break }
            // 键送给那个 App：它的焦点跑到别的窗口去了就停
            if now - checked > 0.5 {
                checked = now
                let there = await AX.run { () -> Bool in
                    let app = AXUIElementCreateApplication(w.pid)
                    guard let f = AX.element(app, kAXFocusedWindowAttribute) else { return true }
                    return AX.isTask(f, w)
                }
                if !there { why = "another window of that app has the focus"; break }
            }
        }
        await eye.close()
        let n = eye.now, secs = CACurrentMediaTime() - t0
        guideLog.notice("reflex: \(rule.see.rawValue, privacy: .public) \(String(format: "%.1f", secs), privacy: .public) s, \(n.frames) frames, \(String(format: "%.1f/%.1f", n.average * 1000, n.slowest * 1000), privacy: .public) ms, targets \(n.seen), acted \(n.acted), \(why, privacy: .public)")
        var s = String(format: "the Mac watched %@ by itself for %.0f s at %.0f frames per second: %d targets, ", rule.see == .gap ? "the gap" : "for the target", secs, Double(n.frames) / max(1, secs), n.seen)
        s += rule.see == .gap ? "\(n.acted) key presses (" + zip(rule.keys, n.pressed).map { "\($0) \($1)" }.joined(separator: ", ") + ")" : "\(n.acted) clicks"
        if n.refused > 0 { s += ", \(n.refused) left alone because they are labelled buttons or links" }
        return (n.acted > 0, s + "; it stopped because \(why)")
    }
}
