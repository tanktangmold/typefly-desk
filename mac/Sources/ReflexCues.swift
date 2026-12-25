import AppKit
import CoreMedia

// MARK: - 同时盯几件事（0.19.24）：AI 一次给几条「看到什么 → 做什么」，这台 Mac 自己看、自己做
//
// 不只是游戏：一直点「下一步」直到出现「完成」、广告一能「跳过」就点、看到哪种颜色点哪个按钮、出现偶数按空格、
// 光标一直留在会动的那一块里……这些都是「看到就做」，每一下都去问 AI 就慢了。
// 看颜色、看变化、比样子：每一帧（每秒约 60 次）；看字：画面一变就读一遍控件（读不到再认字）。
// 付款、删除、发送、密码这类照样不碰；只认方向键、字母、数字、空格。

struct ReflexCue: Equatable {
    enum When: Equatable {
        case color(UInt32)          // 这种颜色的东西出来了
        case text(String)           // 这几个字出来了；/…/ 是规则式（比如 /[02468]$/ 是偶数）
        case change                 // 这一块变了
        case same                   // 这一块里的东西和哪个按钮长得一样
        case keep(UInt32, UInt32)   // 让第一种颜色的东西一直留在第二种颜色的那一块上
        case lights                 // 几块依次亮起来、又暗下去（见 LightLog）
    }
    enum Act: Equatable {
        case it                     // 点它自己
        case items([Int])           // 点这个编号（same：在这几个里挑）
        case points([CGPoint])      // 点这个位置（截图上的点）
        case key(String)            // 按一下
        case hold([String])         // 按住、松开：往左、往右（或者往上、往下）
        case again                  // 亮过的那几块，按同样的顺序再点一遍
    }
    var when: When, act: Act
    /// 只看这一块（截图上的点）；没有就看整个窗口
    var area: CGRect?

    init?(_ o: [String: Any]) {
        guard let w = (o["when"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !w.isEmpty, w.count <= 60,
              let d = (o["do"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        func hex(_ s: Substring) -> UInt32? { s.count == 7 && s.first == "#" ? UInt32(s.dropFirst(), radix: 16) : nil }
        if let a = o["area"] as? [Any] {
            let n = a.compactMap { ($0 as? NSNumber)?.doubleValue }
            guard n.count == 4, n[2] >= 4, n[3] >= 4 else { return nil }
            area = CGRect(x: n[0], y: n[1], width: n[2], height: n[3])
        }
        let parts = w.lowercased().split(separator: " ")
        if let c = hex(w[...]) { when = .color(c) }
        else if parts.count == 4, parts[0] == "keep", parts[2] == "on", let a = hex(parts[1]), let b = hex(parts[3]) { when = .keep(a, b) }
        else if w.lowercased() == "change" { when = .change }
        else if w.lowercased() == "same" { when = .same }
        else if w.lowercased() == "lights" { when = .lights }
        else {
            if w.count > 2, w.hasPrefix("/"), w.hasSuffix("/") { guard (try? NSRegularExpression(pattern: String(w.dropFirst().dropLast()))) != nil else { return nil } }
            // 要点的字是付款、删除、发送、密码这类：这条不要
            else if GuideStep.isRisky(w) || GuideStep.isSecret(w) { return nil }
            when = .text(w)
        }
        let v = d.split(whereSeparator: { " ,;".contains($0) }).map(String.init)
        switch v.first?.lowercased() {
        case "click" where v.count == 2 && v[1].lowercased() == "it": act = .it
        case "click":
            let n = v.dropFirst().compactMap { Int($0) }
            guard !n.isEmpty, n.count == v.count - 1, n.count <= 12, n.allSatisfy({ $0 >= 0 }) else { return nil }
            act = .items(n)
        case "at":
            // at 320x540：没有编号的，给位置
            let p = v.dropFirst().compactMap { s -> CGPoint? in
                let n = s.lowercased().split(separator: "x").compactMap { Double($0) }
                return n.count == 2 ? CGPoint(x: n[0], y: n[1]) : nil
            }
            guard !p.isEmpty, p.count == v.count - 1, p.count <= 12 else { return nil }
            act = .points(p)
        case "press" where v.count == 2 && ReflexRule.keyOK(v[1]): act = .key(v[1])
        case "hold" where v.count == 3 && v.dropFirst().allSatisfy(ReflexRule.keyOK): act = .hold(Array(v.dropFirst()))
        case "repeat" where v.count == 1: act = .again
        default: return nil
        }
        // 配得上的才要
        switch (when, act) {
        case (.keep, .hold), (.lights, .again): break
        case (.keep, _), (_, .hold), (.lights, _), (_, .again): return nil
        case (.same, .items(let n)): guard n.count > 1, area != nil else { return nil }
        case (.same, .points(let p)): guard p.count > 1, area != nil else { return nil }
        case (.same, _): return nil
        case (.change, .it): return nil
        case (.change, _): guard area != nil else { return nil }
        case (_, .items(let n)): guard n.count == 1 else { return nil }
        case (_, .points(let p)): guard p.count == 1 else { return nil }
        default: break
        }
    }

    var object: [String: Any] {
        var o: [String: Any] = [:]
        func h(_ c: UInt32) -> String { String(format: "#%06x", c) }
        switch when {
        case .color(let c): o["when"] = h(c)
        case .text(let t): o["when"] = t
        case .change: o["when"] = "change"
        case .same: o["when"] = "same"
        case .keep(let a, let b): o["when"] = "keep \(h(a)) on \(h(b))"
        case .lights: o["when"] = "lights"
        }
        switch act {
        case .it: o["do"] = "click it"
        case .items(let n): o["do"] = "click " + n.map(String.init).joined(separator: ",")
        case .points(let p): o["do"] = "at " + p.map { "\(Int($0.x))x\(Int($0.y))" }.joined(separator: ",")
        case .key(let k): o["do"] = "press " + k
        case .hold(let k): o["do"] = "hold " + k.joined(separator: ",")
        case .again: o["do"] = "repeat"
        }
        if let a = area { o["area"] = [Int(a.minX), Int(a.minY), Int(a.width), Int(a.height)] }
        return o
    }
}

struct ReflexCues: Equatable {
    static let word = "typefly-cues", maxRules = 8
    var cues: [ReflexCue]
    /// 出现这几个字就停
    var until = ""
    var start = -1
    var most: Double = 60

    /// 有一条看不懂就整个不要（少盯一件，做出来的就是错的）
    init?(rules: [[String: Any]], until: String = "", start: Int = -1, most: Double = 60) {
        let c = rules.compactMap(ReflexCue.init)
        guard !c.isEmpty, c.count == rules.count, c.count <= Self.maxRules else { return nil }
        cues = c
        self.until = String(until.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        self.start = start
        self.most = min(180, max(3, most))
    }

    /// 走命令那条路（和 watch 一样）：写成一行，跑的时候再读回来
    var line: String? {
        let o: [String: Any] = ["r": cues.map(\.object), "u": until, "s": start, "m": most]
        guard let d = try? JSONSerialization.data(withJSONObject: o, options: [.withoutEscapingSlashes, .sortedKeys]) else { return nil }
        let s = Self.word + " " + d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        return s.count <= Commands.maxLength ? s : nil
    }
    init?(line: String) {
        let p = line.split(separator: " ")
        guard p.count == 2, p[0] == Self.word else { return nil }
        var s = p[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        s += String(repeating: "=", count: (4 - s.count % 4) % 4)
        guard let d = Data(base64Encoded: s), let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any], let r = o["r"] as? [[String: Any]] else { return nil }
        self.init(rules: r, until: o["u"] as? String ?? "", start: (o["s"] as? NSNumber)?.intValue ?? -1, most: (o["m"] as? NSNumber)?.doubleValue ?? 60)
    }
}

/// 一块画面里的东西是什么样子：什么颜色、什么形状（不管多大、在哪）
struct ReflexShape: Equatable {
    static let side = 16
    var red = 0.0, green = 0.0, blue = 0.0
    var grid: [Double] = []
    var box = CGRect.zero

    /// 从一块画面里分出「底」和「东西」。底是边上最多的那种颜色；没有东西是 nil
    init?(_ base: UnsafeRawPointer, width: Int, height: Int, stride: Int, area: CGRect) {
        let r = area.intersection(CGRect(x: 0, y: 0, width: width, height: height)).integral
        guard r.width >= 8, r.height >= 8 else { return nil }
        let x0 = Int(r.minX), x1 = Int(r.maxX) - 1, y0 = Int(r.minY), y1 = Int(r.maxY) - 1
        @inline(__always) func at(_ x: Int, _ y: Int) -> UInt32 { (base + y * stride).assumingMemoryBound(to: UInt32.self)[x] & 0xffffff }
        var edge: [UInt32: Int] = [:]
        for x in Swift.stride(from: x0, through: x1, by: 2) { edge[at(x, y0) & 0xf8f8f8, default: 0] += 1; edge[at(x, y1) & 0xf8f8f8, default: 0] += 1 }
        for y in Swift.stride(from: y0, through: y1, by: 2) { edge[at(x0, y) & 0xf8f8f8, default: 0] += 1; edge[at(x1, y) & 0xf8f8f8, default: 0] += 1 }
        guard let ground = edge.max(by: { $0.value < $1.value })?.key else { return nil }
        var a = x1, b = x0, c = y1, d = y0, n = 0, sr = 0.0, sg = 0.0, sb = 0.0
        for y in y0...y1 { for x in x0...x1 {
            let v = at(x, y)
            guard Self.differ(v, ground) else { continue }
            n += 1; a = min(a, x); b = max(b, x); c = min(c, y); d = max(d, y)
            sb += Double(v & 255); sg += Double(v >> 8 & 255); sr += Double(v >> 16 & 255)
        } }
        guard n >= 30, b - a >= 5, d - c >= 5 else { return nil }
        red = sr / Double(n); green = sg / Double(n); blue = sb / Double(n)
        box = CGRect(x: a, y: c, width: b - a + 1, height: d - c + 1)
        // 按长边放进 16×16 的格子里，看每格盖住了多少
        let s = Self.side, long = Double(max(b - a, d - c) + 1), ox = (long - Double(b - a + 1)) / 2, oy = (long - Double(d - c + 1)) / 2
        var hit = [Double](repeating: 0, count: s * s), all = [Double](repeating: 0, count: s * s)
        for y in c...d { for x in a...b {
            let i = min(s - 1, Int((Double(y - c) + oy) / long * Double(s))) * s + min(s - 1, Int((Double(x - a) + ox) / long * Double(s)))
            all[i] += 1
            if Self.differ(at(x, y), ground) { hit[i] += 1 }
        } }
        grid = zip(hit, all).map { $1 > 0 ? $0 / $1 : 0 }
    }

    private static func differ(_ a: UInt32, _ b: UInt32) -> Bool {
        max(abs(Int(a & 255) - Int(b & 255)), abs(Int(a >> 8 & 255) - Int(b >> 8 & 255)), abs(Int(a >> 16 & 255) - Int(b >> 16 & 255))) >= 36
    }

    /// 有多像（0…1）：颜色和形状都要像
    func like(_ o: ReflexShape) -> Double {
        let d = (pow(red - o.red, 2) + pow(green - o.green, 2) + pow(blue - o.blue, 2)).squareRoot() / 441
        var both = 0.0, any = 0.0
        for i in grid.indices { both += min(grid[i], o.grid[i]); any += max(grid[i], o.grid[i]) }
        return max(0, 1 - d * 2.2) * (0.35 + 0.65 * (any > 0 ? both / any : 0))
    }
}

/// 这种颜色的东西一出来就点：同时有好几个，也一个一个点；每一个分开记点过几次。开始以前就有的是界面，不点
struct ReflexTouch {
    struct Pick { var at: CGPoint, center: CGPoint, tries: Int, size: Int }
    private(set) var seen = 0
    private var before: [CGRect] = [], last: [(center: CGPoint, size: Int)] = [], frameAt = 0.0
    private var tried: [(center: CGPoint, t: Double, tries: Int, near: Double)] = []
    /// 那里说是写着字的按钮、没点成的：刚换了一页，控件的清单会慢一点。过 0.35 秒再看，最多看 8 次
    private var held: [(center: CGPoint, t: Double, times: Int)] = []

    mutating func snapshot(_ boxes: [CGRect]) { before = boxes }

    /// 看一帧：这一帧该点哪个（两帧都看到了才算）；alive：有要理的东西；still：做完那一下以后整个窗口一点没变
    mutating func look(_ blobs: [ReflexBlob], at t: Double, still: () -> Bool) -> (pick: Pick?, alive: Bool) {
        let dt = min(0.12, max(0.004, t - frameAt)), prev = last
        frameAt = t
        last = blobs.map { ($0.center, $0.count) }
        var best: Pick?, alive = false
        for b in blobs {
            if before.contains(where: { CueMind.near($0, CueMind.box(b)) }) { continue }
            let c = b.center
            guard let p = prev.min(by: { hypot($0.center.x - c.x, $0.center.y - c.y) < hypot($1.center.x - c.x, $1.center.y - c.y) }),
                  hypot(p.center.x - c.x, p.center.y - c.y) < max(8, 1500 * dt), abs(p.size - b.count) * 100 <= 15 * max(p.size, b.count) else { seen += 1; alive = true; continue }
            var tries = 0
            if let i = tried.firstIndex(where: { hypot($0.center.x - c.x, $0.center.y - c.y) < 8 }) {
                tried[i].near = t
                tries = tried[i].tries
                if tries >= 2 { continue }
                // 平时的按钮：点过了，窗口也变了，就是收到了；东西还留在那里也不再等它（几秒后交回 AI）
                if tries > 0, seen <= 3, t - tried[i].t >= 1.2, !still() { continue }
                alive = true
                if let h = held.first(where: { hypot($0.center.x - c.x, $0.center.y - c.y) < 8 }), t - h.t < 0.35 { continue }
                // 还在：没收到，再来一次。只出来一两个的（平时的按钮）慢一点，而且要整个窗口一点没变才来第二下
                if tries > 0, t - tried[i].t < (seen > 3 ? 0.5 : 1.2) { continue }
            }
            alive = true
            // 没点过的先点，再点大的
            if let k = best, (k.tries, -k.size) <= (tries, -b.count) { continue }
            // 在动的：往前估一点（送到要约 50 毫秒）
            let on = b.inside ?? c
            best = Pick(at: CGPoint(x: on.x + (c.x - p.center.x) / dt * 0.05, y: on.y + (c.y - p.center.y) / dt * 0.05), center: c, tries: tries, size: b.count)
        }
        // 那里已经没有东西了：忘掉，以后同一个地方再出来的是新的
        tried.removeAll { t - $0.near > 0.1 }
        return (best, alive)
    }

    mutating func took(_ p: Pick, at t: Double) {
        tried.removeAll { hypot($0.center.x - p.center.x, $0.center.y - p.center.y) < 8 }
        tried.append((p.center, t, p.tries + 1, t))
    }

    /// 没点成（那里是写着字的按钮，或者没送到）：不算点过
    mutating func undo(_ p: Pick, at t: Double) {
        let near = { (c: CGPoint) in hypot(c.x - p.center.x, c.y - p.center.y) < 8 }
        let times = (held.first { near($0.center) }?.times ?? 0) + 1
        held.removeAll { near($0.center) || t - $0.t > 5 }
        held.append((p.center, t, times))
        guard times < 8, let i = tried.firstIndex(where: { near($0.center) }) else { return }
        tried[i].tries = p.tries
    }
}

/// 盯着的一局：每一帧在这里看（只算和决定，不碰屏幕，方便单独核对）
struct CueMind {
    /// 一条规则在窗口里的样子：看哪一块、点哪里（窗口里的点）
    struct Live {
        var cue: ReflexCue
        var area: CGRect?
        var targets: [CGRect] = []
        var sight: ReflexSight?, zone: ReflexSight?
        /// 做那一下的时候整个窗口的样子（隔几个点取一个）：别处变了就是收到了，不再来第二下
        var atAct: [UInt32] = []
        // 现在看到的
        var seen: CGRect?, since = 0.0, frames = 0, gone = 0.0
        var actedAt: Double?, tries = 0
        var reference: [UInt32] = [], refAt = 0.0
        /// 「看到这个颜色就点它」：好几个一起出来也行
        var touch: ReflexTouch?, picked: ReflexTouch.Pick?
        var acted = 0, sightings = 0
        var pick = 0, last: ReflexShape?
        var held = -1, missing = 0.0
        /// 「亮过的再点一遍」：记着哪几块亮过；正在点的时候不看
        var lights: LightLog?, repeating = false
    }
    enum Out: Equatable { case click(Int, CGPoint), key(Int), hold(Int, Int), again(Int, [CGRect]) }
    var live: [Live]
    /// 一开始就在画面上的（没说看哪一块的规则，不理这些）
    private var before: [Int: [CGRect]] = [:]
    private var ready = false
    private(set) var lastSeen: Double?
    /// 网页那一块：看「有没有反应」时只看这里（光标离开地址栏，工具栏自己也会变样）。nil 是整个窗口
    var page: CGRect?

    init(_ l: [Live]) {
        live = l
        for i in live.indices { if case .color = live[i].cue.when, live[i].cue.act == .it { live[i].touch = ReflexTouch() } }
        for i in live.indices where live[i].cue.when == .lights { live[i].lights = LightLog(area: live[i].area) }
    }

    /// 现在画面上的都是界面
    mutating func snapshot(_ base: UnsafeRawPointer, width: Int, height: Int, stride: Int) {
        for i in live.indices {
            switch live[i].cue.when {
            case .color:
                guard live[i].area == nil else { break }
                before[i] = found(i, live[i].sight, base, width, height, stride).map(Self.box)
                let boxes = before[i] ?? []
                live[i].touch?.snapshot(boxes)
            default: break
            }
        }
        ready = true
    }

    static func box(_ b: ReflexBlob) -> CGRect { CGRect(x: CGFloat(b.x0), y: CGFloat(b.y0), width: CGFloat(b.width), height: CGFloat(b.height)) }

    /// 那一块里这种颜色的东西（大的在前；坐标换回整个窗口的）
    private func found(_ i: Int, _ sight: ReflexSight?, _ base: UnsafeRawPointer, _ width: Int, _ height: Int, _ stride: Int) -> [ReflexBlob] {
        guard let sight else { return [] }
        let all = CGRect(x: 0, y: 0, width: width, height: height), r = (live[i].area ?? all).intersection(all).integral
        guard r.width >= 4, r.height >= 4 else { return [] }
        let dx = Int32(r.minX), dy = Int32(r.minY)
        return sight.blobs(base + Int(r.minY) * stride + Int(r.minX) * 4, width: Int(r.width), height: Int(r.height), stride: stride).map { b in
            var b = b
            // 叠在一起、弯着的：正中间可能是空的，换成里面最宽那一行的中间
            let c = b.center, y = Int32(c.y), x = Int32(c.x)
            if !b.runs.contains(where: { $0.y == y && $0.a <= x && x <= $0.b }), let r = b.runs.max(by: { $0.b - $0.a < $1.b - $1.a }) {
                b.inside = CGPoint(x: CGFloat(r.a + r.b + 1) / 2 + CGFloat(dx), y: CGFloat(r.y) + 0.5 + CGFloat(dy))
            }
            b.x0 += dx; b.x1 += dx; b.y0 += dy; b.y1 += dy
            b.runs = []
            return b
        }.sorted { $0.count > $1.count }
    }

    static func near(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 3 && abs(a.minY - b.minY) < 3 && abs(a.maxX - b.maxX) < 3 && abs(a.maxY - b.maxY) < 3
    }

    /// 看一帧。free：手上没有正在点的一下
    mutating func look(_ base: UnsafeRawPointer, width: Int, height: Int, stride: Int, at t: Double, free: Bool) -> [Out] {
        guard ready else { return [] }
        var out: [Out] = [], free = free
        // 出来就点的：每条都看一遍，先点没点过的、大的
        var best: (i: Int, pick: ReflexTouch.Pick)?
        for i in live.indices where live[i].touch != nil {
            let was = live[i].atAct
            let blobs = found(i, live[i].sight, base, width, height, stride)
            guard var touch = live[i].touch else { continue }
            let r = touch.look(blobs, at: t, still: { Self.same(was, Self.sample(base, width, height, stride, page)) })
            live[i].touch = touch
            if r.alive { lastSeen = t }
            live[i].sightings = touch.seen
            if let p = r.pick, best.map({ (p.tries, -p.size) < ($0.pick.tries, -$0.pick.size) }) ?? true { best = (i, p) }
        }
        if free, let b = best {
            free = false
            live[b.i].touch?.took(b.pick, at: t)
            live[b.i].picked = b.pick
            live[b.i].acted += 1
            live[b.i].atAct = sample(base, width, height, stride)
            out.append(.click(b.i, b.pick.at))
        }
        for i in live.indices where live[i].lights != nil && !live[i].repeating {
            live[i].lights?.see(base, width: width, height: height, stride: stride, at: t)
            if let o = again(i, at: t, free: free) { free = false; out.append(o) }
        }
        for i in live.indices where live[i].touch == nil {
            var hit: CGRect?, pick = 0
            switch live[i].cue.when {
            case .text, .lights: continue
            case .keep:
                if let h = steer(i, base, width, height, stride, t) { out.append(.hold(i, h)) }
                continue
            case .color:
                // 要点的那几个按钮自己也是这个颜色：不算
                let buttons = live.flatMap(\.targets)
                hit = found(i, live[i].sight, base, width, height, stride).map(Self.box).first { b in
                    !buttons.contains { $0.contains(CGPoint(x: b.midX, y: b.midY)) || b.contains(CGPoint(x: $0.midX, y: $0.midY)) && $0.width * $0.height * 3 > b.width * b.height }
                        && !(before[i] ?? []).contains { Self.near($0, b) }
                }
            case .change: hit = changed(i, base, width, height, stride, t)
            case .same:
                guard let a = live[i].area, let s = ReflexShape(base, width: width, height: height, stride: stride, area: a) else { break }
                // 点过了、还是那一个：不用再比
                if let was = live[i].seen, live[i].actedAt != nil, hypot(was.midX - s.box.midX, was.midY - s.box.midY) < 4, abs(was.width - s.box.width) < 4,
                   let k = live[i].last, k.like(s) > 0.9 { hit = s.box; pick = live[i].pick; break }
                // 按钮现在是什么样子，现看（每次换位置的也对得上）
                let looks = live[i].targets.map { t in
                    [t.insetBy(dx: -6, dy: -6), t.insetBy(dx: max(3, t.width * 0.14), dy: max(3, t.height * 0.14))]
                        .compactMap { ReflexShape(base, width: width, height: height, stride: stride, area: $0) }
                }
                let scores = looks.map { $0.map { $0.like(s) }.max() ?? 0 }
                let order = scores.indices.sorted { scores[$0] > scores[$1] }
                // 像、而且比第二个像得多，才算
                if let k = order.first, scores[k] >= 0.62, order.count < 2 || scores[k] - scores[order[1]] >= 0.08 { hit = s.box; pick = k; live[i].pick = k; live[i].last = s }
            }
            guard let hit else {
                // 三帧没看到：走了，下一个是新的
                if live[i].seen != nil, t - live[i].gone > 0.045 { live[i].seen = nil; live[i].actedAt = nil; live[i].tries = 0; live[i].frames = 0 }
                continue
            }
            lastSeen = t
            // 同一个，还是换了一个（一下跳到别处去的是新的）
            if let was = live[i].seen, hypot(was.midX - hit.midX, was.midY - hit.midY) < max(24, was.width) { live[i].frames += 1 }
            else { live[i].since = t; live[i].frames = 1; live[i].actedAt = nil; live[i].tries = 0; live[i].sightings += 1 }
            live[i].seen = hit
            live[i].gone = t
            guard live[i].frames >= 2 else { continue }
            // 还在：1.2 秒了、整个窗口一点没变，说明没收到，再来一次
            if let a = live[i].actedAt { guard t - a > 1.2, live[i].tries < 2, Self.same(live[i].atAct, sample(base, width, height, stride)) else { continue } }
            switch live[i].cue.act {
            case .key: out.append(.key(i))
            case .hold, .again: continue
            case .it: guard free else { continue }; free = false; out.append(.click(i, CGPoint(x: hit.midX, y: hit.midY)))
            case .items, .points:
                guard free, live[i].targets.indices.contains(pick) else { continue }
                free = false
                out.append(.click(i, CGPoint(x: live[i].targets[pick].midX, y: live[i].targets[pick].midY)))
            }
            live[i].actedAt = t; live[i].tries += 1; live[i].acted += 1
            live[i].atAct = sample(base, width, height, stride)
        }
        return out
    }

    /// 亮完了没有：亮完了就交出要再点一遍的几个位置
    private mutating func again(_ i: Int, at t: Double, free: Bool) -> Out? {
        guard let log = live[i].lights, !live[i].repeating else { return nil }
        if log.stirs != live[i].frames { live[i].frames = log.stirs; lastSeen = t }
        guard free, log.over(at: t) else { return nil }
        let all = log.lights
        live[i].sightings += all.count
        guideLog.info("cues: rule \(i + 1) lights \(all.map { String(format: "%d@%.0f,%.0f+%.2f", $0.turn, $0.box.midX, $0.box.midY, $0.t - all[0].t) }.joined(separator: " "), privacy: .public)")
        live[i].acted += 1
        live[i].repeating = true
        lastSeen = t
        return .again(i, all.map(\.box))
    }
    /// 画面不动的时候不来新的一帧：隔一会儿自己看一眼亮完了没有
    mutating func pulse(at t: Double, free: Bool) -> Out? {
        for i in live.indices where live[i].lights != nil && !live[i].repeating {
            live[i].lights?.tick(t)
            if let o = again(i, at: t, free: free) { return o }
        }
        return nil
    }
    /// 点完一遍：从现在的样子重新记
    mutating func repeated(_ i: Int, own: [(box: CGRect, t: Double)], at t: Double) {
        live[i].lights = LightLog(area: live[i].area, own: own)
        live[i].frames = 0
        live[i].repeating = false
        lastSeen = t
    }

    private func sample(_ base: UnsafeRawPointer, _ width: Int, _ height: Int, _ stride: Int) -> [UInt32] { Self.sample(base, width, height, stride, page) }
    private static func sample(_ base: UnsafeRawPointer, _ width: Int, _ height: Int, _ stride: Int, _ page: CGRect?) -> [UInt32] {
        let r = CGRect(x: 0, y: 0, width: width, height: height), p = page.map { $0.intersection(r).integral } ?? r
        guard p.width >= 60, p.height >= 60 else { return page == nil ? [] : sample(base, width, height, stride, nil) }
        var out: [UInt32] = []
        out.reserveCapacity(width * height / 36 + 64)
        for y in Swift.stride(from: Int(p.minY), to: Int(p.maxY), by: 6) {
            let row = (base + y * stride).assumingMemoryBound(to: UInt32.self)
            for x in Swift.stride(from: Int(p.minX), to: Int(p.maxX), by: 6) { out.append(row[x]) }
        }
        return out
    }
    private static func same(_ a: [UInt32], _ b: [UInt32]) -> Bool {
        guard a.count == b.count else { return false }
        var n = 0
        for i in a.indices where a[i] != b[i] && EyeMemory.far(a[i], b[i]) { n += 1; if n > 6 { return false } }
        return true
    }

    /// 这一块和安静的时候比，变了没有。变完停了 0.3 秒，就拿现在的样子当新的
    private mutating func changed(_ i: Int, _ base: UnsafeRawPointer, _ width: Int, _ height: Int, _ stride: Int, _ t: Double) -> CGRect? {
        guard let a = live[i].area?.intersection(CGRect(x: 0, y: 0, width: width, height: height)).integral, a.width >= 4, a.height >= 4 else { return nil }
        let w = Int(a.width), h = Int(a.height)
        var now = [UInt32](repeating: 0, count: w * h)
        now.withUnsafeMutableBytes { to in for y in 0..<h { memcpy(to.baseAddress! + y * w * 4, base + (Int(a.minY) + y) * stride + Int(a.minX) * 4, w * 4) } }
        guard live[i].reference.count == now.count else { live[i].reference = now; live[i].refAt = t; return nil }
        var n = 0
        for k in now.indices where now[k] != live[i].reference[k] && EyeMemory.far(now[k], live[i].reference[k]) { n += 1 }
        guard n >= max(24, w * h / 200) else { live[i].refAt = t; return nil }
        // 做过了：这个样子就是新的起点
        if live[i].actedAt != nil, t - live[i].since > 0.3 { live[i].reference = now; live[i].refAt = t; return nil }
        return a
    }

    /// 让一个东西留在会动的那一块里：按哪个键（0、1；-1 是都松开）。不用变是 nil
    private mutating func steer(_ i: Int, _ base: UnsafeRawPointer, _ width: Int, _ height: Int, _ stride: Int, _ t: Double) -> Int? {
        guard case .hold(let keys) = live[i].cue.act else { return nil }
        let up = ["up", "down", "w", "s"].contains(keys[0].lowercased())
        var want = -1
        let a = found(i, live[i].sight, base, width, height, stride).first.map(Self.box)
        // 那一块会被它挡住一截、分成两半：最大的一块，加上挨着它的
        let zones = found(i, live[i].zone, base, width, height, stride).map(Self.box)
        if let a, let first = zones.first {
            let z = zones.dropFirst().filter { up ? abs($0.midX - first.midX) < first.width / 2 : abs($0.midY - first.midY) < first.height / 2 }
                .filter { $0.insetBy(dx: -a.width - 4, dy: -a.height - 4).intersects(first) }.reduce(first) { $0.union($1) }
            lastSeen = t
            live[i].missing = t
            if live[i].sightings == 0 { live[i].sightings = 1 }
            let off = up ? a.midY - z.midY : a.midX - z.midX, room = up ? z.height : z.width
            // 到中间附近才松开，离开中间一截才再按：不来回抖
            let far = max(3, room * 0.16), close = max(1.5, room * 0.05)
            if live[i].held < 0 { want = off > far ? 0 : off < -far ? 1 : -1 }
            else if live[i].held == 0 { want = off > close ? 0 : off < -far ? 1 : -1 }
            else { want = off < -close ? 1 : off > far ? 0 : -1 }
        } else if t - live[i].missing < 0.25 { want = live[i].held }
        guard want != live[i].held else { return nil }
        if want >= 0 { live[i].acted += 1 }
        live[i].held = want
        return want
    }

    /// 按颜色点的那一下没点成
    mutating func undo(_ i: Int, at t: Double) {
        guard let p = live[i].picked else { return }
        live[i].touch?.undo(p, at: t)
        live[i].acted -= 1
    }

    /// 看字的规则做了一下（字在别处认，这里只记数）
    mutating func note(_ i: Int, at t: Double, sighting: Bool, acted: Bool) {
        lastSeen = t
        if sighting { live[i].sightings += 1 }
        if acted { live[i].acted += 1 }
    }
}

/// 真的去看、去按
final class CueHands: @unchecked Sendable {
    private let window: TaskWindow
    private let lock = NSLock()
    private var mind: CueMind
    private var armed = false, snap = false, clicking = false, refused = 0, frames = 0
    private let codes: [Int: [CGKeyCode]]
    private let hands = DispatchQueue(label: "com.tank.Typefly.Guide.cues", qos: .userInteractive)

    init(_ w: TaskWindow, _ m: CueMind) {
        window = w; mind = m
        var c: [Int: [CGKeyCode]] = [:]
        for (i, l) in m.live.enumerated() {
            switch l.cue.act {
            case .key(let k): c[i] = [KeyPress.parse(k, anyKey: true)?.code].compactMap { $0 }
            case .hold(let k): c[i] = k.compactMap { KeyPress.parse($0, anyKey: true)?.code }
            default: break
            }
        }
        codes = c
    }

    func snapshot() { lock.withLock { snap = true } }
    func arm(_ on: Bool) { lock.withLock { armed = on } }
    /// 停：按住的键一定要松开
    func letGo() {
        arm(false)
        for (i, l) in lock.withLock({ mind.live }).enumerated() where l.held >= 0 { hold(i, -1, was: l.held) }
        hands.sync {}
    }

    struct Now { var sightings: Int, acted: [Int], lastSeen: Double?, refused: Int, frames: Int }
    var now: Now { lock.withLock { Now(sightings: mind.live.map(\.sightings).reduce(0, +), acted: mind.live.map(\.acted), lastSeen: mind.lastSeen, refused: refused, frames: frames) } }
    func note(_ i: Int, sighting: Bool, acted: Bool) { lock.withLock { mind.note(i, at: CACurrentMediaTime(), sighting: sighting, acted: acted) } }

    func frame(_ base: UnsafeRawPointer, _ w: Int, _ h: Int, _ stride: Int, _ t: Double) {
        let out = lock.withLock { () -> [CueMind.Out] in
            frames += 1
            if snap { snap = false; mind.snapshot(base, width: w, height: h, stride: stride) }
            guard armed else { return [] }
            let was = mind.live.map(\.held)
            let o = mind.look(base, width: w, height: h, stride: stride, at: t, free: !clicking)
            for a in o {
                switch a { case .click, .again: clicking = true; default: break }
                if case .hold(let i, let k) = a { hold(i, k, was: was[i]) }
            }
            return o
        }
        go(out)
    }

    /// 画面不动的时候也要看看亮完了没有
    func pulse() {
        let o = lock.withLock { () -> CueMind.Out? in
            guard armed, let o = mind.pulse(at: CACurrentMediaTime(), free: !clicking) else { return nil }
            clicking = true
            return o
        }
        if let o { go([o]) }
    }

    private func go(_ out: [CueMind.Out]) {
        for a in out {
            switch a {
            case .again(let i, let p): Task { await self.again(i, p) }
            case .key(let i): if let c = codes[i]?.first { hands.async { [window] in AX.postKey(c, to: window.pid) } }
            case .click(let i, let p): Task { await self.click(i, p) }
            case .hold: break
            }
        }
    }

    private func hold(_ i: Int, _ k: Int, was: Int) {
        guard let c = codes[i], c.count == 2 else { return }
        hands.async { [window] in
            if was >= 0 { AX.postKey(c[was], down: false, to: window.pid) }
            if k >= 0 { AX.postKey(c[k], down: true, to: window.pid) }
        }
    }

    private func click(_ i: Int, _ p: CGPoint) async {
        defer { lock.withLock { clicking = false } }
        let t0 = CACurrentMediaTime()
        // 按颜色点的：链接、写着字的按钮是界面，不是要点的东西（一局完了，结算页上的「再来一次」常常也是这个颜色）
        let bare = lock.withLock { mind.live[i].touch != nil }
        let ok = await Self.press(p, in: window, bare: bare)
        guideLog.info("cues: rule \(i + 1) click \(ok) at \(Int(p.x)),\(Int(p.y)) in \(Int((CACurrentMediaTime() - t0) * 1000)) ms")
        if !ok { lock.withLock { refused += 1; mind.undo(i, at: CACurrentMediaTime()) } }
    }

    /// 亮过的几块，按顺序再点一遍
    private func again(_ i: Int, _ all: [CGRect]) async {
        var n = 0, own: [(box: CGRect, t: Double)] = []
        for b in all where lock.withLock({ armed }) {
            if await Self.press(CGPoint(x: b.midX, y: b.midY), in: window) { n += 1; own.append((b, CACurrentMediaTime())) } else { lock.withLock { refused += 1 } }
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
        guideLog.info("cues: rule \(i + 1) repeated \(n) of \(all.count) lights")
        lock.withLock { clicking = false; mind.repeated(i, own: own, at: CACurrentMediaTime()) }
    }

    /// 点窗口里的一个位置：付款、删除、发送这类，和密码框不点
    static func press(_ p: CGPoint, in w: TaskWindow, bare: Bool = false) async -> Bool {
        guard let f = WindowList.frame(w.id) else { return false }
        let q = NSPoint(x: f.minX + p.x, y: f.maxY - p.y)
        if await AX.run({ AX.resolve(q, in: w, front: true).map { e in
            AX.risky(e) || AX.subrole(e) == kAXSecureTextFieldSubrole
                || bare && (AX.role(e) == "AXLink" || ["AXButton", "AXMenuItem", "AXPopUpButton"].contains(AX.role(e)) && !AX.name(e).isEmpty) } ?? false }) { return false }
        return await AX.postClick(at: q, window: w)
    }
}

extension AX {
    /// 只按下，或者只松开（按住不放用）
    static func postKey(_ key: CGKeyCode, down: Bool, to pid: pid_t) {
        guard let e = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down) else { return }
        e.setIntegerValueField(.eventSourceUserData, value: AutoClick.marker)
        e.postToPid(FilePanel.keyTarget(pid))
    }
}

@MainActor extension Reflex {
    /// 截图是哪一块屏幕、多大（AI 给的位置是截图上的点）。别的 AI（MCP）给的是屏幕上的点：left、top 是 0，一比一
    struct Look {
        var frame: CGRect       // 左上角原点的屏幕坐标
        var size: CGSize
        func screen(_ r: CGRect) -> CGRect {
            let kx = frame.width / max(1, size.width), ky = frame.height / max(1, size.height)
            return CGRect(x: frame.minX + r.minX * kx, y: frame.minY + r.minY * ky, width: r.width * kx, height: r.height * ky)
        }
    }

    /// 同时盯几件事，直到：出现说好的字、几秒没有要做的、到时间、你按了停
    static func run(_ rules: ReflexCues, in w: TaskWindow, items: [ScreenItem], look: Look, goOn: @MainActor () -> Bool) async -> (ok: Bool, line: String) {
        guard AutoClick.allowed else { return (false, "no Accessibility permission") }
        if SidePreview.covered(w.id) {
            NSRunningApplication(processIdentifier: w.pid)?.activate()
            await AX.run { LongPages.raise(w) }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        guard let eye = await LiveEye.look(at: w), let wf = WindowList.frame(w.id) else { return (false, "could not watch the window") }
        let origin = CGPoint(x: wf.minX, y: WindowList.mainHeight - wf.maxY)
        func local(_ r: CGRect) -> CGRect { r.offsetBy(dx: -origin.x, dy: -origin.y) }
        // 每条规则换成窗口里的位置
        var live: [CueMind.Live] = []
        for c in rules.cues {
            var l = CueMind.Live(cue: c)
            l.area = c.area.map { local(look.screen($0)) }
            switch c.act {
            case .items(let ids):
                for id in ids {
                    guard let it = items.first(where: { $0.id == id }) else { return (false, "there is no item \(id)") }
                    if it.kind == "password box" || GuideStep.isRisky(it.name) || GuideStep.isSecret(it.name) { return (false, "item \(id) is left to the user") }
                    l.targets.append(local(it.frame))
                }
            case .points(let p): l.targets = p.map { local(look.screen(CGRect(x: $0.x - 14, y: $0.y - 14, width: 28, height: 28))) }
            default: break
            }
            switch c.when {
            case .color(let x): l.sight = ReflexSight([x])
            case .keep(let a, let b): l.sight = ReflexSight([a]); l.zone = ReflexSight([b])
            default: break
            }
            live.append(l)
        }
        var mind = CueMind(live)
        mind.page = await AX.run { AX.page(w).flatMap(AX.frame) }.map(local)
        let hands = CueHands(w, mind)
        let words = rules.cues.enumerated().compactMap { i, c -> (Int, String)? in if case .text(let t) = c.when { return (i, t) }; return nil }
        // 一开始就有的「停」的字不算
        let atFirst = items.map { $0.name.lowercased() }
        await eye.watch { hands.frame($0, $1, $2, $3, $4) }
        hands.snapshot()
        try? await Task.sleep(nanoseconds: 60_000_000)
        if rules.start >= 0 {
            guard let it = items.first(where: { $0.id == rules.start }) else { await eye.watch(nil); return (false, "there is no item \(rules.start)") }
            let p = NSPoint(x: it.appKitFrame.midX, y: it.appKitFrame.midY)
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier == w.pid
            // 光标可能停在地址栏里：先放到「开始」上，按的键才进这一页
            if let e = it.element {
                await AX.run { _ = AXUIElementSetAttributeValue(e, kAXFocusedAttribute as CFString, kCFBooleanTrue) }
                try? await Task.sleep(nanoseconds: 80_000_000)
            }
            var acted = await AX.run { AX.open(at: p, in: w, front: front, canFocus: true, label: nil, element: it.element) }
            if !acted.ok, acted.canPost, let to = acted.postTo, await AX.postClick(at: acted.at ?? p, window: to) { acted = Acted(did: .done, how: "posted click") }
            guard acted.ok else { await eye.watch(nil); return (false, "could not press the start control (\(acted.how))") }
        }
        hands.arm(true)
        let t0 = CACurrentMediaTime()
        var why = "time is up", checked = t0, read = CueReader(rules: words, until: rules.until, atFirst: atFirst)
        while CACurrentMediaTime() - t0 < rules.most {
            try? await Task.sleep(nanoseconds: read.needed ? 15_000_000 : 50_000_000)
            let now = CACurrentMediaTime()
            if Task.isCancelled || !goOn() { why = "the user stopped it"; break }
            if !WindowList.exists(w.id) || LiveEye.on(w) == nil { why = "the window is gone or changed size"; break }
            if read.needed {
                if let stop = await read.turn(eye, w, areas: live.map(\.area), hands) { why = stop; break }
            }
            hands.pulse()
            let n = hands.now
            if n.acted.reduce(0, +) > 0, let last = n.lastSeen, CACurrentMediaTime() - last > 6 { why = "nothing to react to for 6 seconds"; break }
            if now - checked > 0.5 {
                checked = now
                let there = await AX.run { () -> Bool in
                    guard let f = AX.element(AXUIElementCreateApplication(w.pid), kAXFocusedWindowAttribute) else { return true }
                    return AX.isTask(f, w)
                }
                if !there { why = "another window of that app has the focus"; break }
            }
        }
        hands.letGo()
        await eye.watch(nil)
        // 这段时间一闪而过的都是自己按出来的：不再说一遍
        _ = eye.noteLook()
        let n = hands.now, secs = CACurrentMediaTime() - t0
        guideLog.notice("cues: \(rules.cues.count) rules, \(String(format: "%.1f", secs), privacy: .public) s, \(n.frames) frames, seen \(n.sightings), acted \(n.acted.map(String.init).joined(separator: "/"), privacy: .public), \(why, privacy: .public)")
        var s = String(format: "the Mac watched by itself for %.0f s: ", secs) + zip(rules.cues, n.acted).map { "\($0.object["when"] as? String ?? "") → \($1)×" }.joined(separator: ", ")
        if n.refused > 0 { s += "; \(n.refused) clicks left alone (links, labelled buttons, or not delivered because another window covers them; name those by their words or ids)" }
        return (n.acted.reduce(0, +) > 0 || why.hasPrefix("\""), s + "; it stopped because \(why)")
    }
}

/// 看字：画面一变就读一遍控件（几十毫秒）；读不到的（画布、图片）认那一块的字
@MainActor struct CueReader {
    let rules: [(Int, String)], until: String, atFirst: [String]
    private var readAt = 0.0, changeSeen = -1.0
    /// 每条规则上一次做的是哪一个：名字、位置、什么时候、那时候别的控件都写着什么
    private struct Done { var name: String, at: CGPoint, time: Double, others: Set<String>, last: CGPoint }
    private var done: [Int: Done] = [:]
    /// 换了一页、还没停稳：马上再看一遍
    private var again = false
    var needed: Bool { !rules.isEmpty || !until.isEmpty }
    /// 「点它自己」最多点这么多次
    static let most = 60

    init(rules: [(Int, String)], until: String, atFirst: [String]) { self.rules = rules; self.until = until; self.atFirst = atFirst }

    static func matches(_ text: String, _ want: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return false }
        if want.count > 2, want.hasPrefix("/"), want.hasSuffix("/") {
            return t.count <= 200 && t.range(of: String(want.dropFirst().dropLast()), options: [.regularExpression, .caseInsensitive]) != nil
        }
        return t.lowercased().contains(want.lowercased())
    }

    /// 一直在走的时间、倒计时、百分比：它变了不算换了一页
    static func clock(_ s: String) -> Bool { s.range(of: #"\d\s*[:：]\s*\d\d|\d\s*(s|sec|secs|seconds?|ms|秒|分|초|%)(\b|$)"#, options: [.regularExpression, .caseInsensitive]) != nil }

    /// 返回要停的原因
    mutating func turn(_ eye: LiveEye, _ w: TaskWindow, areas: [CGRect?], _ hands: CueHands) async -> String? {
        let t = CACurrentMediaTime()
        // 画面没变过就不用再读；半秒也读一次（有的东西画面没变、控件变了）
        let last = eye.lastEvent ?? 0
        guard last != changeSeen || again || t - readAt > 0.5 else { return nil }
        guard t - readAt > 0.06 else { return nil }
        changeSeen = last
        again = false
        readAt = t
        let all = await AX.run { AX.readItems(in: w) }
        guard let f = WindowList.frame(w.id) else { return nil }
        let origin = CGPoint(x: f.minX, y: WindowList.mainHeight - f.maxY)
        if !until.isEmpty, let hit = all.first(where: { Self.matches($0.name, until) }), !atFirst.contains(hit.name.lowercased()) { return "\"\(until)\" is on the screen" }
        for (i, want) in rules {
            guard case let cue = hands.cue(i) else { continue }
            var found: (name: String, at: CGPoint)?
            let area = areas[i]
            let here = all.filter { it in area.map { $0.contains(CGPoint(x: it.frame.midX - origin.x, y: it.frame.midY - origin.y)) } ?? true }
            // 要点它自己：先找能点的那个
            let named = here.filter { Self.matches($0.name, want) }
            if let it = (cue.act == .it ? named.first(where: \.isControl) : nil) ?? named.first {
                if cue.act == .it, GuideStep.isRisky(it.name) || GuideStep.isSecret(it.name) { continue }
                // 灰着点不了：等它亮起来，亮起来的就是新的一个
                if cue.act == .it, it.state.contains("disabled") { done[i] = nil; again = true; continue }
                found = (it.name, CGPoint(x: it.frame.midX - origin.x, y: it.frame.midY - origin.y))
            } else if let area, here.allSatisfy({ $0.name.isEmpty }) {
                // 控件里没有字：认那一块的画面
                let p = eye.picture()
                if let img = EyeMemory.image(p.pixels, width: p.width, height: p.height, crop: area) {
                    let words = await TextFinder.find(in: img, upscale: true)
                    if let hit = words.first(where: { Self.matches($0.text, want) }), !GuideStep.isRisky(hit.text) {
                        found = (hit.text, CGPoint(x: area.minX + hit.box.midX * area.width, y: area.minY + (1 - hit.box.midY) * area.height))
                    }
                }
            }
            guard let found else { done[i] = nil; continue }
            let now = CACurrentMediaTime()
            let others = Set(all.lazy.map(\.name).filter { $0 != found.name && !Self.clock($0) })
            if let d = done[i], d.name == found.name {
                // 还是那几个字。新的一个是：挪到了别处、停住了；或者别处换过内容、停下来了（下一页的「下一步」）
                let far = hypot(d.at.x - found.at.x, d.at.y - found.at.y) > 30, held = hypot(d.last.x - found.at.x, d.last.y - found.at.y) < 2
                done[i]?.last = found.at
                let turned = cue.act == .it && (others != d.others || eye.changedElsewhere(since: d.time))
                guard far || turned else {
                    hands.note(i, sighting: false, acted: false)
                    if cue.act == .it, now - d.time > 8 { return "nothing changed for 8 seconds after pressing \"\(found.name)\"" }
                    continue
                }
                let calm = eye.lastEvent.map { now - $0 > 0.15 } ?? true
                if eye.loading { await eye.knowClock() }
                guard now - d.time > 0.35, far ? held : calm && !eye.loading else { again = true; continue }
            }
            if hands.now.acted[i] >= Self.most { return "that is enough clicks" }
            done[i] = Done(name: found.name, at: found.at, time: now, others: others, last: found.at)
            switch cue.act {
            case .it:
                eye.beforeAct()
                let ok = await CueHands.press(found.at, in: w)
                hands.note(i, sighting: true, acted: ok)
            case .items, .points:
                let ok = await CueHands.press(hands.target(i), in: w)
                hands.note(i, sighting: true, acted: ok)
            case .key: hands.tap(i); hands.note(i, sighting: true, acted: true)
            case .hold, .again: break
            }
        }
        return nil
    }
}

extension CueHands {
    func cue(_ i: Int) -> ReflexCue { lock.withLock { mind.live[i].cue } }
    func target(_ i: Int) -> CGPoint { lock.withLock { mind.live[i].targets.first.map { CGPoint(x: $0.midX, y: $0.midY) } ?? .zero } }
    func tap(_ i: Int) { if let c = codes[i]?.first { hands.async { [window] in AX.postKey(c, to: window.pid) } } }
}
