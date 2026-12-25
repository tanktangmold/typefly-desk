import AppKit
import AVFoundation

// 打开权限时用：系统设置里刚打开「屏幕录制」，正在跑的向导自己还看不出来（要重开才算）。
// 向导另开一个自己（带 --check-screen）问一下系统：开了就退出 0，没开退出 1。什么窗口都不开
// 给别的 AI 用：stdio 转给正在跑的 Typefly Desk（Claude Desktop、Claude Code、Gemini CLI 配这个命令）
if CommandLine.arguments.count == 2 && CommandLine.arguments[1] == "--mcp" { MCPBridge.run() }
if CommandLine.arguments.contains("--mcp-selftest") {
    Task { @MainActor in exit(await MCPSelfTest.run() ? 0 : 1) }
    RunLoop.main.run()
}

if CommandLine.arguments.count == 2 && CommandLine.arguments[1] == "--check-screen" {
    exit(CGPreflightScreenCaptureAccess() ? 0 : 1)
}

// Typefly Desk：Typefly 输入法的扩展，单独安装（放进「应用程序」文件夹）。
// 输入法启动时会在后台把它打开（--background）；按 ⌃⌥G，或点菜单栏输入法图标 ›「找不到在哪？」，弹出提问框。
// 也可以打开 typefly-guide://ask 叫出提问框，typefly-guide://close 关掉。

// 输入法提前退出时，往它的 stdin 写请求不能把向导带崩
signal(SIGPIPE, SIG_IGN)
// 开发用的命令（自测、摆样子）只编进测试版（build.sh 加 DEVTEST=1）；正式版不认这些，也不会当成正常打开
#if DEVTEST
// 开发用：TypeflyGuide --mcp-serve —— 只开一个 MCP 接口（随机端口、随机令牌，印在第一行），不碰正在跑的小飞，也不写 mcp.json
if CommandLine.arguments.contains("--mcp-serve") {
    setvbuf(stdout, nil, _IOLBF, 0)
    NSApplication.shared.setActivationPolicy(.accessory)
    MainActor.assumeIsolated {
        MCPServer.shared.start(test: true)
        print("\(MCPServer.shared.url) \(MCPServer.shared.token)")
    }
    NSApplication.shared.run()
}

// 开发用：--lang-test —— 回答、朗读跟着你说话的语言（UserLanguage）
if CommandLine.arguments.contains("--lang-test") {
    exit(MainActor.assumeIsolated { UserLanguageTest.run() } ? 0 : 1)
}

// 开发用的命令一行一行地打印（被中途停掉时也看得到打到哪里了）
setvbuf(stdout, nil, _IOLBF, 0)
// 开发用的命令都不开麦克风：「提问框一打开就在听」只给真用的时候（输入法在后台打开向导时带 --background）
if CommandLine.arguments.dropFirst().contains(where: { $0.hasPrefix("--") && $0 != "--background" }) { ScreenGuide.autoVoice = false; Speaker.silentForTest = true }

/// 开发用的命令：只跑事件循环（主线程上的事、AppKit 的事件都收），做完自己 exit。
/// 不能用 RunLoop.main.run()：还没有事件源时它马上返回，会接着往下走，当成正常打开的向导（弹出提问框、占用 ⌃⌥G）
func runDevLoop() -> Never {
    NSApplication.shared.setActivationPolicy(.accessory)
    NSApplication.shared.run()
    exit(0)
}

// 开发用：--bignote-test 文件夹 —— 黑底白字的大字画成图（各种语言、长短、浅色深色桌面），算位置；--bignote-test 文件夹 show：真的在屏幕上摆 6 秒
if let i = CommandLine.arguments.firstIndex(of: "--bignote-test"), i + 1 < CommandLine.arguments.count {
    let a = CommandLine.arguments
    Task { @MainActor in exit(await BigNoteTest.run(dir: a[i + 1], show: a.last == "show") ? 0 : 1) }
    runDevLoop()
}

/// Native task report UI verification: no microphone, account, network or real edits.
if let i = CommandLine.arguments.firstIndex(of: "--task-report-test") {
    let path = i + 1 < CommandLine.arguments.count ? CommandLine.arguments[i + 1] : nil
    Task { @MainActor in exit(await ScreenGuide.taskReportTest(render: path) ? 0 : 1) }
    runDevLoop()
}

// 开发用：--mode point|together|goal（不读、不改你在提问框里选的做法）
// 测试被叫停（你一动，测试脚本就发 SIGTERM 停掉它）：剪贴板放回测试开始时的样子再退出
nonisolated(unsafe) var testStopSource: DispatchSourceSignal?
if CommandLine.arguments.contains("--mode-test") || CommandLine.arguments.contains("--live-test") {
    signal(SIGTERM, SIG_IGN)
    let src = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
    src.setEventHandler {
        MainActor.assumeIsolated {
            if let c = Clipboard.keptForKill { Clipboard.restore(c) }
        }
        print("stopped by the test script (SIGTERM): clipboard put back")
        fflush(stdout)
        exit(143)
    }
    src.resume()
    testStopSource = src
}

if let i = CommandLine.arguments.firstIndex(of: "--mode"), i + 1 < CommandLine.arguments.count {
    ScreenGuide.modeOverride = GuideMode.allCases.first { $0.name == CommandLine.arguments[i + 1] }
}

// 开发用：TypeflyGuide --speed-test 截图.png "目标" [模型 …]（"-" 是输入法里选的那个）：第一行动作多久到
if let i = CommandLine.arguments.firstIndex(of: "--speed-test"), i + 2 < CommandLine.arguments.count {
    let a = CommandLine.arguments
    Task { await LiveSteps.speedTest(image: a[i + 1], goal: a[i + 2], models: i + 3 < a.count ? Array(a[(i + 3)...]) : ["-"]); exit(0) }
    runDevLoop()
}

// 开发用：TypeflyGuide --guide-test 截图.png "问题" 输出.png ["已经做过的步骤" …] [--mode …]
// 不弹窗、不截屏：拿现成的截图认字、问 AI（经过装好的输入法），把屏幕上会看到的圈和说明画在图上
if let i = CommandLine.arguments.firstIndex(of: "--guide-test"), i + 3 < CommandLine.arguments.count {
    let a = CommandLine.arguments
    let rest = Array(a.dropFirst(i + 4))
    let history = rest.firstIndex(of: "--mode").map { Array(rest[..<$0]) } ?? rest
    ScreenGuide.runTest(image: a[i + 1], goal: a[i + 2], output: a[i + 3], history: history)
    exit(0)
}

// 开发用：TypeflyGuide --plan-test 截图.png "要做的事" —— 「帮我做」的第一步：拿现成的截图认字、问 AI 做计划（经过装好的输入法），
// 打印计划、要先问的问题、会改什么，和提问框里给你看的样子
if let i = CommandLine.arguments.firstIndex(of: "--plan-test"), i + 2 < CommandLine.arguments.count {
    let a = CommandLine.arguments
    ScreenGuide.runPlanTest(image: a[i + 1], goal: a[i + 2])
    exit(0)
}

// 开发用：TypeflyGuide --voice-test 录音.aiff —— 不用麦克风，拿录音走一遍本机听写，打印听到的字
if let i = CommandLine.arguments.firstIndex(of: "--voice-test"), i + 1 < CommandLine.arguments.count {
    let path = CommandLine.arguments[i + 1]
    Task { await VoiceInput.runTest(file: path); exit(0) }
    runDevLoop()
}

// 开发用：open -n -a "Typefly Guide" --args --mic-test 结果.txt [秒数] —— 用真的麦克风听几秒（用 open 打开，权限才算在向导头上），
// 结果里只有麦克风、格式、音量和认出了几个字：不写说了什么，也不存声音
if let i = CommandLine.arguments.firstIndex(of: "--mic-test"), i + 1 < CommandLine.arguments.count {
    let a = CommandLine.arguments
    let seconds = i + 2 < a.count ? Double(a[i + 2]) ?? 4 : 4
    Task { await VoiceInput.runMicTest(output: a[i + 1], seconds: seconds); exit(0) }
    runDevLoop()
}

// 开发用：TypeflyGuide --pause-test 第一句.aiff 第二句.aiff 停顿秒数 —— 不用麦克风，检查点麦克风说话时什么时候算说完
if let i = CommandLine.arguments.firstIndex(of: "--pause-test"), i + 3 < CommandLine.arguments.count {
    let a = CommandLine.arguments
    Task { @MainActor in await VoiceInput.runPauseTest(first: a[i + 1], second: a[i + 2], gap: Double(a[i + 3]) ?? 1.2); exit(0) }
    runDevLoop()
}

// 开发用：TypeflyGuide --scroll-test 窗口号 down up right left … [--wheel] —— 在这个窗口中间真的滚几下（从终端直接跑，用终端的权限），
// 先拨滚动条（--wheel：只送滚轮），每下滚完只截这个窗口比一比、读出页面右上角的 pos x=… y=…。光标不动
if let i = CommandLine.arguments.firstIndex(of: "--scroll-test"), i + 2 < CommandLine.arguments.count {
    let a = CommandLine.arguments
    let wid = CGWindowID(a[i + 1]) ?? 0
    let steps = a.dropFirst(i + 2).compactMap { ScrollDirection(rawValue: $0) }
    Task { @MainActor in await ScrollLook.runTest(window: wid, steps: steps, wheelOnly: a.contains("--wheel")); exit(0) }
    runDevLoop()
}

// 开发用：TypeflyGuide --ax-test 窗口号 做什么 x y [参数] [--front] —— 在这个窗口里（x y 是从窗口左上角算的点）叫控件做一下，
// 打印做了没有、光标动没动、前台 App 变没变。做什么：describe、open、change、pick 选项、field、fill 字、scroll 方向、post、wheel 方向。
// 默认当成窗口在后台（只在它里面找）；--front：当成它在最前面（按屏幕上看到的找）
if let i = CommandLine.arguments.firstIndex(of: "--ax-test"), i + 4 < CommandLine.arguments.count {
    let a = CommandLine.arguments
    Task { @MainActor in
        await AXTest.run(window: CGWindowID(a[i + 1]) ?? 0, action: a[i + 2], x: Double(a[i + 3]) ?? 0, y: Double(a[i + 4]) ?? 0,
                         arg: i + 5 < a.count && !a[i + 5].hasPrefix("--") ? a[i + 5] : nil, front: a.contains("--front"))
        exit(0)
    }
    runDevLoop()
}

// 开发用：TypeflyGuide --live-test 窗口号 "问题" [秒数] [选项] —— 真的走一遍向导（提问框、问 AI、圈出来、能自动的自动做），
// 但只截这一个窗口、不截整块屏幕；到时间就关掉。从终端直接跑（用终端的录屏和辅助功能权限）。选项：
// --front / --background：当成任务窗口在 / 不在最前面；--fake-ai 回答.json：不问 AI，按顺序用写好的回答；
// --fake-scroll down,up；--manual：当成没有辅助功能权限；--confirm yes|no、--fill yes|no：过一会儿自己答；
// --post-bg：在后台也送点击；--run yes|no：命令那一步过一会儿自己点「运行」/「结束」；--mode point|together|goal：用哪种做法；
// --answers "…"：计划里的问题、做到一半问你的问题都当成你答了这句。每次提问框换样子都打印一行
if let i = CommandLine.arguments.firstIndex(of: "--echo-test"), i + 1 < CommandLine.arguments.count {
    let out = CommandLine.arguments[i + 1]
    Task { await VoiceInput.runEchoTest(output: out); exit(0) }
    runDevLoop()
}

// 开发用：--speak-test [音量 0–1] —— 按平常的路真的开口（默认音量 0）：多久出声、打断以后接着说下一句、排着的一句接一句
if let i = CommandLine.arguments.firstIndex(of: "--speak-test") {
    let a = CommandLine.arguments
    Speaker.silentForTest = false
    Speaker.volumeForTest = i + 1 < a.count ? Float(a[i + 1]) ?? 0 : 0
    Task { @MainActor in
        func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }
        let t0 = Date()
        func log(_ s: String) { print(String(format: "[%5.2f] ", Date().timeIntervalSince(t0)) + s) }
        Speaker.onSayForTest = { log("要说：\($0)") }
        Speaker.onSoundForTest = { log("  出声") }
        log("声音：\(Voices.info(for: Voices.main)?.name ?? "?")")
        Speaker.shared.onChange = { log(Speaker.shared.speaking ? "  说" : "  静") }
        Speaker.shared.warmUp()
        await wait(2)
        Speaker.shared.say("好的", .important)
        await wait(2)
        Speaker.shared.say("我会打开右上角的控制中心，把声音调小一点，然后告诉你调到了多少。", .important)
        await wait(2.5)
        log("打断")
        Speaker.shared.stop()
        Speaker.shared.say("好的，先停下。", .important)
        Speaker.shared.say("要接着做的时候，说一声就行。", .important)
        for _ in 0..<60 where Speaker.shared.speaking { await wait(0.2) }
        log(Speaker.shared.speaking ? "还没说完（不对）" : "说完了")
        exit(0)
    }
    runDevLoop()
}

// 开发用：语音对话真的走一遍（见 ScreenGuide.talkTest）
if let i = CommandLine.arguments.firstIndex(of: "--talk-test"), i + 3 < CommandLine.arguments.count {
    let a = CommandLine.arguments
    ScreenShot.onlyWindow = CGWindowID(a[i + 1]) ?? 0
    OwnWindow.anyBrowserForTest = { nil }
    ScreenGuide.followForTest = true
    ScreenGuide.forceFront = a.contains("--front") ? true : false
    GuidePanel.quiet = true
    if a.contains("--bar") { SystemBar.inTest = true; SystemBar.warmUp() }
    NSApplication.shared.setActivationPolicy(.accessory)
    let script = a.dropFirst(i + 3).compactMap { s -> (when: String, text: String)? in
        let p = s.split(separator: "|", maxSplits: 1).map(String.init)
        return p.count == 2 ? (p[0], p[1]) : nil
    }
    DispatchQueue.main.async { ScreenGuide.talkTest(script, seconds: Double(a[i + 2]) ?? 60, echo: a.contains("--echo")) { exit(0) } }
    NSApplication.shared.run()
}

if let i = CommandLine.arguments.firstIndex(of: "--live-test"), i + 2 < CommandLine.arguments.count {
    let a = CommandLine.arguments
    func value(_ flag: String) -> String? { a.firstIndex(of: flag).flatMap { $0 + 1 < a.count ? a[$0 + 1] : nil } }
    ScreenShot.onlyWindow = CGWindowID(a[i + 1]) ?? 0
    // 只在测试窗口里做：开网页不借你开着的浏览器、不用你的资料（任务窗口本身是测试用的 Chrome 时照旧在它里面开）
    OwnWindow.anyBrowserForTest = { nil }
    let seconds = i + 3 < a.count ? Double(a[i + 3]) ?? 60 : 60
    if let v = value("--fake-scroll") { GuideBrain.fakeScrolls = v.split(separator: ",").compactMap { ScrollDirection(rawValue: String($0)) } }
    if let path = value("--fake-ai"), let data = FileManager.default.contents(atPath: path),
       let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] {
        GuideBrain.fakeAnswers = list
        // 假的回答：别的地方（自己检查、交接）也一次都不问 AI
        HostAI.blockedForTest = true
    }
    if a.contains("--manual") { AutoClick.pretendNotAllowed = true }
    if a.contains("--follow") { ScreenGuide.followForTest = true }
    if a.contains("--front") { ScreenGuide.forceFront = true }
    if a.contains("--background") { ScreenGuide.forceFront = false }
    if let v = value("--confirm") { ScreenGuide.autoAnswer = v == "yes" }
    if let v = value("--fill") { ScreenGuide.autoFill = v == "yes" }
    if a.contains("--post-bg") { ScreenGuide.postInBackground = true }
    // 开发用：大页面也不精简着问（和 Windows 的 --no-lean 一样，拿来比 token 和准确）
    if a.contains("--no-lean") { ScreenGuide.leanOff = true }
    if let v = value("--run") { ScreenGuide.autoRun = v == "yes" }
    if let v = value("--answers") { ScreenGuide.autoAnswers = v }
    // 开发用：先放进这些文件（「|」隔开；测试时生成的文件）
    if let v = value("--files") { ScreenGuide.liveFiles = v.split(separator: "|").map { URL(fileURLWithPath: String($0)) } }
    // 开发用：每几步交接一次、一口气最多几步（测长任务的交接、停下的卡片）；不回的时候（0 每步等我确认，1 倒计时，2 直接做）
    if let v = value("--budget").flatMap({ Int($0) }) { ScreenGuide.budgetForTest = v }
    if let v = value("--hard-stop").flatMap({ Int($0) }) { ScreenGuide.hardStopForTest = v }
    if let v = value("--auto-wait").flatMap({ Int($0) }) { ScreenGuide.autoWaitForTest = min(2, max(0, v)) }
    GuidePanel.quiet = true
    E2E.realMouse = a.contains("--real-mouse")
    E2E.confirmByClick = a.contains("--e2e-confirm")
    E2E.install(window: ScreenShot.onlyWindow ?? 0, pauseAt: value("--e2e-pause").flatMap { Int($0) }, inputAt: value("--e2e-input").flatMap { Int($0) },
                endAtFill: value("--e2e-end-fill").flatMap { Int($0) }, teachAt: value("--e2e-teach").flatMap { Int($0) },
                stopped: value("--e2e-stopped"), why: value("--e2e-why").flatMap { Int($0) })
    // 「复制好了」会动剪贴板：做完放回原来的
    let clip = Clipboard.save()
    Clipboard.keptForKill = clip
    let mouse = NSEvent.mouseLocation
    let front = NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"
    NSApplication.shared.setActivationPolicy(.accessory)
    // 试验：网页扩展（测试用的浏览器配置里装了 BrowserExtension）：等它连上（最多 20 秒），网页里的事都叫它做（和 Windows 0.7.2 的 --ext 一样）
    let ext = a.contains("--ext")
    if ext {
        Web.trial = true
        WebBridge.shared.start()
    }
    var last = ""
    let t0 = Date()
    func done() {
        // 做过的步骤（每步一行，最多 220 个字）、写出来的文件：给测试脚本看
        for h in ScreenGuide.shared.historyForTest {
            print("STEP " + String(h.replacingOccurrences(of: "\n", with: " ⏎ ").prefix(220)))
        }
        for f in ScreenGuide.shared.outputFilesForTest { print("OUTPUT " + f.path) }
        ScreenGuide.shared.end()
        Clipboard.restore(clip)
        // 测「为什么停？」时打开的开发模式：关掉（只在测试副本的数据文件夹里）
        if E2E.whyPick != nil && GuideData.isTestCopy { try? FileManager.default.removeItem(at: GuideData.folder.appendingPathComponent("guide-dev-mode")) }
        print("mouse \(NSEvent.mouseLocation == mouse ? "did not move" : "moved (by you?)"); front app before: \(front), now: \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?")")
        if E2E.checks > 0 { print(E2E.fails == 0 ? "E2E ALL PASSED (\(E2E.checks))" : "E2E \(E2E.fails) FAILED") }
        print("COST task " + GuideCost.summary + " lean_asks=\(ScreenGuide.leanAsksForTest) lean_retries=\(ScreenGuide.leanRetriesForTest)\(ScreenGuide.leanOff ? " (no lean)" : "")")
        if ext { print("WEB calls=\(Web.calls) connected=\(WebBridge.shared.hasPeer(for: WindowList.pid(of: ScreenShot.onlyWindow ?? 0)))") }
        exit(0)
    }
    Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in
        let now = ScreenGuide.shared.panelState
        if now != last { last = now; print(String(format: "[%5.1f] ", Date().timeIntervalSince(t0)) + now) }
    }
    // 向导自己走完了（「好了 ✓」之后会关掉；「帮我做」做完了留着给你看结果）就不用等到时间
    func watchForEnd() {
        var resultSince: Date?
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
            if !ScreenGuide.shared.active { done() }
            // 做完了（自己检查完了，分数接在结果后面），或者停在了「任务停在第 N 步」的卡片上
            let state = ScreenGuide.shared.panelState
            if state.contains("做完了 ✓") && !state.contains("自己检查中…") || state.contains("任务停在第") {
                if Date().timeIntervalSince(resultSince ?? Date()) > 2 { done() }
                if resultSince == nil { resultSince = Date() }
            } else { resultSince = nil }
        }
    }
    if ext {
        Task { @MainActor in
            let up = await WebBridge.shared.waitConnected(seconds: 20, pid: WindowList.pid(of: ScreenShot.onlyWindow ?? 0))
            print("EXT \(up ? "connected " + WebBridge.shared.version : "NOT connected") (\(WebBridge.shared.browserPids.count) browsers)")
            ScreenGuide.liveTest(a[i + 2])
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { watchForEnd() }
        }
    } else {
        DispatchQueue.main.async { ScreenGuide.liveTest(a[i + 2]) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { watchForEnd() }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { done() }
    NSApplication.shared.run()
}

// 开发用：TypeflyGuide --items 窗口号 —— 打印向导看这个窗口时交给 AI 的控件单子（坐标是屏幕上的点）。只用在自己开的测试窗口上
if let i = CommandLine.arguments.firstIndex(of: "--items"), i + 1 < CommandLine.arguments.count, let wid = UInt32(CommandLine.arguments[i + 1]) {
    guard let pid = WindowList.pid(of: wid) else { print("no window \(wid)"); exit(1) }
    let t0 = Date()
    let items = AX.readItems(in: TaskWindow(id: wid, pid: pid))
    print(String(format: "%d items in %.2fs", items.count, Date().timeIntervalSince(t0)))
    if let f = WindowList.frame(wid) { print("window at \(Int(f.minX)), \(Int(WindowList.mainHeight - f.maxY)) size \(Int(f.width))×\(Int(f.height))") }
    for it in items {
        var line = "\(it.id): \(it.kind) \"\(it.name)\" [\(Int(it.frame.minX)), \(Int(it.frame.minY)), \(Int(it.frame.width)), \(Int(it.frame.height))]"
        if !it.state.isEmpty { line += " " + it.state }
        if !it.label.isEmpty { line += " label: \"\(it.label)\"" }
        if !it.row.isEmpty { line += " row: \"\(it.row)\"" }
        if !it.column.isEmpty { line += " column: \"\(it.column)\"" }
        print(line)
    }
    exit(0)
}

// 开发用：TypeflyGuide --ext-items 窗口号 [第几项 click|fill|select|check|files|read [值]] —— 试验（--ext）：等浏览器扩展连上（最多 20 秒），
// 打印扩展读到的单子（屏幕上的点，和 --items 一样的写法，后面带 #编号@框架）；给了第几项就叫扩展做一下，再读一遍。只用在测试用的浏览器窗口上
if let i = CommandLine.arguments.firstIndex(of: "--ext-items"), i + 1 < CommandLine.arguments.count, let wid = UInt32(CommandLine.arguments[i + 1]) {
    let a = CommandLine.arguments
    guard let pid = WindowList.pid(of: wid) else { print("no window \(wid)"); exit(1) }
    Web.trial = true
    WebBridge.shared.start()
    Task { @MainActor in
        let up = await WebBridge.shared.waitConnected(seconds: 20, pid: pid)
        print("EXT \(up ? "connected " + WebBridge.shared.version : "NOT connected"); browsers \(WebBridge.shared.browserPids.map { $0.sorted() }), window pid \(pid)")
        guard up else { exit(2) }
        let task = TaskWindow(id: wid, pid: pid)
        @MainActor func show() async -> [ScreenItem] {
            let t0 = Date()
            guard let items = await Web.readItems(window: task) else {
                print("no web items (tab: \(await Web.tab(for: task).map { String($0) } ?? "not found"), window title: \(WindowList.title(wid)))")
                return []
            }
            print(String(format: "%d items in %.2fs", items.count, Date().timeIntervalSince(t0)))
            if let f = WindowList.frame(wid) { print("window at \(Int(f.minX)), \(Int(WindowList.mainHeight - f.maxY)) size \(Int(f.width))×\(Int(f.height))") }
            for it in items {
                var line = "\(it.id): \(it.kind) \"\(it.name)\" [\(Int(it.frame.minX)), \(Int(it.frame.minY)), \(Int(it.frame.width)), \(Int(it.frame.height))]"
                if !it.state.isEmpty { line += " " + it.state }
                if !it.label.isEmpty { line += " label: \"\(it.label)\"" }
                if let r = it.webRef { line += " #\(r.n)@\(r.frame)" }
                print(line)
            }
            return items
        }
        let items = await show()
        if i + 3 < a.count, let id = Int(a[i + 2]), let it = items.first(where: { $0.id == id }), let ref = it.webRef {
            let action = a[i + 3], value = i + 4 < a.count ? a[i + 4] : ""
            let r: String
            switch action {
            case "click": r = "\(await Web.click(ref))"
            case "fill": r = "\(await Web.fill(ref, value))"
            case "select": r = "\(await Web.pick(ref, value))"
            case "check": r = "\(await Web.toggle(ref))"
            case "files": r = "\(await Web.files(ref, value.components(separatedBy: "|")))"
            case "read": r = await Web.value(ref) ?? "nil"
            default: r = "unknown action"
            }
            print("ACT \(action) on \(id) (\(it.kind)): \(r)")
            _ = await show()
        }
        WebBridge.shared.stop()
        exit(0)
    }
    runDevLoop()
}

// 开发用：TypeflyGuide --ext-page 窗口号 [标题里要等到的字] —— 试验（--ext）：等扩展连上，给了要等的字就叫扩展往下滚整页（最多 30 下，
// 标题里出现了就停：懒加载的名单要滚到底才全），再照 read_page 交给 AI 的样子读整页字（ScreenGuide.pageTextForAI）打印出来：
// 先是扩展读的，再是不带扩展时辅助功能读的（对照）。只用在测试用的浏览器窗口上
if let i = CommandLine.arguments.firstIndex(of: "--ext-page"), i + 1 < CommandLine.arguments.count, let wid = UInt32(CommandLine.arguments[i + 1]) {
    let a = CommandLine.arguments
    let want = i + 2 < a.count ? a[i + 2] : ""
    guard let pid = WindowList.pid(of: wid) else { print("no window \(wid)"); exit(1) }
    Web.trial = true
    WebBridge.shared.start()
    Task { @MainActor in
        let up = await WebBridge.shared.waitConnected(seconds: 20, pid: pid)
        print("EXT \(up ? "connected " + WebBridge.shared.version : "NOT connected")")
        guard up else { exit(2) }
        let task = TaskWindow(id: wid, pid: pid)
        var scrolls = 0
        var now = WindowList.title(wid)
        while !want.isEmpty && !now.contains(want) && scrolls < 30 {
            guard let tab = await Web.tab(for: task) else { print("no tab for window \(wid)"); exit(3) }
            let (_, before, after) = await Web.scroll(nil, tab: tab, pid: pid, "down")
            scrolls += 1
            try? await Task.sleep(nanoseconds: 700_000_000)
            now = WindowList.title(wid)
            if scrolls % 5 == 0 || now.contains(want) { print("scroll \(scrolls): \(before) → \(after), title: \(now)") }
        }
        print("scrolled \(scrolls) times; title: \(now)")
        let text = await ScreenGuide.pageTextForAI(task)
        print("PAGE extension \(text.count) characters")
        print("----- page -----")
        print(text)
        print("----- end -----")
        Web.trial = false
        let ax = await ScreenGuide.pageTextForAI(task)
        print("PAGE accessibility \(ax.count) characters")
        print("----- ax page -----")
        print(ax)
        print("----- ax end -----")
        WebBridge.shared.stop()
        exit(0)
    }
    runDevLoop()
}

// 开发用：TypeflyGuide --ext-bridge-test —— 试验（--ext）的本机通道自己测一遍（不开窗口、不问 AI、不用浏览器）：在测试端口 47839 上开，
// 两个假扩展连进来：Origin 不对的（网页）连不上；我们的扩展编号说了 hello 才算连上，能收命令、回话；不回话的命令到时间算没回；断开了算没连上
if CommandLine.arguments.contains("--ext-bridge-test") {
    Task {
        var fails = 0
        func check(_ name: String, _ ok: Bool) {
            print((ok ? "ok " : "FAIL ") + name)
            if !ok { fails += 1 }
        }
        let bridge = WebBridge()
        bridge.start(port: 47839)
        try? await Task.sleep(nanoseconds: 300_000_000)
        func client(_ origin: String) -> URLSessionWebSocketTask {
            var r = URLRequest(url: URL(string: "ws://127.0.0.1:47839/typefly-guide")!)
            r.setValue(origin, forHTTPHeaderField: "Origin")
            let t = URLSession.shared.webSocketTask(with: r)
            t.resume()
            return t
        }
        let hello = "{\"hello\":\"typefly-bridge\",\"version\":\"9.9\",\"ua\":\"test\"}"
        let page = client("http://127.0.0.1:8813")
        page.send(.string(hello)) { _ in }
        let other = client("chrome-extension://aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
        other.send(.string(hello)) { _ in }
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        check("网页、别的扩展（Origin 不对）连不上", !bridge.connected)
        let ours = client(WebBridge.origin)
        try? await Task.sleep(nanoseconds: 500_000_000)
        check("我们的扩展连进来、还没说 hello：不算连上", !bridge.connected)
        try? await ours.send(.string(hello))
        let up = await bridge.waitConnected(seconds: 3)
        check("我们的扩展说了 hello 就算连上", up && bridge.version == "9.9")
        // 假扩展：tabs 回一个标签页，snapshot 不回话
        Task {
            while true {
                guard let m = try? await ours.receive() else { return }
                guard case .string(let s) = m, let d = s.data(using: .utf8),
                      let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any], let id = o["id"], o["cmd"] as? String == "tabs",
                      let reply = try? JSONSerialization.data(withJSONObject: ["id": id, "ok": true, "result": [["id": 5, "active": true, "title": "门店"]]])
                else { continue }
                try? await ours.send(.string(String(decoding: reply, as: UTF8.self)))
            }
        }
        let tabs = await bridge.call("tabs", [:], pid: nil, timeout: 3) as? [[String: Any]]
        check("发命令、收回话", (tabs?.first?["id"] as? NSNumber)?.intValue == 5)
        let t0 = Date()
        let none = await bridge.call("snapshot", ["tabId": 5], pid: nil, timeout: 1)
        check("不回话的命令到时间算没回（不卡住）", none == nil && Date().timeIntervalSince(t0) < 2.5)
        ours.cancel(with: .goingAway, reason: nil)
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        check("断开了算没连上", !bridge.connected)
        bridge.stop()
        page.cancel()
        other.cancel()
        print(fails == 0 ? "EXT BRIDGE PASSED" : "EXT BRIDGE \(fails) FAILED")
        exit(fails == 0 ? 0 : 1)
    }
    runDevLoop()
}

// 开发用：TypeflyGuide --set-text 窗口号 第几项 字 —— 用填字那一套（日期框一格一格调）改控件单子里的那一项，读回来看看。只用在自己开的测试窗口上
if let i = CommandLine.arguments.firstIndex(of: "--set-text"), i + 3 < CommandLine.arguments.count, let wid = UInt32(CommandLine.arguments[i + 1]),
   let id = Int(CommandLine.arguments[i + 2]) {
    guard let pid = WindowList.pid(of: wid) else { print("no window \(wid)"); exit(1) }
    let items = AX.readItems(in: TaskWindow(id: wid, pid: pid))
    guard let it = items.first(where: { $0.id == id }), let e = it.element else { print("no item \(id)"); exit(1) }
    let text = CommandLine.arguments[i + 3]
    let t0 = Date()
    let ok = AX.setText(e, text)
    print(String(format: "%@ \"%@\" → set %@ in %.2fs, now \"%@\", same: %@", it.kind, it.name, ok ? "ok" : "FAILED", Date().timeIntervalSince(t0),
                 AX.value(e), AX.sameValue(AX.value(e), text) ? "yes" : "no"))
    exit(ok ? 0 : 2)
}

// 开发用：TypeflyGuide --shot 窗口号 输出.png —— 用向导在后台时的截法只截这个窗口（和它上面同一个 App 的对话框），存成 PNG 看看；
// 顺便打印它算不算整个被挡住、它的 App 画不画网页。只用在自己开的测试窗口上
if let i = CommandLine.arguments.firstIndex(of: "--shot"), i + 2 < CommandLine.arguments.count {
    let a = CommandLine.arguments
    let wid = CGWindowID(a[i + 1]) ?? 0
    Task {
        do {
            let shot = try await ScreenShot.capture(window: wid, forAI: false)
            let rep = NSBitmapImageRep(cgImage: shot.image)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: a[i + 2]))
            let pid = WindowList.pid(of: wid) ?? 0
            print("wrote \(shot.image.width)×\(shot.image.height); frame \(NSStringFromRect(shot.screenFrame)); fully covered \(WindowList.fullyCovered(wid)); draws web \(WindowList.drawsWeb(pid)); same-app windows above \(WindowList.sameAppAbove(wid))")
        } catch { print("error: \(error)") }
        exit(0)
    }
    runDevLoop()
}

if let i = CommandLine.arguments.firstIndex(of: "--draws-web"), i + 1 < CommandLine.arguments.count {
    for p in CommandLine.arguments.dropFirst(i + 1) {
        guard let pid = pid_t(p) else { continue }
        print("\(p) \(NSRunningApplication(processIdentifier: pid)?.localizedName ?? "?"): draws web \(WindowList.drawsWeb(pid))")
    }
    exit(0)
}

// 开发用：TypeflyGuide --command-test —— 「运行命令」那一步的规则（哪些拦、哪些放）、并成一行，和在后台跑（中文输出、出错、
// 到时间停、留在后台的一起停、输出太长、不接键盘输入、按「结束」停）。只跑 sleep、ls、printf 这种不碰东西的命令
if let i=CommandLine.arguments.firstIndex(of:"--movie-test"),i+1<CommandLine.arguments.count {
    NSApplication.shared.setActivationPolicy(.accessory)
    Task { @MainActor in exit(await TaskMovie.test(URL(fileURLWithPath:CommandLine.arguments[i+1])) ? 0 : 1) }
    NSApplication.shared.run()
}
if CommandLine.arguments.contains("--cad-proposal-test") {

 let raw:[String:Any] = ["kind":"drag","done":false,"text":"球","target_id":-1,"to_id":-1,"x":934.5,"y":248,"to_x":410,"to_y":300]
 let screen = CGRect(x:-1920,y:120,width:1920,height:968)
 func make(_ d:[String:Any])->CADProposal? { CADProposal(d,pixels:CGSize(width:960,height:484),screen:screen) }
 let proposal=make(raw)!
 let (a,b)=proposal.local(screen)!
 precondition(a == CGPoint(x:1869,y:496) && b == CGPoint(x:820,y:600))
 precondition(proposal.local(screen.offsetBy(dx:1920,dy:0)) == nil)
 precondition(CADProposal.requested("请在当前 Tinkercad 新建一个 3D 设计，用界面里的基本形状独立做一只猫"))
 precondition(!CADProposal.requested("看一下 Tinkercad 项目"))
 precondition(!CADProposal.requested("帮我建模"))
 for (key,value) in ["target_id":3,"to_id":4,"text":"未知","x":-1,"y":484,"to_x":960,"to_y":Double.nan,"done":true,"kind":"open"] as [String:Any] {
 var d=raw; d[key]=value; precondition(make(d)==nil,key)
 }
 let shape=CADGesture(shape:"球",a:a,b:b)
 precondition(shape.permitted(screen.size))
 precondition(!CADGesture(shape:"球",a:b,b:a).permitted(screen.size))
 precondition(!CADGesture(shape:"球",a:a,b:CGPoint(x:200,y:20)).permitted(screen.size))
 precondition(!CADGesture.validURL("https://tinkercad.com.example.org/things/123/edit"))
 precondition(CADGesture.validURL("https://www.tinkercad.com/things/123/edit"))

 let ask = "请在当前 Tinkercad 新建一个 3D 设计，用界面里的基本形状独立做一只猫"
 let name = "3D design - Tinkercad (Google Chrome)"
 let prompt = GuideBrain.systemFor(mode:.goal,window:name,goal:ask,items:[],verifiedCAD:true)
 let dedicated = GuideBrain.systemFor(mode:.goal,window:name,goal:ask,items:[],verifiedCAD:true,independent:true)
 let unverified = GuideBrain.systemFor(mode:.goal,window:name,goal:ask,items:[],independent:true)
 precondition(dedicated.contains("Typefly virtual pointer") && !dedicated.contains("Only the system mouse"))
 precondition(prompt.contains("Only the system mouse") && !prompt.contains("virtual pointer"))
 precondition(!unverified.contains("virtual pointer") && !unverified.contains("palette-to-workplane"))
 precondition(LiveSteps.system.contains("Typefly local tools") && LiveSteps.system.contains("system mouse only"))
 precondition(prompt.contains("palette-to-workplane") && prompt.contains("exact shape token") && !prompt.contains("to_id, to_x, to_y: always -1"))
 precondition(!GuideBrain.systemFor(mode:.point,window:name,goal:ask,items:[]).contains("palette-to-workplane"))
 precondition(!GuideBrain.systemFor(mode:.goal,window:"Mail",goal:ask,items:[]).contains("palette-to-workplane"))
 let ctx = CGContext(data:nil,width:4,height:4,bitsPerComponent:8,bytesPerRow:16,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
 let shot = GuideShot(image:ctx.makeImage()!,screenFrame:screen,aiImage:Data(),aiSize:CGSize(width:960,height:484),scale:1)
 let browserPrompt = GuideBrain.systemFor(mode:.goal,window:"Web",goal:"拖动方块",items:[],independent:true)
 precondition(browserPrompt.contains("isolated web page only"))
 let label=FoundText(id:3,text:"Sample",box:CGRect(x:0.2,y:0.3,width:0.1,height:0.1))
 let webClick=GuideBrain.parse(["kind":"open","field":"double","target_id":3,"say":"双击"],shot:shot,texts:[label],mode:.goal)
 precondition(webClick.webButton=="double" && webClick.targetKind=="text (OCR)" && webClick.target != nil)
 let webDrag=GuideBrain.parse(["kind":"drag","x":50,"y":100,"to_x":300,"to_y":240,"target_id":-1,"to_id":-1],shot:shot,texts:[],mode:.goal)
 precondition(webDrag.target != nil && webDrag.dragTo != nil && webDrag.safeKind == .drag)
 QuickRead.test()
 precondition(LiveSteps.maxLines==6)
 precondition(LiveSteps.endsBatch(["kind":"key","text":"Return"]))
 precondition(LiveSteps.endsBatch(["kind":"open","target_id":2]))
 precondition(!LiveSteps.endsBatch(["kind":"type","target_id":4,"expect":"20"]))
 precondition(LiveSteps.endsBatch(["kind":"type","target_id":4,"done":true]))
 precondition(!LiveSteps.endsBatch(["kind":"type","target_id":4]))
 let row:[String:Any]=["kind":"type","target_id":3,"text":"x"]
 let parsed=GuideBrain.parse(["kind":"type","text":"a","target_id":1,"then":Array(repeating:row,count:5)],shot:shot,texts:[],mode:.goal)
 precondition(parsed.then.count==5)
 var batch=FieldPlan()
 batch.begin(1,window:nil,title:"",request:"sample")
 for i in 2...6 {precondition(batch.append(["kind":"type","target_id":i,"text":"test"]))}
 precondition(batch.ready.count==1 && batch.reserve.count==4)
 precondition(!batch.append(["kind":"type","target_id":7]))
 for i in 2...6 {
    batch.advance()
    precondition(batch.ready.count<=2)
    let issued=batch.take()
    precondition(issued?["target_id"] as? Int == i)
 }
 precondition(!batch.pending)
 batch.begin(1,window:nil,title:"",request:"sample")
 precondition(!batch.append(["kind":"type","target_id":1]))
 precondition(!batch.append(["kind":"type","target_id":2]))
 var original=ScreenItem(id:2,kind:"text box",name:"Title",frame:CGRect(x:50,y:50,width:100,height:25))
 var revised=original
 revised.id=9
 precondition(FieldPlan.matches(original,revised))
 revised.state="user typed"
 precondition(!FieldPlan.matches(original,revised))
 print("Six-step planning, 2+2+2 cadence, duplicate and changed value checks passed")
 var pass=ShortPass()
 precondition(!pass.retry("请登录",eligible:true))
 precondition(!pass.retry("付款",eligible:true))
 precondition(!pass.retry("",eligible:true))
 precondition(!pass.retry("未完成步骤",eligible:false))
 precondition(pass.retry("还缺标题",eligible:true))
 precondition(!pass.retry("还缺标题。",eligible:true))
 precondition(pass.retry("还缺图例",eligible:true))
 precondition(!pass.retry("其他事项",eligible:true))
 print("Short pass, batch boundaries and bounded audit continuation passed")
 print("Independent browser prompt, OCR target and coordinate drag passed")
 let step = GuideBrain.parse(raw,shot:shot,texts:[],mode:.goal)
 precondition(step.safeKind == .drag && step.cadProposal?.local(screen)?.0 == a)
 precondition(CADProposal.editorRequest("这个小猫之前失败了，重新再建"))
 precondition(!CADProposal.editorRequest("给我泡杯茶"))
 let follow = GuideBrain.systemFor(mode:.goal,window:name,goal:"重做这只小猫",items:[],verifiedCAD:true)
 precondition(follow.contains("palette-to-workplane") && follow.contains("resize one anchor"))
 precondition(!GuideBrain.systemFor(mode:.point,window:name,goal:ask,items:[],verifiedCAD:true).contains("palette-to-workplane"))
 let normal = GuideBrain.systemFor(mode:.together,window:"Editor (Safari)",goal:"完成上一项",items:[])
 for rules in [normal, prompt, follow, LiveSteps.system] {
     for key in ["single click","Cmd+A","right-click","scroll","drag","dimension","upload","download","expect"] {
         precondition(rules.contains(key),key)
     }
 }
 precondition(normal.contains("\"drag\":") && !normal.contains("palette-to-workplane"))
 precondition(!GuideBrain.systemFor(mode:.point,window:name,goal:ask,items:[]).contains(PointerRules.actions))
 precondition(CADProposal.editorRequest("编辑尺寸，把宽度改成 12 mm"))
 let move = LiveSteps.expand(#"{"kind":"drag","id":2,"to_id":6,"done":true}"#)!
 precondition(move["target_id"] as? Int == 2 && move["to_id"] as? Int == 6 && move["done"] as? Bool == false && LiveSteps.endsBatch(move))
 precondition(LiveSteps.expand(#"{"kind":"drag","id":2,"to_id":2}"#) == nil)
 precondition(LiveSteps.expand(#"{"kind":"drag","id":2,"to_x":120}"#) == nil)
 let size = LiveSteps.expand(#"{"kind":"type","id":3,"field":"宽度","text":"12","expect":"宽度 12 mm","done":true}"#)!
 precondition(size["expect"] as? String == "宽度 12 mm" && size["done"] as? Bool == false && !LiveSteps.endsBatch(size))
 precondition(!LiveSteps.endsBatch(LiveSteps.expand(#"{"kind":"type","id":3,"text":"12"}"#)!))
 precondition(LiveSteps.expand(#"{"kind":"scroll","dir":"down","id":3}"#)?["scroll"] as? String == "down")
 let cat = "请在 Tinkercad 新建一个 3D 设计，用基本形状独立建模一只猫，不要导入模型。"
 precondition(CADProposal.automatic(cat,enabled:true,goalMode:true,dedicated:false) == .system)
 precondition(CADProposal.automatic(cat,enabled:true,goalMode:true,dedicated:true) == .independent)
 precondition(CADProposal.automatic(cat,enabled:false,goalMode:true,dedicated:false) == nil)
 precondition(CADProposal.automatic(cat,enabled:true,goalMode:false,dedicated:true) == nil)
 for q in ["如何拖动球体","只看这个模型","帮我建模一只猫但不要拖动","看看 Tinkercad","继续","先问我再做一只猫"] {
     precondition(CADProposal.automatic(q,enabled:true,goalMode:true,dedicated:true) == nil)
 }
 let followCat="额，你做这个猫的模型的话，我提示你，你可以把右边的图标图形，然后通过搭积木的形式做出这个猫的形状"
 precondition(CADProposal.automatic(followCat,enabled:true,goalMode:true,dedicated:false) == .system)
 let voiceCAD="你好，小飞，请在目前我这个页面上新建一个 3D 建模，然后在建模中里把用右边的模块化建一个小猫建议只小猫；确定；确定确定；允许鼠标允许"
 for dedicated in [true,false] {
     precondition(CADProposal.automatic(voiceCAD,enabled:true,goalMode:true,dedicated:dedicated) == (dedicated ? .independent : .system))
 }
 for phrase in ["确定","确定确定","允许鼠标允许","允许使用系统鼠标"] {
     precondition(CADProposal.acknowledgement(phrase))
     precondition(CADProposal.automatic(phrase,enabled:true,goalMode:true,dedicated:false)==nil)
 }
 for phrase in ["不允许","确定然后发送","暂停","不要用系统鼠标"] {
     precondition(!CADProposal.acknowledgement(phrase))
 }
 precondition(CADProposal.automatic(voiceCAD+"，不要用系统鼠标",enabled:true,goalMode:true,dedicated:false)==nil)
 precondition(CADRecovery.test())
 precondition(CADPlan.test())
 precondition(CADProposal.continuation("操作") && !CADProposal.continuation("停止操作"))
 precondition(CADProposal.namedBlock("但当前操作方式不支持这种拖放，因此暂时无法继续建模"))
 precondition(!CADProposal.namedBlock("请登录后再继续"))
 precondition(CADProposal.continuation("不用切换，继续做这个任务了，这个任务还没完呢"))
 precondition(!CADProposal.continuation("继续做这个任务然后发送给客户"))
 precondition(CADProposal.namedBlock("当前界面未提供可用于拖放基本形状的具名目标"))
 precondition(prompt.contains("do not need named targets") && !prompt.contains("distinct visible named rows"))
 precondition(CADChoices.eligible(cat) && !CADChoices.eligible("建模一只猫，耳朵宽度 12 mm"))
 precondition(CADChoices.resize([CGPoint(x:216,y:617),CGPoint(x:290,y:617),CGPoint(x:213,y:674),CGPoint(x:291,y:674)]).map(\.id)==["grow","shrink"])
 precondition(CADChoices.resize([.zero]).isEmpty)
 print("CAD menu and resize tests passed")
 print("CAD proposal, same-design continuation, coordinate prompts and automatic delivery tests passed")
 exit(0)
}

if CommandLine.arguments.contains("--command-test") {
    Task { await CommandTest.run(); exit(0) }
    runDevLoop()
}

// 开发用：TypeflyGuide --notch-demo [notch] —— 摆出「提问框收成小刘海」的样子（几秒，换几次字），用来截图看样子；notch：当成有刘海
if let i = CommandLine.arguments.firstIndex(of: "--notch-demo") {
    if i + 1 < CommandLine.arguments.count, CommandLine.arguments[i + 1] == "notch" { GuideNotch.fakeNotch = CGSize(width: 190, height: 32) }
    NSApplication.shared.setActivationPolicy(.accessory)
    DispatchQueue.main.async { ScreenGuide.demoNotch([("点左边栏里的「通知」", true), ("把「显示预览」改成「永不」？", false)]) }
    DispatchQueue.main.asyncAfter(deadline: .now() + 5) { exit(0) }
    NSApplication.shared.run()
}

// 开发用：TypeflyGuide --voice-look 文件夹 —— 语音图标的几种样子，各截一张图
// 开发用：--desk-look 文件夹 —— 设置窗口（每一种 AI 服务、浅色深色）各画一张图；不动真的设置
if let i = CommandLine.arguments.firstIndex(of: "--desk-look"), i + 1 < CommandLine.arguments.count {
    let dir = CommandLine.arguments[i + 1], was = UserDefaults.standard.string(forKey: "ai.service")
    NSApplication.shared.setActivationPolicy(.accessory)
    Task { @MainActor in
        @MainActor func shot(_ name: String, dark: Bool) async {
            let w = DeskSettings.shared.window!
            w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            try? await Task.sleep(nanoseconds: 900_000_000)
            // 真的截屏幕上的窗口（侧边栏的玻璃画不进 cacheDisplay）
            let t = Process()
            t.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            t.arguments = ["-x", "-o", "-l", "\(w.windowNumber)", "\(dir)/desk-\(name)-\(dark ? "dark" : "light").png"]
            try? t.run(); t.waitUntilExit()
            print("\(name) \(NSStringFromSize(w.frame.size))")
        }
        for page in DeskPage.allCases {
            DeskSettings.shared.show(page: page)
            for dark in page == .start ? [false, true] : [false] { await shot(page.rawValue, dark: dark) }
        }
        DeskSettings.shared.show(page: .ai)
        for s in DeskAI.Service.allCases { DeskModel.shared.service = s; await shot("ai-\(s.rawValue)", dark: false) }
        if let was { UserDefaults.standard.set(was, forKey: "ai.service") } else { UserDefaults.standard.removeObject(forKey: "ai.service") }
        exit(0)
    }
    NSApplication.shared.run()
}

if let i = CommandLine.arguments.firstIndex(of: "--voice-look"), i + 1 < CommandLine.arguments.count {
    let dir = CommandLine.arguments[i + 1]
    NSApplication.shared.setActivationPolicy(.accessory)
    Task { @MainActor in await ScreenGuide.voiceLook(dir); exit(0) }
    NSApplication.shared.run()
}

// Isolated cloud fixture only; no physical microphone, app automation or real user data.
if CommandLine.arguments.contains("--inkscape-photo-e2e") || CommandLine.arguments.contains("--inkscape-photo-asr-e2e") {
    Task { @MainActor in
        let ok = await ScreenGuide.photoCopyIntegrationTest(acoustic:CommandLine.arguments.contains("--inkscape-photo-asr-e2e"))
        exit(ok ? 0 : 1)
    }
    runDevLoop()
}

// 开发用：TypeflyGuide --auto-voice-test —— 「提问框一打开就在听」走一遍：打开、出字、打字删字就不听、Esc、回车、⌃⌥G、
// 点麦克风、10 秒没人说话……不开麦克风（假装听到一句话）、不截屏、不问 AI，提问框不抢前台。全过打印 ALL PASSED
if CommandLine.arguments.contains("--auto-voice-test") {
    ScreenGuide.autoVoice = true
    GuidePanel.quiet = true
    NSApplication.shared.setActivationPolicy(.accessory)
    DispatchQueue.main.async { ScreenGuide.autoVoiceTest { ok in exit(ok ? 0 : 1) } }
    NSApplication.shared.run()
}

// 开发用：TypeflyGuide --mode-test 窗口号 [shots] —— 三种做法（指给我看、一起做、交给 AI）、计划和问题、做到一半问你、回答时听写、
// 做完的结果，走一遍。不截屏（用一张白图）、不问 AI（写好的回答）、不真的点（当成做好了）、不开麦克风（假装听到）、提问框不抢前台。
// 窗口号是一个自己开的小测试窗口（只拿来当「任务窗口」，不截它、不点它）。全过打印 ALL PASSED；shots：每个样子打印窗口号，好截图
// 开发用：TypeflyGuide --files-test [keep 文件夹] —— 放入文件（0.9.14）：临时生成 Excel、Word、PPT、PDF、照片、CSV，读出来对；给 AI 的那一段、路径、
// 只读你给的、PPT 和 PDF 成果、提示词。不截屏、不问 AI、不开窗口、不用你的文件。全过打印 ALL PASSED
if let i = CommandLine.arguments.firstIndex(of: "--files-test") {
    NSApplication.shared.setActivationPolicy(.accessory)
    let keep = i + 2 < CommandLine.arguments.count && CommandLine.arguments[i + 1] == "keep" ? URL(fileURLWithPath: CommandLine.arguments[i + 2]) : nil
    Task { @MainActor in exit(await FilesTest.run(keep: keep) ? 0 : 1) }
    NSApplication.shared.run()
}

// 开发用：TypeflyGuide --search-test "搜什么" ["要做的事"] —— 真的借输入法上网搜一次（不截屏、不开窗口、不点）：打印搜到的、网页、花了多少
if let i = CommandLine.arguments.firstIndex(of: "--search-test"), i + 1 < CommandLine.arguments.count {
    NSApplication.shared.setActivationPolicy(.accessory)
    let query = CommandLine.arguments[i + 1]
    let goal = i + 2 < CommandLine.arguments.count ? CommandLine.arguments[i + 2] : query
    Task { @MainActor in
        print("input method extension API \(HostAI.hostAPI()) · can search: \(HostAI.canSearch)")
        let t0 = Date()
        let found = await HostAI.search(query, goal: goal)
        print(String(format: "took %.1f s", Date().timeIntervalSince(t0)))
        if let f = found {
            print("answer (\(f.answer.count) chars):\n" + f.answer)
            print("sources: \(f.sources.count)")
            for s in f.sources { print("- \(s.title) \(s.url)") }
        } else {
            print("no search result: " + ScreenGuide.noSearchLine)
        }
        for a in GuideCost.asks { print("cost: \(a.kind) model \(a.model) in \(a.input) cached \(a.cached) out \(a.output) \(String(format: "%.1f", a.seconds))s") }
        exit(found == nil ? 1 : 0)
    }
    NSApplication.shared.run()
}

// 开发用：TypeflyGuide --history-test —— 「历史记录」（0.9.18）走一遍（临时文件夹，不问 AI、不碰你自己的记录）：只存做成的、
// 窗口里看得到、搜、看步骤、删一条、全部删除
if CommandLine.arguments.contains("--history-test") {
    NSApplication.shared.setActivationPolicy(.accessory)
    Task { @MainActor in
        var fails = 0
        func check(_ name: String, _ ok: Bool) { print((ok ? "ok   " : "FAIL ") + name); if !ok { fails += 1 } }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("typefly-history-test-\(UUID().uuidString)")
        GuideData.folderOverride = tmp
        defer { try? FileManager.default.removeItem(at: tmp) }
        func make(_ goal: String, _ end: String, score: Int, steps: [String] = [], changes: [String] = []) {
            let r = TaskRecord()
            r.goal = goal; r.mode = "Goal"; r.app = "Safari"; r.score = score
            r.steps = steps.map { TaskRecord.Step(say: $0) }
            r.changes = changes
            r.save(end)
        }
        make("把价格改成 39", "done", score: 92, steps: ["点「编辑」", "在「价格」里输入 39", "点「保存」"], changes: ["价格：45 → 39"])
        make("改库存", "done", score: -1)
        make("取消的任务", "user-ended", score: -1)
        make("没做完的任务", "done", score: 50)
        make("关掉的任务", "closed", score: -1)
        make("停下的任务", "stopped", score: -1)
        let all = TaskHistory.load()
        check("只存做成的（2 条：做完 92 分、做完没评分；取消、关掉、停下、50 分的不存）", all.count == 2 && Set(all.map(\.goal)) == ["把价格改成 39", "改库存"])
        TaskHistoryWindow.quietForTest = true
        let w = TaskHistoryWindow.shared
        w.show()
        check("窗口摆出来了", w.isShownForTest)
        let t = w.textForTest
        check("窗口里：做了什么、帮我做、Safari、步数、改了什么", t.contains("把价格改成 39") && t.contains("帮我做") && t.contains("Safari")
              && t.contains("3 步") && t.contains("价格：45 → 39") && t.contains("改库存") && !t.contains("取消的任务"))
        w.setSearchForTest("库存")
        check("搜「库存」只剩那一条", w.textForTest.contains("改库存") && !w.textForTest.contains("把价格改成 39"))
        w.setSearchForTest("价格")
        w.toggleFirstStepsForTest()
        check("看步骤：一步一行", w.textForTest.contains("1. 点「编辑」") && w.textForTest.contains("3. 点「保存」") && w.textForTest.contains("[收起步骤]"))
        w.deleteFirstForTest()
        let left = TaskHistory.load()
        check("删一条：剩 1 条，另一条还在", left.count == 1 && left.first?.goal == "改库存")
        w.setSearchForTest("")
        check("删了以后窗口里也没了", !w.textForTest.contains("把价格改成 39") && w.textForTest.contains("改库存"))
        w.deleteAllForTest()
        let files = (try? FileManager.default.contentsOfDirectory(atPath: TaskRecord.folder.path)) ?? []
        check("全部删除：没有记录、文件也删了", TaskHistory.load().isEmpty && !files.contains { $0.hasSuffix(".jsonl") })
        check("空的时候写着怎么才会有", w.textForTest.contains("还没有做成的任务"))
        w.hide()
        print(fails == 0 ? "history test: all ok" : "history test: \(fails) failed")
        exit(fails == 0 ? 0 : 1)
    }
    NSApplication.shared.run()
}

// 开发用：TypeflyGuide --recipe-ai-test —— 真的问 AI 两次（不发截图，用编好的例子）：把做过的几步整理成做法、把一句话变成定时；打印结果和花了多少
if CommandLine.arguments.contains("--recipe-ai-test") {
    NSApplication.shared.setActivationPolicy(.accessory)
    Task { @MainActor in
        // 和做的时候记下的一样（种类用 Windows 的名字；密码记成 •••）
        func d(_ kind: String, _ say: String, _ tk: String, _ name: String, choose: String = "", text: String = "", field: String = "") -> RecipeStep {
            var s = RecipeStep()
            s.kind = kind; s.say = say; s.targetKind = tk; s.targetName = name; s.choose = choose; s.text = text; s.field = field
            return s
        }
        let steps = [
            d("Sensitive", "在「パスワード」里输入密码，点「ログイン」", "text field", "パスワード", text: "•••", field: "パスワード"),
            d("Open", "点「ご利用明細」", "link", "ご利用明細"),
            d("Open", "点「2026年11月」", "tab", "2026年11月"),
            d("Change", "在「形式」里选「CSV」", "pop-up button", "形式", choose: "CSV", field: "形式"),
            d("Open", "点「明細をダウンロード」", "button", "明細をダウンロード"),
        ]
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .current
        let now = c.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 18))!
        GuideCost.startTask()
        var name = "下载信用卡明细"
        do {
            let r = try await GuideRecipeMaker.make(goal: "把 2026年11月 的信用卡明细下载成 CSV", steps: steps, app: "Safari", window: "カード会員ページ",
                                                    startURL: "https://www.example-card.co.jp/member", now: now)
            name = r.name
            let data = try JSONSerialization.data(withJSONObject: r.json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            print(String(decoding: data, as: UTF8.self))
            print("this run on 2027-01-03: " + r.valuesText(r.values(now: c.date(from: DateComponents(year: 2027, month: 1, day: 3, hour: 9))!)))
            print("goal then: " + GuideRecipe.fill(r.goal, r.values(now: c.date(from: DateComponents(year: 2027, month: 1, day: 3, hour: 9))!)))
        } catch { print("recipe: \(error.localizedDescription)") }
        do {
            let it = try await ScheduleMaker.make(sentence: "每个月 3 号早上 9 点帮我下载上个月的明细", recipes: [name, "整理周报"], now: now)
            print("schedule: \(it.describe) · next \(it.next.map { GuideFolders.stamp($0, "yyyy-MM-dd HH:mm") } ?? "-")")
        } catch { print("schedule: \(error.localizedDescription)") }
        for a in GuideCost.asks { print("cost: \(a.kind) model \(a.model) in \(a.input) cached \(a.cached) out \(a.output) \(String(format: "%.1f", a.seconds))s") }
        exit(0)
    }
    NSApplication.shared.run()
}

// 开发用：TypeflyGuide --preview-test <测试浏览器的进程号> —— 用测试的 Chrome 窗口量一量：在最前面、整个被挡住、露出一块时，
// 网页画不画、截图新不新、读整页的字一样不一样、往下滚才出来的内容出不出来；再真的指、点一遍侧边预览
if let i = CommandLine.arguments.firstIndex(of: "--preview-test"), i + 1 < CommandLine.arguments.count {
    let pid = pid_t(CommandLine.arguments[i + 1]) ?? 0
    NSApplication.shared.setActivationPolicy(.accessory)
    Task { @MainActor in exit(await SidePreview.realTest(pid: pid) ? 0 : 1) }
    NSApplication.shared.run()
}

// 开发用：TypeflyGuide --control-test <测试浏览器的进程号> —— 真的按两下 Control（只按 Control，前面是测试开的浏览器）：
// 向导开、关，太慢、按太久不算，第二下按住说话（假麦克风）
if let i = CommandLine.arguments.firstIndex(of: "--control-test"), i + 1 < CommandLine.arguments.count {
    let pid = pid_t(CommandLine.arguments[i + 1]) ?? 0
    NSApplication.shared.setActivationPolicy(.accessory)
    Task { @MainActor in exit(await ScreenGuide.controlRealTest(frontPid: pid) ? 0 : 1) }
    NSApplication.shared.run()
}

// 开发用：TypeflyGuide --long-split-test 原文.txt "要做的事" —— 真的问一次 AI 把原文拆成清单（经过装好的输入法），打印清单。不截屏、不开窗口
if let i = CommandLine.arguments.firstIndex(of: "--long-split-test"), i + 2 < CommandLine.arguments.count {
    NSApplication.shared.setActivationPolicy(.accessory)
    let text = (try? String(contentsOfFile: CommandLine.arguments[i + 1], encoding: .utf8)) ?? ""
    let goal = CommandLine.arguments[i + 2]
    Task { @MainActor in
        let t0 = Date()
        do {
            let (items, summary) = try await LongSplitter.split(goal: goal, source: LongTask.cap(text), origin: "test", labels: [LongLabel()])
            let l = LongTaskState(); l.goal = goal; l.items = items; l.summary = summary; l.sourceChars = text.count; l.origin = "test"
            print(LongTask.checklistText(l))
            print(String(format: "%.1f s", Date().timeIntervalSince(t0)))
            exit(items.isEmpty ? 1 : 0)
        } catch { print("FAIL", error); exit(1) }
    }
    NSApplication.shared.run()
}

// 开发用：TypeflyGuide --long-test [清单截图.png] —— 长任务（0.18.0）自测：分法、清单、页面编号、整个流程（模拟的网页、假的 AI）。
// 不问 AI、不截屏、不真的点，向导的窗口不摆到屏幕上（不占你的屏幕）。全过打印 ALL PASSED
if let i = CommandLine.arguments.firstIndex(of: "--long-test") {
    let shot = i + 1 < CommandLine.arguments.count ? CommandLine.arguments[i + 1] : nil
    NSApplication.shared.setActivationPolicy(.accessory)
    Task { @MainActor in exit(await LongTaskTest.run(shot: shot) ? 0 : 1) }
    NSApplication.shared.run()
}

if let i = CommandLine.arguments.firstIndex(of: "--mode-test"), i + 1 < CommandLine.arguments.count {
    let wid = CGWindowID(CommandLine.arguments[i + 1]) ?? 0
    GuidePanel.quiet = true
    NSApplication.shared.setActivationPolicy(.accessory)
    DispatchQueue.main.async { ScreenGuide.modeTest(window: wid, shots: CommandLine.arguments.contains("shots")) { ok in exit(ok ? 0 : 1) } }
    NSApplication.shared.run()
}

// 开发用：TypeflyGuide --fill-test 窗口号 [front] —— 在自己开的测试台上（商品表单、下拉菜单）真的按名字改框、只改一段字、选下拉菜单的一项：
// 辅助功能，在后台，不动鼠标；不截屏、不问 AI。front：把测试台拿到前面、用粘贴改（做完还给原来的 App；只在没人用电脑时跑）。全过打印 ALL PASSED
// 开发用：TypeflyGuide --fill-shop <窗口号> [front] —— 商品编辑页（框都没有名字，名字是框上面那行字）：按名字找框，改在庫数和说明里的日期
if let i = CommandLine.arguments.firstIndex(of: "--fill-shop"), i + 1 < CommandLine.arguments.count {
    let wid = CGWindowID(CommandLine.arguments[i + 1]) ?? 0
    GuidePanel.quiet = true
    NSApplication.shared.setActivationPolicy(.accessory)
    let front = CommandLine.arguments.dropFirst(i + 2).first == "front"
    DispatchQueue.main.async { ScreenGuide.shopFillTest(window: wid, front: front) { ok in exit(ok ? 0 : 1) } }
    NSApplication.shared.run()
}

if let i = CommandLine.arguments.firstIndex(of: "--fill-test"), i + 1 < CommandLine.arguments.count {
    let wid = CGWindowID(CommandLine.arguments[i + 1]) ?? 0
    GuidePanel.quiet = true
    NSApplication.shared.setActivationPolicy(.accessory)
    let front = CommandLine.arguments.dropFirst(i + 2).first == "front"
    DispatchQueue.main.async { ScreenGuide.fillTest(window: wid, front: front) { ok in exit(ok ? 0 : 1) } }
    NSApplication.shared.run()
}

// 开发用：TypeflyGuide --setup-test 屏幕录制|辅助功能|麦克风（screen|accessibility|microphone）[秒数] —— 摆出权限单子（当成这一项没打开，
// 真的权限不动），点它的「去打开」：打开系统设置那一页，用辅助功能找到向导那一行的开关圈出来。只打印圈在哪、系统设置窗口在哪（坐标），
// 不截系统设置（认字找那一行的退路在这里关掉）
if let i = CommandLine.arguments.firstIndex(of: "--setup-test"), i + 1 < CommandLine.arguments.count {
    let a = CommandLine.arguments
    let item: SetupGuide.Item? = switch a[i + 1] {
    case "screen", "屏幕录制": .screen
    case "accessibility", "辅助功能": .accessibility
    case "microphone", "麦克风": .microphone
    default: nil
    }
    let seconds = i + 2 < a.count ? Double(a[i + 2]) ?? 6 : 6
    GuidePanel.quiet = true
    SetupGuide.axOnly = true
    // 麦克风：当成以前没允许过（走「打开设置」那条路；不真的弹系统的麦克风提示）
    if item == .microphone { SetupGuide.fakeMicDenied = true }
    NSApplication.shared.setActivationPolicy(.accessory)
    DispatchQueue.main.async {
        guard let item else { print("which item?"); exit(1) }
        ScreenGuide.shared.testSetup(missing: [item], open: item)
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            let settings = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences").first
            let wid = settings.flatMap { WindowList.top(of: $0.processIdentifier) }
            print("settings window: \(wid.flatMap(WindowList.frame).map { NSStringFromRect($0) } ?? "none")")
            if let r = ScreenGuide.shared.setupRing { print("ring (\(r.how)): \(NSStringFromRect(r.rect))") } else { print("ring: none") }
            let strip = ScreenGuide.shared.setupStrip
            print("strip: \(strip.isVisible ? "\(NSStringFromRect(strip.frame)) side \(strip.side) mode \(strip.mode) · \(strip.text)" : "hidden")")
            print("step: \(ScreenGuide.shared.setupStep)")
            print("panel: \(ScreenGuide.shared.panelState)")
            // shot：打印向导自己的两个窗口号（提示条、提问框），等 2 秒让脚本只截这两个窗口
            if a.contains("shot") {
                if strip.isVisible { print("shot strip \(strip.windowNumber)") }
                print("shot panel \(ScreenGuide.shared.panelWindow)")
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + (a.contains("shot") ? 2.0 : 0)) {
                ScreenGuide.shared.end()
                exit(0)
            }
        }
    }
    NSApplication.shared.run()
}

// 开发用：TypeflyGuide --setup-shot <测试窗口号> —— 权限卡片摆几个样子（1/3、3/3、要重开），再把提示条摆在测试窗口旁边；
// 每换一个打印「shot 名字 窗口号」，等 1.5 秒，让脚本只截向导自己的窗口（不开系统设置、不碰真的权限）
if let i = CommandLine.arguments.firstIndex(of: "--setup-shot"), i + 1 < CommandLine.arguments.count, let wid = UInt32(CommandLine.arguments[i + 1]) {
    GuidePanel.quiet = true
    NSApplication.shared.setActivationPolicy(.accessory)
    Task { @MainActor in
        func pause(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }
        let g = ScreenGuide.shared
        SetupGuide.fakeShotWorks = true
        SetupGuide.fakeSystemScreen = false
        SetupGuide.relaunchHook = {}
        for (name, state) in [("step1", [SetupGuide.Item.screen: false, .accessibility: false, .microphone: false]),
                              ("step3", [.screen: true, .accessibility: true, .microphone: false])] {
            SetupGuide.fakeState = state
            g.testSetup(missing: [], open: nil)
            await pause(1.2)
            print("shot \(name) \(g.panelWindow)")
            await pause(1.5)
            g.end()
            await pause(0.3)
        }
        // 屏幕录制：系统里开了、这个向导还看不到
        SetupGuide.fakeState = [.screen: false, .accessibility: false, .microphone: false]
        g.testSetup(missing: [], open: .screen)
        await pause(1.0)
        SetupGuide.fakeSystemScreen = true
        await pause(1.6)
        print("shot relaunch \(g.panelWindow)")
        await pause(1.5)
        g.end()
        if let wf = WindowList.frame(CGWindowID(wid)) {
            let demo = PermissionStrip()
            demo.show(beside: wf, mode: .unknown, list: SetupGuide.Item.accessibility.listName, drag: true)
            await pause(0.8)
            print("shot strip \(demo.windowNumber)")
            await pause(1.5)
            demo.show(beside: wf, mode: .switchOn, list: SetupGuide.Item.accessibility.listName, drag: true)
            await pause(0.5)
            print("shot strip-on \(demo.windowNumber)")
            await pause(1.5)
            demo.hide()
        }
        exit(0)
    }
    NSApplication.shared.run()
}

// 开发用：TypeflyGuide --notch-panel-demo [notch] [avoid x,y,w,h] —— 提问框（变大的刘海）走一遍各种样子，每换一个打印一行窗口号，
// 用来只截向导自己的窗口看样子；notch：当成有刘海；avoid：第 5 步圈住屏幕上这块地方（屏幕坐标，左下角是原点）
if let i = CommandLine.arguments.firstIndex(of: "--notch-panel-demo") {
    let a = CommandLine.arguments
    if a.dropFirst(i + 1).contains("notch") { GuideNotch.fakeNotch = CGSize(width: 190, height: 32) }
    var avoid: NSRect?
    if let j = a.firstIndex(of: "avoid"), j + 1 < a.count {
        let n = a[j + 1].split(separator: ",").compactMap { Double($0) }
        if n.count == 4 { avoid = NSRect(x: n[0], y: n[1], width: n[2], height: n[3]) }
    }
    NSApplication.shared.setActivationPolicy(.accessory)
    DispatchQueue.main.async { ScreenGuide.demoNotchPanel(avoid: avoid) }
    DispatchQueue.main.asyncAfter(deadline: .now() + 15) { exit(0) }
    NSApplication.shared.run()
}

if CommandLine.arguments.contains("--click-test") {
    NSApplication.shared.setActivationPolicy(.accessory)
    DispatchQueue.main.async { ScreenGuide.clickTest() }
    NSApplication.shared.run()
}

// 开发用：TypeflyGuide --recipes-click-test [shots] ——「我的技能」窗口和「定时任务…」「新提醒」框用真的点击走一遍（光标不动；做法和定时都在临时的测试文件夹里）。
// shots：把向导自己的窗口截成 PNG 放在当前文件夹。全过打印 RECIPES CLICK TEST: OK
if CommandLine.arguments.contains("--recipes-click-test") {
    NSApplication.shared.setActivationPolicy(.accessory)
    let shots = CommandLine.arguments.contains("shots") ? URL(fileURLWithPath: FileManager.default.currentDirectoryPath) : nil
    DispatchQueue.main.async { ScreenGuide.recipesClickTest(shots: shots) }
    NSApplication.shared.run()
}

// 开发用：TypeflyGuide --watch-click-test <wid> [shots] ——「看我做」用真的点击、真的按键走一遍（另开的测试窗口 AGT-watch-test；光标点完放回原处，
// 输入法、前面的 App 测完换回原来的；做法存在临时的测试文件夹里）。shots：把向导自己的窗口截成 PNG 放在当前文件夹。全过打印 WATCH CLICK TEST: OK
if let i = CommandLine.arguments.firstIndex(of: "--watch-click-test"), i + 1 < CommandLine.arguments.count,
   let wid = UInt32(CommandLine.arguments[i + 1]) {
    NSApplication.shared.setActivationPolicy(.accessory)
    let shots = CommandLine.arguments.contains("shots") ? URL(fileURLWithPath: FileManager.default.currentDirectoryPath) : nil
    DispatchQueue.main.async { ScreenGuide.watchClickTest(window: CGWindowID(wid), shots: shots) }
    NSApplication.shared.run()
}

// 开发用：TypeflyGuide --own-window-test <pid> ——「换到自己的窗口」用真的浏览器走一遍（测试脚本另开的 Chrome、临时的用户资料、本机的测试页；
// 不碰你的浏览器）。全过打印 OWN WINDOW TEST: OK
if let i = CommandLine.arguments.firstIndex(of: "--own-window-test"), i + 1 < CommandLine.arguments.count,
   let pid = Int32(CommandLine.arguments[i + 1]) {
    NSApplication.shared.setActivationPolicy(.accessory)
    DispatchQueue.main.async { Task { @MainActor in await ScreenGuide.ownWindowTest(pid: pid) } }
    NSApplication.shared.run()
}

// 开发用：TypeflyGuide --control-demo —— 「暂停」「结束」这一套的样子走一遍（每换一个打印一行窗口号），用来只截向导自己的窗口
if CommandLine.arguments.contains("--control-demo") {
    NSApplication.shared.setActivationPolicy(.accessory)
    DispatchQueue.main.async { ScreenGuide.demoControls() }
    DispatchQueue.main.asyncAfter(deadline: .now() + 15) { exit(0) }
    NSApplication.shared.run()
}

// 开发用：TypeflyGuide --panel-demo [nosound] —— 摆出「在听」（或者「麦克风没声音」）的样子 3 秒（不碰麦克风、不注册快捷键），用来截图看样子
if let i = CommandLine.arguments.firstIndex(of: "--panel-demo") {
    let variant = i + 1 < CommandLine.arguments.count ? CommandLine.arguments[i + 1] : nil
    NSApplication.shared.setActivationPolicy(.accessory)
    DispatchQueue.main.async { ScreenGuide.demoListening(variant) }
    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { exit(0) }
    NSApplication.shared.run()
}
#else
if let x = CommandLine.arguments.dropFirst().first(where: { $0.hasPrefix("--") && $0 != "--background" }) {
    print("unknown option \(x)")
    exit(2)
}
#endif

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor func applicationShouldTerminate(_ sender:NSApplication)->NSApplication.TerminateReply {
        guard TaskMovie.shared.active else {return .terminateNow}
        TaskMovie.shared.stop()
        Task { @MainActor in
            while TaskMovie.shared.active {try? await Task.sleep(nanoseconds:100_000_000)}
            sender.reply(toApplicationShouldTerminate:true)
        }
        return .terminateLater
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        // 菜单栏 App 没有看得见的菜单，但 ⌘V、⌘C、⌘W 要靠它（设置里粘贴 API Key）
        let menu = NSMenu(), edit = NSMenuItem(), file = NSMenuItem()
        edit.submenu = NSMenu(title: String(localized: "编辑"))
        for (t, s, k) in [(String(localized: "撤销"), "undo:", "z"), (String(localized: "剪切"), "cut:", "x"), (String(localized: "拷贝"), "copy:", "c"), (String(localized: "粘贴"), "paste:", "v"), (String(localized: "全选"), "selectAll:", "a")] {
            edit.submenu?.addItem(withTitle: t, action: Selector((s)), keyEquivalent: k)
        }
        file.submenu = NSMenu(title: String(localized: "窗口"))
        file.submenu?.addItem(withTitle: String(localized: "关闭窗口"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        menu.addItem(NSMenuItem()); menu.addItem(edit); menu.addItem(file)
        NSApp.mainMenu = menu
        ScreenGuide.shared.installHotKey()
        DeskMenu.shared.install()
        Voices.cleanUpOld()
        MCPServer.shared.startIfOn()
        // 定时、提醒（「我的技能」里加的）：开机加载起每 30 秒看一次，到时间了摆一张卡片（锁屏、正在做事时等着）
        GuideSchedule.shared.onDue = { item in ScreenGuide.shared.showDue(item) }
        GuideSchedule.shared.canShow = { ScreenGuide.shared.canShowDue }
        GuideSchedule.shared.start()
        // 认中文的模型第一次在这个 App 里用要先编译（这台 Mac 上要半分钟）：开机加载时就在后台准备好，第一次提问不用等
        TextFinder.warmUp()
        // 右上角的图标是哪些 App 的：先在后台问好，说「点右上角那个」时不用等
        SystemBar.warmUp()
        // 「呼叫小飞」（打开了才听）
        WakeWord.shared.begin()
        // 自己在访达里双击打开的（不是输入法在后台加载的、也不是链接打开的）：直接弹出提问框
        if !CommandLine.arguments.contains("--background") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                // 第一次用：先接上 AI
                if DeskModel.shared.stepsLeft > 0 { DeskSettings.shared.show(page: .start) }
                else if !ScreenGuide.shared.active { ScreenGuide.shared.openedFromOutside() }
            }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme == "typefly-guide" {
            // typefly-guide://settings 打开设置窗口
            if url.host == "close" { ScreenGuide.shared.end() } else if url.host == "settings" { DeskSettings.shared.show() } else { ScreenGuide.shared.openedFromOutside() }
        }
    }

    /// 已经在运行，又在访达里双击：弹出提问框（不开麦克风；正在做事的不打断）
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        ScreenGuide.shared.openedFromOutside()
        return false
    }
}

let delegate = AppDelegate()
NSApplication.shared.delegate = delegate
NSApplication.shared.setActivationPolicy(.accessory)
NSApplication.shared.run()
