import AppKit
import ImageIO

// 开发用：TypeflyGuide --preview-test <测试浏览器的进程号>
// 测试用的 Chrome（临时的用户资料夹、本机的测试页）开两个窗口：测试页（当成向导自己的窗口）和一张挡在它前面的白页（当成你的窗口）。
// 1. 量一量：测试页在最前面、整个被挡住时，网页画不画（visibilityState、动画帧、定时器）、小图新不新、读整页的字一样不一样、
//    往下滚才出来的内容（IntersectionObserver）出不出来。
// 2. 侧边预览真的走一遍：真的把鼠标指到把手上、真的点「拉出来看」「收回去」、点把手开关；面板不抢键盘、向导不变前台。
// 只读测试页（不读你窗口里的字）；鼠标测完放回原处；挪、叠的只有测试用的 Chrome 窗口
extension SidePreview {
    @MainActor
    static func realTest(pid: pid_t) async -> Bool {
        var failures = 0
        func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
            if !ok { failures += 1 }
            let more = ok ? "" : detail()
            print("\(ok ? "ok  " : "FAIL") \(name)\(more.isEmpty ? "" : "\n       " + more)")
        }
        func info(_ s: String) { print("info \(s)") }
        func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }
        func until(_ s: Double, _ cond: () -> Bool) async -> Bool {
            let t0 = Date()
            while Date().timeIntervalSince(t0) < s {
                if cond() { return true }
                await wait(0.05)
            }
            return cond()
        }
        func title(_ w: TaskWindow) -> String { AX.window(w).flatMap { AX.string($0, kAXTitleAttribute) } ?? "" }
        func page(_ w: TaskWindow) -> [String: Int] {
            var out: [String: Int] = [:]
            for part in title(w).split(separator: " ") {
                let kv = part.split(separator: "=", maxSplits: 1)
                guard kv.count == 2 else { continue }
                out[String(kv[0])] = Int(kv[1]) ?? (kv[1] == "visible" ? 1 : 0)
            }
            return out
        }
        func digest(_ img: CGImage?) -> UInt64 {
            guard let img, let data = img.dataProvider?.data as Data? else { return 0 }
            var h: UInt64 = 0xcbf29ce484222325
            for b in data { h = (h ^ UInt64(b)) &* 0x100000001b3 }
            return h
        }
        func place(_ w: TaskWindow, _ r: CGRect) async {
            await AX.run {
                guard let e = AX.window(w) else { return }
                var p = r.origin, s = r.size
                if let v = AXValueCreate(.cgPoint, &p) { AXUIElementSetAttributeValue(e, kAXPositionAttribute as CFString, v) }
                if let v = AXValueCreate(.cgSize, &s) { AXUIElementSetAttributeValue(e, kAXSizeAttribute as CFString, v) }
            }
        }
        func toFront(_ w: TaskWindow) async {
            await AX.run { OwnWindow.giveBack(w) }
            _ = await until(3) { WindowList.front() == w }
            await wait(1.2)
        }
        func press(_ name: String, in w: TaskWindow) async -> Bool {
            let items = await AX.run { AX.readItems(in: w) }
            guard let it = items.first(where: { $0.name == name && $0.kind == "button" }) ?? items.first(where: { $0.name == name }) else {
                print("       (no \(name) button: \(items.prefix(10).map { "\($0.kind) \($0.name)" }.joined(separator: " | ")))")
                return false
            }
            let at = NSPoint(x: it.appKitFrame.midX, y: it.appKitFrame.midY)
            let acted = await AX.run { AX.open(at: at, in: w, front: false, canFocus: false, label: name, element: it.element) }
            return acted.ok
        }
        /// 测试的小图、向导截的图存成 PNG 看一眼（只有测试用的 Chrome 窗口）
        let shotsDir = ProcessInfo.processInfo.environment["PREVIEW_SHOTS"]
        func save(_ img: CGImage?, _ name: String) {
            guard let img, let shotsDir, let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: shotsDir + "/" + name + ".png") as CFURL,
                                                                                "public.png" as CFString, 1, nil) else { return }
            CGImageDestinationAddImage(d, img, nil)
            CGImageDestinationFinalize(d)
        }
        /// 一串图里，相邻两张变了几次（和面板一样比：缩成小格子，有一格差得明显才算）
        func changes(_ imgs: [CGImage?]) -> Int {
            let sigs = imgs.map { $0.map(SidePreview.signature) }
            return zip(sigs, sigs.dropFirst()).filter { a, b in a == nil || b == nil || SidePreview.differs(a!, b!) }.count
        }
        /// 先只看标题量 2 秒（这时不截图）：看得见吗、动画帧、定时器各走了多少；再截 5 张小图（隔 0.5 秒）、3 张向导截的图（隔 0.7 秒），
        /// 看变了几次；读整页的字
        func measure(_ w: TaskWindow, _ name: String) async -> (vis: Int, raf: Int, tick: Int, thumbChanges: Int, shotChanges: Int, text: String) {
            let a = page(w)
            await wait(2.0)
            let b = page(w)
            var thumbs: [CGImage?] = []
            for k in 0..<5 {
                if k > 0 { await wait(0.5) }
                thumbs.append(await SidePreview.thumbnail(of: w))
            }
            var shots: [CGImage?] = []
            for k in 0..<3 {
                if k > 0 { await wait(0.7) }
                shots.append((try? await ScreenShot.capture(window: w.id))?.image)
            }
            save(thumbs.first ?? nil, name + "-thumb")
            save(shots.first ?? nil, name + "-shot")
            let text = await AX.run { AX.pageText(of: w, max: 60_000) }
            return (b["vis"] ?? -1, (b["raf"] ?? 0) - (a["raf"] ?? 0), (b["tick"] ?? 0) - (a["tick"] ?? 0), changes(thumbs), changes(shots), text)
        }
        func describe(_ m: (vis: Int, raf: Int, tick: Int, thumbChanges: Int, shotChanges: Int, text: String)) -> String {
            "visible=\(m.vis) 2 秒动画帧 \(m.raf)、定时器 \(m.tick)；5 张小图变了 \(m.thumbChanges)/4 次；3 张小飞截的图变了 \(m.shotChanges)/2 次；读到 \(m.text.count) 个字"
        }
        func lines(_ text: String, _ word: String) -> Int { text.components(separatedBy: word).count - 1 }
        /// 往下跳到底：往下滚才出来的内容（IntersectionObserver）出没出来，读到的字里有几条
        func lazy(_ w: TaskWindow, _ name: String) async -> (pressed: Bool, fired: Bool, y: Int, items: Int) {
            let pressed = await press("Jump to bottom", in: w)
            let fired = await until(4.0) { (page(w)["io"] ?? 0) >= 1 }
            let y = page(w)["y"] ?? -1
            // 读到的字跟上网页要一会儿：最多再等 3 秒
            var text = ""
            let t0 = Date()
            repeat {
                text = await AX.run { AX.pageText(of: w, max: 60_000) }
                if lines(text, "Lazy item") > 0 { break }
                await wait(0.3)
            } while Date().timeIntervalSince(t0) < 3
            info("\(name)往下跳到底：按得动 \(pressed)，滚到了 y=\(y)；往下滚才出来的内容出来了 \(fired)（读到的字里有 \(lines(text, "Lazy item")) 条）")
            return (pressed, fired, y, lines(text, "Lazy item"))
        }
        /// 回到顶上（测试页上这个按钮顺手清掉往下滚才出来的内容）
        func reset(_ w: TaskWindow) async {
            _ = await press("Back to top", in: w)
            let ok = await until(3) { (page(w)["io"] ?? 1) == 0 && (page(w)["y"] ?? 1) == 0 }
            if !ok { print("       (back to top did not come back: \(title(w)))") }
        }

        // 找两个测试窗口：标题以 vis= 开头的是测试页，叫 cover 的是挡在前面的
        var test: TaskWindow?, cover: TaskWindow?
        _ = await until(10) {
            let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
            for info in list where (info[kCGWindowOwnerPID as String] as? Int) == Int(pid) && (info[kCGWindowLayer as String] as? Int) == 0 {
                guard let n = info[kCGWindowNumber as String] as? Int else { continue }
                let w = TaskWindow(id: CGWindowID(n), pid: pid)
                let t = title(w)
                if t.hasPrefix("vis=") { test = w } else if t.hasPrefix("cover") { cover = w }
            }
            return test != nil && cover != nil
        }
        guard let test, let cover else {
            print("FAIL no test windows for pid \(pid) (test \(String(describing: test)), cover \(String(describing: cover)))")
            return false
        }
        // 测试页 1000×700 在左上；白页把它整个盖住，一直铺到屏幕右边（面板、把手底下也是它：万一点歪了也只点到测试窗口）
        let screen = NSScreen.screens.first { $0.frame.contains(NSPoint(x: 1, y: 1)) } ?? NSScreen.screens[0]
        let v = screen.visibleFrame, H = WindowList.mainHeight
        let work = CGRect(x: v.minX, y: H - v.maxY, width: v.width, height: v.height)
        let testFrame = CGRect(x: work.minX + 200, y: work.minY + 60, width: 1000, height: 700)
        let coverFrame = CGRect(x: work.minX + 160, y: work.minY + 20, width: work.width - 160, height: min(work.height - 40, 860))
        await place(test, testFrame)
        await place(cover, coverFrame)
        print("test window \(test.id), cover \(cover.id); screen \(Int(v.width))×\(Int(v.height))")

        // 0. 隐私（0.9.11）：挡在测试页上面的白页（同一个浏览器，当成你在用的窗口，写着 MARKER-COVER-7Q4Z）、
        //    旁边别的 App 浮着的窗口（写着 MARKER-OTHER-8W2K）：向导这一步截的图、认的字、读的控件、发给 AI 的字和图里都不能有。
        //    只打印有没有、几处，不打印认出来的字
        let markerWin = ProcessInfo.processInfo.environment["MARKER_WIN"].flatMap { UInt32($0) }.map { CGWindowID($0) }
        func ocr(_ img: CGImage?) async -> [String] {
            guard let img else { return [] }
            return await TextFinder.find(in: img, upscale: false).map(\.text)
        }
        func marked(_ texts: [String]) -> [String] { texts.filter { $0.uppercased().contains("MARKER") } }
        func jpeg(_ d: Data) -> CGImage? {
            guard !d.isEmpty, let src = CGImageSourceCreateWithData(d as CFData, nil) else { return nil }
            return CGImageSourceCreateImageAtIndex(src, 0, nil)
        }
        // 对照：认字认得出记号字（不然下面的「没有」是白测）。单独截白页、别的 App 的那个窗口（都是测试自己开的）
        await toFront(cover)
        let coverAlone = try? await ScreenShot.capture(window: cover.id, forAI: false)
        let coverSeen = marked(await ocr(coverAlone?.image)).count
        var otherSeen = 0
        if let markerWin, let mw = try? await ScreenShot.capture(window: markerWin, forAI: false) { otherSeen = marked(await ocr(mw.image)).count }
        check("对照：单独截白页、别的 App 的那个窗口，认得出上面的记号字（白页 \(coverSeen) 处，别的 App \(otherSeen) 处）", coverSeen >= 1 && otherSeen >= 1)

        // 后台：测试页被白页整个挡着（同一个浏览器：0.9.11 以前这时截到的是白页）
        let bgShot = try? await ScreenShot.capture(window: test.id)
        var bgTexts: [FoundText] = [], bgItems: [ScreenItem] = []
        if let bgShot { (bgTexts, bgItems) = await ScreenGuide.readScreen(bgShot, window: test) }
        let bgMsg = bgShot.map { GuideBrain.userMessage(goal: "比较三款加热鞋", history: [], window: "测试页", background: true, covered: true, shot: $0,
                                                        texts: bgTexts, mode: .goal, items: bgItems) } ?? ""
        let bgAI = await ocr(jpeg(bgShot?.aiImage ?? Data()))
        // WindowList.frame 是左下角为原点（AppKit），控件的位置是左上角为原点：换成一样的再比。
        // 只看读到的控件（认出来的字不算：在前面截图时菜单栏、程序坞上的字也在单子里，它们没有记号字就行）
        let twf = WindowList.frame(test.id).map { CGRect(x: $0.minX, y: WindowList.mainHeight - $0.maxY, width: $0.width, height: $0.height) } ?? .zero
        func outside(_ items: [ScreenItem]) -> [ScreenItem] { items.filter { $0.element != nil && !$0.frame.intersects(twf.insetBy(dx: -2, dy: -2)) } }
        func showOutside(_ items: [ScreenItem]) {
            for it in outside(items).prefix(3) {
                print("       outside: \(it.kind) [\(Int(it.frame.minX)), \(Int(it.frame.minY)), \(Int(it.frame.width)), \(Int(it.frame.height))] "
                      + "window [\(Int(twf.minX)), \(Int(twf.minY)), \(Int(twf.width)), \(Int(twf.height))]")
            }
        }
        let bgOut = outside(bgItems).count
        showOutside(bgItems)
        let bgPage = bgTexts.contains { $0.text.contains("Paragraph") }
        check("隐私（后台）：测试页被同一个浏览器的白页整个挡着：这一步截的图、认的字、读的控件、发给 AI 的字和图里都没有白页上的记号字；"
              + "控件都在测试页里；截到的是测试页",
              bgShot != nil && marked(bgTexts.map(\.text)).isEmpty && marked(bgItems.map(\.name)).isEmpty && !bgMsg.uppercased().contains("MARKER")
              && marked(bgAI).isEmpty && bgOut == 0 && bgPage && !bgItems.isEmpty,
              "shot \(bgShot != nil) texts \(marked(bgTexts.map(\.text))) items \(marked(bgItems.map(\.name))) msg \(bgMsg.uppercased().contains("MARKER")) "
              + "ai \(marked(bgAI)) outside \(bgOut) page \(bgPage) items \(bgItems.count)")

        // 前面：测试页在最前面；白页在它后面，右边露出写着记号字的一块；别的 App 的窗口浮在右上（0.9.11 以前截整块屏幕，这两处都会截进去）
        await toFront(test)
        // WindowList.top(at:) 要左下角为原点的点（coverFrame、别的 App 的窗口的位置都是左上角为原点）
        let coverMark = NSPoint(x: coverFrame.maxX - 260, y: WindowList.mainHeight - (coverFrame.minY + 527))
        let exposed = WindowList.top(at: coverMark)?.id == cover.id
        let otherOnTop = markerWin.map { mw in WindowList.top(at: NSPoint(x: 1550, y: WindowList.mainHeight - 220))?.id == mw } ?? false
        let fgShot = try? await ScreenShot.capture(screen, task: test)
        var fgTexts: [FoundText] = [], fgItems: [ScreenItem] = []
        if let fgShot { (fgTexts, fgItems) = await ScreenGuide.readScreen(fgShot, window: test) }
        let fgMsg = fgShot.map { GuideBrain.userMessage(goal: "比较三款加热鞋", history: [], window: "测试页", background: false, covered: false, shot: $0,
                                                        texts: fgTexts, mode: .goal, items: fgItems) } ?? ""
        let fgAI = await ocr(jpeg(fgShot?.aiImage ?? Data()))
        let menuWords = ["File", "Edit", "View", "History", "Window", "Help", "文件", "编辑", "显示", "历史记录", "窗口", "帮助",
                         "ファイル", "編集", "表示", "履歴", "ウインドウ", "ヘルプ"]
        let menuBar = fgTexts.contains { t in t.box.midY > 0.95 && menuWords.contains { t.text.contains($0) } }
        let fgPage = fgTexts.contains { $0.text.contains("Paragraph") }
        let fgOut = outside(fgItems).count
        showOutside(fgItems)
        check("隐私（前面）：测试页在最前面，旁边露出来的白页（同一个浏览器的别的窗口）、浮在右上的别的 App 的窗口都不进截图："
              + "认的字、控件、发给 AI 的字和图里都没有记号字；测试页、菜单栏照样截到",
              exposed && otherOnTop && fgShot != nil && marked(fgTexts.map(\.text)).isEmpty && marked(fgItems.map(\.name)).isEmpty
              && !fgMsg.uppercased().contains("MARKER") && marked(fgAI).isEmpty && fgPage && menuBar && fgOut == 0,
              "exposed \(exposed) other on top \(otherOnTop) shot \(fgShot != nil) texts \(marked(fgTexts.map(\.text))) items \(marked(fgItems.map(\.name))) "
              + "msg \(fgMsg.uppercased().contains("MARKER")) ai \(marked(fgAI)) page \(fgPage) menu bar \(menuBar) outside \(fgOut)")
        // 别的 App 的那个窗口用完就关（测试自己开的）
        if let mp = ProcessInfo.processInfo.environment["MARKER_PID"].flatMap({ pid_t($0) }) { kill(mp, SIGTERM) }
        await wait(0.5)

        // 1. 量一量：A 在最前面；B 被同一个浏览器的窗口整个挡住（你在用这个浏览器时）；C 被别的 App 的窗口整个挡住；
        //    D 向导照它平时的做法在后面新开一个窗口（OwnWindow.open，放在白页后面）
        await toFront(test)
        await reset(test)
        let frontCovered = SidePreview.covered(test.id)
        let f = await measure(test, "A")
        info("A 在最前面：" + describe(f))
        let fl = await lazy(test, "A 在最前面")
        await reset(test)

        await toFront(cover)
        let isCovered = SidePreview.covered(test.id)
        check("整个挡住了才算挡住（和看一眼时用的那条一样）：在最前面不算，白页盖住算", !frontCovered && isCovered
              && isCovered == WindowList.fullyCovered(test.id), "front \(frontCovered) covered \(isCovered) fullyCovered \(WindowList.fullyCovered(test.id))")
        let c = await measure(test, "B")
        info("B 被同一个浏览器的窗口整个挡住：" + describe(c))
        check("准确：被同一个浏览器的窗口整个挡住时，读整页读到的字和在最前面时一模一样（\(c.text.count) 个字）", !f.text.isEmpty && c.text == f.text,
              "front \(f.text.count) covered \(c.text.count)")
        let cl = await lazy(test, "B 被挡住时")
        await toFront(test)
        let lateB = (page(test)["io"] ?? 0) >= 1
        info("B 之后拿到最前面：往下滚才出来的内容出来了 \(lateB)")
        await reset(test)

        // C：别的 App 的窗口（这个测试程序自己开一张不透明的白纸，盖住测试页；测完就关）
        let sheet = NSWindow(contentRect: NSRect(x: coverFrame.minX, y: H - coverFrame.maxY, width: coverFrame.width, height: coverFrame.height),
                             styleMask: [.borderless], backing: .buffered, defer: false)
        sheet.isOpaque = true
        sheet.backgroundColor = NSColor(white: 0.96, alpha: 1)
        sheet.hasShadow = false
        sheet.isReleasedWhenClosed = false
        sheet.orderFrontRegardless()
        await wait(1.5)
        let o = await measure(test, "C")
        info("C 被别的 App 的窗口整个挡住：" + describe(o))
        check("准确：被别的 App 的窗口整个挡住时，读整页读到的字和在最前面时一模一样（\(o.text.count) 个字）", !f.text.isEmpty && o.text == f.text,
              "front \(f.text.count) covered \(o.text.count)")
        let ol = await lazy(test, "C 被挡住时")
        sheet.orderOut(nil)
        await toFront(test)
        let lateC = (page(test)["io"] ?? 0) >= 1
        info("C 之后拿到最前面：往下滚才出来的内容出来了 \(lateC)")
        await reset(test)
        info("往下滚才出来的内容：A 在最前面 \(fl.items) 条，B 被同一个浏览器挡住 \(cl.items) 条，C 被别的 App 挡住 \(ol.items) 条")
        check("按得动：在最前面、被挡住时都按得动测试页上的按钮（按名字找，不看位置）", fl.pressed && cl.pressed && ol.pressed, "A \(fl) B \(cl) C \(ol)")

        // D：向导平时的做法：在测试的 Chrome 里新开一个窗口、放在白页后面
        await toFront(cover)
        let own = await OwnWindow.open("http://127.0.0.1:8798/preview.html?own=1", like: test, behind: cover)
        var ownFrozen = false
        if let own {
            await wait(2.5)
            let ownFrame = WindowList.frame(own.id) ?? .zero
            let ownCovered = SidePreview.covered(own.id)
            let d = await measure(own, "D")
            ownFrozen = d.thumbChanges <= 1
            info("D 小飞新开在后面的窗口（\(Int(ownFrame.width))×\(Int(ownFrame.height))，整个被挡住 \(ownCovered)，最前面是白页 \(WindowList.front() == cover)）：" + describe(d))
            check("准确：小飞新开在后面的窗口读整页读到的字和测试页在最前面时一样（\(d.text.count) 个字）", d.text == f.text,
                  "front \(f.text.count) own \(d.text.count)")
            let dl = await lazy(own, "D 在后面时")
            info("D 往下滚才出来的内容：\(dl.items) 条（在最前面时 \(fl.items) 条）")
            await reset(own)
        } else {
            check("小飞平时的做法在测试的 Chrome 里新开一个窗口", false, "OwnWindow.open came back nil")
        }
        await toFront(cover)

        // 2. 侧边预览：真指、真点
        let mouse0 = CGEvent(source: nil)?.location ?? CGPoint(x: work.midX, y: work.midY)
        func cg(_ p: NSPoint) -> CGPoint { CGPoint(x: p.x, y: H - p.y) }
        // 你回来动了鼠标（鼠标不在测试上次放的地方）：马上停，不再挪鼠标、不再点
        var lastSet: CGPoint?
        var userBack = false
        func move(_ p: CGPoint) {
            if let lastSet, let now = CGEvent(source: nil)?.location, abs(now.x - lastSet.x) > 3 || abs(now.y - lastSet.y) > 3 {
                if !userBack { print("       (the mouse moved by itself: you are back, the test stops moving it)") }
                userBack = true
            }
            guard !userBack else { return }
            CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
            lastSet = p
        }
        /// 在那一点按下去会落到这个程序自己的窗口（面板、把手）上才点：点歪了不点到别的东西上。
        /// （不能看窗口列表里最上面的是谁：程序坞有一个看不见、点不到的全屏窗口，比面板高一层）
        func ours(_ p: CGPoint) -> Bool {
            let n = NSWindow.windowNumber(at: NSPoint(x: p.x, y: H - p.y), belowWindowWithWindowNumber: 0)
            let mine = NSApp.windows.contains { $0.isVisible && $0.windowNumber == n }
            if !mine {
                let owner = (CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(n)) as? [[String: Any]])?.first?[kCGWindowOwnerName as String] as? String
                print("       (at \(Int(p.x)),\(Int(p.y)) a click would land on window \(n) of \(owner ?? "?"), not ours)")
            }
            return mine
        }
        func click(_ p: CGPoint) async -> Bool {
            move(p)
            await wait(0.15)
            guard !userBack, ours(p) else { return false }
            CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
            await wait(0.06)
            CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
            return true
        }
        // 一直看着：这个程序有没有变成前台、面板有没有抢键盘
        var tookFront = false, tookKey = false
        let watcher = Timer(timeInterval: 0.05, repeats: true) { _ in
            if NSApp.isActive || NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid() { tookFront = true }
            if NSApp.keyWindow != nil { tookKey = true }
        }
        RunLoop.main.add(watcher, forMode: .common)

        let sp = SidePreview()
        SidePreview.closeAfter = 2
        let s = PreviewStatus(task: SidePreview.taskName("比较三款加热鞋，做成表格给我"),
                              progress: SidePreview.progressText(step: 3, percent: 40), percent: 40, window: test, working: true)
        sp.update(s, on: screen)
        let hf = sp.handleFrameForTest ?? .zero
        check("把手：贴着屏幕右边、上下居中，写着「小飞在做：…」和进度，点在闪",
              sp.handleShownForTest && hf.maxX == v.maxX && abs(hf.midY - v.midY) <= 1 && hf.width >= 150 && hf.width <= 250
              && sp.handleForTest?.titleText == "小飞在做：比较三款加热鞋，做成表格给我" && sp.handleForTest?.progressText == "第 3 步 · 已完成约 40%"
              && sp.handleForTest?.pulsing == true,
              "\(hf) «\(sp.handleForTest?.titleText ?? "")» «\(sp.handleForTest?.progressText ?? "")»")
        let handlePoint = cg(NSPoint(x: hf.midX, y: hf.midY))
        move(handlePoint)
        let hoverOpen = await until(2) { sp.isOpen && sp.panelForTest?.isVisible == true }
        // 刷新 4 张以后再看（连着 3 张一样才标暂停）
        let gotPicture = await until(5) { sp.panelForTest?.hasImage == true && (sp.panelForTest?.imageVersion ?? 0) >= 4 }
        // 同一个窗口 Chrome 这回画、下回不画（两轮实测不一样）：这会儿另截 4 张对照
        var nowThumbs: [CGImage?] = []
        for k in 0..<4 {
            if k > 0 { await wait(0.5) }
            nowThumbs.append(await SidePreview.thumbnail(of: test))
        }
        let nowChanges = changes(nowThumbs)
        let want: PreviewLook? = nowChanges >= 2 ? .live : nowChanges == 0 ? .paused : nil
        let settled = await until(3) { want == nil || sp.panelForTest?.look == want }
        let p1 = sp.panelForTest
        check("真的指到把手上：滑出面板，里面是测试页的小图（被白页整个挡着）；这会儿小图在变 → 写「实时画面」，不变 → 标「画面暂停」（这回另截的 4 张变了 \(nowChanges)/3 次）",
              hoverOpen && gotPicture && settled && p1?.titleText == "小飞在做：比较三款加热鞋，做成表格给我" && p1?.pullEnabled == true
              && p1?.pausedShown == (p1?.look == .paused),
              "open \(hoverOpen) picture \(gotPicture) look \(String(describing: p1?.look)) note «\(p1?.noteText ?? "")»")
        let pullAt = cg(NSPoint(x: p1?.pullOnScreen.midX ?? 0, y: p1?.pullOnScreen.midY ?? 0))
        let pulled = await click(pullAt)
        let testFront = await until(3) { WindowList.front() == test }
        check("真的点「拉出来看」：测试页拿到最前面，面板收起来", pulled && testFront && !sp.isOpen,
              "clicked \(pulled) front \(String(describing: WindowList.front())) open \(sp.isOpen)")
        await wait(0.8)
        move(CGPoint(x: handlePoint.x, y: handlePoint.y + 200))
        await wait(0.3)
        move(handlePoint)
        let reopen = await until(2) { sp.isOpen }
        let live = await until(4) { sp.panelForTest?.look == .front && (sp.panelForTest?.imageVersion ?? 0) >= 2 }
        let v0 = sp.panelForTest?.imageVersion ?? 0
        await wait(2.0)
        let v1 = sp.panelForTest?.imageVersion ?? 0
        let p2 = sp.panelForTest
        check("在最前面时再指上去：小图一秒刷新一两次（2 秒换了 \(v1 - v0) 次），没有「画面暂停」，「拉出来看」点不了、提示点「收回去」",
              reopen && live && v1 - v0 >= 2 && p2?.pausedShown == false && p2?.pullEnabled == false
              && p2?.noteText == "小飞的窗口在最前面：点「收回去」放回你的窗口后面", "open \(reopen) live \(live) look \(String(describing: p2?.look)) \(v0)→\(v1)")
        let backAt = cg(NSPoint(x: p2?.backOnScreen.midX ?? 0, y: p2?.backOnScreen.midY ?? 0))
        let backed = await click(backAt)
        let coverFront = await until(3) { WindowList.front() == cover }
        check("真的点「收回去」：原来在前面的窗口（白页）拿回前面，测试页回到它后面，面板收起来", backed && coverFront && !sp.isOpen,
              "clicked \(backed) front \(String(describing: WindowList.front()))")
        await wait(0.8)
        move(CGPoint(x: handlePoint.x, y: handlePoint.y + 200))
        await wait(0.3)
        move(handlePoint)
        let open3 = await until(2) { sp.isOpen }
        move(CGPoint(x: work.minX + 400, y: work.minY + 300))
        let t0 = Date()
        let selfClosed = await until(5) { !sp.isOpen }
        let after = Date().timeIntervalSince(t0)
        check("鼠标离开 2 秒没碰：面板自己收起来（这回 \(String(format: "%.1f", after)) 秒），把手还在", open3 && selfClosed && after >= 1.5 && after <= 3.5
              && sp.handleShownForTest, "open \(open3) closed \(selfClosed) after \(after)")
        await wait(0.5)
        let clicked1 = await click(handlePoint)
        let byClick = await until(2) { sp.isOpen }
        await wait(2.0)
        let stillOpen = sp.isOpen
        let clicked2 = await click(handlePoint)
        let toggled = await until(2) { !sp.isOpen }
        check("真的点把手：滑出面板（刚滑出来就点不会关掉）；过一会儿再点一下：收起来", clicked1 && byClick && stillOpen && clicked2 && toggled,
              "\(clicked1) \(byClick) \(stillOpen) \(clicked2) \(toggled)")
        // 向导平时的做法新开在后面的那个窗口：面板上看它（量的时候小图不动 → 应该标「画面暂停」）
        if let own {
            SidePreview.closeAfter = 8
            var so = s
            so.window = own
            sp.update(so, on: screen)
            // 面板换过的图是累计的：从现在起再换 4 张（连着 3 张一样才标暂停）
            let base = sp.panelForTest?.imageVersion ?? 0
            sp.open()
            let gotOwn = await until(6) { (sp.panelForTest?.imageVersion ?? 0) >= base + 4 }
            let po = sp.panelForTest
            check("面板看小飞新开在后面的窗口：量的时候小图\(ownFrozen ? "不动 → 标「画面暂停」、写着小飞照样在读、在做" : "在变 → 写「实时画面」")",
                  gotOwn && (ownFrozen ? po?.look == .paused && po?.pausedShown == true
                                         && po?.noteText == "被挡着：画面不更新，下面的内容要露出来才加载；小飞照样在做"
                                       : po?.look == .live),
                  "look \(String(describing: po?.look)) «\(po?.noteText ?? "")»")
            sp.close()
            await wait(0.3)
            let closed = await AX.run { OwnWindow.close(own) }
            info("D 的窗口关掉了 \(closed)")
            SidePreview.closeAfter = 2
        }
        watcher.invalidate()
        check("从头到尾：小飞没变成前台，面板、把手没抢键盘", !tookFront && !tookKey, "front \(tookFront) key \(tookKey)")
        sp.hide()
        check("做完、结束：把手、面板都收走", !sp.handleShownForTest && sp.panelForTest == nil && !sp.isOpen)
        check("测试中途你没有回来动鼠标（动了的话后面那些真指、真点没做完，要重测）", !userBack)
        if !userBack {
            CGWarpMouseCursorPosition(mouse0)
            CGAssociateMouseAndMouseCursorPosition(1)
        }
        SidePreview.closeAfter = 4

        print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
        return failures == 0
    }
}
