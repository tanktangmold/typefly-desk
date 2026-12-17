import AppKit
import ApplicationServices

// MARK: - 向导自己的浏览器窗口（和 Windows 0.6.6 的 MoveToOwnWindowAsync 一样）
//
// 向导在浏览器里做事时你在那个窗口里动了手：向导先停手，等你停下来再接着做。接着做之前，在同一个浏览器里
// 给自己另开一个窗口（同一个用户资料，打开这一页的完整网址，带着 ? 后面的），放在你的窗口后面，以后只在它里面做：
// 你用你的窗口，它用它的，不再抢。
// 不用 AppleScript（那要多一个「自动化」权限，系统会在你做事的时候弹窗问你）：Chrome、Edge、Brave、ego 这类
// （Chromium 做的浏览器）用它自己再开一次，带上「--new-window 网址」，开着的那个用的 --user-data-dir、--profile-directory
// 也照抄；新开的这一个把话交给已经开着的那个，自己马上退出。新窗口跑到了前面：马上把你的窗口放回最前面。
// Safari、Firefox 这次不开新窗口：等你停手以后照旧在原来的窗口里做。

enum OwnWindow {
    /// 这个 App 是 Chromium 做的浏览器（能打开网址、里面有画网页的「… Helper (Renderer).app」，不是 Electron 做的 App）
    static func isChromiumBrowser(_ pid: pid_t) -> Bool {
        if let f = isBrowserForTest { return f(pid) }
        lock.lock()
        let known = cache[pid]
        lock.unlock()
        if let known { return known }
        let yes = lookIsChromium(pid)
        lock.lock()
        cache[pid] = yes
        lock.unlock()
        return yes
    }
    private static var cache: [pid_t: Bool] = [:]
    private static let lock = NSLock()

    private static func lookIsChromium(_ pid: pid_t) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid), let url = app.bundleURL,
              let info = Bundle(url: url)?.infoDictionary else { return false }
        let schemes = (info["CFBundleURLTypes"] as? [[String: Any]] ?? []).flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
        guard schemes.contains(where: { ["http", "https"].contains($0.lowercased()) }) else { return false }
        let fm = FileManager.default
        let frameworks = url.appendingPathComponent("Contents/Frameworks")
        let names = (try? fm.contentsOfDirectory(atPath: frameworks.path)) ?? []
        if names.contains("Electron Framework.framework") { return false }
        for f in names where f.hasSuffix(" Framework.framework") {
            let helpers = frameworks.appendingPathComponent(f).appendingPathComponent("Versions/Current/Helpers").path
            if ((try? fm.contentsOfDirectory(atPath: helpers)) ?? []).contains(where: { $0.hasSuffix("Renderer).app") }) { return true }
        }
        return false
    }
    /// 测试用：当成是 / 不是 Chromium 做的浏览器
    static var isBrowserForTest: ((pid_t) -> Bool)?

    /// 一个进程启动时带的参数（和「活动监视器」里看到的一样；只读自己这个用户的 App，不要别的权限）
    static func arguments(of pid: pid_t) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [] }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0 else { return [] }
        let argc = Int(buf.withUnsafeBytes { $0.load(as: Int32.self) })
        var i = MemoryLayout<Int32>.size
        while i < size && buf[i] != 0 { i += 1 }          // 可执行文件的路径
        while i < size && buf[i] == 0 { i += 1 }
        var args: [String] = []
        while args.count < argc && i < size {
            let start = i
            while i < size && buf[i] != 0 { i += 1 }
            args.append(String(decoding: buf[start..<i], as: UTF8.self))
            i += 1
        }
        return args
    }

    /// 开着的那个浏览器用的用户资料（照抄给新开的那一次，新窗口和你的窗口是同一个登录；无痕的也还是无痕。和 Windows 一样）
    static func profileArguments(of pid: pid_t) -> [String] {
        arguments(of: pid).dropFirst().filter { $0.hasPrefix("--user-data-dir=") || $0.hasPrefix("--profile-directory=") || $0 == "--incognito" }
    }

    /// 在 task 那个浏览器里给向导开一个自己的窗口，打开 url，放在 user（你在用的窗口）后面。
    /// 开好了回来新窗口；开不了（不是认得的浏览器、6 秒里没出来）是 nil
    @MainActor static func open(_ url: String, like task: TaskWindow, behind user: TaskWindow?) async -> TaskWindow? {
        if let fake = openForTest { return fake(url, task) }
        guard isChromiumBrowser(task.pid), let app = NSRunningApplication(processIdentifier: task.pid), let bundle = app.bundleURL else { return nil }
        let before = WindowList.ids(of: task.pid)
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = false
        cfg.createsNewApplicationInstance = true
        cfg.addsToRecentItems = false
        cfg.promptsUserIfNeeded = false
        cfg.arguments = profileArguments(of: task.pid) + ["--new-window", url]
        do {
            _ = try await NSWorkspace.shared.openApplication(at: bundle, configuration: cfg)
        } catch {
            guideLog.error("own window: could not start the browser again")
            return nil
        }
        for _ in 0..<60 {
            try? await Task.sleep(nanoseconds: 100_000_000)
            guard let w = WindowList.appWindows().first(where: { $0.pid == task.pid && !before.contains($0.id) }) else { continue }
            // 新窗口跑到了前面（浏览器就是你在用的 App）：把你的窗口放回最前面，键盘焦点回到你那里
            if let user, WindowList.front()?.id == w.id { await AX.run { giveBack(user) } }
            guideLog.notice("own window: opened behind yours")
            return w
        }
        guideLog.notice("own window: no new window came up")
        return nil
    }
    /// 测试用：不真的开窗口，回来这个窗口（nil：开不了）
    static var openForTest: ((String, TaskWindow) -> TaskWindow?)?
    /// 测试用：不真的关窗口，记下要关的是哪个（回来关上没有）
    static var closeForTest: ((TaskWindow) -> Bool)?
    /// 测试用：当成开着的浏览器窗口是这个（nil：一个都没开）
    static var anyBrowserForTest: (() -> TaskWindow?)?

    /// 开着的 Chromium 做的浏览器窗口（最前面的那个）：任务窗口不是浏览器时，开网页用它的浏览器、它的用户资料
    static func anyBrowserWindow() -> TaskWindow? {
        if let f = anyBrowserForTest { return f() }
        return WindowList.appWindows().first { isChromiumBrowser($0.pid) }
    }

    /// 关掉向导自己开的那个窗口：按它的关闭按钮（只认窗口号对得上的那一个，不按位置猜，不会关到你的窗口）
    static func close(_ w: TaskWindow) -> Bool {
        if let f = closeForTest { return f(w) }
        let app = AXUIElementCreateApplication(w.pid)
        AXUIElementSetMessagingTimeout(app, 1.5)
        guard let win = AX.elements(app, kAXWindowsAttribute).first(where: { AX.windowID($0) == w.id }),
              let button = AX.element(win, kAXCloseButtonAttribute) else { return false }
        AXUIElementSetMessagingTimeout(button, 1.5)
        return AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
    }
    /// 测试用：当成网页现在是这个网址（不去读辅助功能）
    static var urlForTest: ((TaskWindow) -> String?)?

    /// 把你的窗口放回最前面：它是那个 App 的主窗口、那个 App 在前台（只用辅助功能，不动鼠标）
    static func giveBack(_ user: TaskWindow) {
        guard let w = AX.window(user) else { return }
        AXUIElementSetMessagingTimeout(w, 1.0)
        AXUIElementPerformAction(w, kAXRaiseAction as CFString)
        AXUIElementSetAttributeValue(w, kAXMainAttribute as CFString, kCFBooleanTrue)
        if NSWorkspace.shared.frontmostApplication?.processIdentifier != user.pid {
            let app = AXUIElementCreateApplication(user.pid)
            AXUIElementSetMessagingTimeout(app, 1.0)
            AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        }
    }
}

extension AX {
    /// 网页现在的完整网址（带 ? 后面的，不截断；认 http、https、file）：向导自己开窗口时打开同一页。
    /// 只在浏览器的外框里找第一块网页（不往网页里面找，快）
    static func fullWebURL(of task: TaskWindow) -> String? {
        guard let win = window(task) else { return nil }
        var queue = [win], seen = 0
        while !queue.isEmpty && seen < 400 {
            let e = queue.removeFirst()
            seen += 1
            let r = role(e)
            if r == "AXWebArea" {
                guard let u = attr(e, kAXURLAttribute) else { continue }
                let raw = (u as? NSURL)?.absoluteString ?? (u as? String) ?? ""
                // http、https（和 Windows 一样也认 file：本机的网页）
                if let c = URLComponents(string: raw), let scheme = c.scheme?.lowercased(),
                   ["http", "https"].contains(scheme) && c.host != nil || scheme == "file" {
                    return raw
                }
                continue
            }
            // 工具栏、标签页、按钮、地址栏里没有网页：不往里找（每看一次屏幕都要找，要快）
            if skipped.contains(r) { continue }
            queue += children(e)
        }
        return nil
    }
    private static let skipped: Set<String> = ["AXToolbar", "AXTabGroup", "AXButton", "AXMenuButton", "AXPopUpButton", "AXTextField",
                                               "AXComboBox", "AXStaticText", "AXImage", "AXCheckBox", "AXRadioButton", "AXMenuBar", "AXMenu"]
}

// MARK: - 开发用：--own-window-test <pid>（真的浏览器、测试用的用户资料；不碰你的浏览器）

extension ScreenGuide {
    /// 「换到自己的窗口」真的走一遍：读那个浏览器窗口现在的完整网址，在同一个浏览器（同一个用户资料）里开一个新窗口打开它，
    /// 放在原来的窗口后面；原来的窗口还在最前面。全过打印 OWN WINDOW TEST: OK
    @MainActor static func ownWindowTest(pid: pid_t) async {
        var fails = 0
        func say(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
            if !ok { fails += 1 }
            print("\(ok ? "ok  " : "FAIL") \(name)\(ok ? "" : "\n       " + detail())")
        }
        func sleep(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }
        var task: TaskWindow?
        for _ in 0..<40 {
            task = WindowList.appWindows().first { $0.pid == pid }
            if task != nil { break }
            await sleep(0.25)
        }
        guard let task else { print("OWN WINDOW TEST: no window of \(pid)"); exit(2) }
        say("认出是 Chromium 做的浏览器", OwnWindow.isChromiumBrowser(pid))
        say("带上它的用户资料（同一个登录）", OwnWindow.profileArguments(of: pid).contains { $0.hasPrefix("--user-data-dir=") },
            OwnWindow.profileArguments(of: pid).joined(separator: " "))
        _ = await AX.run { AX.wakeWebTree(pid: pid) }
        var url: String?
        let t0 = Date()
        for _ in 0..<40 {
            url = await AX.run { AX.fullWebURL(of: task) }
            if url != nil { break }
            await sleep(0.25)
        }
        print(String(format: "read the address in %.2fs", Date().timeIntervalSince(t0)))
        let t1 = Date()
        _ = await AX.run { AX.fullWebURL(of: task) }
        print(String(format: "reading it again took %.0f ms", Date().timeIntervalSince(t1) * 1000))
        say("读到网页的完整网址（带 ? 后面的）", url?.contains("?tab=price&sort=desc") == true, url ?? "nil")
        let front0 = WindowList.front()
        let before = WindowList.ids(of: pid)
        let t2 = Date()
        let own = await OwnWindow.open(url ?? "http://127.0.0.1/", like: task, behind: front0)
        print(String(format: "opened in %.1fs: %@", Date().timeIntervalSince(t2), own.map { "\($0.id)" } ?? "nil"))
        say("在同一个浏览器里开了一个新窗口", own.map { $0.pid == pid && !before.contains($0.id) } == true, "\(String(describing: own))")
        await sleep(1.5)
        let front1 = WindowList.front()
        say("你原来在用的窗口还在最前面（新窗口在后面）", front0 != nil && front1?.id == front0?.id,
            "front \(String(describing: front0)) → \(String(describing: front1))")
        if let own {
            var u2: String?
            for _ in 0..<24 {
                u2 = await AX.run { AX.fullWebURL(of: own) }
                if u2 != nil { break }
                await sleep(0.25)
            }
            say("新窗口打开的是同一页（完整网址）", u2 != nil && u2 == url, "\(u2 ?? "nil") vs \(url ?? "nil")")
        }
        // 读整页（read_page）：滚到下面看不见的字也读得到（不滚、不截图）；前面的窗口、后面自己的窗口都能读
        say("开着的浏览器窗口找得到（任务窗口不是浏览器时开网页用它）", OwnWindow.anyBrowserWindow()?.pid == pid,
            "\(String(describing: OwnWindow.anyBrowserWindow()))")
        let t3 = Date()
        let raw = await AX.run { AX.pageText(of: task, max: 60_000) }
        let page = PageText.tidy(raw, max: ScreenGuide.pageMax)
        print(String(format: "read the whole page in %.2fs: %d characters (%d before tidying)", Date().timeIntervalSince(t3), page.count, raw.count))
        say("读整页：最上面的标题、最下面（滚出去看不见）的字都读到了", page.contains("Item 42") && page.contains("页面最底下：加热鞋 Z-99 ¥128"),
            String(page.prefix(300)) + " … " + String(page.suffix(200)))
        say("读整页：价格一样的几行都留着（带数字的行只去掉紧挨着的重复）", page.components(separatedBy: "Price: 39").count - 1 >= 3,
            "\(page.components(separatedBy: "Price: 39").count - 1) times")
        // Chrome 整块给的字段落之间不换行：一块块读、按位置分行，价格自己一行，不和下一段连在一起
        let priceLines = page.components(separatedBy: "\n").filter { $0 == "Price: 39" }.count
        say("读整页：一段一行（Chrome 整块给的字不分行，一块块读、按位置分行）：「Price: 39」自己一行、不和下一段连着", priceLines >= 100
            && page.hasPrefix("Item 42\n") && !page.contains("Price: 39加热鞋"), "\(priceLines) lines; " + String(page.prefix(160)))
        // 卡片里的价格（「¥」「39」「.00」三段）、销量（中间加粗）、表格（一行一行，不重复列、表头）
        let lines = Set(page.components(separatedBy: "\n"))
        say("读整页：卡片的价格、销量各自一行、字连着（¥39.00、月销 100+ 件）；表格一行一行、格子之间有空格，不重复列和表头",
            lines.isSuperset(of: ["加热鞋 卡片 K1", "¥39.00", "月销 100+ 件", "款式 价格 库存", "A1 ¥89 300", "H8 ¥69 120"])
            && !page.contains("款式A1") && page.components(separatedBy: "A1 ¥89 300").count == 2,
            String(page.suffix(220)).replacingOccurrences(of: "\n", with: "⏎"))
        let cut = await AX.run { () -> String in
            guard let win = AX.window(task), let web = AX.webAreas(in: win).first, let whole = AX.markerText(web) else { return "" }
            return AX.leafText(web, whole: whole, max: 60_000, maxNodes: 60)
        }
        say("读整页：一块块读没读完（只看 60 项）：读到的分好行，后面接整块字里剩下的（最下面的字还在、不重复）",
            cut.hasPrefix("Item 42\n") && cut.contains("页面最底下：加热鞋 Z-99 ¥128") && cut.components(separatedBy: "Item 42").count == 2
            && cut.components(separatedBy: "Price: 39").count - 1 == 120, String(cut.prefix(160)))
        // 再开一页（open_page）：开第二个自己的窗口，关掉第一个自己的窗口；你的窗口不动、还在最前面
        if let own {
            let page2 = "http://127.0.0.1:8797/item2.html?q=heated+shoes"
            let own2 = await OwnWindow.open(page2, like: task, behind: WindowList.front())
            say("又开了一个自己的窗口（第二页）", own2.map { $0.pid == pid && $0.id != own.id && !before.contains($0.id) } == true, "\(String(describing: own2))")
            let closed = await AX.run { OwnWindow.close(own) }
            var gone = false
            for _ in 0..<20 {
                if !WindowList.exists(own.id) { gone = true; break }
                await sleep(0.2)
            }
            say("上一个自己的窗口关掉了（按它的关闭按钮；只关它）", closed && gone && WindowList.exists(task.id)
                && own2.map { WindowList.exists($0.id) } == true, "closed \(closed) gone \(gone) yours \(WindowList.exists(task.id))")
            await sleep(1.0)
            say("你的窗口还在最前面", WindowList.front()?.id == front0?.id, "\(String(describing: WindowList.front())) vs \(String(describing: front0))")
            if let own2 {
                var text2 = ""
                for _ in 0..<20 {
                    text2 = PageText.tidy(await AX.run { AX.pageText(of: own2, max: 60_000) }, max: ScreenGuide.pageMax)
                    if text2.contains("第二页的最后一行：适合日本冬天") { break }
                    await sleep(0.25)
                }
                say("在后面的自己的窗口里也读得到整页", text2.contains("Second page") && text2.contains("第二页的最后一行：适合日本冬天"), String(text2.prefix(200)))
                _ = await AX.run { OwnWindow.close(own2) }
            }
        }
        print(fails == 0 ? "OWN WINDOW TEST: OK" : "OWN WINDOW TEST: \(fails) FAILED")
        exit(fails == 0 ? 0 : 1)
    }
}
