import AppKit

// MARK: - 自动滚动：看网页、长列表时往下、往上、往右、往左滑
//
// AI 看到要找的东西被滚出了视野（在网页、列表、左边栏的更下面、更上面，或者宽表格的右边、左边），
// 给一步 kind "scroll"：往哪滚、在哪块地方滚（光标要停在那块里面，滚的就是它）。
// 能自动（「一起做」「帮我做」、有辅助功能权限）：圈出来 0.8 秒 → 叫那一块自己滚一页（拨它的滚动条，AXActions.swift）；
// 不接受的往那个 App 送滚轮。光标都不动，窗口在后台也行 → 0.7 秒后再看一眼。
// 不能自动：圈出那块地方，里面画一个大箭头，你自己滑好点「下一步」（或者点了别处，也接着看）。
// 滚动另算，不占 12 步，最多滚 10 次；同一个方向连着滚两次、那块地方都没动，就是到头了，停下来告诉你。

enum ScrollDirection: String {
    case down, up, right, left

    /// 往下 / 往上 / 往右 / 往左
    var zh: String {
        switch self {
        case .down: return String(localized: "往下")
        case .up: return String(localized: "往上")
        case .right: return String(localized: "往右")
        case .left: return String(localized: "往左")
        }
    }

    /// 屏幕上大箭头的方向（AppKit 坐标，y 朝上）
    var angle: CGFloat {
        switch self {
        case .right: return 0
        case .up: return .pi / 2
        case .left: return .pi
        case .down: return -.pi / 2
        }
    }

    /// 滚轮事件的正负（实测，见 --scroll-test）：竖着滚 wheel1，正的往上；横着滚 wheel2，正的往左
    var wheel: (vertical: Int32, horizontal: Int32) {
        switch self {
        case .down: return (-1, 0)
        case .up: return (1, 0)
        case .right: return (0, -1)
        case .left: return (0, 1)
        }
    }
}

/// 滚之前那块地方的样子：滚完再截一张比一比，看动了没有（到头了就不动）。
/// 比的是光标下面那个窗口（右边、下边各让出一条，滚动条一闪不算动），缩成 48×48 的灰度图，一格一格比
struct ScrollLook {
    let dir: ScrollDirection
    let area: NSRect          // 全局坐标（AppKit，左下角原点）
    let before: [UInt8]

    /// 多少格变了才算动了：页面滚过一段，大半格子都会变；到头了只有光标下面那一点会变
    static let movedAbove = 0.03
    private static let side = 48

    init?(_ dir: ScrollDirection, at p: NSPoint, in shot: GuideShot) {
        self.init(dir, area: Self.windowFrame(at: p) ?? NSRect(x: p.x - 300, y: p.y - 300, width: 600, height: 600), in: shot)
    }

    /// window：要比的那个窗口（全局坐标）
    init?(_ dir: ScrollDirection, area window: NSRect, in shot: GuideShot) {
        let area = NSRect(x: window.minX, y: window.minY + 22, width: window.width - 22, height: window.height - 22)
        guard let thumb = Self.thumbnail(of: area, in: shot) else { return nil }
        self.dir = dir
        self.area = area
        self.before = thumb
    }

    /// 和滚之前比，有几成格子变了（0…1）；截不到那块地方算全变了
    func change(in shot: GuideShot) -> Double {
        guard let after = Self.thumbnail(of: area, in: shot), after.count == before.count else { return 1 }
        let changed = zip(before, after).filter { abs(Int($0) - Int($1)) > 10 }.count
        return Double(changed) / Double(before.count)
    }

    static func windowFrame(at p: NSPoint) -> NSRect? { topWindow(at: p)?.frame }

    /// p 下面最上层的那个窗口（滚轮就是滚它）：不算向导自己的，也不算程序坞、菜单栏这些。只看窗口的位置，不要录屏权限
    static func topWindow(at p: NSPoint) -> (id: CGWindowID, frame: NSRect)? {
        let mainHeight = NSScreen.screens.first?.frame.height ?? 0
        let q = CGPoint(x: p.x, y: mainHeight - p.y)
        let dock = Int(CGWindowLevelForKey(.dockWindow))
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for w in list {
            guard let layer = w[kCGWindowLayer as String] as? Int, layer >= 0, layer < dock,
                  (w[kCGWindowOwnerPID as String] as? Int32) != getpid(),
                  (w[kCGWindowAlpha as String] as? Double ?? 1) > 0.1,
                  let id = w[kCGWindowNumber as String] as? Int,
                  let b = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b),
                  r.width > 80, r.height > 80, r.contains(q) else { continue }
            return (CGWindowID(id), NSRect(x: r.minX, y: mainHeight - r.maxY, width: r.width, height: r.height))
        }
        return nil
    }

    private static func thumbnail(of area: NSRect, in shot: GuideShot) -> [UInt8]? {
        let f = shot.screenFrame
        let r = area.intersection(f)
        guard r.width > 40, r.height > 40 else { return nil }
        // 换成截图上的像素（左上角原点）
        let sx = CGFloat(shot.image.width) / f.width, sy = CGFloat(shot.image.height) / f.height
        let px = CGRect(x: (r.minX - f.minX) * sx, y: (f.maxY - r.maxY) * sy, width: r.width * sx, height: r.height * sy).integral
        guard let crop = shot.image.cropping(to: px),
              let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let data = ctx.data else { return nil }
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        let row = ctx.bytesPerRow
        var out: [UInt8] = []
        out.reserveCapacity(side * side)
        for y in 0..<side { for x in 0..<side { out.append(bytes[y * row + x]) } }
        return out
    }
}

/// 滚过了（向导滚的、你滚好点了「下一步」、或者你点了别处）：下次看屏幕时比一比动了没有，写进给 AI 的「已经做过的步骤」
struct ScrollCheck {
    enum By: String { case guide, user, click }
    let dir: ScrollDirection
    let look: ScrollLook?
    let by: By
    /// 已经知道动没动（向导拨的滚动条，位置变没变）；nil 就拿截图比
    var known: Bool? = nil

    /// moved 是 nil：没法比（这一步没圈出地方）
    func line(moved: Bool?) -> String {
        let d = dir.rawValue
        switch (by, moved) {
        case (.guide, false?): return "Scrolled \(d) (the guide scrolled, but nothing moved: this is already the end)"
        case (.guide, _): return "Scrolled \(d) (the guide scrolled)"
        case (.user, false?): return "Asked the user to scroll \(d); they pressed Next, but nothing moved (maybe already the end)"
        case (.user, _): return "Scrolled \(d) (the user scrolled)"
        case (.click, false?): return "Asked the user to scroll \(d); they clicked somewhere instead, and that part did not move"
        case (.click, _): return "Asked the user to scroll \(d); they scrolled or clicked somewhere"
        }
    }
}

// MARK: - 开发用：在一个窗口上真的滚几下，看方向对不对、比对准不准

extension ScrollLook {
    /// TypeflyGuide --scroll-test 窗口号 down down up right left …（从终端直接跑，用终端的辅助功能、录屏权限）
    /// 只截那一个窗口；先叫那一块自己滚（滚动条），不接受的往那个 App 送滚轮。光标不动，窗口在后面、被挡住也行。
    /// 页面右上角要有一行 pos x=… y=…（scrolltest 页面自带）
    @MainActor static func runTest(window: CGWindowID, steps: [ScrollDirection], wheelOnly: Bool = false) async {
        ScreenShot.onlyWindow = window
        let screen = NSScreen.screens[0]
        let mouse = NSEvent.mouseLocation
        guard let pid = WindowList.pid(of: window), let first = try? await ScreenShot.capture(screen, task: nil, forAI: false) else {
            print("can't capture window \(window)"); return
        }
        let task = TaskWindow(id: window, pid: pid)
        let f = first.screenFrame
        let p = NSPoint(x: f.midX, y: f.midY - 40)
        print("window \(Int(f.width))×\(Int(f.height)) at \(Int(f.minX)),\(Int(f.minY)); scrolling at \(Int(p.x)),\(Int(p.y)); AX \(AutoClick.allowed); on top \(topWindow(at: p)?.id == window)")
        for dir in steps {
            guard let before = try? await ScreenShot.capture(screen, task: nil, forAI: false), let look = ScrollLook(dir, area: f, in: before) else {
                print("\(dir.rawValue): can't capture"); continue
            }
            let t0 = Date()
            var how = "wheel"
            if !wheelOnly {
                let (acted, b, a) = await AX.run { AX.scroll(at: p, in: task, front: false, dir) }
                how = acted.ok ? String(format: "%@ %.3f → %.3f", acted.how, b, a) : "AX: \(acted.how), then wheel"
                if !acted.ok { await AX.postWheel(dir, at: p, window: task) }
            } else {
                await AX.postWheel(dir, at: p, window: task)
            }
            let took = Date().timeIntervalSince(t0)
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard let after = try? await ScreenShot.capture(screen, task: nil, forAI: false) else { continue }
            let change = look.change(in: after)
            let pos = await TextFinder.find(in: after.image, upscale: false).first { $0.text.lowercased().hasPrefix("pos") }?.text ?? "?"
            print(String(format: "%@: %@ (%.1f%% changed; %@; took %.2f s); page says %@", dir.rawValue,
                         change > movedAbove ? "moved" : "nothing moved", change * 100, how, took, pos))
        }
        let now = NSEvent.mouseLocation
        print("mouse \(now == mouse ? "did not move" : "moved (by you?)")")
    }
}
