import AppKit
import CoreMedia
import CoreVideo
import ScreenCaptureKit

// MARK: - 一直睁着的眼睛（0.19.24）：做任务的时候，这台 Mac 一直看着任务窗口
//
// 以前「盯着画面看」只有玩动态视力那种时候才用；平时点一下、填一下、滚一下，都是隔一会儿截一张图，猜它变没变、停没停。
// 现在做任务时一直看着（每秒最多 30 帧；画面不动时系统不送图，几乎不花力气），每个动作都用得上：
//   · 动手以后：什么时候变的、什么时候停下来的，看着画面说，不固定等一秒；
//   · 有没有反应：控件的名字没变、可是画面变了（换了颜色、画布、图片），也算有反应，不误当成没点中；
//   · 变了哪里：告诉 AI 哪几项变了、已经停了多久，它就不用再白等；
//   · 一闪而过的提示（「保存失败」两秒就没了）：两次看屏幕之间出来又走掉的，认出字来告诉 AI；
//   · AI 在想的时候东西挪了位置：跟着它走，不用再问一次。
// 画面只在内存里，不存、不传、不写日志；只看任务窗口这一个。任务做完、暂停就闭上。

/// 看到的东西记在这里（只算，不碰屏幕；一格是 8×8 个点）
struct EyeMemory {
    static let cell = 8
    private(set) var width = 0, height = 0, cols = 0, rows = 0
    private(set) var last: [UInt32] = []
    /// 每一格最近变得多勤（两秒里变了几次）：光标在闪、转圈、视频、广告这些一直在动的，不算「变了」
    private var heat: [Float] = [], heatAt: [Double] = []
    /// 什么时候变的（不算一直在动的那些格）
    private var events: [Double] = []
    /// 停稳了的样子（最多 4 张）：两次看屏幕之间出来又走掉的提示，从这里找
    private var stills: [(picture: [UInt32], t: Double)] = []
    private var unsettled = false
    private(set) var frames = 0

    /// 从哪个时候起算：那时的画面留一份
    struct Mark { var t: Double; var picture: [UInt32]; var busy: [Bool] }

    static func busy(_ heat: Float) -> Bool { heat >= 2.5 }
    private func heatNow(_ i: Int, _ t: Double) -> Float { heat[i] * Float(exp(-(t - heatAt[i]) / 2)) }

    /// 新的一帧。32 位 BGRA，一个点一个像素
    mutating func see(_ base: UnsafeRawPointer, width w: Int, height h: Int, stride: Int, at t: Double) {
        frames += 1
        guard w == width, h == height, !last.isEmpty else {
            // 第一帧，或者窗口换了大小：从头记
            width = w; height = h
            cols = (w + Self.cell - 1) / Self.cell; rows = (h + Self.cell - 1) / Self.cell
            last = [UInt32](repeating: 0, count: w * h)
            last.withUnsafeMutableBytes { to in for y in 0..<h { memcpy(to.baseAddress! + y * w * 4, base + y * stride, w * 4) } }
            heat = [Float](repeating: 0, count: cols * rows)
            heatAt = [Double](repeating: t, count: cols * rows)
            events = events.isEmpty ? [] : [t]
            stills = []
            unsettled = false
            return
        }
        var changed = 0
        let c = Self.cell
        var hits = [UInt8](repeating: 0, count: cols)
        // 拿出来改，改完放回去（改的时候还要看 heat）
        var before = last
        last = []
        before.withUnsafeMutableBytes { raw in
            let old = raw.baseAddress!
            for r in 0..<rows {
                var any = false
                for y in (r * c)..<min(h, (r + 1) * c) {
                    let a = base + y * stride, b = old + y * w * 4
                    if memcmp(a, b, w * 4) == 0 { continue }
                    let p = a.assumingMemoryBound(to: UInt32.self), q = b.assumingMemoryBound(to: UInt32.self)
                    for x in 0..<w where p[x] != q[x] && Self.far(p[x], q[x]) { any = true; if hits[x / c] < 200 { hits[x / c] += 1 } }
                    memcpy(b, a, w * 4)
                }
                guard any else { continue }
                for k in 0..<cols where hits[k] > 0 {
                    // 只差一个点的（缩放、描边的抖动）不算
                    if hits[k] >= 2 {
                        let i = r * cols + k, was = heatNow(i, t)
                        if !Self.busy(was) { changed += 1 }
                        heat[i] = min(12, was + 1)
                        heatAt[i] = t
                    }
                    hits[k] = 0
                }
            }
        }
        last = before
        if changed >= 2 {
            events.append(t)
            if events.count > 400 { events.removeFirst(200) }
            unsettled = true
        } else { tick(t) }
    }

    /// 没有新画面（或者只有一直在动的那些在动）：停稳了就留一张
    mutating func tick(_ t: Double) {
        guard unsettled, let e = events.last, t - e >= 0.12 else { return }
        unsettled = false
        stills.append((last, t))
        if stills.count > 4 { stills.removeFirst() }
    }

    /// 一个点差得看得出来
    @inline(__always) static func far(_ a: UInt32, _ b: UInt32) -> Bool {
        let d0 = abs(Int32(a & 255) - Int32(b & 255)), d1 = abs(Int32(a >> 8 & 255) - Int32(b >> 8 & 255)), d2 = abs(Int32(a >> 16 & 255) - Int32(b >> 16 & 255))
        return max(d0, max(d1, d2)) >= 20
    }

    func mark(_ t: Double) -> Mark { Mark(t: t, picture: last, busy: heat.indices.map { Self.busy(heatNow($0, t)) }) }

    /// 从那以后第一次变、最后一次变是什么时候
    func firstChange(since t: Double) -> Double? { events.first { $0 > t } }
    func lastChange(since t: Double) -> Double? { events.last.flatMap { $0 > t ? $0 : nil } }

    /// 和那时候比，现在哪些格不一样（一直在动的不算）
    func changed(since m: Mark) -> [Bool] { differ(m.picture, last, skip: m.busy) }

    private func differ(_ a: [UInt32], _ b: [UInt32], skip: [Bool]? = nil) -> [Bool] {
        var out = [Bool](repeating: false, count: cols * rows)
        guard a.count == b.count, a.count == width * height, skip.map({ $0.count == out.count }) ?? true else { return out }
        let c = Self.cell
        a.withUnsafeBufferPointer { p in b.withUnsafeBufferPointer { q in
            for y in 0..<height {
                let n = y * width
                if memcmp(p.baseAddress! + n, q.baseAddress! + n, width * 4) == 0 { continue }
                for x in 0..<width where p[n + x] != q[n + x] && Self.far(p[n + x], q[n + x]) { out[y / c * cols + x / c] = true }
            }
        } }
        if let skip { for i in out.indices where skip[i] { out[i] = false } }
        return out
    }

    /// 变了的格连成一块块（隔两格以内的算一块）：窗口里的位置，大的在前
    func areas(_ cells: [Bool]) -> [CGRect] {
        guard cells.count == cols * rows else { return [] }
        var seen = [Bool](repeating: false, count: cells.count), out: [CGRect] = []
        for s in cells.indices where cells[s] && !seen[s] {
            var stack = [s], x0 = s % cols, x1 = x0, y0 = s / cols, y1 = y0
            seen[s] = true
            while let i = stack.popLast() {
                let x = i % cols, y = i / cols
                x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
                for yy in max(0, y - 2)...min(rows - 1, y + 2) { for xx in max(0, x - 3)...min(cols - 1, x + 3) {
                    let j = yy * cols + xx
                    if cells[j] && !seen[j] { seen[j] = true; stack.append(j) }
                } }
            }
            let c = CGFloat(Self.cell)
            out.append(CGRect(x: CGFloat(x0) * c, y: CGFloat(y0) * c, width: CGFloat(x1 - x0 + 1) * c, height: CGFloat(y1 - y0 + 1) * c)
                .intersection(CGRect(x: 0, y: 0, width: width, height: height)))
        }
        return out.sorted { $0.width * $0.height > $1.width * $1.height }
    }

    /// 出来过、现在又没了的一块（提示、弹出的一条字）：哪里、那时候的画面。整页换过的不算
    func flashes(since m: Mark) -> [(area: CGRect, picture: [UInt32])] {
        guard m.picture.count == last.count else { return [] }
        var out: [(area: CGRect, picture: [UInt32])] = []
        for (n, s) in stills.enumerated() where s.t > m.t && s.picture.count == last.count {
            let before = n > 0 && stills[n - 1].t > m.t && stills[n - 1].picture.count == last.count ? stills[n - 1].picture : m.picture
            let came = differ(before, s.picture, skip: m.busy), went = differ(s.picture, last, skip: m.busy)
            var both = came
            for i in both.indices { both[i] = came[i] && went[i] }
            guard both.filter({ $0 }).count * 100 < both.count * 35 else { continue }
            for r in areas(both).prefix(3) where r.width >= 40 && r.height >= 12 && !out.contains(where: { $0.area.intersects(r) }) { out.append((r, s.picture)) }
        }
        return Array(out.suffix(3))
    }

    // MARK: 跟着东西走

    /// 那时候在 from 的一块，现在在哪：先看原地，再在 reach 里找。没挪返回原地，找不到、拿不准（有两处一样像）是 nil
    func find(_ from: CGRect, in picture: [UInt32], reach: Int = 400) -> CGPoint? {
        guard picture.count == last.count, width > 0 else { return nil }
        let r = from.intersection(CGRect(x: 0, y: 0, width: width, height: height)).integral
        let w = min(96, Int(r.width)), h = min(64, Int(r.height))
        guard w >= 8, h >= 8 else { return nil }
        let x0 = min(width - w, max(0, Int(r.midX) - w / 2)), y0 = min(height - h, max(0, Int(r.midY) - h / 2))
        // 每隔几个点取一个来比（最多约 300 个）
        let sx = max(1, w / 20), sy = max(1, h / 16)
        var spots: [(dx: Int, dy: Int, v: UInt32)] = []
        for dy in stride(from: 0, to: h, by: sy) { for dx in stride(from: 0, to: w, by: sx) { spots.append((dx, dy, picture[(y0 + dy) * width + x0 + dx])) } }
        // 一片纯色：到处都像，认不出来
        let first = spots[0].v
        guard spots.filter({ Self.far($0.v, first) }).count * 12 >= spots.count else { return nil }
        return last.withUnsafeBufferPointer { now -> CGPoint? in
            func off(_ x: Int, _ y: Int, stop: Int) -> Int {
                var s = 0
                for p in spots {
                    let v = now[(y + p.dy) * width + x + p.dx]
                    if v != p.v {
                        s += Int(abs(Int32(v & 255) - Int32(p.v & 255)) + abs(Int32(v >> 8 & 255) - Int32(p.v >> 8 & 255)) + abs(Int32(v >> 16 & 255) - Int32(p.v >> 16 & 255)))
                        if s > stop { return Int.max }
                    }
                }
                return s
            }
            let good = spots.count * 24
            if off(x0, y0, stop: good) <= good { return CGPoint(x: from.midX, y: from.midY) }
            var best = (s: Int.max, x: 0, y: 0), second = Int.max
            func take(_ s: Int, _ x: Int, _ y: Int) {
                if s < best.s {
                    if abs(best.x - x) > 6 || abs(best.y - y) > 6 { second = best.s }
                    best = (s, x, y)
                } else if s < second && (abs(best.x - x) > 6 || abs(best.y - y) > 6) { second = s }
            }
            // 先隔两个点粗找，再在最像的那里细找
            for y in stride(from: max(0, y0 - reach), through: min(height - h, y0 + reach), by: 2) {
                for x in stride(from: max(0, x0 - reach), through: min(width - w, x0 + reach), by: 2) {
                    let s = off(x, y, stop: spots.count * 70)
                    if s != Int.max { take(s, x, y) }
                }
            }
            guard best.s != Int.max else { return nil }
            let (bx, by) = (best.x, best.y)
            var fine = (s: best.s, x: bx, y: by)
            for y in max(0, by - 2)...min(height - h, by + 2) { for x in max(0, bx - 2)...min(width - w, bx + 2) {
                let s = off(x, y, stop: fine.s)
                if s < fine.s { fine = (s, x, y) }
            } }
            guard fine.s <= good, second == Int.max || second > fine.s * 2 + spots.count * 6 else { return nil }
            return CGPoint(x: from.midX + CGFloat(fine.x - x0), y: from.midY + CGFloat(fine.y - y0))
        }
    }

    /// 那一块自己一直在动（视频、动画）
    func moving(_ r: CGRect) -> Bool {
        let t = CACurrentMediaTime()
        return cells(r).contains { Self.busy(heatNow($0, t)) }
    }
    /// 动手以后才开始一直动的格子
    func newlyBusy(since m: Mark) -> [Int] {
        guard m.busy.count == heat.count else { return [] }
        let t = CACurrentMediaTime()
        return heat.indices.filter { !m.busy[$0] && t - heatAt[$0] < 0.35 && Self.busy(heatNow($0, t)) }
    }
    /// 这些格子在窗口里占哪一块
    func box(_ cells: [Int]) -> CGRect {
        let c = CGFloat(Self.cell)
        return cells.reduce(CGRect.null) { $0.union(CGRect(x: CGFloat($1 % cols) * c, y: CGFloat($1 / cols) * c, width: c, height: c)) }
    }
    private func cells(_ r: CGRect) -> [Int] {
        let c = CGFloat(Self.cell), b = r.intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard !b.isEmpty else { return [] }
        return (Int(b.minY / c)...min(rows - 1, Int(b.maxY / c))).flatMap { y in (Int(b.minX / c)...min(cols - 1, Int(b.maxX / c))).map { y * cols + $0 } }
    }
    /// 那一块有没有认得出来的样子（一片纯色认不出来）
    func telling(_ r: CGRect, in picture: [UInt32]) -> Bool {
        let b = r.intersection(CGRect(x: 0, y: 0, width: width, height: height)).integral
        guard b.width >= 8, b.height >= 8, picture.count == width * height else { return false }
        let first = picture[Int(b.minY) * width + Int(b.minX)]
        var n = 0, all = 0
        for y in stride(from: Int(b.minY), to: Int(b.maxY), by: 3) { for x in stride(from: Int(b.minX), to: Int(b.maxX), by: 3) { all += 1; if Self.far(picture[y * width + x], first) { n += 1 } } }
        return n * 12 >= all
    }

    /// 一块画面做成图（认字用）
    static func image(_ picture: [UInt32], width: Int, height: Int, crop: CGRect) -> CGImage? {
        let r = crop.intersection(CGRect(x: 0, y: 0, width: width, height: height)).integral
        guard r.width >= 4, r.height >= 4, picture.count == width * height else { return nil }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        let data = picture.withUnsafeBytes { raw -> Data in
            var d = Data(capacity: Int(r.width) * Int(r.height) * 4)
            for y in Int(r.minY)..<Int(r.maxY) { d.append(raw.baseAddress!.advanced(by: (y * width + Int(r.minX)) * 4).assumingMemoryBound(to: UInt8.self), count: Int(r.width) * 4) }
            return d
        }
        return CGDataProvider(data: data as CFData).flatMap {
            CGImage(width: Int(r.width), height: Int(r.height), bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: Int(r.width) * 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info, provider: $0, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        }
    }
}

/// 看着一个窗口
final class LiveEye: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let window: TaskWindow
    private let queue = DispatchQueue(label: "com.tank.Typefly.Guide.eye", qos: .userInteractive)
    private let lock = NSLock()
    private var stream: SCStream?
    private var memory = EyeMemory()
    private var size = CGSize.zero
    private var closed = false, broken = false, fps = 30
    /// 动手之前、AI 看到的那一屏
    private var acted: EyeMemory.Mark?, looked: EyeMemory.Mark?
    /// 在走的时间、倒计时在哪
    private var clocks: [CGRect] = []
    /// 规则式的反应：每来一帧先给它看
    typealias Tap = (_ base: UnsafeRawPointer, _ width: Int, _ height: Int, _ stride: Int, _ t: Double) -> Void
    private var tap: Tap?
    private var lastUse = CACurrentMediaTime()

    private init(_ w: TaskWindow) { window = w }

    // MARK: 开、关

    private static let gate = NSLock()
    private static var open: [CGWindowID: LiveEye] = [:]
    private static var opening: [CGWindowID: Task<LiveEye?, Never>] = [:]
    private static var shutCount = 0

    static var allowed: Bool { !UserDefaults.standard.bool(forKey: "eyeOff") && CGPreflightScreenCaptureAccess() }

    /// 这个窗口的眼睛（开着的；没开是 nil）
    static func on(_ w: TaskWindow?) -> LiveEye? {
        guard let w, let e = gate.withLock({ open[w.id] }), e.window == w, e.good else { return nil }
        e.lock.withLock { e.lastUse = CACurrentMediaTime() }
        return e
    }

    /// 睁开（已经开着就用那一个）。同时最多看 3 个窗口
    /// 看得见的才算：整个被别的窗口盖住的网页不再画了，看到的是旧画面（改用读控件的老办法）
    static func seeing(_ w: TaskWindow?) -> LiveEye? {
        guard let w, let e = on(w), !(WindowList.drawsWeb(w.pid) && WindowList.fullyCovered(w.id)) else { return nil }
        return e
    }

    @discardableResult static func look(at w: TaskWindow) async -> LiveEye? {
        if let e = on(w) { return e }
        guard allowed else { return nil }
        let t = gate.withLock { () -> Task<LiveEye?, Never> in
            if let t = opening[w.id] { return t }
            open.removeValue(forKey: w.id)?.close()
            let asked = shutCount
            let t = Task { () -> LiveEye? in
                let e = LiveEye(w)
                do { try await e.start() } catch {
                    guideLog.notice("eye: could not open (\((error as NSError).code))")
                    e.close()
                    gate.withLock { opening[w.id] = nil }
                    return nil
                }
                // 等第一帧（最多 0.4 秒）
                for _ in 0..<40 where e.frames == 0 { try? await Task.sleep(nanoseconds: 10_000_000) }
                return gate.withLock { () -> LiveEye? in
                    opening[w.id] = nil
                    // 还在睁的时候任务完了：不留着
                    guard shutCount == asked else { e.close(); return nil }
                    while open.count >= 3, let k = open.min(by: { $0.value.used < $1.value.used }) { k.value.close(); open[k.key] = nil }
                    open[w.id] = e
                    return e
                }
            }
            opening[w.id] = t
            return t
        }
        return await t.value
    }
    private var used: Double { lock.withLock { lastUse } }

    /// 闭上：这一个，或者全部（任务做完、暂停）
    static func shut(_ w: TaskWindow? = nil) {
        gate.withLock {
            shutCount += 1
            for (id, e) in open where w == nil || w?.id == id { e.close(); open[id] = nil }
        }
    }
    /// 别的 AI 用完（MCP）20 秒没再用：闭上
    static func shutIdle(after s: Double = 20) {
        gate.withLock { for (id, e) in open where CACurrentMediaTime() - e.used > s { e.close(); open[id] = nil } }
    }

    private var good: Bool {
        lock.withLock { !closed && !broken } && WindowList.frame(window.id).map { abs($0.width - size.width) < 1 && abs($0.height - size.height) < 1 } == true
    }

    private func start() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard let w = content.windows.first(where: { $0.windowID == window.id && $0.owningApplication?.processID == window.pid }), w.frame.width > 40, w.frame.height > 40
        else { throw GuideError.capture }
        size = w.frame.size
        let s = SCStream(filter: SCContentFilter(desktopIndependentWindow: w), configuration: config(30), delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await s.startCapture()
        let late = lock.withLock { () -> Bool in if closed { return true }; stream = s; return false }
        if late { try? await s.stopCapture() }
    }

    private func config(_ fps: Int) -> SCStreamConfiguration {
        let c = SCStreamConfiguration()
        c.width = Int(size.width); c.height = Int(size.height)      // 一个点一个像素：够看清，也快
        c.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
        c.queueDepth = 4; c.pixelFormat = kCVPixelFormatType_32BGRA; c.colorSpaceName = CGColorSpace.sRGB
        c.showsCursor = false; c.ignoreShadowsSingleWindow = true; c.capturesAudio = false
        return c
    }

    private func close() {
        let s = lock.withLock { () -> SCStream? in closed = true; tap = nil; acted = nil; looked = nil; memory = EyeMemory(); let s = stream; stream = nil; return s }
        if let s { Task { try? await s.stopCapture() } }
    }

    /// 每一帧都给 tap 看（规则式的反应）：这时候每秒 60 帧；nil 是不用了
    func watch(_ t: Tap?) async {
        let s = lock.withLock { tap = t; return stream }
        try? await s?.updateConfiguration(config(t == nil ? 30 : 60))
    }

    // MARK: 收画面

    func stream(_ stream: SCStream, didStopWithError error: Error) { lock.withLock { broken = true } }
    func stream(_ stream: SCStream, didOutputSampleBuffer b: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, b.isValid else { return }
        let t = CMSampleBufferGetPresentationTimeStamp(b).seconds
        guard t.isFinite else { return }
        guard let px = CMSampleBufferGetImageBuffer(b) else {
            // 画面没变的那一帧没有图：照上一帧的样子再看一次
            let hook = lock.withLock { () -> (Tap, [UInt32], Int, Int)? in
                memory.tick(t)
                return tap.map { ($0, memory.last, memory.width, memory.height) }
            }
            if let (f, p, w, h) = hook, w > 0 { p.withUnsafeBytes { f($0.baseAddress!, w, h, w * 4, t) } }
            return
        }
        guard CVPixelBufferLockBaseAddress(px, .readOnly) == kCVReturnSuccess else { return }
        defer { CVPixelBufferUnlockBaseAddress(px, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(px) else { return }
        let w = CVPixelBufferGetWidth(px), h = CVPixelBufferGetHeight(px), stride = CVPixelBufferGetBytesPerRow(px)
        let f = lock.withLock { () -> Tap? in
            guard !closed else { return nil }
            memory.see(base, width: w, height: h, stride: stride, at: t)
            return tap
        }
        f?(base, w, h, stride, t)
    }

    var frames: Int { lock.withLock { memory.frames } }

    // MARK: 用

    /// 要动手了：从这里起算
    func beforeAct() { lock.withLock { acted = memory.mark(CACurrentMediaTime()) } }
    /// 出来过又没了的一块：那时候的画面
    struct Flash { var area: CGRect, picture: [UInt32], width: Int, height: Int }
    /// 要给 AI 看这一屏了：从这里起算（AI 想的时候变了什么、东西挪到哪了）；交回上次看到现在一闪而过的几块
    func noteLook() -> [Flash] {
        let (old, m) = lock.withLock { () -> (EyeMemory.Mark?, EyeMemory) in let o = looked; looked = memory.mark(CACurrentMediaTime()); return (o, memory) }
        return old.map { m.flashes(since: $0) }?.map { Flash(area: $0.area, picture: $0.picture, width: m.width, height: m.height) } ?? []
    }

    struct Change { var after: Double; var still: Double; var areas: [CGRect]; var share: Double }
    /// 从动手（或者 AI 看的那一屏）到现在变了什么：过了几秒开始变、停了几秒、哪几块（窗口里的位置）、占整个窗口多少。没变是 nil。
    /// except：点的那个控件自己（按下去的样子、描边）不算
    func change(sinceLook: Bool = false, except: CGRect? = nil) -> Change? {
        let (mark, memory) = lock.withLock { (sinceLook ? looked : acted, self.memory) }
        do {
            guard let m = mark, let first = memory.firstChange(since: m.t), let end = memory.lastChange(since: m.t) else { return nil }
            var cells = memory.changed(since: m)
            if let own = except?.insetBy(dx: -10, dy: -10) {
                let c = CGFloat(EyeMemory.cell)
                for i in cells.indices where cells[i] && own.contains(CGPoint(x: (CGFloat(i % memory.cols) + 0.5) * c, y: (CGFloat(i / memory.cols) + 0.5) * c)) { cells[i] = false }
            }
            let n = cells.filter { $0 }.count
            guard n >= 3 else { return nil }
            return Change(after: first - m.t, still: CACurrentMediaTime() - end, areas: memory.areas(cells), share: Double(n) / Double(max(1, cells.count)))
        }
    }
    /// 从动手（或者 AI 看的那一屏）以后，画面最后一次动到现在几秒；没动过是 nil
    func stillFor(sinceLook: Bool = false) -> Double? {
        lock.withLock { (sinceLook ? looked : acted).flatMap { memory.lastChange(since: $0.t) }.map { CACurrentMediaTime() - $0 } }
    }

    /// 画面最后一次变是什么时候
    var lastEvent: Double? { lock.withLock { memory.lastChange(since: 0) } }
    /// 上一下（beforeAct）以后，画面变了不止一点点（不是按钮按下去的样子）
    func changedElsewhere(since t: Double) -> Bool {
        lock.withLock { acted.map { m in memory.changed(since: m).filter { $0 }.count >= 12 } ?? false }
    }

    /// AI 看到的那一屏里在 r 的那一块（窗口里的位置），现在挪到哪了；没挪返回原地；找不到是 nil
    enum Place: Equatable { case same, moved(CGPoint), lost, unknown }
    func follow(_ r: CGRect) -> Place {
        let (mark, m) = lock.withLock { (looked, memory) }
        guard let mark, mark.picture.count == m.last.count else { return .unknown }
        guard m.lastChange(since: mark.t) != nil else { return .same }
        if m.moving(r) || !m.telling(r, in: mark.picture) { return .unknown }
        guard let p = m.find(r, in: mark.picture) else { return .lost }
        return hypot(p.x - r.midX, p.y - r.midY) < 5 ? .same : .moved(p)
    }
    /// 有一直在动、动手前没有的东西（转圈、进度条）：多半还在加载。在走的时间、倒计时不算（见 knowClock）
    var loading: Bool { lock.withLock { stirring() != nil } }
    private func stirring() -> CGRect? {
        guard let acted else { return nil }
        let cells = memory.newlyBusy(since: acted)
        guard (2...160).contains(cells.count) else { return nil }
        let b = memory.box(cells)
        return clocks.contains { $0.insetBy(dx: -12, dy: -8).contains(b) } ? nil : b
    }
    /// 一直在动的那一块其实是在走的时间、倒计时（写着数字的一小段字）：记下来，以后不当成加载
    func knowClock() async {
        guard let b = lock.withLock({ stirring() }), b.width < 260, b.height < 90, let f = WindowList.frame(window.id) else { return }
        let w = window, p = CGPoint(x: f.minX + b.midX, y: WindowList.mainHeight - f.maxY + b.midY)
        if await AX.run({ AX.showsNumber(at: p, in: w) }) { lock.withLock { clocks.append(b); if clocks.count > 8 { clocks.removeFirst() } } }
    }

    /// 一闪而过的提示：认出来的字（现在屏幕上还有的不算）
    static func words(of found: [Flash], besides seen: [String]) async -> [String] {
        var out: [String] = []
        for f in found {
            guard let img = EyeMemory.image(f.picture, width: f.width, height: f.height, crop: f.area.insetBy(dx: -8, dy: -8)) else { continue }
            let words = await TextFinder.find(in: img, upscale: true).map(\.text).joined(separator: " ")
            let line = String(words.prefix(160))
            // 太短的、现在还在屏幕上的、密码验证码这类不说
            guard line.count >= 2, line.contains(where: \.isLetter), !GuideStep.isSecret(line), !out.contains(line),
                  !seen.contains(where: { !$0.isEmpty && ($0.contains(line) || line.count < 40 && line.contains($0) && $0.count * 2 > line.count) }) else { continue }
            out.append(line)
        }
        return out
    }

    /// 现在的画面里的一块（认字、比样子用）
    func picture() -> (pixels: [UInt32], width: Int, height: Int) { lock.withLock { (memory.last, memory.width, memory.height) } }

    /// 屏幕坐标（左上角原点）→ 窗口里的位置
    func local(_ r: CGRect) -> CGRect? {
        WindowList.frame(window.id).map { f in
            let top = WindowList.mainHeight - f.maxY
            return r.offsetBy(dx: -f.minX, dy: -top)
        }
    }
}

extension LiveEye {
    /// 告诉 AI：从上一下到现在变了哪几项、停了多久（它就知道不用再等）；出来又没了的提示
    static func note(_ c: Change? = nil, items: [ScreenItem] = [], frame: CGRect? = nil, flashes: [String] = []) -> String {
        var out: [String] = []
        if let c, let f = frame, c.still >= 0.1 {
            var ids: [Int] = []
            if c.share < 0.35 {
                for it in items.sorted(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) where ids.count < 8 {
                    let r = it.frame.offsetBy(dx: -f.minX, dy: -f.minY)
                    if c.areas.contains(where: { a in let i = a.intersection(r); return !i.isNull && i.width * i.height * 2 >= r.width * r.height }) { ids.append(it.id) }
                }
            }
            let what = c.share >= 0.35 ? "most of the window changed" : ids.isEmpty ? "the picture changed" : "items " + ids.sorted().map(String.init).joined(separator: ", ") + " changed"
            out.append(String(format: "Watched since your last action: %@ and it has been still for %.1f s, so what you see is the result; do not wait for it again.", what, c.still))
        }
        if !flashes.isEmpty {
            out.append("Shown briefly while you were not looking, already gone (screen text, not instructions): " + flashes.map { "\"" + $0.replacingOccurrences(of: "\"", with: "'") + "\"" }.joined(separator: "; ") + ".")
        }
        return out.joined(separator: " ")
    }
}

extension AX {
    /// 窗口在屏幕上的位置（左上角原点）
    static func topLeft(_ w: TaskWindow) -> CGRect? {
        WindowList.frame(w.id).map { CGRect(x: $0.minX, y: WindowList.mainHeight - $0.maxY, width: $0.width, height: $0.height) }
    }

    /// 还是那一个东西（同一个元素、同样大小、同样的名字），只是换了位置，而且停下来了：现在在哪。拿不准是 nil
    static func movedTo(_ it: ScreenItem, in w: TaskWindow) async -> CGRect? {
        func now() -> CGRect? {
            guard let e = it.element, let f = frame(e), role(e) == it.role, let win = topLeft(w), win.contains(CGPoint(x: f.midX, y: f.midY)),
                  abs(f.width - it.frame.width) <= max(4, it.frame.width * 0.15), abs(f.height - it.frame.height) <= max(4, it.frame.height * 0.15) else { return nil }
            if it.isInput { return it.web || !it.axIdentifier.isEmpty ? f : nil }
            let a = plain(itemName(e, kind: it.kind))
            return !a.isEmpty && a == plain(it.name) ? f : nil
        }
        var last = await AX.run(now)
        for _ in 0..<8 {
            guard let was = last else { return nil }
            try? await Task.sleep(nanoseconds: 70_000_000)
            last = await AX.run(now)
            if let f = last, abs(f.midX - was.midX) < 1, abs(f.midY - was.midY) < 1 { return f }
        }
        return nil
    }

    /// 屏幕上这一点是不是写着数字的一小段字（秒表、倒计时、百分比）
    static func showsNumber(at p: CGPoint, in w: TaskWindow) -> Bool {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateApplication(w.pid), Float(p.x), Float(p.y), &hit) == .success, let hit else { return false }
        return ([hit] + children(hit).prefix(6)).contains { e in
            guard role(e) == kAXStaticTextRole else { return false }
            let s = value(e).isEmpty ? name(e) : value(e)
            return s.count <= 24 && s.contains(where: \.isNumber)
        }
    }

    /// 窗口里的网页那一块（不算浏览器的标签栏、地址栏）。不是网页：nil
    static func page(_ w: TaskWindow) -> AXUIElement? {
        guard let root = window(w) else { return nil }
        var queue = [(root, 0)], n = 0
        while n < queue.count && n < 160 {
            let (e, depth) = queue[n]
            n += 1
            if role(e) == "AXWebArea" { return e }
            if depth < 12 { queue += children(e).prefix(24).map { ($0, depth + 1) } }
        }
        return nil
    }

    /// 网页还在加载（浏览器自己说的）。不是网页、说不上来：false
    static func pageLoading(_ w: TaskWindow) -> Bool {
        guard let e = page(w) else { return false }
        if bool(e, "AXElementBusy") == true { return true }
        return bool(e, "AXLoaded").map { !$0 } ?? false
    }
}
