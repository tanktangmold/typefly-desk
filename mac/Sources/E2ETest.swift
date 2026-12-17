import AppKit

/// 开发用：--live-test 里跑的端到端测试（和 Windows 0.4.5 一样，用真实的 AI 在测试网页上做任务）：
/// --e2e-pause N：向导动手做第 N 步时点「暂停」→ 做完这一下就停；6 秒里不该多出步骤、不该再问 AI；再点「继续」接着做完。
/// --e2e-input N：向导做第 N 步时，当成你在网页空白处点了一下 → 该自动停下（提问框收着就不放下来）；2 秒后点「继续」。
/// --e2e-end-fill N：向导填第 N 个框的那一刻点「结束」→ 等这一下填完、核对完才停；框里不留半截字；留一张小结。
/// --e2e-confirm：「帮我做」计划出来后不自己开始，点「开始做」→ 面板收起来，小条写「帮我做：第 1 步」（在后台是「后台做：第 1 步」）。
/// --e2e-teach N：做第 N 步时点小条上的「暂停」→「这步教我」→ 下一步圈给你看时点「剩下的你帮我做」→ 收起来接着做完。
/// --e2e-why N（配 --e2e-end-fill 用，只在测试副本里）：开发模式下结束以后问「为什么停？」，点第 N 个（1「它做错了」：AI 写一张改进建议，状态：待审核）。
/// --e2e-stopped go|other：任务停下来（「任务停在第 N 步」的卡片，配 --hard-stop N 用）时点「继续做」/「换个办法」→ 接着做，本机存的删掉。
/// --real-mouse：真的用鼠标点（光标移过去按下、松开，点完放回原处）。只在你没在用电脑的时候跑。向导自己从来不动鼠标
enum E2E {
    static var fails = 0
    static var checks = 0
    static var realMouse = false
    static var confirmByClick = false
    static var whyPick: Int?

    static func say(_ name: String, _ ok: Bool, _ detail: String = "") {
        checks += 1
        if !ok { fails += 1 }
        print("E2E \(ok ? "ok  " : "FAIL") \(name)" + (detail.isEmpty ? "" : "\n       \(detail)"))
        fflush(stdout)
    }

    @MainActor
    static func until(_ timeout: Double, _ cond: () -> Bool) async -> Bool {
        let t0 = Date()
        while Date().timeIntervalSince(t0) < timeout {
            if cond() { return true }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return cond()
    }

    static func sleep(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }

    /// 点向导自己的按钮（提问框右上角、小条上）。--real-mouse 时你在用电脑：不动你的鼠标，改成只发给向导窗口的点击
    @MainActor
    static func press(_ r: NSRect?) async -> Bool {
        guard let r else { return false }
        if realMouse && userActive() {
            print("E2E note: you are using the computer, so this click does not move the mouse")
            return GuidePanel.clickForTest(r)
        }
        return realMouse ? await realClick(NSPoint(x: r.midX, y: r.midY)) : GuidePanel.clickForTest(r)
    }

    static var lastRealClick: Date?

    /// 你在用电脑吗：30 秒内有输入，而且不是我们自己刚才真点的那一下
    static func userActive() -> Bool {
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        guard idle < 30 else { return false }
        guard let t = lastRealClick else { return true }
        return idle + 0.5 < Date().timeIntervalSince(t)
    }

    /// 真的用鼠标点一下（屏幕坐标，左下角是原点）：光标移过去、按下、松开，再放回原处
    @MainActor
    static func realClick(_ p: NSPoint) async -> Bool {
        let back = CGEvent(source: nil)?.location
        let at = CGPoint(x: p.x, y: WindowList.mainHeight - p.y)
        guard let move = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: at, mouseButton: .left),
              let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: at, mouseButton: .left),
              let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: at, mouseButton: .left) else { return false }
        move.post(tap: .cghidEventTap)
        await sleep(0.08)
        down.post(tap: .cghidEventTap)
        await sleep(0.07)
        up.post(tap: .cghidEventTap)
        await sleep(0.35)
        if let back { CGWarpMouseCursorPosition(back) }
        lastRealClick = Date()
        return true
    }

    /// 任务窗口里没被别的窗口挡住的一块空白（窗口下面那一截）
    static func blankPoint(in wid: CGWindowID) -> NSPoint? {
        guard let f = WindowList.frame(wid) else { return nil }
        for fy in [0.1, 0.18, 0.28] {
            for fx in [0.5, 0.7, 0.3, 0.88] {
                let p = NSPoint(x: f.minX + f.width * fx, y: f.minY + f.height * fy)
                if WindowList.top(at: p)?.id == wid { return p }
            }
        }
        return nil
    }

    /// 任务停下来的卡片上点「继续做」或「换个办法」（只点第一次停下的那张）
    @MainActor
    static func stoppedTest(_ g: ScreenGuide, other: Bool) async {
        await sleep(0.8)
        let title = other ? "换个办法" : "继续做"
        let saved = FileManager.default.fileExists(atPath: PausedTask.file.path)
        say("停下来：卡片「任务停在第 N 步」，有「\(title)」，存在本机", saved && g.testPanel.buttonOnScreen(title) != nil
            && g.panelState.contains("任务停在第"), g.panelState)
        let r0 = GuideBrain.requestsForTest
        let clicked = await press(g.testPanel.buttonOnScreen(title))
        let goes = await until(20) { GuideBrain.requestsForTest > r0 && !g.panelState.contains("任务停在第") }
        say("点「\(title)」：接着做，本机存的删掉", clicked && goes && !FileManager.default.fileExists(atPath: PausedTask.file.path)
            && (!other || g.testHistory.contains { $0.hasPrefix("The user asked the guide to try a different way") }),
            "\(g.testPanel.notchText) · \(g.panelState)")
    }

    static func install(window wid: CGWindowID, pauseAt: Int?, inputAt: Int?, endAtFill: Int?, teachAt: Int? = nil, stopped: String? = nil, why: Int? = nil) {
        // 「为什么停？」要开发模式：只在测试副本自己的数据文件夹里打开（不碰你的）
        if let why, GuideData.isTestCopy {
            whyPick = why
            try? GuideData.write(Data(), to: GuideData.folder.appendingPathComponent("guide-dev-mode"))
        }
        if let stopped {
            var once = false
            ScreenGuide.onStoppedForTest = {
                guard !once else { return }
                once = true
                Task { @MainActor in await stoppedTest(ScreenGuide.shared, other: stopped == "other") }
            }
        }
        guard pauseAt != nil || inputAt != nil || endAtFill != nil || teachAt != nil else { return }
        var fills = 0
        var pauseDone = false, inputDone = false, endDone = false, teachDone = false
        ScreenGuide.onActionForTest = { kind, step in
            let g = ScreenGuide.shared
            if let n = teachAt, !teachDone, step >= n {
                teachDone = true
                Task { @MainActor in await teachTest(g, step: step) }
            }
            if let n = pauseAt, !pauseDone, step >= n {
                pauseDone = true
                Task { @MainActor in await pauseTest(g, step: step) }
            }
            if let n = inputAt, !inputDone, step >= n {
                inputDone = true
                Task { @MainActor in await inputTest(g, step: step, window: wid) }
            }
            if kind == "fill" { fills += 1 }
            if let n = endAtFill, !endDone, kind == "fill", fills == n, let pid = WindowList.pid(of: wid) {
                endDone = true
                // 这一刻还没往框里写：记下每个框里现在的字（填完对一对：变了的框只能是整段新字，不能是半截）
                let before = AX.allFields(in: TaskWindow(id: wid, pid: pid)).map { ($0.element, AX.value($0.element)) }
                let text = ScreenGuide.fillTextForTest
                Task { @MainActor in await endTest(g, step: step, window: TaskWindow(id: wid, pid: pid), before: before, text: text) }
            }
        }
    }

    /// 「等你确认」的计划下面点「开始做」
    @MainActor
    static func confirmTest(_ g: ScreenGuide) async {
        await sleep(0.9)   // 等面板放下来
        let shown = g.testPanel.buttonOnScreen("开始做") != nil && g.testPanel.buttonOnScreen("改一下") != nil
        say("「帮我做」列好计划：等你确认，下面是「开始做」「改一下」", shown && g.panelState.contains("等你确认"), g.panelState)
        let clicked = await press(g.testPanel.buttonOnScreen("开始做"))
        // 任务窗口在后面（--background）是「后台做：第 1 步」，在最前面是「帮我做：第 1 步」（和 Windows 0.6.4 一样）
        let ok = await until(5) { g.testPanel.collapsed && (g.testPanel.notchText.hasPrefix("帮我做：第 1 步") || g.testPanel.notchText.hasPrefix("后台做：第 1 步")) }
        say("点「开始做」：面板收起来，小条写「帮我做 / 后台做：第 1 步」", clicked && ok, "\(g.testPanel.notchText) · collapsed \(g.testPanel.collapsed)")
    }

    /// 「帮我做」做到一半：小条上「暂停」→「这步教我」→「剩下的你帮我做」
    @MainActor
    static func teachTest(_ g: ScreenGuide, step: Int) async {
        let clicked = await press(g.testPanel.toggleOnScreen)
        let paused = await until(15) { g.testPaused && !g.testDoing && g.testPanel.buttonOnScreen("这步教我") != nil }
        say("第 \(step) 步点小条上的「暂停」：面板放下来，有「这步教我」", clicked && paused, g.panelState)
        let teach = await press(g.testPanel.buttonOnScreen("这步教我"))
        let circled = await until(40) { ScreenGuide.mode == .point && g.testPanel.buttonOnScreen("剩下的你帮我做") != nil }
        say("点「这步教我」：换成「指给我看」，下一步圈给你看，旁边有「剩下的你帮我做」", teach && circled, g.panelState)
        let r0 = GuideBrain.requestsForTest
        let hand = await press(g.testPanel.buttonOnScreen("剩下的你帮我做"))
        let goes = await until(25) { ScreenGuide.mode == .goal && g.testPanel.collapsed && GuideBrain.requestsForTest > r0 }
        say("点「剩下的你帮我做」：换回「帮我做」，面板收起来接着做", hand && goes, "\(g.testPanel.notchText) · collapsed \(g.testPanel.collapsed)")
    }

    @MainActor
    static func pauseTest(_ g: ScreenGuide, step: Int) async {
        let clicked = await press(g.testPanel.toggleOnScreen)
        let stopped = await until(15) { g.testPaused && !g.testDoing && g.panelState.contains("已暂停") }
        say("第 \(step) 步动手时点「暂停」：做完这一下就停，说「已暂停。」", clicked && stopped, g.panelState)
        let s0 = g.testStepCount, r0 = GuideBrain.requestsForTest
        await sleep(6)
        say("暂停着 6 秒：没多出步骤，也没再问 AI", g.testStepCount == s0 && GuideBrain.requestsForTest == r0 && g.testPaused,
            "steps \(s0)→\(g.testStepCount), AI asks \(r0)→\(GuideBrain.requestsForTest)")
        let again = await press(g.testPanel.toggleOnScreen)
        let goes = await until(25) { GuideBrain.requestsForTest > r0 }
        say("点「继续」：先记一句「暂停过」，再看一眼屏幕接着做", again && goes && g.testHistory.contains { $0.contains("paused the guide") }, g.panelState)
    }

    @MainActor
    static func inputTest(_ g: ScreenGuide, step: Int, window wid: CGWindowID) async {
        let wasCollapsed = g.testPanel.collapsed
        let open = blankPoint(in: wid)
        // 先当成你一直在动（没停手）：看清楚它停着、没再问 AI，再放手，看它自己接着做（和 Windows 0.6.6 一样）
        ScreenGuide.userIdleForTest = { 0 }
        defer { ScreenGuide.userIdleForTest = nil }
        if realMouse {
            // 真的鼠标：网页上得有露出来的空白才点得到
            guard let p = open else {
                say("第 \(step) 步：你在网页空白处点一下 → 停手让你", false, "测试网页整个被别的窗口挡住了，没有能点的空白")
                return
            }
            _ = await realClick(p)
        } else {
            // 后台：送一个「你在网页上点了一下」给向导（不带记号，和你自己的点击一样）；网页被别的窗口挡着时，
            // 当作点在网页上（向导平时按那个点上面最上层是哪个窗口来判断）
            let p = open ?? WindowList.frame(wid).map { NSPoint(x: $0.midX, y: $0.minY + $0.height * 0.18) } ?? .zero
            if open == nil { ScreenGuide.userInTaskForTest = true }
            if let e = NSEvent.mouseEvent(with: .leftMouseDown, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                g.userInputForTest(e, at: p)
            }
            ScreenGuide.userInTaskForTest = nil
        }
        let stopped = await until(15) { g.testPaused && !g.testDoing && g.panelState.contains("你在用这个窗口：停手后我") }
        say("第 \(step) 步：你在网页空白处点了一下 → 做完这一下就停手，说「你在用这个窗口：停手后我接着做」", stopped, g.panelState)
        if wasCollapsed {
            say("提问框原来收着：不放下来，小条上写「你在用这个窗口：停手后我…接着做」+「继续」「结束」",
                g.testPanel.collapsed && g.testPanel.notchText.hasPrefix("你在用这个窗口：停手后我") && g.testPanel.notchControls == .resume,
                "\(g.testPanel.notchText) \(g.testPanel.notchControls) collapsed \(g.testPanel.collapsed)")
        }
        let r0 = GuideBrain.requestsForTest
        await sleep(2)
        say("你还在动（2 秒）：停着，没再问 AI", GuideBrain.requestsForTest == r0 && g.testPaused)
        // 你停手了：不用点「继续」
        ScreenGuide.userIdleForTest = nil
        let goes = await until(25) { GuideBrain.requestsForTest > r0 }
        say("你停手 3 秒：不用点「继续」，自己记一句「你动过」，再看一眼屏幕接着做", goes
            && g.testHistory.contains { $0.contains("user did something") || $0.hasPrefix("The user was using the browser window") }, g.panelState)
    }

    @MainActor
    static func endTest(_ g: ScreenGuide, step: Int, window: TaskWindow, before: [(AXUIElement, String)], text: String) async {
        let clicked = await press(g.testPanel.endOnScreen)
        let waited = g.panelState.contains("做完手上这一下就停") || g.testDoing
        let summary = await until(20) { g.panelState.contains("已结束：停在这里了。") }
        say("填第 \(step) 步那个框的时候点「结束」：等这一下填完再停，留一张小结", clicked && summary, g.panelState)
        say("小结里有刚才填的这一步，写着「还没做」", g.panelState.contains("做了这些：") && g.panelState.contains("还没做："), "waited for the fill: \(waited)")
        // 框里：变了的只能是整段新字（没有半截）
        let after = await AX.run { before.map { ($0.1, AX.value($0.0)) } }
        let changed = after.filter { $0.0 != $0.1 }
        let half = changed.filter { !AX.sameValue($0.1, text) }
        say("框里没有半截字：变了的框都是整段「\(text)」", half.isEmpty,
            "changed: " + changed.map { "「\($0.0)」→「\($0.1)」" }.joined(separator: ", "))
        let r0 = GuideBrain.requestsForTest, s0 = g.testStepCount
        await sleep(3)
        say("结束了：不再往下做（3 秒里没再问 AI）", GuideBrain.requestsForTest == r0 && g.testStepCount == s0)
        if let n = whyPick { await whyTest(g, pick: n) }
        g.end()
    }

    /// 开发模式：结束的小结下面问「为什么停？」，点一个；「它做错了」「它太慢了」：用真的 AI 写一张改进建议（存在测试副本的 guide-review 里）
    @MainActor
    static func whyTest(_ g: ScreenGuide, pick n: Int) async {
        let asked = g.panelState.contains("（开发模式）为什么停？点一个，帮向导改进：")
        say("开发模式：小结下面问「为什么停？」（我自己不想做了 / 它做错了 / 它太慢了 / 跳过）", asked
            && g.panelState.contains("{[我自己不想做了] [它做错了] [它太慢了] [跳过]}"), g.panelState)
        let before = (try? FileManager.default.contentsOfDirectory(atPath: ReviewCards.folder.path)) ?? []
        let clicked = await press(g.testPanel.optionOnScreen(0, n))
        let mine = n == 0 || n == 3
        let done = await until(60) { g.panelState.contains(mine ? "好，记下了。" : "改进建议已记下，等你审核（") || g.panelState.contains("改进建议没写成。") }
        let after = (try? FileManager.default.contentsOfDirectory(atPath: ReviewCards.folder.path)) ?? []
        let new = after.filter { !before.contains($0) }
        let text = new.first.flatMap { try? String(contentsOf: ReviewCards.folder.appendingPathComponent($0), encoding: .utf8) } ?? ""
        if mine {
            say("点「\(n == 0 ? "我自己不想做了" : "跳过")」：「好，记下了。」，不写建议", clicked && done && new.isEmpty, g.panelState)
        } else {
            // 原因是那几类之一、有证据、改法是那几种之一（走 ChatGPT 时 schema 不发给模型，全靠提示词）
            let causeOK = ReviewCards.causes.contains { text.contains("## 原因\n\n\($0)\n") }
            let kindOK = ReviewCards.fixKinds.contains { text.contains("## 建议怎么改（\($0)）") }
            say("点「\(n == 1 ? "它做错了" : "它太慢了")」：AI 写好一张改进建议（状态：待审核、证据、原因和改法都是那几类之一），面板上说文件名", clicked && done
                && g.panelState.contains("改进建议已记下，等你审核（") && new.count == 1 && text.contains("状态：待审核")
                && text.contains("## 证据（步骤记录）\n\n- ") && causeOK && kindOK, (new.first ?? "no card") + "\n" + text.prefix(1400))
            if let f = new.first { print("CARD \(ReviewCards.folder.appendingPathComponent(f).path)") }
        }
    }
}
