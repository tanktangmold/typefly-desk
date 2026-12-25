import AppKit
import ApplicationServices
import Network

// MARK: - 给别的 AI 用（MCP）
//
// Claude、ChatGPT、Gemini 这类桌面 Agent 接上 Typefly Desk，用它代替「截图 → 猜坐标 → 点」的电脑控制：
// read_window 用辅助功能读出窗口里的按钮、框、开关（带编号的文字单子，零点几秒，不用截图），
// click / set_text / choose / toggle / press_key / scroll 按编号直接对那个控件下命令（不抢鼠标，窗口在后面也行），
// 做完顺手把新的单子带回去（少一来一回）。画出来的界面读不到时才用 screenshot。
//
// 怎么接：Typefly Desk 自己（有辅助功能、录屏权限）在 127.0.0.1 上开一个 MCP 接口（Streamable HTTP，只回 JSON），
// 要带令牌（~/Library/Application Support/Typefly Desk/mcp.json，只有你自己读得到）。
// Claude Desktop、Claude Code、Gemini CLI 这类用命令接的：配 `TypeflyGuide --mcp`，它只是把一行行 JSON 转给正在跑的 Desk
// （权限算在 Desk 头上，不算在启动它的那个 App 头上）。默认关着：设置 › 接入其他 AI 里打开。
// 付款、删除、发送这类按钮照样不按（AX.risky），密码框不填：留给你。你按 Esc 停下向导时，正在做的这一步也停。

@MainActor final class MCPServer {
    static let shared = MCPServer()
    static let version = "2025-06-18"
    static var on: Bool {
        get { UserDefaults.standard.bool(forKey: "mcp.on") }
        set { UserDefaults.standard.set(newValue, forKey: "mcp.on"); newValue ? shared.start() : shared.stop() }
    }
    nonisolated static var folder: URL {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Typefly Desk")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    nonisolated static var infoFile: URL { folder.appendingPathComponent("mcp.json") }
    static let preferredPort: UInt16 = 47821

    private var listener: NWListener?
    private(set) var port: UInt16 = 0
    private(set) var token = ""
    /// 最近一次读到的单子（每个窗口一张）：按编号动手时用
    var lists: [CGWindowID: [ScreenItem]] = [:]
    /// 每个窗口里，哪个控件是几号（见 ItemNumbers）
    var numbers: [CGWindowID: ItemNumbers] = [:]
    /// 每个窗口里上一次动的是哪一个：没说按在谁身上的键，跟着它走
    var touched: [CGWindowID: ScreenItem] = [:]
    /// 最近一次有 AI 来用的时间（设置里显示）
    var lastUse: Date?
    var calls = 0

    func startIfOn() { if Self.on { start() } }

    /// test：自测用，随机端口、随机令牌，不写 mcp.json（不碰正在跑的那个 Desk）
    func start(test: Bool = false) {
        guard listener == nil else { return }
        token = test ? "test-" + UUID().uuidString : (Self.loadToken() ?? Self.newToken())
        for p in (test ? [UInt16(0)] : [Self.preferredPort, 0]) {
            let params = NWParameters.tcp
            params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: p) ?? .any)
            params.allowLocalEndpointReuse = true
            guard let l = try? NWListener(using: params) else { continue }
            l.newConnectionHandler = { c in Task { @MainActor in MCPHTTP.serve(c) } }
            let ready = DispatchSemaphore(value: 0)
            final class Flag: @unchecked Sendable { var ok = false }
            let flag = Flag()
            l.stateUpdateHandler = { s in
                switch s { case .ready: flag.ok = true; ready.signal(); case .failed, .cancelled: ready.signal(); default: break }
            }
            l.start(queue: .global())
            _ = ready.wait(timeout: .now() + 2)
            if flag.ok, let real = l.port?.rawValue { listener = l; port = real; break }
            l.cancel()
        }
        guard listener != nil else { guideLog.error("mcp: could not listen"); return }
        if test { return }
        writeInfo()
        guideLog.notice("mcp: listening on 127.0.0.1:\(self.port)")
    }

    func stop() {
        let was = listener != nil && !token.hasPrefix("test-")
        listener?.cancel(); listener = nil; port = 0
        if was { try? FileManager.default.removeItem(at: Self.infoFile) }
    }

    var url: String { "http://127.0.0.1:\(port)/mcp" }

    private func writeInfo() {
        let d: [String: Any] = ["url": url, "port": Int(port), "token": token, "pid": Int(getpid())]
        guard let data = try? JSONSerialization.data(withJSONObject: d, options: [.prettyPrinted, .sortedKeys]) else { return }
        FileManager.default.createFile(atPath: Self.infoFile.path, contents: data, attributes: [.posixPermissions: 0o600])
    }

    nonisolated static func newToken() -> String {
        var b = [UInt8](repeating: 0, count: 24)
        _ = SecRandomCopyBytes(kSecRandomDefault, b.count, &b)
        let t = b.map { String(format: "%02x", $0) }.joined()
        UserDefaults.standard.set(t, forKey: "mcp.token")
        return t
    }
    nonisolated static func loadToken() -> String? { UserDefaults.standard.string(forKey: "mcp.token") }
    /// 换一个令牌（之前配好的都要重新配）
    func resetToken() { token = Self.newToken(); if listener != nil { writeInfo() } }
}

// MARK: - HTTP（只在本机，最简单的一问一答）

@MainActor enum MCPHTTP {
    static func serve(_ c: NWConnection) {
        c.start(queue: .global())
        read(c, Data())
    }

    nonisolated private static func read(_ c: NWConnection, _ have: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, done, err in
            var buf = have
            if let data { buf.append(data) }
            if let (head, body, need) = split(buf), body.count >= need {
                Task { @MainActor in await answer(c, head: head, body: body.prefix(need)) }
            } else if done || err != nil || buf.count > 8 << 20 {
                c.cancel()
            } else {
                read(c, buf)
            }
        }
    }

    nonisolated static func split(_ d: Data) -> (String, Data, Int)? {
        guard let r = d.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(decoding: d[..<r.lowerBound], as: UTF8.self)
        let need = head.split(separator: "\r\n").first { $0.lowercased().hasPrefix("content-length:") }
            .flatMap { Int($0.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) } ?? 0
        return (head, Data(d[r.upperBound...]), need)
    }

    static func answer(_ c: NWConnection, head: String, body: Data) async {
        let lines = head.split(separator: "\r\n").map(String.init)
        let first = lines.first?.split(separator: " ").map(String.init) ?? []
        let headers = Dictionary(lines.dropFirst().compactMap { l -> (String, String)? in
            guard let i = l.firstIndex(of: ":") else { return nil }
            return (l[..<i].lowercased(), l[l.index(after: i)...].trimmingCharacters(in: .whitespaces))
        }, uniquingKeysWith: { a, _ in a })
        // 网页不许来（浏览器里的网页能往 127.0.0.1 发请求：有 Origin 的一律拒）
        if headers["origin"] != nil { return send(c, 403, "") }
        guard first.count >= 2, first[1].hasPrefix("/mcp") else { return send(c, 404, "") }
        guard headers["authorization"] == "Bearer \(MCPServer.shared.token)" else { return send(c, 401, "") }
        if first[0] == "GET" { return send(c, 405, "") }      // 不推送消息
        if first[0] == "DELETE" { return send(c, 200, "") }
        guard first[0] == "POST" else { return send(c, 405, "") }
        guard let msg = try? JSONSerialization.jsonObject(with: body) else {
            return send(c, 400, MCPRPC.json(MCPRPC.error(nil, -32700, "parse error")))
        }
        let reply = await MCPRPC.handle(msg)
        if let reply { send(c, 200, MCPRPC.json(reply), type: "application/json") } else { send(c, 202, "") }
    }

    nonisolated static func send(_ c: NWConnection, _ code: Int, _ body: String, type: String = "text/plain") {
        let text: [Int: String] = [200: "OK", 202: "Accepted", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found", 405: "Method Not Allowed"]
        let b = Data(body.utf8)
        var h = "HTTP/1.1 \(code) \(text[code] ?? "OK")\r\nContent-Type: \(type); charset=utf-8\r\nContent-Length: \(b.count)\r\nConnection: close\r\n"
        if code == 200 && type == "application/json" { h += "Mcp-Session-Id: typefly-desk\r\n" }
        h += "\r\n"
        c.send(content: Data(h.utf8) + b, completion: .contentProcessed { _ in c.cancel() })
    }
}

// MARK: - JSON-RPC 和工具

@MainActor enum MCPRPC {
    static func json(_ o: Any) -> String {
        (try? JSONSerialization.data(withJSONObject: o, options: [.withoutEscapingSlashes])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
    static func error(_ id: Any?, _ code: Int, _ message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id ?? NSNull(), "error": ["code": code, "message": message]]
    }
    static func result(_ id: Any?, _ r: Any) -> [String: Any] { ["jsonrpc": "2.0", "id": id ?? NSNull(), "result": r] }

    /// 一条或者一批；通知（没有 id）不回
    static func handle(_ msg: Any) async -> Any? {
        if let batch = msg as? [Any] {
            var out: [Any] = []
            for m in batch { if let r = await one(m) { out.append(r) } }
            return out.isEmpty ? nil : out
        }
        return await one(msg)
    }

    static func one(_ m: Any) async -> [String: Any]? {
        guard let m = m as? [String: Any], let method = m["method"] as? String else { return error(nil, -32600, "invalid request") }
        let id = m["id"]
        let params = m["params"] as? [String: Any] ?? [:]
        guard id != nil else { return nil }
        switch method {
        case "initialize":
            return result(id, [
                "protocolVersion": (params["protocolVersion"] as? String) ?? MCPServer.version,
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "typefly-desk", "title": "Typefly Desk", "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"],
                "instructions": MCPTools.instructions,
            ])
        case "ping": return result(id, [:])
        case "tools/list": return result(id, ["tools": MCPTools.list])
        case "tools/call":
            let name = params["name"] as? String ?? ""
            let args = params["arguments"] as? [String: Any] ?? [:]
            MCPServer.shared.calls += 1
            MCPServer.shared.lastUse = Date()
            let t0 = Date()
            let out = await MCPTools.call(name, args)
            guideLog.notice("mcp: \(name, privacy: .public) \(Int(Date().timeIntervalSince(t0) * 1000))ms \(out.error ? "error" : "ok", privacy: .public)")
            return result(id, out.json)
        case "resources/list": return result(id, ["resources": []])
        case "prompts/list": return result(id, ["prompts": []])
        default: return error(id, -32601, "method not found: \(method)")
        }
    }
}

struct MCPOut {
    var text: String
    var error = false
    var image: Data? = nil
    var json: [String: Any] {
        var content: [[String: Any]] = [["type": "text", "text": text]]
        if let image { content.append(["type": "image", "data": image.base64EncodedString(), "mimeType": "image/jpeg"]) }
        return ["content": content, "isError": error]
    }
}

@MainActor enum MCPTools {
    static let instructions = """
    Typefly Desk controls Mac apps through the Accessibility API, without screenshots. \
    Call read_window to get a numbered list of the controls in a window (buttons, text boxes, switches, pop-up menus, links, rows, text). \
    Then act on a control by its number with click, set_text, choose, toggle or scroll. Every action returns the window's new list, \
    so you rarely need to read again. A control keeps its number as long as it exists, so you can send several clicks at once. Use screenshot only when the list is empty \
    or the window draws its own interface (games, canvases, maps); click there with at. Payment, delete and send buttons and password fields are left to the user.
    """

    static func obj(_ props: [String: Any], _ required: [String] = []) -> [String: Any] {
        ["type": "object", "properties": props, "required": required]
    }
    static let win: [String: Any] = ["type": "integer", "description": "window_id from list_windows or read_window. Omit for the frontmost window."]
    static let item: [String: Any] = ["type": "integer", "description": "The control's number in the latest read_window list of that window."]
    static let after: [String: Any] = ["type": "boolean", "description": "Return the window's new control list after acting (default true)."]

    static let list: [[String: Any]] = [
        ["name": "list_windows", "title": "List windows",
         "description": "Open app windows, frontmost first: window_id, app, title.",
         "inputSchema": obj([:]), "annotations": ["readOnlyHint": true]],
        ["name": "read_window", "title": "Read a window",
         "description": "Numbered list of what is in a window: kind, name, [x, y, width, height] in screen points, state, label, table row/column. Fast (no screenshot).",
         "inputSchema": obj(["window_id": win, "app": ["type": "string", "description": "App name, instead of window_id (its top window)."],
                             "controls_only": ["type": "boolean", "description": "Leave out plain text (default false)."]]),
         "annotations": ["readOnlyHint": true]],
        ["name": "click", "title": "Click a control",
         "description": "Press a button, link, tab, menu item, row or cell by its number. For a thing without a number (canvas, map, game, picture): at. Works with the window in the background.",
         "inputSchema": obj(["window_id": win, "id": item, "at": ["type": "array", "items": ["type": "integer"], "minItems": 2, "maxItems": 2, "description": "Instead of id: [x, y] in screen points, inside the window. Prefer id."], "read_after": after])],
        ["name": "set_text", "title": "Fill a text box",
         "description": "Replace the text in a text box, search field or text area. submit=true presses Return afterwards.",
         "inputSchema": obj(["window_id": win, "id": item, "text": ["type": "string"], "submit": ["type": "boolean"], "read_after": after], ["id", "text"])],
        ["name": "choose", "title": "Choose in a pop-up menu",
         "description": "Pick an option in a pop-up menu, combo box or list by the option's text.",
         "inputSchema": obj(["window_id": win, "id": item, "option": ["type": "string"], "read_after": after], ["id", "option"])],
        ["name": "toggle", "title": "Flip a switch",
         "description": "Turn a switch, checkbox or radio button on or off (one press).",
         "inputSchema": obj(["window_id": win, "id": item, "read_after": after], ["id"])],
        ["name": "press_key", "title": "Press a key",
         "description": "Send a key or shortcut to the window's app, e.g. return, escape, tab, cmd+s, cmd+shift+g. Optionally focus a control first.",
         "inputSchema": obj(["window_id": win, "key": ["type": "string"], "id": item, "read_after": after], ["key"])],
        ["name": "type_text", "title": "Type text",
         "description": "Type text into the focused field of the window's app (or focus control id first), keeping what is there.",
         "inputSchema": obj(["window_id": win, "text": ["type": "string"], "id": item, "read_after": after], ["text"])],
        ["name": "scroll", "title": "Scroll",
         "description": "Scroll a list or area (the control id, or the middle of the window) one page: up, down, left or right.",
         "inputSchema": obj(["window_id": win, "id": item, "direction": ["type": "string", "enum": ["up", "down", "left", "right"]], "read_after": after], ["direction"])],
        ["name": "react", "title": "Watch and react",
         "description": "For things that move or flash by too fast for screenshots (games, reaction and tracking tests): the Mac watches the window about 60 times a second and reacts by itself until nothing shows for 3 seconds or the time is up, then returns what it did and the new list. see=gap: a ring with an opening (like the letter C), presses the key for the side the opening faces. Everything else: give rules.",
         "inputSchema": obj(["window_id": win, "see": ["type": "string", "enum": ["gap"]], "color": ["type": "string", "description": "Color of the ring, #rrggbb (roughly). Several: separated by commas. Optional: the ring is found by itself."],
                             "keys": ["type": "string", "description": "Four keys for up, right, down, left. Default \"Up,Right,Down,Left\"."],
                             "id": ["type": "integer", "description": "Control to press first to start the round (its number in the latest list)."],
                             "seconds": ["type": "integer", "description": "The most seconds, up to 100 (default 90)."],
                             "rules": ["type": "array", "maxItems": 8, "description": "Instead of see: several rules watched at the same time, for games and for everyday work (press Next until the end, skip as soon as possible, press the button that matches). when: \"#rrggbb\" (that color shows), a word or button text, \"/regex/\" on the text there, \"change\" (the area changes), \"same\" (what shows in the area looks like one of the controls in do), \"keep #marker on #zone\" (steer a marker so it stays on a moving zone), \"lights\" (parts light up one after another or together and go out again). do: \"click it\", \"click ID\" (for same: \"click 12,13,14\"), \"at 320x540\" (screen points), \"press KEY\", \"hold Left,Right\" (keep only), \"repeat\" (lights only: click the parts that lit up, in the same order, every round).",
                                       "items": obj(["when": ["type": "string"], "do": ["type": "string"], "area": ["type": "array", "items": ["type": "integer"], "description": "[x, y, width, height] in screen points: where to look."]], ["when", "do"])],
                             "until": ["type": "string", "description": "With rules: stop when this text shows."], "read_after": after])],
        ["name": "wait", "title": "Wait for the window",
         "description": "Wait without polling: returns as soon as the text in until shows (plain text or /regex/), or, without until, as soon as the window has changed since your last read and is still again. Then returns the new list.",
         "inputSchema": obj(["window_id": win, "until": ["type": "string"], "seconds": ["type": "integer", "description": "The most seconds, up to 100 (default 30)."], "read_after": after]),
         "annotations": ["readOnlyHint": true]],
        ["name": "open", "title": "Open an app or link",
         "description": "Open (or bring up) an app by name, or a URL / file path, and return its window's control list.",
         "inputSchema": obj(["target": ["type": "string", "description": "App name (\"Notes\"), URL or file path."]], ["target"])],
        ["name": "menu", "title": "Use the menu bar",
         "description": "Choose an item in an app's menu bar by path, e.g. [\"File\", \"Export as PDF…\"]. Without path, lists the top menus (or one menu with path of one).",
         "inputSchema": obj(["app": ["type": "string", "description": "App name; omit for the frontmost app."],
                             "path": ["type": "array", "items": ["type": "string"]], "list": ["type": "boolean", "description": "List the items under path instead of choosing."]])],
        ["name": "screenshot", "title": "Screenshot a window",
         "description": "JPEG of one window. Only when read_window shows too little (canvas, game, image).",
         "inputSchema": obj(["window_id": win]), "annotations": ["readOnlyHint": true]],
    ]

    static func call(_ name: String, _ a: [String: Any]) async -> MCPOut {
        guard AXIsProcessTrusted() else {
            return MCPOut(text: "Typefly Desk has no Accessibility permission. Ask the user to allow it in System Settings › Privacy & Security › Accessibility.", error: true)
        }
        switch name {
        case "list_windows": return listWindows()
        case "read_window":
            guard let w = window(a) else { return noWindow(a) }
            return MCPOut(text: await read(w, controlsOnly: a["controls_only"] as? Bool ?? false))
        case "click", "toggle", "set_text", "choose", "press_key", "type_text", "scroll", "react", "wait":
            BigNote.shared.hide()   // 要点的东西可能就在大字下面
            return await act(name, a)
        case "open": return await open(a["target"] as? String ?? "")
        case "menu": return await menu(a)
        case "screenshot":
            guard let w = window(a) else { return noWindow(a) }
            guard let shot = try? await ScreenShot.capture(window: w.id) else {
                return MCPOut(text: "Could not capture the window (Screen Recording permission?).", error: true)
            }
            return MCPOut(text: "Window \(w.id) (\(w.appName)), \(Int(shot.aiSize.width))×\(Int(shot.aiSize.height)) px.", image: shot.aiImage)
        default: return MCPOut(text: "Unknown tool \(name).", error: true)
        }
    }

    // MARK: 窗口

    static func appName(_ pid: pid_t) -> String { NSRunningApplication(processIdentifier: pid)?.localizedName ?? "?" }
    /// 一个 App 的各种叫法：界面上的名字（文本编辑）、英文名（TextEdit）、bundle id
    nonisolated static func names(_ app: NSRunningApplication) -> [String] {
        var n = [app.localizedName ?? ""]
        if let u = app.bundleURL {
            n.append(u.deletingPathExtension().lastPathComponent)
            if let b = Bundle(url: u) {
                n.append(b.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "")
                n.append(b.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "")
            }
        }
        n.append(app.bundleIdentifier ?? "")
        return n.filter { !$0.isEmpty }.map { $0.lowercased() }
    }
    /// 按名字找正在跑的 App：先找一样的，再找包含的
    nonisolated static func running(_ name: String) -> NSRunningApplication? {
        let want = name.lowercased().trimmingCharacters(in: .whitespaces)
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        return apps.first { names($0).contains(want) } ?? apps.first { names($0).contains { $0.contains(want) } }
    }

    static func listWindows() -> MCPOut {
        let ws = WindowList.appWindows().filter { $0.pid != getpid() }
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        return windowListText(ws.prefix(40).map { w in
            (w.id, label(w.pid), WindowList.title(w.id), w.pid == front)
        })
    }

    static func windowListText(_ rows: [(CGWindowID, String, String, Bool)]) -> MCPOut {
        guard !rows.isEmpty else { return MCPOut(text: "No app windows are open.") }
        return MCPOut(text: rows.map { id, app, title, isFront in
            "window_id \(id): \(app) — \"\(title)\"" + (isFront ? " (frontmost app)" : "")
        }.joined(separator: "\n"))
    }

    /// 「文本编辑 (TextEdit)」：界面名和英文名不一样时两个都写
    static func label(_ pid: pid_t) -> String {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return "?" }
        let shown = app.localizedName ?? "?"
        let file = app.bundleURL?.deletingPathExtension().lastPathComponent ?? shown
        return file.lowercased() == shown.lowercased() ? shown : "\(shown) (\(file))"
    }

    static func window(_ a: [String: Any]) -> TaskWindow? {
        if let n = a["window_id"] as? Int, let pid = WindowList.pid(of: CGWindowID(n)) { return TaskWindow(id: CGWindowID(n), pid: pid) }
        if a["window_id"] != nil { return nil }
        if let app = a["app"] as? String, !app.isEmpty {
            guard let r = running(app) else { return nil }
            return WindowList.top(of: r.processIdentifier).map { TaskWindow(id: $0, pid: r.processIdentifier) }
        }
        return WindowList.front()
    }

    static func noWindow(_ a: [String: Any]) -> MCPOut {
        MCPOut(text: a["window_id"] != nil ? "That window is gone. Call list_windows." : "No such window. Call list_windows.", error: true)
    }

    static func read(_ w: TaskWindow, controlsOnly: Bool = false) async -> String {
        if AX.isMinimized(w) { AX.unminimize(w) }
        var items = await AX.run { AX.readItems(in: w) }
        MCPServer.shared.numbers[w.id, default: ItemNumbers()].number(&items)
        MCPServer.shared.lists[w.id] = items
        let shown = controlsOnly ? items.filter(\.isControl) : items
        var out = "window_id \(w.id): \(label(w.pid)) — \"\(WindowList.title(w.id))\""
        if let f = WindowList.frame(w.id) {
            out += " at [\(Int(f.minX)), \(Int(WindowList.mainHeight - f.maxY)), \(Int(f.width)), \(Int(f.height))]"
        }
        out += "\n"
        if shown.isEmpty { out += "(Nothing readable. The app may draw its own interface: use screenshot.)" }
        out += shown.map(line).joined(separator: "\n")
        return out
    }

    static func line(_ it: ScreenItem) -> String {
        func q(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "'") + "\"" }
        var s = "\(it.id): \(it.kind) \(q(it.name)) [\(Int(it.frame.minX)), \(Int(it.frame.minY)), \(Int(it.frame.width)), \(Int(it.frame.height))]"
        if !it.state.isEmpty { s += " " + it.state }
        if !it.label.isEmpty { s += " label: " + q(it.label) }
        if !it.row.isEmpty { s += " row: " + q(it.row) }
        if !it.column.isEmpty { s += " column: " + q(it.column) }
        return s
    }

    // MARK: 动手

    static func act(_ name: String, _ a: [String: Any]) async -> MCPOut {
        guard let w = window(a) else { return noWindow(a) }
        var it: ScreenItem?
        if let n = a["id"] as? Int {
            guard let list = MCPServer.shared.lists[w.id] else {
                return MCPOut(text: "Read this window first (read_window window_id \(w.id)).", error: true)
            }
            guard let found = list.first(where: { $0.id == n }) else {
                return MCPOut(text: "No control \(n) in the last list of window \(w.id). Read it again.", error: true)
            }
            var now = found
            // 上一下刚点完、网页正在重画的那一瞬间读不准：最多再看几眼（共 0.2 秒）
            var there = await AX.run { AX.stillThere(found) }
            for _ in 0..<4 where !there {
                try? await Task.sleep(nanoseconds: 50_000_000)
                there = await AX.run { AX.stillThere(found) }
            }
            if !there {
                // 还是那个东西、只是挪了位置：跟过去做
                guard !GuideStep.requiresManualReview(found.name), let to = await AX.movedTo(found, in: w) else {
                    return MCPOut(text: "Control \(n) moved or changed since the last read. New list:\n" + (await read(w)), error: true)
                }
                now.frame = to
            }
            it = now
        } else if name == "click", let n = a["at"] as? [Any] {
            return await clickAt(n.compactMap { ($0 as? NSNumber)?.doubleValue }, w, readAfter: a["read_after"] as? Bool ?? true)
        } else if ["click", "toggle", "set_text", "choose"].contains(name) {
            return MCPOut(text: "Give the control's id.", error: true)
        }
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier == w.pid
        // 刚动过网页里的东西，接着按键、打字：键要进网页，不进地址栏
        if let it { MCPServer.shared.touched[w.id] = it }
        else if ["press_key", "type_text"].contains(name), let last = MCPServer.shared.touched[w.id], last.web, let e = last.element {
            await AX.run { AX.intoPage(e) }
        }
        let p = it.map { NSPoint(x: $0.appKitFrame.midX, y: $0.appKitFrame.midY) }
            ?? WindowList.frame(w.id).map { NSPoint(x: $0.midX, y: $0.midY) } ?? .zero
        if let it, name != "scroll" { Ripple.show(at: p) }
        var said: String
        var ok = true
        // 一直看着这个窗口（20 秒没再用就闭上）：做完什么时候变的、什么时候停下来，看着画面说
        await LiveEye.look(at: w)
        let eye = LiveEye.seeing(w)
        let windows = WindowList.ids(of: w.pid)
        if name != "wait" { eye?.beforeAct() }
        switch name {
        case "click", "toggle":
            var acted = await AX.run { name == "click"
                ? AX.open(at: p, in: w, front: front, canFocus: true, label: nil, element: it?.element)
                : AX.change(at: p, in: w, front: front, label: nil, element: it?.element) }
            if acted.how == "toggle there" { acted = await AX.run { AX.change(at: p, in: w, front: front, label: nil, element: it?.element) } }
            if !acted.ok, acted.canPost, let to = acted.postTo, await AX.postClick(at: acted.at ?? p, window: to) { acted = Acted(did: .done, how: "posted click") }
            ok = acted.ok
            said = acted.did == .refused ? "Refused: this looks like a payment, delete or send control. Ask the user to press it." : "\(acted.did.rawValue) (\(acted.how))"
        case "choose":
            let option = a["option"] as? String ?? ""
            let acted = await AX.run { AX.pick(at: p, in: w, front: front, choose: option, element: it?.element) }
            ok = acted.ok
            said = "\(acted.did.rawValue) (\(acted.how))" + (acted.items.isEmpty ? "" : ". Options: " + acted.items.prefix(40).joined(separator: " | "))
        case "set_text", "type_text":
            let text = a["text"] as? String ?? ""
            if let e = it?.element, AX.role(e) == "AXSecureTextField" || AX.subrole(e) == "AXSecureTextField" {
                return MCPOut(text: "That is a password field: leave it to the user.", error: true)
            }
            if name == "set_text", let e = it?.element {
                said = await AX.run { setText(e, text, pid: w.pid) }
            } else {
                if let e = it?.element { _ = await AX.run { AX.focus(e) } }
                await AX.run { AX.typeString(text, to: w.pid) }
                said = "typed"
            }
            if a["submit"] as? Bool == true { _ = await AX.run { AX.press(key: "return", on: it?.element, in: w, front: front, anyKey: true) } }
        case "press_key":
            let key = a["key"] as? String ?? ""
            said = await AX.run { AX.press(key: key, on: it?.element, in: w, front: front, anyKey: true) }
            ok = said == "pressed"
            if said == "unknown key" { said = "unknown key \"\(key)\" (write it like return, escape, tab, up, f5, cmd+s, cmd+shift+g, ctrl+option+a; cmd+shift+delete is never pressed)" }
        case "scroll":
            let dir: ScrollDirection = { switch a["direction"] as? String { case "up": return .up; case "left": return .left; case "right": return .right; default: return .down } }()
            var (acted, _, _) = await AX.run { AX.scroll(at: p, in: w, front: front, dir) }
            if !acted.ok { await AX.postWheel(dir, at: p, window: w); acted = Acted(did: .done, how: "wheel") }
            ok = acted.ok
            said = "\(acted.did.rawValue) (\(acted.how))"
        case "wait":
            let r = await wait(w, eye, until: a["until"] as? String ?? "", most: min(100, max(1, Double(a["seconds"] as? Int ?? 30))))
            ok = r.ok
            said = r.line
        case "react" where a["rules"] != nil:
            guard let rules = a["rules"] as? [[String: Any]],
                  let cues = ReflexCues(rules: rules, until: a["until"] as? String ?? "", start: a["id"] as? Int ?? -1, most: min(100, Double(a["seconds"] as? Int ?? 60))) else {
                return MCPOut(text: "Could not read the rules. Each needs when and do; change and same need area; same needs several ids in do; words about paying, deleting or sending are refused.", error: true)
            }
            // 位置写的是屏幕上的点（和 read_window 一样）
            let r = await Reflex.run(cues, in: w, items: MCPServer.shared.lists[w.id] ?? [], look: Reflex.Look(frame: CGRect(x: 0, y: 0, width: 1, height: 1), size: CGSize(width: 1, height: 1))) { true }
            ok = r.ok
            said = r.line
        case "react":
            guard a["see"] as? String == "gap", let rule = ReflexRule(color: a["color"] as? String ?? "", keys: a["keys"] as? String ?? "",
                                        most: min(100, Double(a["seconds"] as? Int ?? 90))) else {
                return MCPOut(text: "Give rules, or see = gap (with color as #rrggbb if you know it, and four plain keys if not the arrows).", error: true)
            }
            let r = await Reflex.run(rule, in: w, start: it) { true }
            ok = r.ok
            said = r.line
        default: said = "?"
        }
        var out = "\(name): \(said)"
        if a["read_after"] as? Bool ?? true {
            if let eye, !["wait", "react"].contains(name) {
                let own = it.flatMap { i in AX.topLeft(w).map { i.frame.offsetBy(dx: -$0.minX, dy: -$0.minY) } }
                await ScreenGuide.calm(eye, w, 0.6, except: own, windows: windows)
                if let c = eye.change(except: own) { out += String(format: " (the window changed and has been still for %.1f s)", c.still) }
                else if WindowList.ids(of: w.pid) == windows, eye.change() == nil { out += " (nothing in the window changed)" }
            } else if eye == nil { try? await Task.sleep(nanoseconds: 350_000_000) }
            // 点开了新窗口（对话框、新文档）：读最上面那个同一 App 的窗口
            let now = WindowList.top(of: w.pid).map { TaskWindow(id: $0, pid: w.pid) } ?? w
            out += "\n\n" + (await read(WindowList.exists(w.id) && !WindowList.sitsOn(now.id, w.id) && now.id != w.id ? now : (WindowList.exists(w.id) ? w : now)))
        }
        Task { try? await Task.sleep(nanoseconds: 21_000_000_000); if !ScreenGuide.shared.active { LiveEye.shutIdle() } }
        return MCPOut(text: out, error: !ok)
    }

    /// 点一个位置：画布、地图、游戏里没有编号的东西
    static func clickAt(_ n: [Double], _ w: TaskWindow, readAfter: Bool) async -> MCPOut {
        guard n.count == 2, n.allSatisfy(\.isFinite) else { return MCPOut(text: "at takes [x, y] in screen points.", error: true) }
        guard let f = WindowList.frame(w.id) else { return MCPOut(text: "That window is gone. Call list_windows.", error: true) }
        let p = CGPoint(x: n[0] - f.minX, y: n[1] - (WindowList.mainHeight - f.maxY))
        guard CGRect(origin: .zero, size: f.size).contains(p) else {
            return MCPOut(text: "That point is outside the window. The window is at [\(Int(f.minX)), \(Int(WindowList.mainHeight - f.maxY)), \(Int(f.width)), \(Int(f.height))].", error: true)
        }
        Ripple.show(at: NSPoint(x: f.minX + p.x, y: f.maxY - p.y))
        await LiveEye.look(at: w)
        let eye = LiveEye.seeing(w), windows = WindowList.ids(of: w.pid)
        eye?.beforeAct()
        guard await CueHands.press(p, in: w) else {
            return MCPOut(text: "Not clicked: there is a payment, delete or send control or a password field there (left to the user), or the click could not be delivered.", error: true)
        }
        var out = "click: done (at \(Int(n[0])), \(Int(n[1])))"
        if readAfter {
            if let eye {
                await ScreenGuide.calm(eye, w, 0.6, except: nil, windows: windows)
                if eye.change() == nil, WindowList.ids(of: w.pid) == windows { out += " (nothing in the window changed)" }
            } else { try? await Task.sleep(nanoseconds: 350_000_000) }
            let now = WindowList.top(of: w.pid).map { TaskWindow(id: $0, pid: w.pid) } ?? w
            out += "\n\n" + (await read(WindowList.exists(w.id) && WindowList.sitsOn(now.id, w.id) ? w : now))
        }
        return MCPOut(text: out)
    }

    /// 等：出现说好的字，或者画面变了、又停下来
    static func wait(_ w: TaskWindow, _ eye: LiveEye?, until: String, most: Double) async -> (ok: Bool, line: String) {
        let t0 = CACurrentMediaTime(), want = until.trimmingCharacters(in: .whitespacesAndNewlines)
        // 从上一次动手算起：等之前就变了的也算
        let base = MCPServer.shared.lists[w.id].map(AX.signature)
        var readAt = -1.0, seenAt = -1.0
        while CACurrentMediaTime() - t0 < most, WindowList.exists(w.id) {
            let t = CACurrentMediaTime() - t0, event = eye?.lastEvent ?? 0
            if t - readAt > (event != seenAt ? 0.12 : 0.5) {
                readAt = t; seenAt = event
                let items = await AX.run { AX.readItems(in: w) }
                if !want.isEmpty {
                    if let hit = items.first(where: { CueReader.matches($0.name, want) }) { return (true, String(format: "\"%@\" is there after %.1f s", String(hit.name.prefix(80)), CACurrentMediaTime() - t0)) }
                } else if let base, AX.signature(items) != base, (event == 0 || CACurrentMediaTime() - event > 0.4) {
                    return (true, String(format: "the window changed after %.1f s", CACurrentMediaTime() - t0))
                }
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return (false, want.isEmpty ? "nothing changed" : "\"\(want)\" did not show")
    }

    /// 整个框换成这段字：能直接写值就写（核对写进去了），不能就全选再打
    nonisolated static func setText(_ e: AXUIElement, _ text: String, pid: pid_t) -> String {
        if AX.isDateField(e) { return AX.setDate(e, text) ? "set" : "could not set the date" }
        if AX.settable(e, kAXValueAttribute) {
            _ = AX.focus(e)
            AXUIElementSetAttributeValue(e, kAXValueAttribute as CFString, text as CFString)
            usleep(120_000)
            if AX.value(e) == text { return "set" }
        }
        AX.typeInto(e, text, pid: pid)
        usleep(150_000)
        return AX.value(e) == text ? "typed" : "typed (the box now shows \"\(AX.value(e).prefix(200))\")"
    }

    // MARK: 打开、菜单栏

    static func open(_ target: String) async -> MCPOut {
        let t = target.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return MCPOut(text: "Give an app name, URL or path.", error: true) }
        var pid: pid_t?
        if let u = URL(string: t), u.scheme != nil, !t.hasPrefix("/") {
            NSWorkspace.shared.open(u)
        } else if t.hasPrefix("/") || t.hasPrefix("~") {
            NSWorkspace.shared.open(URL(fileURLWithPath: (t as NSString).expandingTildeInPath))
        } else if let app = running(t), names(app).contains(t.lowercased()) {
            app.activate(); pid = app.processIdentifier
        } else {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            p.arguments = ["-a", t]
            try? p.run(); p.waitUntilExit()
            if p.terminationStatus != 0 { return MCPOut(text: "No app called \"\(t)\".", error: true) }
        }
        for i in 0..<20 {
            try? await Task.sleep(nanoseconds: 250_000_000)
            // App 起来了但没有文档窗口（文本编辑先弹「打开」面板这类）：不再干等
            if i >= 6, pid == nil, let r = running(t), r.isFinishedLaunching, WindowList.top(of: r.processIdentifier) == nil {
                return MCPOut(text: "\(label(r.processIdentifier)) is open but has no window. Use menu (for example File › New) or list_windows.")
            }
            if let pid, let id = WindowList.top(of: pid) { return MCPOut(text: await read(TaskWindow(id: id, pid: pid))) }
            if pid == nil, let f = WindowList.front(), f.pid != getpid(), let a = NSWorkspace.shared.frontmostApplication,
               a.processIdentifier == f.pid, (a.localizedName ?? "").lowercased().contains(t.lowercased()) || t.contains(":") || t.hasPrefix("/") || t.hasPrefix("~") {
                try? await Task.sleep(nanoseconds: 400_000_000)
                return MCPOut(text: await read(WindowList.front() ?? f))
            }
        }
        if let f = WindowList.front() { return MCPOut(text: "Opened. Frontmost window now:\n" + (await read(f))) }
        return MCPOut(text: "Opened, but no window showed up yet.")
    }

    static func menu(_ a: [String: Any]) async -> MCPOut {
        let pid: pid_t
        if let name = a["app"] as? String, !name.isEmpty {
            guard let app = running(name) else { return MCPOut(text: "\(name) is not running.", error: true) }
            pid = app.processIdentifier
        } else if let f = NSWorkspace.shared.frontmostApplication, f.processIdentifier != getpid() { pid = f.processIdentifier }
        else if let w = WindowList.front() { pid = w.pid }
        else { return MCPOut(text: "No app.", error: true) }
        let path = a["path"] as? [String] ?? []
        let listOnly = a["list"] as? Bool ?? path.isEmpty
        return await AX.run { menuWalk(pid: pid, path: path, listOnly: listOnly) }
    }

    nonisolated static func menuWalk(pid: pid_t, path: [String], listOnly: Bool) -> MCPOut {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1.5)
        guard let bar = AX.element(app, kAXMenuBarAttribute) else { return MCPOut(text: "That app has no menu bar.", error: true) }
        func title(_ e: AXUIElement) -> String { AX.string(e, kAXTitleAttribute) ?? "" }
        func norm(_ s: String) -> String { s.lowercased().replacingOccurrences(of: "…", with: "").replacingOccurrences(of: "...", with: "").trimmingCharacters(in: .whitespaces) }
        func items(_ e: AXUIElement) -> [AXUIElement] {
            // 菜单栏的一项 → 它的菜单 → 菜单里的项
            let kids = AX.children(e)
            if let m = kids.first(where: { AX.role($0) == "AXMenu" }) { return AX.children(m) }
            return kids
        }
        var here = bar
        var level = AX.children(bar)
        for (i, want) in path.enumerated() {
            guard let hit = level.first(where: { norm(title($0)) == norm(want) }) ?? level.first(where: { norm(title($0)).hasPrefix(norm(want)) }) else {
                return MCPOut(text: "No \"\(want)\". There: " + level.map(title).filter { !$0.isEmpty }.joined(separator: " | "), error: true)
            }
            here = hit
            if i == path.count - 1 && !listOnly {
                if AX.bool(hit, kAXEnabledAttribute) == false { return MCPOut(text: "\"\(want)\" is greyed out.", error: true) }
                if AX.risky(hit) { return MCPOut(text: "Refused: \"\(want)\" looks like delete, pay or send. Ask the user.", error: true) }
                let r = AXUIElementPerformAction(hit, kAXPressAction as CFString)
                return MCPOut(text: r == .success ? "chose \(path.joined(separator: " › "))" : "could not press it (\(r.rawValue))", error: r != .success)
            }
            level = items(hit)
        }
        _ = here
        let names = level.map { e -> String in
            let t = title(e)
            if t.isEmpty { return "" }
            return AX.bool(e, kAXEnabledAttribute) == false ? t + " (greyed)" : t
        }.filter { !$0.isEmpty }
        return MCPOut(text: names.joined(separator: "\n"))
    }
}

// MARK: - `TypeflyGuide --mcp`：stdio ↔ 正在跑的 Typefly Desk

enum MCPBridge {
    static func run() -> Never {
        setvbuf(stdout, nil, _IOLBF, 0)
        while let line = readLine(strippingNewline: true) {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { continue }
            let id = (try? JSONSerialization.jsonObject(with: Data(t.utf8)) as? [String: Any])?["id"]
            if let reply = forward(t, id: id) { print(reply); fflush(stdout) }
        }
        exit(0)
    }

    static func info() -> (url: URL, token: String)? {
        guard let d = try? Data(contentsOf: MCPServer.infoFile), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let u = (o["url"] as? String).flatMap(URL.init(string:)), let t = o["token"] as? String,
              let pid = o["pid"] as? Int, kill(pid_t(pid), 0) == 0 else { return nil }
        return (u, t)
    }

    /// Desk 没在跑：叫它起来（在后台），等它把接口开好
    static func ensureRunning() -> (url: URL, token: String)? {
        if let i = info() { return i }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-g", "-b", "com.tank.Typefly.Guide", "--args", "--background"]
        try? p.run(); p.waitUntilExit()
        for _ in 0..<40 { usleep(250_000); if let i = info() { return i } }
        return nil
    }

    static func errorLine(_ id: Any?, _ msg: String) -> String? {
        guard id != nil else { return nil }
        return MCPRPC_plain.error(id, msg)
    }

    static func forward(_ body: String, id: Any?) -> String? {
        guard let (url, token) = ensureRunning() else {
            return errorLine(id, "Typefly Desk is not answering. Open Typefly Desk and turn on Settings › Connect other AI (MCP).")
        }
        var req = URLRequest(url: url, timeoutInterval: 120)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.httpBody = Data(body.utf8)
        let done = DispatchSemaphore(value: 0)
        var out: String?
        URLSession.shared.dataTask(with: req) { data, resp, err in
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 200, let data { out = String(decoding: data, as: UTF8.self) }
            else if code == 202 { out = nil }
            else { out = errorLine(id, err.map { "Typefly Desk: \($0.localizedDescription)" } ?? "Typefly Desk answered \(code).") }
            done.signal()
        }.resume()
        done.wait()
        return out?.replacingOccurrences(of: "\n", with: " ")
    }
}

/// 转接那一头不在主线程上（没有 AppKit 循环）：自己拼一条错误
enum MCPRPC_plain {
    static func error(_ id: Any?, _ msg: String) -> String {
        let o: [String: Any] = ["jsonrpc": "2.0", "id": id ?? NSNull(), "error": ["code": -32000, "message": msg]]
        return (try? JSONSerialization.data(withJSONObject: o)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
}

/// 同一个控件一直是同一个编号（0.19.25）。以前每读一次就从头编一遍：别的 AI 一次发来几个点击，
/// 中间只要重读过一次，后面几下就会点到别的东西上。现在编号跟着控件走，控件没了编号也作废，不会给别人用。
struct ItemNumbers {
    private struct Key: Hashable {
        let e: AXUIElement
        static func == (a: Key, b: Key) -> Bool { CFEqual(a.e, b.e) }
        func hash(into h: inout Hasher) { h.combine(CFHash(e)) }
    }
    private var of: [Key: Int] = [:], next = 0

    mutating func number(_ items: inout [ScreenItem]) {
        if of.count > 20_000 { of = [:] }
        var used = Set<Int>()
        for i in items.indices {
            if let e = items[i].element {
                let k = Key(e: e)
                if let n = of[k], used.insert(n).inserted { items[i].id = n; continue }
                if of[k] == nil { of[k] = next }
            }
            items[i].id = next
            used.insert(next)
            next += 1
        }
    }
}

// MARK: - 自测：TypeflyGuide --mcp-selftest

@MainActor enum MCPSelfTest {
    /// 亮过的几块（见 LightLog）：假画面，一帧一帧喂
    private static func lights(_ c: (String, Bool) -> Void) {
        let w = 320, h = 240
        func tile(_ i: Int) -> CGRect { CGRect(x: 20 + i % 3 * 60, y: 20 + i / 3 * 60, width: 50, height: 50) }
        var log = LightLog(), t = 0.0
        /// lit：哪几块亮着、多亮（0…1）；thin：翻面时变窄到几成
        func show(_ lit: [Int: Double], for s: Double, bare: Bool = false, thin: [Int: Double] = [:]) {
            for _ in 0..<max(1, Int(s * 60)) {
                var px = [UInt32](repeating: 0xff2b87d1, count: w * h)
                if !bare { for i in 0..<9 {
                    let v = lit[i] ?? 0, f = tile(i), r = f.insetBy(dx: 0, dy: f.height * (1 - (thin[i] ?? 1)) / 2)
                    let k = UInt32(0x25 + v * 218) << 16 | UInt32(0x73 + v * 140) << 8 | UInt32(0xc1 + v * 62) | 0xff000000
                    for y in Int(r.minY)..<Int(r.maxY) { for x in Int(r.minX)..<Int(r.maxX) { px[y * w + x] = k } }
                } }
                px.withUnsafeBytes { log.see($0.baseAddress!, width: w, height: h, stride: w * 4, at: t) }
                t += 1.0 / 60
            }
        }
        func order() -> [[Int]] {
            Dictionary(grouping: log.lights, by: \.turn).sorted { $0.key < $1.key }.map { $0.value.map { l in (0..<9).first { tile($0).contains(CGPoint(x: l.box.midX, y: l.box.midY)) } ?? -1 } }
        }
        show([:], for: 0.5)
        for i in [4, 0, 0, 8] { show([i: 1], for: 0.3); show([:], for: 0.2) }
        c("亮过的几块：顺序对，同一块连亮两次算两次", order() == [[4], [0], [0], [8]])
        c("刚暗下去：还不算完", !log.over(at: t))
        show([:], for: 1)
        c("安静一会儿：亮完了", log.over(at: t))
        log = LightLog(); t = 0
        show([:], for: 0.3)
        // 一块接一块，中间不暗；慢慢亮、慢慢暗
        for i in [2, 5, 7] { for k in 1...6 { show([i: Double(k) / 6], for: 0.02) }; show([i: 1], for: 0.3) }
        c("最后一块还亮着：不算完", !log.over(at: t))
        for k in 1...6 { show([7: 1 - Double(k) / 6], for: 0.02) }
        show([:], for: 1.2)
        c("一块接一块、慢慢亮的：顺序对", order() == [[2], [5], [7]] && log.over(at: t))
        log = LightLog(); t = 0
        show([:], for: 0.3)
        let run = [3, 6, 3, 1, 8]
        for f in 0..<Int((Double(run.count) * 0.3 + 0.4) * 60) {
            // 每 0.3 秒换一块；一块亮 0.12 秒、再用 0.28 秒慢慢暗下去：一直有东西在动
            var now: [Int: Double] = [:]
            for (n, i) in run.enumerated() { let a = Double(f) / 60 - Double(n) * 0.3; if a >= 0, a < 0.4 { now[i] = max(now[i] ?? 0, a < 0.12 ? 1 : 1 - (a - 0.12) / 0.28) } }
            show(now, for: 0.017)
        }
        show([:], for: 1.2)
        c("前一块还没暗完、后一块已经亮了：一块不漏", order() == run.map { [$0] })
        // 慢慢亮、慢慢暗、一块叠着一块，一连 24 块：哪一刻记下来都不能漏
        log = LightLog(); t = 0
        show([:], for: 0.3)
        let long = (0..<24).map { [0, 4, 2, 6, 1, 8, 3, 5, 7][$0 % 9] }
        for f in 0..<Int((Double(long.count) * 0.31 + 0.6) * 60) {
            var now: [Int: Double] = [:]
            for (n, i) in long.enumerated() { let a = Double(f) / 60 - Double(n) * 0.31; if a >= 0, a < 0.55 { now[i] = max(now[i] ?? 0, a < 0.25 ? a / 0.25 : a < 0.3 ? 1 : 1 - (a - 0.3) / 0.25) } }
            show(now, for: 0.017)
        }
        show([:], for: 1.2)
        c("慢慢亮慢慢暗、叠在一起的 24 块：一块不漏", order() == long.map { [$0] })
        log = LightLog(); t = 0
        show([:], for: 0.3, bare: true); show([:], for: 0.4); show([1: 1, 3: 1, 4: 1], for: 1); show([:], for: 1.2)
        c("一起亮的算一次，刚出来的格子不算亮", order() == [[1, 3, 4]] && log.over(at: t))
        // 一下变白、翻一圈（边上露出底色）、停一秒、再翻回来：还是这三块
        log = LightLog(); t = 0
        show([:], for: 0.4)
        let turned = [0, 4, 5]
        for v in [1.0, 0] {
            for k in 0..<18 { show(.init(uniqueKeysWithValues: turned.map { ($0, v) }), for: 0.017, thin: .init(uniqueKeysWithValues: turned.map { ($0, abs(cos(Double(k) / 18 * .pi))) })) }
            show(.init(uniqueKeysWithValues: turned.map { ($0, v) }), for: 1.2)
        }
        c("翻面的格子：一格算一块", order() == [turned] && log.over(at: t))
        // 刚点过的格子，0.35 秒以后真的亮了：算
        t = 0; log = LightLog(own: [(tile(3), -0.1), (tile(7), 0)])
        for k in 0..<21 { show([3: max(0, 0.6 - Double(k) / 10), 7: max(0, 1 - Double(k) / 10)], for: 0.017) }
        for i in [3, 7, 3] { show([i: 1], for: 0.3); show([:], for: 0.2) }
        show([:], for: 1.2)
        c("刚点过的格子接着又亮：一次不漏", order() == [[3], [7], [3]])
        t = 10; log = LightLog(own: [(tile(6), t)])
        show([:], for: 0.05); show([6: 1], for: 0.15); show([:], for: 0.4); show([2: 1], for: 0.3); show([:], for: 1.2)
        c("自己刚点的那一下闪了一下：不算", order() == [[2]])
        // 刚点过两块、还在褪色的时候开始记；接着这两块又都亮了
        t = 0; log = LightLog(own: [(tile(4), -0.1), (tile(2), 0)])
        for k in 0..<12 { show([4: max(0, 0.3 - Double(k) / 30), 2: 1 - Double(k) / 14], for: 0.017) }
        show([4: 0.1, 2: 0.14], for: 0.1); show([:], for: 0.5)
        for i in [4, 2, 6] { show([i: 1], for: 0.3); show([:], for: 0.2) }
        show([:], for: 1.2)
        c("还在褪色的时候开始记：下一次照样一块不漏、不多", order() == [[4], [2], [6]])
        // 不管怎么个亮法：颜色不变，只是多一圈边、长大一圈、缩小一圈、冒出一个图标（一直在跳的数字不算）
        let ways: [(String, (CGRect, Int, Int) -> Bool?)] = [
            ("外面多一圈边", { r, x, y in r.insetBy(dx: -5, dy: -5).contains(CGPoint(x: x, y: y)) && !r.contains(CGPoint(x: x, y: y)) ? true : nil }),
            ("长大一圈", { r, x, y in r.insetBy(dx: -4, dy: -4).contains(CGPoint(x: x, y: y)) ? false : nil }),
            ("缩小一圈", { r, x, y in r.contains(CGPoint(x: x, y: y)) && !r.insetBy(dx: 5, dy: 5).contains(CGPoint(x: x, y: y)) ? nil : r.contains(CGPoint(x: x, y: y)) ? false : nil }),
            ("冒出一个叉", { r, x, y in let a = Double(x) - r.midX, b = Double(y) - r.midY; return r.contains(CGPoint(x: x, y: y)) ? max(abs(a), abs(b)) < 15 && min(abs(a - b), abs(a + b)) < 5 : nil }),
        ]
        for (name, look) in ways {
            log = LightLog(); t = 0
            let want = [4, 1, 1, 8, 3]
            for f in 0..<Int(60 * (0.4 + Double(want.count) * 0.55 + 1.6)) {
                let a = t - 0.4, k = Int(floor(a / 0.55)), on = a >= 0 && k < want.count && a - Double(k) * 0.55 < 0.32 ? want[k] : -1
                var px = [UInt32](repeating: 0xff2b87d1, count: w * h)
                for i in 0..<9 { let r = tile(i), b = r.insetBy(dx: -6, dy: -6)
                    for y in Int(b.minY)..<Int(b.maxY) { for x in Int(b.minX)..<Int(b.maxX) {
                        let ink = i == on ? look(r, x, y) : r.contains(CGPoint(x: x, y: y)) ? false : nil
                        if let ink { px[y * w + x] = ink ? 0xffffffff : 0xff7a2a55 }
                    } } }
                // 右上角的数字：每半秒换一次
                for y in 24..<44 { for x in 250..<264 where (f / 30) % 2 == 0 ? x < 254 || y < 28 : x > 259 || y > 39 { px[y * w + x] = 0xffffffff } }
                px.withUnsafeBytes { log.see($0.baseAddress!, width: w, height: h, stride: w * 4, at: t) }
                t += 1.0 / 60
            }
            c("亮法：\(name)，顺序对", order() == want.map { [$0] } && log.over(at: t))
        }
        c("规则：lights 只配 repeat", ReflexCue(["when": "lights", "do": "repeat"])?.object["do"] as? String == "repeat"
            && ReflexCue(["when": "lights", "do": "click it"]) == nil && ReflexCue(["when": "#ff0000", "do": "repeat"]) == nil)
    }

    /// 编号跟着控件走（见 ItemNumbers）
    private static func numbers(_ c: (String, Bool) -> Void) {
        func item(_ pid: pid_t) -> ScreenItem { var i = ScreenItem(kind: "button", name: "\(pid)", frame: .zero); i.element = AXUIElementCreateApplication(pid); return i }
        var n = ItemNumbers(), a = [item(101), item(102), item(103)]
        n.number(&a)
        var b = [item(104), item(103), ScreenItem(kind: "text (OCR)", name: "x", frame: .zero), item(101)]
        n.number(&b)
        func text(_ s: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat = 11) -> ScreenItem {
            var i = ScreenItem(kind: "text", name: s, frame: CGRect(x: x, y: y, width: w, height: 22))
            i.web = true
            return i
        }
        let said = AX.joined([text("t", 39, 0), text("f", 29, 0), text("i", 39, 0, 0), text("Hi", 0, 0), text("o", 0, 34), text("a", 18, 0), text("n", 11, 34), text("7", 60, 34), text("8", 90, 34), text("Long name", 101, 34, 80)])
        c("一个字一项的网页：同一行拼回一句，隔开的不拼", said.map(\.name) == ["Long name", "Hi afit", "on", "7", "8"])
        c("编号：第一次从 0 往下排", a.map(\.id) == [0, 1, 2])
        c("编号：重读以后还是原来的号，新来的用新号，没了的号不给别人", b.map(\.id) == [3, 2, 4, 0])
    }

    static func run() async -> Bool {
        var fails = 0
        func c(_ name: String, _ ok: Bool) { print((ok ? "ok   " : "FAIL ") + name); if !ok { fails += 1 } }
        let s = MCPServer.shared
        s.start(test: true)
        c("开了一个本机端口", s.port != 0)
        func post(_ body: String, token: String? = nil, origin: String? = nil) async -> (Int, [String: Any]?) {
            var r = URLRequest(url: URL(string: s.url)!)
            r.httpMethod = "POST"
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if let t = token ?? Optional(s.token), !t.isEmpty { r.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization") }
            if let origin { r.setValue(origin, forHTTPHeaderField: "Origin") }
            r.httpBody = Data(body.utf8)
            guard let (d, resp) = try? await URLSession.shared.data(for: r) else { return (0, nil) }
            return ((resp as? HTTPURLResponse)?.statusCode ?? 0, try? JSONSerialization.jsonObject(with: d) as? [String: Any])
        }
        let initBody = #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}"#
        c("没带令牌：拒绝（401）", await post(initBody, token: "").0 == 401)
        c("令牌不对：拒绝（401）", await post(initBody, token: "wrong").0 == 401)
        c("网页发来的（带 Origin）：拒绝（403）", await post(initBody, origin: "https://example.com").0 == 403)
        let (code, ini) = await post(initBody)
        let info = (ini?["result"] as? [String: Any])?["serverInfo"] as? [String: Any]
        c("initialize：名字 typefly-desk", code == 200 && info?["name"] as? String == "typefly-desk")
        c("通知不回（202）", await post(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#).0 == 202)
        let tools = ((await post(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#).1?["result"] as? [String: Any])?["tools"] as? [[String: Any]]) ?? []
        let names = Set(tools.compactMap { $0["name"] as? String })
        c("工具清单齐：读、点、填、选、开关、按键、打字、滚、开、菜单、截图、等", names == ["react", "list_windows", "read_window", "click", "set_text", "choose", "toggle", "press_key", "type_text", "scroll", "open", "menu", "screenshot", "wait"])
        let err = await post(#"{"jsonrpc":"2.0","id":3,"method":"nope"}"#).1?["error"] as? [String: Any]
        c("不认识的方法：报 -32601", err?["code"] as? Int == -32601)
        let batch = await post(#"[{"jsonrpc":"2.0","id":4,"method":"ping"},{"jsonrpc":"2.0","method":"notifications/x"}]"#)
        c("一批里的通知不回，ping 回", batch.0 == 200)
        lights(c)
        numbers(c)
        func tool(_ name: String, _ args: String) async -> (String, Bool) {
            let r = await post(#"{"jsonrpc":"2.0","id":9,"method":"tools/call","params":{"name":"\#(name)","arguments":\#(args)}}"#).1?["result"] as? [String: Any]
            return (((r?["content"] as? [[String: Any]])?.first?["text"] as? String) ?? "", r?["isError"] as? Bool ?? true)
        }
        // Use real permission behavior over RPC; hosted runners normally have no
        // Accessibility grant. Do not substitute a grant or touch the permission store.
        let sample = MCPTools.windowListText([(42, "Fixture App", "Fixture Window", true)])
        c("窗口列表格式：编号、应用、标题、前台标记", !sample.error && sample.text == "window_id 42: Fixture App — \"Fixture Window\" (frontmost app)")
        let empty = MCPTools.windowListText([])
        c("没有窗口时返回明确的空结果", !empty.error && empty.text == "No app windows are open.")
        let trusted = AXIsProcessTrusted()
        let (lw, lwErr) = await tool("list_windows", "{}")
        if !trusted {
            let (rw, rwErr) = await tool("read_window", #"{"window_id":42}"#)
            let (click, clickErr) = await tool("click", "{}")
            c("系统未授权时，RPC 拒绝列出、读取或点击窗口",
              lwErr && rwErr && clickErr && [lw, rw, click].allSatisfy { $0.hasPrefix("Typefly Desk has no Accessibility permission.") })
            print("NATIVE AX: not exercised (no macOS Accessibility grant)")
        } else {
            let hasWindows = lw.hasPrefix("window_id ")
            c("有权限时，列窗口返回窗口列表或明确的空结果", !lwErr && (hasWindows || lw == empty.text))
            if hasWindows, let first = lw.split(separator: "\n").first,
               let idText = first.split(separator: " ").dropFirst().first,
               let id = Int(idText.dropLast()) {
                let t1 = Date()
                let (rw, rwErr) = await tool("read_window", #"{"window_id":\#(id)}"#)
                let ms = Int(Date().timeIntervalSince(t1) * 1000)
                c("read_window 读到单子（\(ms) 毫秒，不到 1.5 秒）", !rwErr && rw.hasPrefix("window_id \(id)") && ms < 1500)
                c("未知控件编号：报错", await tool("click", #"{"window_id":\#(id),"id":99999}"#).1)
            } else if hasWindows {
                c("返回了可解析的窗口编号", false)
            } else {
                print("NATIVE AX read: not exercised (no visible app windows)")
            }
            c("没给编号的点按：报错", await tool("click", "{}").1)
            c("不存在的窗口：报错", await tool("read_window", #"{"window_id":1}"#).1)
            c("找不到的 App：报错", await tool("read_window", #"{"app":"NoSuchAppXYZ"}"#).1)
        }
        c("任意快捷键能按（cmd+b、ctrl+option+a、f5）", KeyPress.parse("cmd+b", anyKey: true) != nil && KeyPress.parse("ctrl+option+a", anyKey: true) != nil && KeyPress.parse("f5", anyKey: true) != nil)
        c("清倒废纸篓 ⌘⇧⌫ 不按", KeyPress.parse("cmd+shift+delete", anyKey: true) == nil)
        c("小飞自己的按键规矩不变（cmd+b 不按）", Asked.full || KeyPress.parse("cmd+b") == nil)
        c("App 认英文名：Finder", MCPTools.running("finder") != nil)
        s.stop()
        print(fails == 0 ? "MCP selftest: all ok" : "MCP selftest: \(fails) failed")
        return fails == 0
    }
}
