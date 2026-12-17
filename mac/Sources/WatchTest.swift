import AppKit
import Carbon

// 开发用（--watch-click-test <wid> [shots]）：「看我做」用真的点击、真的按键走一遍。测试窗口「AGT-watch-test」（在庫、パスワード、
// メール通知、言語、保存、メモ）是另开的一个 App（向导听不到自己 App 里的点击）；它的メモ框把「@」当成输入法正在拼的字（にほん）。
// 光标点完放回原处；测完换回原来的输入法、原来在前面的 App；做法存在临时的测试文件夹里。全过打印 WATCH CLICK TEST: OK
extension ScreenGuide {
    static func watchClickTest(window wid: CGWindowID, shots: URL?) {
        let data = FileManager.default.temporaryDirectory.appendingPathComponent("typefly-watch-click-\(getpid())")
        GuideData.folderOverride = data
        GuidePanel.quiet = true
        var fails = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            if !ok { fails += 1 }
            print((ok ? "  ok   " : "  FAIL ") + name + (ok || detail.isEmpty ? "" : "\n       " + detail))
            fflush(stdout)
        }
        // 都在主线程上看（「我的做法」窗口第一次用时才建，不能在别的线程上建）
        @MainActor func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }
        @MainActor func until(_ s: Double, _ cond: () -> Bool) async -> Bool {
            let end = Date().addingTimeInterval(s)
            while Date() < end {
                if cond() { return true }
                await wait(0.1)
            }
            return cond()
        }
        @MainActor func shot(_ name: String, _ w: NSWindow?) async {
            guard let shots, let w else { return }
            guard let s = try? await ScreenShot.capture(window: CGWindowID(w.windowNumber), forAI: false),
                  let png = NSBitmapImageRep(cgImage: s.image).representation(using: .png, properties: [:]) else { print("  (no shot: \(name))"); return }
            try? png.write(to: shots.appendingPathComponent("watch-\(name).png"))
        }
        guard let pid = WindowList.pid(of: wid) else { print("no test window \(wid)"); exit(2) }
        let task = TaskWindow(id: wid, pid: pid)
        let inputSource = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue()
        let front = NSWorkspace.shared.frontmostApplication

        @MainActor func finish(aborted: Bool = false) {
            ScreenGuide.shared.end()
            RecipesWindow.shared.hide()
            if let src = inputSource { TISSelectInputSource(src) }
            if let front, !front.isTerminated { front.activate(options: []) }
            try? FileManager.default.removeItem(at: data)
            GuideData.folderOverride = nil
            print(aborted ? "WATCH CLICK TEST: ABORTED" : fails == 0 ? "WATCH CLICK TEST: OK" : "WATCH CLICK TEST: \(fails) FAILED")
            fflush(stdout)
            exit(aborted ? 3 : fails == 0 ? 0 : 1)
        }
        /// 你在用电脑：马上停（不跟你抢鼠标键盘）
        @MainActor func stopIfYouAreHere() {
            guard E2E.userActive() else { return }
            print("ABORTED: you were using the computer")
            finish(aborted: true)
        }
        @MainActor func click(_ it: ScreenItem?) async -> Bool {
            stopIfYouAreHere()
            guard let it else { return false }
            let f = it.appKitFrame
            // 勾选框点在框上（系统的勾选框只认框和字，点在后面的空白不算）
            let x = WatchAX.toggleKinds.contains(it.kind) ? f.minX + min(9, f.width / 2) : f.midX
            return await E2E.realClick(NSPoint(x: x, y: f.midY))
        }
        /// 打字前换成英文键盘（你平时用的输入法不来拼字；测完换回原来的）
        @MainActor func useABC() {
            if let abc = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue() { TISSelectInputSource(abc) }
        }
        /// 换成这台 Mac 上已经开着的某个输入法（没开就不换）
        @MainActor func useInputSource(_ id: String) -> Bool {
            let list = TISCreateInputSourceList([kTISPropertyInputSourceID as String: id] as CFDictionary, false)?.takeRetainedValue() as? [TISInputSource]
            guard let src = list?.first else { return false }
            return TISSelectInputSource(src) == noErr
        }
        /// 一个一个真的按键（输入法按键码拼字）
        @MainActor func keys(_ codes: [Int]) async {
            stopIfYouAreHere()
            for c in codes {
                for down in [true, false] { CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(c), keyDown: down)?.post(tap: .cghidEventTap) }
                E2E.lastRealClick = Date()
                await wait(0.09)
            }
        }
        /// 像你一样打字（不带向导的记号）：每个字一个按键
        @MainActor func type(_ text: String) async {
            stopIfYouAreHere()
            for ch in text {
                let u = Array(String(ch).utf16)
                for down in [true, false] {
                    guard let e = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_A), keyDown: down) else { continue }
                    e.keyboardSetUnicodeString(stringLength: u.count, unicodeString: u)
                    e.post(tap: .cghidEventTap)
                }
                E2E.lastRealClick = Date()
                await wait(0.07)
            }
        }
        @MainActor func key(_ code: Int) async {
            stopIfYouAreHere()
            for down in [true, false] { CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: down)?.post(tap: .cghidEventTap) }
            E2E.lastRealClick = Date()
            await wait(0.2)
        }
        func findMenuItem(_ root: AXUIElement, _ title: String) -> AXUIElement? {
            var queue = [root], seen = 0
            while !queue.isEmpty && seen < 600 {
                let e = queue.removeFirst()
                seen += 1
                if AX.role(e) == kAXMenuItemRole, AX.string(e, kAXTitleAttribute) == title { return e }
                queue += AX.children(e)
            }
            return nil
        }

        Task { @MainActor in
            let g = ScreenGuide.shared
            var bar: WatchBar?
            onWatchStartedForTest = { bar = $0 }
            var review: WatchReview?
            onWatchReviewForTest = { review = $0 }

            // 1. 提问框上的「看我做」（点在向导自己的窗口里）
            g.start()
            await wait(0.8)
            let c1 = GuidePanel.clickForTest(g.watchButtonOnScreenForTest)
            let started = await until(3) { g.watchingForTest != nil && bar?.isVisible == true }
            await wait(0.3)
            check("点提问框上的「看我做」：提问框收起来，最上面一条「● 正在记：第 0 步」「■ 停止」「取消」",
                  c1 && started && !g.active && bar?.statusForTest == "● 正在记：第 0 步",
                  "click \(c1) started \(started) active \(g.active) bar \(bar?.statusForTest ?? "-")")
            await shot("1-bar-start", bar)

            // 2. 在测试窗口里真的点、真的打字
            let items = await AX.run { AX.readItems(in: task) }
            func item(_ name: String) -> ScreenItem? { items.first { $0.isControl && ($0.name == name || $0.label == name) } }
            print("  (controls: " + items.filter(\.isControl).map { "\($0.kind) 「\($0.name)」" + ($0.label.isEmpty ? "" : "/\($0.label)") }.joined(separator: ", ") + ")")
            _ = await click(item("在庫"))
            useABC()
            await wait(0.3)
            await type("15")
            await wait(0.3)
            _ = await click(item("パスワード"))
            await type("abc123")
            await wait(0.3)
            _ = await click(item("メール通知"))
            await wait(0.6)
            let mailNow = await AX.run { item("メール通知")?.element.map { AX.number($0, kAXValueAttribute) } ?? nil }
            print("  (メール通知 after the click: \(mailNow.map { $0 == 1 ? "on" : "off" } ?? "?"))")
            _ = await click(item("言語"))
            await wait(0.6)
            let jp = await AX.run { findMenuItem(AXUIElementCreateApplication(pid), "日本語") }
            let jpFrame = jp.flatMap { e in AX.frame(e) }
            if let f = jpFrame {
                stopIfYouAreHere()
                _ = await E2E.realClick(NSPoint(x: f.midX, y: WindowList.mainHeight - f.midY))
            } else {
                await key(kVK_Escape)
            }
            await wait(0.9)
            // メモ像聊天框：回车就发出去、清空。用这台 Mac 上开着的日文输入法真的拼「nihon」，回车确认（不算一步），再回车发出去（算一步）
            _ = await click(item("メモ"))
            let kotoeri = useInputSource("com.apple.inputmethod.Kotoeri.RomajiTyping.Japanese")
            if !kotoeri { useABC() }
            await wait(0.4)
            if kotoeri {
                await keys([kVK_ANSI_N, kVK_ANSI_I, kVK_ANSI_H, kVK_ANSI_O, kVK_ANSI_N])
                await wait(0.7)
                await key(kVK_Return)
                await wait(1.0)
            } else {
                await type("1")
                await wait(0.4)
            }
            await key(kVK_Return)
            await wait(1.0)
            _ = await click(item("保存"))
            await wait(1.0)
            let values = await AX.run { () -> String in
                ["在庫", "メモ"].map { n in item(n)?.element.map { "\(n)=\(AX.value($0))" } ?? "\(n)=?" }.joined(separator: " ")
            }
            print("  (test window: \(values), 日本語 menu item \(jpFrame != nil ? "found" : "not found"))")
            let barLine = bar?.statusForTest ?? ""
            await shot("2-bar-recording", bar)

            // 3. 横条上的「■ 停止」→ 确认窗口
            var stopClicked = false
            if let b = bar, let stop = b.stopButtonForTest {
                stopClicked = GuidePanel.postClick(stop, in: b)
            }
            let reviewed = await until(4) { review != nil && g.watchingForTest == nil }
            await wait(0.8)
            let steps = review?.stepsForTest ?? []
            let want = ["在「在庫」里填「15」", "在「パスワード」里输入（每次轮到你，不记内容）", "勾上「メール通知」", "在「言語」里选「日本語」",
                        kotoeri ? "在「メモ」里填「（日文）」" : "在「メモ」里填「1」", "按回车", "点「保存」"]
            // 日文输入法拼出来的是「にほん」还是「日本」看设置：只要是日文
            let memoStep = steps.count == 7 ? steps[4] : ""
            let memoOK = kotoeri ? memoStep.hasPrefix("在「メモ」里填「") && memoStep.unicodeScalars.contains { (0x3040...0x9FFF).contains($0.value) }
                                 : memoStep == want[4]
            print("  (input method for メモ: \(kotoeri ? "Japanese" : "ABC"))")
            check("真的点、真的打字（在另一个 App 里）：按顺序记下 7 步；密码只记「轮到你」；下拉列表里点的那一项不单记；日文输入法确认拼字的回车不记，发出去的回车记",
                  barLine == "● 正在记：第 7 步" && stopClicked && reviewed && steps.count == 7 && memoOK
                  && Array(steps[0..<4]) == Array(want[0..<4]) && Array(steps[5...]) == Array(want[5...]),
                  "bar \(barLine) stop \(stopClicked) review \(reviewed)\n       got:  \(steps.joined(separator: " / "))\n       want: \(want.joined(separator: " / "))")
            check("确认窗口：名字按窗口标题起「AGT-watch-test 的做法」；没有会变的日期，15、日本語默认每次一样",
                  review?.nameForTest == "AGT-watch-test 的做法" && review?.ruleForTest("15") == "fixed" && review?.ruleForTest("日本語") == "fixed",
                  "\(review?.nameForTest ?? "-") \(review?.valueRowsForTest ?? [])")
            await shot("3-review", review?.window)

            // 4. 「存成做法」→ 存好打开「我的做法」
            var saveClicked = false
            if let r = review, let w = r.window {
                let b = r.saveButtonForTest
                saveClicked = GuidePanel.postClick(w.convertToScreen(b.convert(b.bounds, to: nil)).center, in: w)
            }
            let opened = await until(4) { RecipesWindow.shared.isShownForTest && g.watchReviewForTest == nil }
            await wait(0.8)
            let saved = GuideRecipe.named("AGT-watch-test 的做法")
            let json = saved.map { (try? String(contentsOf: $0.folder.appendingPathComponent(GuideRecipe.jsonName), encoding: .utf8)) ?? "" } ?? ""
            check("点「存成做法」：存好（7 步，密码那步轮到你，文件里没有 abc123），打开「我的做法」列着它",
                  saveClicked && opened && saved?.steps.count == 7 && saved?.steps[1].manual == true && !json.contains("abc123")
                  && saved?.steps[3].choose == "日本語" && saved?.steps[2].choose == "on" && saved?.steps[5].kind == "Key"
                  && RecipesWindow.shared.textForTest.contains("AGT-watch-test 的做法"),
                  "click \(saveClicked) opened \(opened) steps \(saved?.steps.map { "\($0.kind) \($0.targetName) \($0.choose)" } ?? [])")
            await shot("4-my-recipes", RecipesWindow.shared.window)
            onWatchStartedForTest = nil
            onWatchReviewForTest = nil
            finish()
        }
    }
}

private extension NSRect {
    var center: NSPoint { NSPoint(x: midX, y: midY) }
}

extension WatchBar {
    /// 测试用：「■ 停止」在屏幕上的中心
    var stopButtonForTest: NSPoint? {
        guard isVisible else { return nil }
        return convertToScreen(stopButton.convert(stopButton.bounds, to: nil)).center
    }
}
