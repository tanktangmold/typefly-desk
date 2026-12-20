import AppKit

// MARK: - 开发用：TypeflyGuide --long-test [清单截图.png] —— 长任务（0.18.0）自测。不问 AI（写好的回答）、不截屏（白图）、不真的点、
// 向导的窗口不摆到屏幕上（不占你的屏幕）；任务窗口是一个透明、点不着的小窗口。临时文件夹，不碰你自己的记录。全过打印 ALL PASSED
//
// 1. 短任务 / 长任务的分法（中日英 26 句）；2. 清单的解析、改清单、带走的值、原文截断、存盘接着做；
// 3. 页面编号：关掉的重新打开、挪到别的窗口的找到、滚走了的滚回去；
// 4. 一整个长任务（模拟的网页：长公告要读到最下面才有入口和活动编号 → 入口页 → 申请表填编号、上传照片 → 回到页面2 → 回到被关掉的页面1）；
// 5. 一条卡住只停这一条、跳过；6. 关了再开接着做；做完、点「结束」以后页面编号都删掉

enum LongTaskTest {
    nonisolated(unsafe) static var fails = 0
    static func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
        if !ok { fails += 1 }
        print("\(ok ? "ok  " : "FAIL") \(name)\(ok ? "" : "\n       " + detail())")
    }

    // MARK: 1. 分法

    static let table: [(String, Bool, Bool)] = [   // 要求、放了文件、是长任务
        ("关掉 ChatGPT", false, false),
        ("把这个调大", false, false),
        ("把音量调到 40", false, false),
        ("打开蓝牙", false, false),
        ("把价格改成 39", false, false),
        ("帮我回复这条消息，说明天到", false, false),
        ("按这个按钮", false, false),
        ("ChatGPTを閉じて", false, false),
        ("Wi-Fiをオフにして", false, false),
        ("文字を大きくして", false, false),
        ("close Safari", false, false),
        ("make the font bigger", false, false),
        ("turn on dark mode", false, false),
        ("参加楽天原資的活动", false, true),
        ("照这个做", false, true),
        ("看看这个页面写的，帮我弄好", false, true),
        ("按公告参加", false, true),
        ("按步骤做：先登录再导出", false, true),
        ("帮我调研一下三家竞品的价格", false, true),
        ("このページの通りに設定して", false, true),
        ("お知らせを読んで対応して", false, true),
        ("キャンペーンにエントリーして", false, true),
        ("follow the instructions on this page", false, true),
        ("do what this announcement says", false, true),
        ("research the best budget laptops", false, true),
        ("总结一下", true, true),
    ]

    static func classification() {
        var wrong: [String] = []
        for (q, f, want) in table where LongTask.isLong(q, files: f) != want { wrong.append("\(q) → \(want ? "short" : "long")") }
        check("分法：\(table.count) 句中日英（短 13、长 13）都分对", wrong.isEmpty, wrong.joined(separator: "; "))
        check("粘了一大段说明（300 字以上）是长任务", LongTask.isLong(String(repeating: "活动规则说明。", count: 50), files: false))
    }

    // MARK: 2. 清单

    static func checklist() {
        let (items, summary) = LongSplitter.parse([
            "items": [
                ["where": "公告最下面「立即报名」", "what": "打开报名页", "done_when": "报名页打开", "page": "页面1", "gives": ["活动编号"], "takes": [], "upload": ""],
                ["where": "", "what": "", "done_when": "x", "page": "", "gives": [], "takes": [], "upload": ""],
                ["where": "报名表", "what": "填活动编号", "done_when": "编号填好", "page": "页面3", "gives": [], "takes": ["活动编号"], "upload": "营业执照"],
            ],
            "summary": "12 月 31 日截止",
        ])
        check("拆清单的回答：空的那条去掉，页面、带走的值、要用的值、上传都在", items.count == 2 && items[0].page == "页面1"
              && items[0].gives == ["活动编号"] && items[1].takes == ["活动编号"] && items[1].upload == "营业执照" && summary == "12 月 31 日截止",
              "\(items)")
        let edited = LongTask.parseEdited("""
            1. 去哪里：公告最下面「立即报名」 | 做什么：打开报名页 | 做成什么样：报名页打开
            ☐ 报名表 | 填店铺名
            看一眼活动规则

            """, old: items)
        check("改清单：一行一条，编号、勾、「去哪里：」去掉；原来那条的页面、值照旧；加的那行也在", edited.count == 3
              && edited[0].place == "公告最下面「立即报名」" && edited[0].action == "打开报名页" && edited[0].doneWhen == "报名页打开"
              && edited[0].gives == ["活动编号"] && edited[1].place == "报名表" && edited[1].action == "填店铺名" && edited[2].action == "看一眼活动规则",
              "\(edited)")
        let v = LongTask.values(in: "找到了 ✓「活动编号」=CP-2026-0415；报名页打开了", wanted: ["活动编号"])
        let v2 = LongTask.values(in: "Campaign code: AB12, done", wanted: ["Campaign code"])
        check("带走的值：「活动编号」=CP-2026-0415、Campaign code: AB12", v.first?.0 == "活动编号" && v.first?.1 == "CP-2026-0415" && v2.first?.1 == "AB12",
              "\(v) \(v2)")
        let long = String(repeating: "あ", count: 40_000) + "入口はこちら"
        let capped = LongTask.cap(long)
        check("原文截到 3 万字：开头、结尾都留（入口常在最下面）", capped.count < 30_100 && capped.hasSuffix("入口はこちら") && capped.contains("中间省略"))
        let src = (1...200).map { "第\($0)段：普通的说明文字，和任务无关。" }.joined(separator: "\n") + "\n报名入口：点「立即报名」\n活动编号 CP-9"
        let ex = LongTask.excerpt(src, for: LongItem(place: "立即报名", action: "打开报名入口", doneWhen: ""), limit: 400)
        check("跟这一条有关的原文：长文里挑出报名入口那段", ex.contains("立即报名") && ex.count <= 500, ex)

        // 存盘、接着做
        let l = LongTaskState()
        l.goal = "参加活动"; l.source = "原文"; l.items = items; l.items[0].done = true; l.started = true
        var lbl = LongLabel(); lbl.url = "https://a.test/1"; lbl.anchor = "第三章"; lbl.fraction = 0.4; lbl.listPage = 3
        l.labels = [lbl]; l.setValue("活动编号", "CP-1")
        l.save()
        let back = LongTaskState.load()
        check("存盘再读：清单、勾、页面编号和看到哪、值、从第 2 条接着做", back?.items.count == 2 && back?.items[0].done == true && back?.firstOpen == 1
              && back?.labels.first?.anchor == "第三章" && back?.labels.first?.listPage == 3 && back?.value("活动编号") == "CP-1" && back?.label("页面1") != nil)
        l.when = Date(timeIntervalSinceNow: -16 * 86400)
        l.save()
        check("正在做的任务按最后存盘计时，不会因为两周前开始而消失", LongTaskState.load().map { abs($0.when.timeIntervalSinceNow) < 10 } == true)
        if let data = try? Data(contentsOf: LongTaskState.file), var json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            json["when"] = ISO8601DateFormatter().string(from: Date(timeIntervalSinceNow: -16 * 86400))
            try? JSONSerialization.data(withJSONObject: json).write(to: LongTaskState.file)
            check("真正过期的检查点不能恢复", LongTaskState.load() == nil)
        } else { check("能读测试检查点", false) }
        var win = LongLabel(); win.kind = "window"
        l.labels.append(win)
        check("同一编号按类型解析；未知类型或有歧义的裸编号不能执行",
              l.label("Window #1")?.kind == "window" && l.label("页面1")?.kind == "page"
              && l.label("file 1") == nil && l.label("1") == nil && l.label("unknown1") == nil)
        l.labels = [win]
        check("老版本裸编号仅在唯一时可用", l.label("#1")?.kind == "window")
        l.items[1].done = true
        l.save()
        check("都打勾了的不再拿出来（文件也删了）", LongTaskState.load() == nil && !FileManager.default.fileExists(atPath: LongTaskState.file.path))
        let goal = LongTask.itemGoal(back!, 1)
        check("给 AI 的一条：只做第 2 条、清单、要用的值、上传、页面编号和看到哪", goal.contains("Do ONLY item 2 of 2") && goal.contains("活动编号 = CP-1")
              && goal.contains("uploads a file: 营业执照") && goal.contains("页面1") && goal.contains("list page 3") && goal.contains("第三章"))
        check("看你要什么时不看原文那段（原文里的「送信」不算你说的）", LongTask.without(goal) == "参加活动")
    }

    // MARK: 3. 页面编号：关掉的、挪走的、滚走的

    static func labels() {
        var urls: [CGWindowID: String] = [11: "https://shop.test/notice/1", 13: "https://shop.test/entry", 14: "https://shop.test/other"]
        var revealed: [String] = []
        let env = LongEnv(windows: { urls.keys.sorted().map { TaskWindow(id: $0, pid: 77) } }, url: { urls[$0.id] }, title: { _ in "" },
                          path: { _ in nil }, pressTab: { _, _ in false }, raise: { _ in }, reveal: { _, a in revealed.append(a); return true },
                          scrollTo: { _, _ in true }, fraction: { _ in -1 })
        var a = LongLabel(); a.n = 1; a.url = "https://shop.test/notice/1"; a.window = 11; a.pid = 77
        var b = LongLabel(); b.n = 2; b.url = "https://shop.test/entry"; b.window = 12; b.pid = 77; b.anchor = "参加条件"
        let cur = TaskWindow(id: 14, pid: 77)
        check("还开着、窗口号没变：找到它（不重新打开）", LongPages.move(to: a, current: cur, env: env) == .window(TaskWindow(id: 11, pid: 77), raise: true))
        urls[11] = nil   // 你把页面1关掉了
        check("关掉了：重新打开它的网址", LongPages.move(to: a, current: cur, env: env) == .reopen("https://shop.test/notice/1"))
        // 页面2 记的是窗口 12，你把它拖到了另一个窗口（现在是 13）：按网址找，不信旧窗口号
        check("挪到别的窗口了：按网址找到（不信旧窗口号）", LongPages.move(to: b, current: cur, env: env) == .window(TaskWindow(id: 13, pid: 77), raise: true))
        check("就在这一页：不动", LongPages.move(to: b, current: TaskWindow(id: 13, pid: 77), env: env) == .stay)
        var c = LongLabel(); c.n = 3; c.url = "https://shop.test/form"; c.title = "申请表"; c.pid = 77
        let tabEnv = LongEnv(windows: env.windows, url: env.url, title: { _ in "别的标题" }, path: { _ in nil },
                             pressTab: { w, t in w.id == 14 && t == "申请表" }, raise: { _ in }, reveal: env.reveal, scrollTo: env.scrollTo, fraction: env.fraction)
        check("在一个窗口的另一个标签里：按那个标签", LongPages.move(to: c, current: TaskWindow(id: 13, pid: 77), env: tabEnv) == .tab(TaskWindow(id: 14, pid: 77), "申请表"))
        check("同标题的标签切换成功不等于到达指定网址", !LongPages.matches(c, cur, env: tabEnv))
        check("保留网址的路径大小写、应用路由、查询参数和协议",
              LongPages.sameURL("https://SHOP.test:443/form?q=A#first", "https://shop.test/form?q=A#first")
              && !LongPages.sameURL("https://shop.test/Form", "https://shop.test/form")
              && !LongPages.sameURL("https://shop.test/app#doc-A", "https://shop.test/app#doc-B")
              && !LongPages.sameURL("https://shop.test/?id=AB", "https://shop.test/?id=ab")
              && !LongPages.sameURL("http://shop.test/", "https://shop.test/"))
        var duplicate = LongLabel(); duplicate.kind = "window"; duplicate.title = "Untitled"; duplicate.pid = 77; duplicate.window = 14
        var namedEnv = env; namedEnv.title = { _ in "Untitled" }
        check("同标题窗口必须与保存的进程和窗口一致",
              LongPages.matches(duplicate, cur, env: namedEnv)
              && !LongPages.matches(duplicate, TaskWindow(id: 13, pid: 77), env: namedEnv)
              && !LongPages.matches(duplicate, TaskWindow(id: 14, pid: 78), env: namedEnv))
        var f = LongLabel(); f.kind = "file"; f.n = 1; f.path = NSTemporaryDirectory() + "long-test-\(getpid()).txt"
        FileManager.default.createFile(atPath: f.path, contents: Data("x".utf8))
        check("文件也编号（文件1）；关掉了重新打开那个文件", f.tag == "文件1" && LongPages.move(to: f, current: cur, env: env) == .reopen(f.path))
        try? FileManager.default.removeItem(atPath: f.path)
        // 看到哪：最上面那行字、列表第几页、展开了哪块
        var s = LongLabel()
        let items = [ScreenItem(id: 1, kind: "button", name: "検索", frame: CGRect(x: 0, y: 200, width: 40, height: 20)),
                     ScreenItem(id: 2, kind: "text", name: "第3章 参加条件について", frame: CGRect(x: 0, y: 260, width: 200, height: 20)),
                     ScreenItem(id: 3, kind: "text", name: "下のほうの段落", frame: CGRect(x: 0, y: 500, width: 200, height: 20)),
                     ScreenItem(id: 4, kind: "disclosure triangle", name: "注意事項", frame: CGRect(x: 0, y: 300, width: 20, height: 20), state: "expanded")]
        LongPages.spot(&s, items: items, window: nil, url: "https://shop.test/list?page=4", env: env)
        check("记下看到哪：最上面那行字、列表第 4 页、展开的「注意事項」", s.anchor == "第3章 参加条件について" && s.listPage == 4 && s.expanded == ["注意事項"], "\(s)")
    }

    // MARK: 4–6. 整个流程（不占屏幕）

    struct Page { let url: String; let title: String; let html: String }

    @MainActor static func flow(shot: String?) async {
        let g = ScreenGuide.shared
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("typefly-long-test-\(getpid())")
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        GuideData.folderOverride = tmp.appendingPathComponent("data")

        // 模拟的三页：长公告（入口、活动编号在最下面）、入口页、申请表
        let filler = (1...60).map { "<p>第\($0)項：店舗運営に関する一般的なご案内です。本キャンペーンとは関係ありません。</p>" }.joined()
        let pages = [
            Page(url: "https://shop.test/notice/2026", title: "お知らせ一覧", html: "<h1>【重要】ポイント原資キャンペーンのご案内</h1>\(filler)"
                 + "<h2>参加方法</h2><p>キャンペーン番号：CP-2026-0415</p><p>下の「エントリーはこちら」から申請フォームへ進み、キャンペーン番号と店舗画像を登録してください。</p>"
                 + "<p><a href='https://shop.test/entry'>エントリーはこちら</a></p>"),
            Page(url: "https://shop.test/entry", title: "エントリー画面", html: "<h1>エントリー画面</h1><p>注意事項：締切は12月31日です。</p><a href='https://shop.test/form'>申請フォームを開く</a>"),
            Page(url: "https://shop.test/form", title: "申請フォーム", html: "<h1>申請フォーム</h1><label>キャンペーン番号</label><input><label>店舗画像</label><input type=file><button>確認する</button>"),
        ]
        var text: [String: String] = [:]
        for p in pages {
            let file = tmp.appendingPathComponent(p.title + ".html")
            try? p.html.write(to: file, atomically: true, encoding: .utf8)
            let a = try? NSAttributedString(url: file, options: [.documentType: NSAttributedString.DocumentType.html, .characterEncoding: String.Encoding.utf8.rawValue],
                                            documentAttributes: nil)
            text[p.url] = a?.string ?? ""
        }
        func page(_ u: String) -> Page { pages.first { $0.url == u } ?? pages[0] }

        // 透明、点不着的任务窗口（不占屏幕）；向导自己的窗口不摆出来
        GuidePanel.invisibleForTest = true
        GuidePanel.quiet = true
        let tw = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 600, height: 500), styleMask: [.borderless], backing: .buffered, defer: false)
        tw.alphaValue = 0
        tw.ignoresMouseEvents = true
        tw.isReleasedWhenClosed = false
        tw.orderFrontRegardless()
        let wid = CGWindowID(tw.windowNumber)
        let task = TaskWindow(id: wid, pid: getpid())
        ScreenShot.onlyWindow = wid
        // 任务窗口一定得是这个透明的测试窗口：不是就停下，绝不碰你自己的窗口
        try? await Task.sleep(nanoseconds: 300_000_000)
        print("test window \(wid): pid \(WindowList.pid(of: wid).map(String.init) ?? "nil") (mine \(getpid())), on screen \(WindowList.isOnScreen(wid))")
        guard WindowList.pid(of: wid) == getpid() else {
            check("透明的测试窗口找得到（找不到就不往下测，免得碰到你的窗口）", false)
            return
        }
        let ctx = CGContext(data: nil, width: 600, height: 500, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 600, height: 500))
        ScreenShot.fake = GuideShot(image: ctx.makeImage()!, screenFrame: tw.frame, aiImage: Data(), aiSize: CGSize(width: 600, height: 500), scale: 2)
        ScreenGuide.forceFront = false
        ScreenGuide.fakeActions = true
        ScreenGuide.autoVoice = false
        ScreenGuide.autoWaitForTest = 0
        ScreenGuide.previewWanted = false
        ScreenGuide.offerRecipes = false
        HostAI.searchForTest = false
        PanelPrefs.testStore = [:]
        GuideScorer.fakeForTest = .some(TaskScore(score: 95, reason: "（测试）都对上了。", missing: ""))
        GuideCheckpoint.fakeForTest = []
        ReviewCards.fakeForTest = ["title": "（测试）", "what_happened": "", "evidence": [], "cause": "别的", "fix_kind": "提示词规则", "fix": ""]

        // 模拟的浏览器：一个窗口，几个标签（开过的页），现在在哪一页
        var cur = pages[0].url
        var tabs = [pages[0].url]
        var opened: [String] = []
        var revealed: [String] = []
        var moves: [(String, LongPages.Move)] = []
        OwnWindow.isBrowserForTest = { _ in true }
        OwnWindow.urlForTest = { _ in cur }
        OwnWindow.openForTest = { u, _ in opened.append(u); cur = u; if !tabs.contains(u) { tabs.append(u) }; return task }
        OwnWindow.closeForTest = { _ in true }
        LongGather.pageForTest = { _ in text[cur] ?? "" }
        LongGather.expandedForTest = ["もっと見る"]
        LongEnv.test = LongEnv(windows: { [task] }, url: { _ in cur }, title: { _ in page(cur).title }, path: { _ in nil },
                               pressTab: { _, t in
                                   guard let p = pages.first(where: { $0.title == t }), tabs.contains(p.url) else { return false }
                                   cur = p.url; return true },
                               raise: { _ in }, reveal: { _, a in revealed.append(a); return true }, scrollTo: { _, _ in true }, fraction: { _ in -1 })
        ScreenGuide.onLongMoveForTest = { mv, tag in
            moves.append((tag, mv))
            // 回到页面2 的时候，你顺手把页面1（公告）那个标签关掉了
            if tag == "页面2", case .tab = mv { tabs.removeAll { $0 == pages[0].url } }
        }
        // 屏幕上的东西：跟着现在这一页（最上面那行字 = 看到哪）
        let top = WindowList.mainHeight - tw.frame.maxY
        ScreenGuide.itemsForTest = { _ in
            let p = page(cur)
            var out = [ScreenItem(id: 1, kind: "button", name: "検索", frame: CGRect(x: 80, y: top + 10, width: 50, height: 20)),
                       ScreenItem(id: 2, kind: "text", name: p.title + "：いま読んでいる所", frame: CGRect(x: 80, y: top + 60, width: 300, height: 20))]
            for (i, line) in (text[cur] ?? "").components(separatedBy: "\n").filter({ !$0.isEmpty }).prefix(12).enumerated() {
                out.append(ScreenItem(id: 10 + i, kind: "text", name: line, frame: CGRect(x: 80, y: top + 100 + CGFloat(i) * 24, width: 400, height: 20)))
            }
            if cur == pages[0].url { out.append(ScreenItem(id: 40, kind: "link", name: "エントリーはこちら", frame: CGRect(x: 80, y: top + 420, width: 120, height: 20))) }
            if cur == pages[2].url { out.append(ScreenItem(id: 41, kind: "text box", name: "キャンペーン番号", frame: CGRect(x: 80, y: top + 120, width: 200, height: 22))) }
            return out
        }

        func until(_ s: Double, _ cond: () -> Bool) async -> Bool {
            let t0 = Date()
            while Date().timeIntervalSince(t0) < s { if cond() { return true }; try? await Task.sleep(nanoseconds: 50_000_000) }
            return cond()
        }
        func step(_ say: String, _ kind: String, done: Bool = false, text: String = "", field: String = "", target: String? = nil) -> [String: Any] {
            var o: [String: Any] = ["say": say, "target_id": -1, "x": -1, "y": -1, "kind": kind, "scroll": "", "choose": "", "text": text, "command": "",
                                    "confirm": "", "done": done, "open_url": "", "field": field, "options": [], "find": ""]
            if let target { o["target_name"] = target }
            return o
        }
        func ask(_ q: String, _ answers: [[String: Any]]) {
            g.end()
            GuideBrain.fakeAnswers = answers
            GuideBrain.fakeMessages = []
            GuideBrain.fakeSystems = []
            ScreenGuide.modeOverride = .goal
            g.start()
            g.testPanel.attachFieldForTest()
            g.testPanel.setFieldTextForTest(q)
            g.testPanel.pressEnterForTest()
        }
        let panel = g.testPanel
        func message(_ marker: String) -> String { GuideBrain.fakeMessages.first { $0.contains(marker) } ?? "" }

        // ---------- 4. 整个长任务 ----------
        ask("参加ポイント原資キャンペーン的活动", [
            ["items": [
                ["where": "お知らせの一番下「エントリーはこちら」", "what": "キャンペーン番号を控えてエントリー画面を開く", "done_when": "エントリー画面が開く",
                 "page": "页面1", "gives": ["キャンペーン番号"], "takes": [], "upload": ""],
                ["where": "エントリー画面「申請フォームを開く」", "what": "申請フォームを開く", "done_when": "申請フォームが開く", "page": "页面2", "gives": [], "takes": [], "upload": ""],
                ["where": "申請フォーム", "what": "キャンペーン番号を入力", "done_when": "番号が入っている", "page": "页面3", "gives": [], "takes": ["キャンペーン番号"], "upload": ""],
                ["where": "申請フォーム「店舗画像」", "what": "店舗画像をアップロード", "done_when": "画像が選ばれている", "page": "页面3", "gives": [], "takes": [], "upload": "店舗画像"],
                ["where": "エントリー画面", "what": "注意事項（締切）を確認", "done_when": "締切を確認した", "page": "页面2", "gives": [], "takes": [], "upload": ""],
                ["where": "お知らせ", "what": "お知らせに戻って参加方法をもう一度確認", "done_when": "参加方法が見える", "page": "页面1", "gives": [], "takes": [], "upload": ""],
             ], "summary": "キャンペーン番号 CP-2026-0415、入口はお知らせ最下部、締切 12/31"],
            step("エントリー画面を開く", "open_page", text: "https://shop.test/entry"),
            step("「キャンペーン番号」=CP-2026-0415；エントリー画面を開いた", "open", done: true),
            step("申請フォームを開く", "open_page", text: "https://shop.test/form"),
            step("申請フォームが開いた", "open", done: true),
            step("キャンペーン番号を入力", "type", text: "CP-2026-0415", field: "キャンペーン番号", target: "キャンペーン番号"),
            step("番号を入力した", "open", done: true),
            step("店舗画像を選んだ", "open", done: true),
            step("締切は12月31日", "open", done: true),
            step("参加方法が見える", "open", done: true),
        ])
        check("任务窗口是透明的测试窗口（不是你的窗口）", await until(2) { g.taskWindowForTest == task }, "\(String(describing: g.taskWindowForTest))")
        guard g.taskWindowForTest == task else { g.end(); return }
        var checklistShown = false
        ScreenGuide.onLongChecklistForTest = { checklistShown = true }
        check("长任务：读完、拆成清单、摆出来（开始 / 改清单 / 看原文）", await until(8) { checklistShown && panel.cardTitlesForTest == ["开始", "改清单", "看原文"] },
              panel.currentMessage)
        let l = g.longForTest
        check("先读完：原文里有最下面的入口和活动编号（不滚到底就看不到的）", l?.source.contains("エントリーはこちら") == true && l?.source.contains("CP-2026-0415") == true,
              String(l?.source.suffix(200) ?? "nil"))
        check("原文和出处存下来；只按了只露出字的「もっと見る」", l?.origin.contains("お知らせ一覧") == true && l?.labels.first?.expanded == ["もっと見る"])
        check("拆清单那次 AI 拿到的是原文和你的要求", message("<source>").contains("エントリーはこちら") && message("<source>").contains("参加ポイント原資"))
        check("当前这一页编成「页面1」（网址记下）", l?.labels.first?.tag == "页面1" && l?.labels.first?.url == pages[0].url, "\(l?.labels ?? [])")
        let card = panel.currentMessage
        check("清单上：去哪里、做什么、做成什么样、页面、要记下的值、要上传的", card.contains("去哪里：お知らせの一番下") && card.contains("做什么：キャンペーン番号を控えて")
              && card.contains("做成什么样：エントリー画面が開く") && card.contains("页面3") && card.contains("记下：キャンペーン番号") && card.contains("上传：店舗画像"), card)
        if let shot { render(panel, to: shot) }
        // 改清单：放进框里、原样回车，清单还是 6 条
        _ = panel.pressCardForTest("改清单")
        check("改清单：一行一条放进框里", panel.fieldText.components(separatedBy: "\n").count == 6, panel.fieldText)
        panel.pressEnterForTest()
        check("改完回车：清单还在（6 条）", await until(3) { panel.cardTitlesForTest.first == "开始" } && g.longForTest?.items.count == 6)
        _ = panel.pressCardForTest("开始")
        check("第 1 条做好：打勾，记下「キャンペーン番号」= CP-2026-0415；新开的入口页编成页面2", await until(10) { g.longForTest?.items[0].done == true }
              && g.longForTest?.value("キャンペーン番号") == "CP-2026-0415" && g.longForTest?.label("页面2")?.url == pages[1].url, "\(g.longForTest?.values ?? [])")
        check("每一条只发这一条（第 1/6 条），带着这条的原文", message("Do ONLY item 1 of 6").contains("エントリーはこちら"))
        check("第 4 条要上传，还没放文件：请你把文件拖进来", await until(14) { panel.cardTitlesForTest == ["继续", "跳过这条"] }, panel.currentMessage)
        let m3 = message("Do ONLY item 3 of 6")
        check("第 3 条（页面3 的申请表）拿到第 1 条在页面1 记下的值", m3.contains("キャンペーン番号 = CP-2026-0415") && m3.contains("页面3"), String(m3.prefix(600)))
        check("第 3 条（填编号）做好打勾", g.longForTest?.items[2].done == true)
        let photo = tmp.appendingPathComponent("店舗画像.png")
        try? NSImage(size: NSSize(width: 8, height: 8)).tiffRepresentation.flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }?.write(to: photo)
        if !FileManager.default.fileExists(atPath: photo.path) { try? Data([0x89, 0x50, 0x4E, 0x47]).write(to: photo) }
        g.addFiles([photo], quiet: true)
        _ = panel.pressCardForTest("继续")
        check("放了文件点「继续」：第 4 条带着文件走原来的上传路（「To upload a file」那条规则、放入文件那段都在）", await until(8) { g.longForTest?.items[3].done == true }
              && message("Do ONLY item 4").contains(Attachments.startMark) && GuideBrain.fakeSystems.contains { $0.contains("To upload a file") })
        check("第 5 条回到页面2：在开着的标签里找到它（按标签，不新开窗口），滚回上次看到的地方", await until(8) { g.longForTest?.items[4].done == true }
              && moves.contains { $0.0 == "页面2" && { if case .tab = $0.1 { return true }; return false }($0) } && opened.count == 2
              && revealed.contains("エントリー画面：いま読んでいる所") && message("Do ONLY item 5").contains("went back to 页面2"), "\(moves) opened \(opened) revealed \(revealed)")
        let all = await until(10) { g.longForTest == nil && panel.currentMessage.contains("长任务做完了") }
        check("第 6 条回到页面1：它被关掉了，重新打开那个网址，滚回看到的地方", moves.contains { $0.0 == "页面1" && $0.1 == .reopen(pages[0].url) }
              && opened.last == pages[0].url && opened.count == 3 && revealed.contains("お知らせ一覧：いま読んでいる所"), "\(moves) \(opened) \(revealed)")
        check("都做完：结果里有每一条和记下的值", all && panel.currentMessage.contains("✓ 6.") && panel.currentMessage.contains("キャンペーン番号 = CP-2026-0415"),
              panel.currentMessage)
        check("做完以后：清单、原文、页面编号和看到哪都删掉了", !FileManager.default.fileExists(atPath: LongTaskState.file.path))

        // ---------- 5. 一条卡住只停这一条，跳过 ----------
        ScreenGuide.hardStopForTest = 1
        GuideCheckpoint.fakeForTest = [CheckpointJudgement(verdict: "continue", percent: 10, reason: "（测试）一直在点检索。", done: "", left: "", summary: "S")]
        cur = pages[0].url
        ask("按公告参加", [
            ["items": [["where": "公告", "what": "找入口", "done_when": "入口页", "page": "", "gives": [], "takes": [], "upload": ""],
                       ["where": "入口页", "what": "看条件", "done_when": "条件", "page": "", "gives": [], "takes": [], "upload": ""]], "summary": ""],
            step("点「検索」", "open", target: "検索"),
            step("条件を見た", "open", done: true),
        ])
        _ = await until(6) { panel.cardTitlesForTest.first == "开始" }
        _ = panel.pressCardForTest("开始")
        check("卡住了：只停这一条（换个办法 / 再试一次 / 跳过这条），清单存着", await until(8) { panel.cardTitlesForTest == ["换个办法", "再试一次", "跳过这条"] }
              && LongTaskState.load()?.items[0].stuck == true, panel.currentMessage)
        ScreenGuide.hardStopForTest = nil
        _ = panel.pressCardForTest("跳过这条")
        check("跳过这条：接着做下一条，最后如实显示有未完成的项", await until(8) { panel.currentMessage.contains("跳过 1 条") } && !panel.currentMessage.contains("长任务做完了"), panel.currentMessage)

        // ---------- 6. 关了再开：从第一条没打勾的接着做；点「结束」就删掉 ----------
        let saved = LongTaskState()
        saved.goal = "按公告参加"; saved.source = "原文"; saved.origin = "页面「公告」"; saved.started = true; saved.mode = GuideMode.goal.rawValue
        saved.items = [LongItem(action: "第一件"), LongItem(action: "第二件"), LongItem(action: "第三件")]
        saved.items[0].done = true
        var lbl = LongLabel(); lbl.url = pages[0].url; lbl.title = "お知らせ一覧"; lbl.anchor = "参加方法"
        saved.labels = [lbl]
        saved.save()
        g.end()
        ScreenGuide.offerSavedForTest = true
        GuideBrain.fakeAnswers = [step("第二件做好", "open", done: true), step("第三件做好", "open", done: true)]
        GuideBrain.fakeMessages = []
        g.start()
        check("重开向导：问要不要从第 2/3 条接着做", await until(3) { panel.cardTitlesForTest == ["接着做", "不要了"] } && panel.currentMessage.contains("第 2/3 条"),
              panel.currentMessage)
        _ = panel.pressCardForTest("接着做")
        check("接着做：从第 2 条做起，做完；页面编号跟着删掉", await until(8) { panel.currentMessage.contains("长任务做完了") }
              && message("Do ONLY item 2 of 3").contains("第二件") && !message("Do ONLY item 2 of 3").isEmpty && !FileManager.default.fileExists(atPath: LongTaskState.file.path),
              panel.currentMessage)
        // Fake reopen says "success" but the visible document is still the old one.
        saved.items[1].page = "页面1"
        let oldOpen = OwnWindow.openForTest, oldLabel = saved.labels[0]
        saved.labels[0].url = "https://different.test/doc"
        saved.labels[0].title = "Different document"
        let revealCount = revealed.count
        OwnWindow.openForTest = { _, _ in task }
        saved.save()
        g.end()
        GuideBrain.fakeMessages = []
        g.start()
        _ = await until(3) { panel.cardTitlesForTest.first == "接着做" }
        _ = panel.pressCardForTest("接着做")
        check("重开错页：停在原步骤、不滚动、不向模型提交下一步",
              await until(8) { g.longForTest?.items[1].stuck == true }
              && panel.cardTitlesForTest == ["再试一次", "跳过这条"]
              && revealed.count == revealCount && message("Do ONLY item 2 of 3").isEmpty)
        panel.onEnd?()
        OwnWindow.openForTest = oldOpen
        saved.items[1].page = ""
        saved.labels[0] = oldLabel
        saved.save()
        g.end()
        GuideBrain.fakeAnswers = [step("点「検索」", "open", target: "検索"), step("点「検索」", "open", target: "検索")]
        g.start()
        _ = await until(3) { panel.cardTitlesForTest.first == "接着做" }
        _ = panel.pressCardForTest("接着做")
        _ = await until(3) { g.longForTest != nil }
        panel.onEnd?()
        check("做到一半点「结束」：清单和页面编号、看到哪都删掉", await until(3) { !FileManager.default.fileExists(atPath: LongTaskState.file.path) } && g.longForTest == nil)
        ScreenGuide.offerSavedForTest = false

        // ---------- 短任务照旧走快的路 ----------
        ask("把音量调到 40", [step("（测试）好了", "open", done: true)])
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        check("短任务：不读、不拆清单（照旧走原来的路）", g.longForTest == nil && !GuideBrain.fakeMessages.contains { $0.contains("<source>") }
              && !FileManager.default.fileExists(atPath: LongTaskState.file.path))
        g.end()
        tw.orderOut(nil)
    }

    /// 清单面板画成图（不摆到屏幕上）
    @MainActor static func render(_ w: NSWindow, to path: String) {
        guard let v = w.contentView else { return }
        v.layoutSubtreeIfNeeded()
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: path))
            print("checklist panel drawn: \(path)")
        }
    }

    @MainActor static func run(shot: String?) async -> Bool {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("typefly-long-unit-\(getpid())")
        GuideData.folderOverride = tmp
        classification()
        checklist()
        labels()
        try? FileManager.default.removeItem(at: tmp)
        await flow(shot: shot)
        print(fails == 0 ? "LONG TASK TEST: ALL PASSED" : "LONG TASK TEST: \(fails) FAILED")
        return fails == 0
    }
}
