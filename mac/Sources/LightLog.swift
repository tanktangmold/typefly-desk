import AppKit

// MARK: - 亮过的几块（0.19.25）：一块一块亮起来、又暗下去，记住是哪几块、什么顺序
//
// 引导提示里依次高亮的几步、闪过的格子、指示灯：没有名字，控件单子里也没有，截一张图又正好错过。
// 这里每一帧都看：哪一块自己停稳了，就和它上一次停稳的样子比（不等整个画面停下来：前一块还在慢慢暗、后一块已经亮了）；
// 变了样、后来又变回去的，就是「亮过」。整块变色、外面多一圈边、发光、变大变小、中间冒出图标或字，都算；不管是哪种亮法（0.19.26）。
// 只算，不碰屏幕。用在规则「lights → repeat」里（见 ReflexCues）。

struct LightLog {
    /// 两只眼睛各记各的。whole：只认整块变色的；bits：连一圈边、一个图标、几条纹这样零碎的也认。先信整块的，见 best
    private var whole: Blinks, bits: Blinks
    init(area: CGRect? = nil, own: [(box: CGRect, t: Double)] = []) { whole = Blinks(loose: false, area: area, own: own); bits = Blinks(loose: true, area: area, own: own) }
    typealias Light = Blinks.Light
    var own: [(box: CGRect, t: Double)] { get { whole.own } set { whole.own = newValue; bits.own = newValue } }
    mutating func see(_ base: UnsafeRawPointer, width: Int, height: Int, stride: Int, at t: Double) {
        whole.see(base, width: width, height: height, stride: stride, at: t); bits.see(base, width: width, height: height, stride: stride, at: t)
    }
    mutating func tick(_ t: Double) { whole.tick(t); bits.tick(t) }
    var lights: [Light] { best.lights }
    /// 有几次停稳是有变化的（在亮，还没完）
    var stirs: Int { max(whole.stirs, bits.stirs) }
    /// 亮完了没有
    func over(at t: Double) -> Bool {
        guard whole.quiet(at: t) || bits.quiet(at: t) else { return false }
        let b = best
        return b.eye.quiet(at: t) && !b.lights.isEmpty
    }
    private var best: (eye: Blinks, lights: [Light]) {
        let w = whole.lights, a = bits.lights
        guard a.count > w.count else { return (whole, w) }
        // 别的地方也亮过的有几个（new）。大多数都在别处，或者整块的那只几乎没看见：信零碎的
        let known = a.filter { l in w.contains { Blinks.over($0.box, l.box) } }.count, new = a.count - known
        if w.isEmpty || new > w.count || new == 0 && a.count > w.count * 2 { return (bits, a) }
        // 同一处记重了的（翻面翻两半）不信；整块的只是亮起来的一部分（「12」里的 1）、或者和它一样大小、只是有的认成了零碎的，才信
        guard new > 0, known * 2 < w.count * 3 else { return (whole, w) }
        let part = w.allSatisfy { l in a.contains { abs($0.t - l.t) < 0.3 && $0.box.width * $0.box.height > 1.3 * l.box.width * l.box.height && Blinks.over($0.box, l.box) } }
        let alike = a.allSatisfy { l in w.contains { Blinks.alike($0.box, l.box) } }
        return part || alike ? (bits, a) : (whole, w)
    }
}

/// 一只眼睛：看着画面，记下变了样、又变回去的地方
struct Blinks {
    /// 零碎的也认
    let loose: Bool
    /// 每隔几个点取一个来看
    static let step = 2
    struct Light: Equatable { var box: CGRect; var turn: Int; var t: Double }
    /// 一块变了颜色：在哪、从什么颜色变成什么颜色、什么时候开始变的
    private struct Mark { var box: CGRect, cells: [Int32], from: UInt32, to: UInt32, t: Double }

    /// 只看这一块（窗口里的点）；没有就看整个窗口
    let area: CGRect?
    /// 自己刚点过的地方：点下去闪的那一下不算
    var own: [(box: CGRect, t: Double)]

    private var x0 = 0, y0 = 0, cols = 0, rows = 0
    /// 停稳了的样子、现在的样子、每一点最后一次动是什么时候
    private var rest: [UInt32] = [], now: [UInt32] = [], since: [Float] = []
    /// 离开停稳的样子以后，差得最多的时候差多少、是什么颜色（亮一下马上就暗，从来没停稳过的，靠它认）
    private var high: [Int32] = [], peak: [UInt32] = [], left: [Float] = []
    private var zero = 0.0, stirring = false, stirAt = 0.0
    private var marks: [Mark] = [], turns = 0, settledAt = 0.0
    /// 两次亮之间最长暗了多久、一次最长亮了多久
    private var dark = 0.0, lit = 0.0, back = false, turnAt = 0.0

    init(loose: Bool, area: CGRect?, own: [(box: CGRect, t: Double)]) { self.loose = loose; self.area = area; self.own = own }

    @inline(__always) private static func off(_ a: UInt32, _ b: UInt32) -> Int32 {
        max(abs(Int32(a & 255) - Int32(b & 255)), max(abs(Int32(a >> 8 & 255) - Int32(b >> 8 & 255)), abs(Int32(a >> 16 & 255) - Int32(b >> 16 & 255))))
    }

    /// 新的一帧。32 位 BGRA，一个点一个像素
    mutating func see(_ base: UnsafeRawPointer, width: Int, height: Int, stride: Int, at t: Double) {
        let all = CGRect(x: 0, y: 0, width: width, height: height), r = (area ?? all).intersection(all).integral
        guard r.width >= 30, r.height >= 30 else { return }
        let c = Int(r.width) / Self.step, n = Int(r.height) / Self.step
        if c != cols || n != rows || Int(r.minX) != x0 || Int(r.minY) != y0 {
            // 第一帧，或者窗口换了大小：从头记
            self = Blinks(loose: loose, area: area, own: own)
            x0 = Int(r.minX); y0 = Int(r.minY); cols = c; rows = n
            now = [UInt32](repeating: 0, count: c * n)
            since = [Float](repeating: 0, count: c * n)
            zero = t
            _ = take(base, stride, t)
            rest = now; settledAt = t
            since = [Float](repeating: -1, count: c * n)
            high = [Int32](repeating: 0, count: c * n); peak = rest; left = since
            return
        }
        if take(base, stride, t), !stirring { stirring = true; stirAt = t }
        tick(t)
    }

    /// 把这一帧取下来；哪几点动了（慢慢变淡的也算在动）
    private mutating func take(_ base: UnsafeRawPointer, _ stride: Int, _ t: Double) -> Bool {
        var moved = false
        let (x0, y0, cols, rows, at) = (x0, y0, cols, rows, Float(t - zero))
        now.withUnsafeMutableBufferPointer { p in since.withUnsafeMutableBufferPointer { q in
            for y in 0..<rows {
                let row = (base + (y0 + y * Self.step) * stride).assumingMemoryBound(to: UInt32.self)
                for x in 0..<cols {
                    let v = row[x0 + x * Self.step] & 0xffffff, i = y * cols + x
                    if p[i] != v { if Self.off(p[i], v) > 3 { moved = true; q[i] = at }; p[i] = v }
                }
            }
        } }
        return moved
    }

    /// 停稳了的几块：记下来（一直在动、超过 0.7 秒的不等了）
    mutating func tick(_ t: Double) {
        guard stirring else { return }
        let at = Float(t - zero), late = t - stirAt > 0.7
        var state = [UInt8](repeating: 0, count: now.count), some = false     // 1 停稳了、和以前不一样；2 还在动；3 亮到顶、在往回走
        for i in now.indices {
            let d = now[i] == rest[i] ? 0 : Self.off(now[i], rest[i])
            if d > high[i] { high[i] = d; peak[i] = now[i] }
            if d >= 20, left[i] < 0 { left[i] = at }
            if high[i] >= 40, d + 20 < high[i] { state[i] = 3; some = true }
            else if at - since[i] < 0.034, since[i] >= 0 { state[i] = 2; some = true }
            else if d >= 20 { state[i] = 1; some = true } else { high[i] = 0; left[i] = -1 }
        }
        guard some else { stirring = false; return }
        if late { stirAt = t }
        var new: [Mark] = [], bits: [Bit] = [], young: [Bit] = []
        for s in state.indices where state[s] > 0 {
            var stack = [s], cells: [Int32] = [], moving = state[s] == 2, fell = 0, ax = s % cols, bx = ax, ay = s / cols, by = ay
            func took(_ j: Int) { if state[j] == 2 { moving = true } else if state[j] == 3 { fell += 1 }; state[j] = 0 }
            func go(_ j: Int) { if state[j] > 0 { took(j); stack.append(j) } }
            took(s)
            while let i = stack.popLast() {
                cells.append(Int32(i))
                let x = i % cols, y = i / cols
                ax = min(ax, x); bx = max(bx, x); ay = min(ay, y); by = max(by, y)
                if x > 0 { go(i - 1) }
                if x + 1 < cols { go(i + 1) }
                if y > 0 { go(i - cols); if loose, x > 0 { go(i - cols - 1) }; if loose, x + 1 < cols { go(i - cols + 1) } }
                if y + 1 < rows { go(i + cols); if loose, x > 0 { go(i + cols - 1) }; if loose, x + 1 < cols { go(i + cols + 1) } }
            }
            // 亮到顶、在往回走：按最亮的样子记一次，回去的那一下另外记
            let top = fell * 2 > cells.count
            if moving && !top && !late {
                if loose { young.append(Bit(cells: [], ax: ax, ay: ay, bx: bx, by: by, top: top)) }
                continue
            }
            if let m = mark(cells, ax, ay, bx, by, to: top ? peak : now) { new.append(m); settle(cells, top); continue }
            var b = Bit(cells: cells, ax: ax, ay: ay, bx: bx, by: by, top: top)
            b.ring = loose && closed(b)
            // 只是一条细的：翻面翻到一半，等一等旁边的
            if !late, !b.ring, at - cells.reduce(at, { let l = left[Int($1)]; return l < 0 ? $0 : min($0, l) }) < 0.2 { young.append(b) } else { bits.append(b) }
        }
        // 一个图标的几笔差一点点时间的，凑齐了一起记
        if !late, !young.isEmpty { bits.removeAll { b in !b.ring && young.contains { b.near($0) } && at - b.cells.reduce(at) { let l = left[Int($1)]; return l < 0 ? $0 : min($0, l) } < 0.26 } }
        if loose { new += gather(bits) }
        for b in bits { settle(b.cells, b.top) }
        add(new, t)
    }

    /// 记过了：现在的样子就是停稳的样子
    private mutating func settle(_ cells: [Int32], _ top: Bool) {
        for c in cells { let i = Int(c); rest[i] = top ? peak[i] : now[i]; high[i] = 0; peak[i] = rest[i]; left[i] = -1 }
    }

    private mutating func add(_ new: [Mark], _ t: Double) {
        guard !new.isEmpty else { return }
        // 前后不到 0.05 秒的算同一次
        let same = turns > 0 && t - turnAt < 0.05
        // 这一次全是变回最初的样子：灯都灭了
        let returned = new.allSatisfy { m in
            guard let f = marks.first(where: { Self.over($0.box, m.box) }) else { return false }
            let fading = f.t - zero < 0.15 || mine(f)
            // 一眨眼就开始变的，是上一次的亮还在褪色：褪完的才是最初的样子
            let base = fading ? f.to : f.from
            let most = marks.reduce(Self.off(base, m.from)) { Self.over($1.box, m.box) ? max($0, Self.off(base, $1.to)) : $0 }
            return Self.off(base, m.to) < max(20, most * 35 / 100)
        }
        if same { back = back && returned } else {
            if turns > 0 { if back { dark = max(dark, t - turnAt) } else { lit = max(lit, t - turnAt) } }
            turns += 1
            back = returned
            turnAt = t
        }
        settledAt = t
        marks += new
        if marks.count > 1200 { marks.removeFirst(300) }
    }

    /// 零碎的一片：一圈边、一笔字、一条纹
    private struct Bit { var cells: [Int32], ax, ay, bx, by: Int, top: Bool
        /// 围成一圈、中间空的，本身就是完整的一个
        var ring = false
        func near(_ o: Bit) -> Bool { o.ax <= bx + 5 && ax <= o.bx + 5 && o.ay <= by + 5 && ay <= o.by + 5 } }

    /// 同时变的零碎几片，挨得近的合成一个；一直在跳的数字、换了一句话，不算（见 together）
    private func gather(_ bits: [Bit]) -> [Mark] {
        guard !bits.isEmpty, bits.count < 400 else { return [] }
        var g = bits, k = 0
        while k < g.count {
            if let j = g.indices.first(where: { $0 > k && g[$0].top == g[k].top && !(g[$0].ring && g[k].ring) && g[k].near(g[$0]) }) {
                let b = g.remove(at: j)
                g[k].cells += b.cells; g[k].ring = g[k].ring || b.ring
                g[k].ax = min(g[k].ax, b.ax); g[k].ay = min(g[k].ay, b.ay); g[k].bx = max(g[k].bx, b.bx); g[k].by = max(g[k].by, b.by)
                k = 0
            } else { k += 1 }
        }
        return g.compactMap { mark($0.cells, $0.ax, $0.ay, $0.bx, $0.by, to: $0.top ? peak : now, bits: true) }
    }

    /// 是不是围成一圈：从外面进不去的地方占了大半
    private func closed(_ b: Bit) -> Bool {
        let w = b.bx - b.ax + 3, h = b.by - b.ay + 3
        guard w * Self.step >= 28, h * Self.step >= 28, b.cells.count >= w + h else { return false }
        var seen = [Bool](repeating: false, count: w * h), stack = [0], n = 0
        for c in b.cells { seen[(Int(c) / cols - b.ay + 1) * w + Int(c) % cols - b.ax + 1] = true }
        seen[0] = true
        while let i = stack.popLast() {
            n += 1
            let x = i % w, y = i / w
            for (j, ok) in [(i - 1, x > 0), (i + 1, x + 1 < w), (i - w, y > 0), (i + w, y + 1 < h)] where ok && !seen[j] { seen[j] = true; stack.append(j) }
        }
        return (w * h - n) * 100 >= (w - 2) * (h - 2) * 55
    }

    /// 是不是平的一片：九成的点颜色差不多
    private static func flat(_ p: [UInt32], _ cells: [Int32]) -> Bool {
        let m = mean(p, cells)
        return cells.reduce(0) { $0 + (off(p[Int($1)], m) <= 28 ? 1 : 0) } * 10 >= cells.count * 9
    }

    /// 是不是往同一个方向变的：有的变亮、有的变暗，是换了内容（数字跳了一下），不是亮了
    private func together(_ to: [UInt32], _ cells: [Int32], _ most: Int) -> Bool {
        var sum = [0, 0, 0], way = [0, 0, 0]
        for c in cells { for k in 0..<3 { let d = Int(to[Int(c)] >> (8 * k) & 255) - Int(rest[Int(c)] >> (8 * k) & 255); sum[k] += d; way[k] += abs(d) } }
        return (0..<3).contains { way[$0] >= cells.count * 12 && abs(sum[$0]) * 100 >= way[$0] * most }
    }

    /// 整块的才算（字的笔画、细线、整页换掉的不算）；bits：零碎的几片合起来的
    private func mark(_ cells: [Int32], _ ax: Int, _ ay: Int, _ bx: Int, _ by: Int, to: [UInt32], bits: Bool = false) -> Mark? {
        let w = bx - ax + 1, h = by - ay + 1, st = CGFloat(Self.step)
        guard max(w, h) * Self.step >= 14, min(w, h) * Self.step >= (bits ? 10 : 14), bits || cells.count * 100 >= w * h * 55, w * h * 100 < cols * rows * 40 else { return nil }
        let some = cells.count <= 200 ? cells : Swift.stride(from: 0, to: cells.count, by: cells.count / 100).map { cells[$0] }
        guard together(to, some, bits ? 85 : 60) || Self.flat(rest, some) || Self.flat(to, some) else { return nil }
        return Mark(box: CGRect(x: CGFloat(x0) + CGFloat(ax) * st, y: CGFloat(y0) + CGFloat(ay) * st, width: CGFloat(w) * st, height: CGFloat(h) * st),
                    cells: some, from: Self.mean(rest, some), to: Self.mean(to, some), t: zero + Double(some.map { left[Int($0)] }.filter { $0 >= 0 }.min() ?? Float(settledAt - zero)))
    }

    /// 自己刚点的那一下引起的：整块马上变的；或者只是一部分（点了会翻面的，翻到一半）
    private func mine(_ m: Mark) -> Bool {
        own.contains { o in
            let part = m.box.width * m.box.height < 0.8 * o.box.width * o.box.height
            return m.t - o.t < (part ? 0.6 : 0.22) && Self.over(o.box, m.box)
        }
    }

    /// 差不多一样大
    static func alike(_ a: CGRect, _ b: CGRect) -> Bool { abs(a.width - b.width) <= 0.25 * max(a.width, b.width) && abs(a.height - b.height) <= 0.25 * max(a.height, b.height) }

    static func over(_ a: CGRect, _ b: CGRect) -> Bool {
        let i = a.intersection(b)
        return !i.isNull && i.width * i.height > 0.4 * min(a.width * a.height, b.width * b.height)
    }

    /// 紧挨着、一样宽（一样高）的两条：同一块东西的上下两半
    private static func joined(_ a: CGRect, _ b: CGRect) -> Bool {
        let e = CGFloat(step) * 2
        return abs(a.minX - b.minX) <= e && abs(a.maxX - b.maxX) <= e && max(a.minY, b.minY) - min(a.maxY, b.maxY) <= e
            || abs(a.minY - b.minY) <= e && abs(a.maxY - b.maxY) <= e && max(a.minX, b.minX) - min(a.maxX, b.maxX) <= e
    }

    private static func mean(_ p: [UInt32], _ cells: [Int32]) -> UInt32 {
        var r = 0, g = 0, b = 0
        for c in cells { let v = p[Int(c)]; b += Int(v & 255); g += Int(v >> 8 & 255); r += Int(v >> 16 & 255) }
        let n = max(1, cells.count)
        return UInt32(r / n) << 16 | UInt32(g / n) << 8 | UInt32(b / n)
    }

    /// 亮过、现在已经暗下去的几块，按先后；一起亮的 turn 一样，从上到下、从左到右。
    /// 「原来的样子」以最后安静下来的为准：开始记的时候，上一次的亮可能还没褪完
    var lights: [Light] {
        var out: [(l: Light, n: Int32, half: Bool, to: UInt32)] = [], open: [(box: CGRect, n: Int, t: Double)] = [], top: Int32 = 0
        for m in marks {
            let end = Self.mean(rest, m.cells), was = Self.off(m.from, end), new = Self.off(m.to, end)
            if new < max(20, was * 35 / 100) {
                // 灭了。没有真的回到原来的颜色，就可能是翻面翻到一半、露出了底
                open.removeAll { o in
                    guard Self.over(o.box, m.box) else { return false }
                    if o.n >= 0 { out[o.n].half = new >= 12 }
                    return true
                }
                continue
            }
            if new < was { continue }
            // 从暗的样子亮起来、又隔了一会儿的：前一次早就灭了（整页一起换掉的时候，灭的那一下没有单独记）
            if was < max(20, new * 35 / 100) { open.removeAll { m.t - $0.t > 0.3 && Self.over($0.box, m.box) } }
            // 慢慢亮起来的，中间记过一下：还是同一次，亮度按最亮的时候算
            if let k = open.firstIndex(where: { Self.over($0.box, m.box) }) {
                let o = open[k]
                open[k].t = m.t
                if o.n >= 0 { if new > out[o.n].n { out[o.n].n = new; out[o.n].to = m.to }; top = max(top, new) }
                continue
            }
            open.append((m.box, -1, m.t))
            if mine(m) { continue }
            // 翻面的格子露一下底，再一半一半地亮起来：一转眼同一个地方又亮，还是同一次
            if let k = out.lastIndex(where: { o in
                let part = m.box.width * m.box.height < 0.8 * o.l.box.width * o.l.box.height
                return m.t - o.l.t < (o.half ? 0.6 : part ? 0.45 : 0.25) && Self.over(o.l.box, m.box) || m.t - o.l.t < 0.25 && Self.joined(o.l.box, m.box)
            }) {
                out[k].l.box = out[k].l.box.union(m.box); if new > out[k].n { out[k].n = new; out[k].to = m.to }; top = max(top, new)
                open[open.count - 1].n = k
                continue
            }
            open[open.count - 1].n = out.count
            out.append((Light(box: m.box, turn: 0, t: m.t), new, false, m.to)); top = max(top, new)
        }
        // 比别的亮淡得多的（鼠标移过去变一点点颜色这类）不算；别处一样大小的亮成一样的颜色、这里只是原来就差不多的，算
        // 开始亮的时候相差不到 0.05 秒的是一起亮的
        let best = out.filter { $0.n * 100 >= top * 35 }
        var bright: [Light] = out.filter { o in o.n * 100 >= top * 35 || best.contains { Self.off($0.to, o.to) < 20 && Self.alike($0.l.box, o.l.box) } && !best.contains { Self.over($0.l.box, o.l.box) } }.map { $0.l }.sorted { $0.t < $1.t }, turn = 0
        for i in bright.indices {
            if i == 0 || bright[i].t - bright[i - 1].t >= 0.05 { turn += 1 }
            bright[i].turn = turn
        }
        return bright.sorted { (a: Light, b: Light) -> Bool in
            if a.turn != b.turn { return a.turn < b.turn }
            if abs(a.box.midY - b.box.midY) > 8 { return a.box.midY < b.box.midY }
            return a.box.midX < b.box.midX
        }
    }

    var stirs: Int { turns }

    /// 都暗下去、又安静了一会儿（比中间暗的时候久得多）
    func quiet(at t: Double) -> Bool { turns > 0 && t - settledAt >= (back ? min(4, max(0.9, dark * 2.2)) : min(6, max(2.5, lit * 2.2))) }
}
