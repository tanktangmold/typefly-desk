import AppKit
import ApplicationServices
import Carbon.HIToolbox

// MARK: - 按键这一步

/// AI 说「按一个键」：只认这几个（回车、Tab、Esc、方向键、翻页、空格、退格，⌘S ⌘Z ⌘A ⌘F；打开文件的窗口里「前往文件夹」⌘⇧G）。
/// ⌘Q ⌘W ⌘⌫ ⌘↩ 这类关窗口、退出、删东西、发出去的组合一律不按
enum KeyPress {
    struct Spec: Equatable {
        let code: CGKeyCode
        let flags: CGEventFlags
        let name: String          // 写进 history 的名字：Return、Shift+Tab、Cmd+S
    }

    private static let plainKeys: [String: (CGKeyCode, String)] = [
        "return": (CGKeyCode(kVK_Return), "Return"), "enter": (CGKeyCode(kVK_Return), "Return"), "↩": (CGKeyCode(kVK_Return), "Return"),
        "tab": (CGKeyCode(kVK_Tab), "Tab"), "⇥": (CGKeyCode(kVK_Tab), "Tab"),
        "escape": (CGKeyCode(kVK_Escape), "Escape"), "esc": (CGKeyCode(kVK_Escape), "Escape"),
        "up": (CGKeyCode(kVK_UpArrow), "Up"), "uparrow": (CGKeyCode(kVK_UpArrow), "Up"), "↑": (CGKeyCode(kVK_UpArrow), "Up"),
        "down": (CGKeyCode(kVK_DownArrow), "Down"), "downarrow": (CGKeyCode(kVK_DownArrow), "Down"), "↓": (CGKeyCode(kVK_DownArrow), "Down"),
        "left": (CGKeyCode(kVK_LeftArrow), "Left"), "leftarrow": (CGKeyCode(kVK_LeftArrow), "Left"), "←": (CGKeyCode(kVK_LeftArrow), "Left"),
        "right": (CGKeyCode(kVK_RightArrow), "Right"), "rightarrow": (CGKeyCode(kVK_RightArrow), "Right"), "→": (CGKeyCode(kVK_RightArrow), "Right"),
        "home": (CGKeyCode(kVK_Home), "Home"), "end": (CGKeyCode(kVK_End), "End"),
        "pageup": (CGKeyCode(kVK_PageUp), "PageUp"), "pgup": (CGKeyCode(kVK_PageUp), "PageUp"),
        "pagedown": (CGKeyCode(kVK_PageDown), "PageDown"), "pgdn": (CGKeyCode(kVK_PageDown), "PageDown"),
        "space": (CGKeyCode(kVK_Space), "Space"), "spacebar": (CGKeyCode(kVK_Space), "Space"),
        "delete": (CGKeyCode(kVK_Delete), "Delete"), "backspace": (CGKeyCode(kVK_Delete), "Delete"), "⌫": (CGKeyCode(kVK_Delete), "Delete"),
    ]
    /// 带 ⌘ 的只认这四个：保存、撤销、全选、查找（Windows 的 Ctrl+S 这类也当成 ⌘）
    private static let commandKeys: [String: (CGKeyCode, String)] = [
        "s": (CGKeyCode(kVK_ANSI_S), "Cmd+S"), "z": (CGKeyCode(kVK_ANSI_Z), "Cmd+Z"),
        "a": (CGKeyCode(kVK_ANSI_A), "Cmd+A"), "f": (CGKeyCode(kVK_ANSI_F), "Cmd+F"),
    ]

    /// 拆开 "Shift+Tab"、"Cmd+S"、"⌘S"、"Enter"；不认识的、不让按的是 nil
    static func parse(_ raw: String, anyKey: Bool = false) -> Spec? {
        var t = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        t = t.replacingOccurrences(of: "⌘", with: "cmd+").replacingOccurrences(of: "⇧", with: "shift+")
            .replacingOccurrences(of: "⌃", with: "ctrl+").replacingOccurrences(of: "⌥", with: "option+")
        t = t.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "-", with: "+")
        var parts = t.split(separator: "+").map(String.init).filter { !$0.isEmpty }
        guard let last = parts.popLast() else { return nil }
        var cmd = false, shift = false, other = false
        for m in parts {
            switch m {
            case "cmd", "command", "meta", "ctrl", "control": cmd = true
            case "shift": shift = true
            default: other = true          // option、alt 这类：不按
            }
        }
        if Asked.full || anyKey, let s = freeKey(last, cmd: cmd, shift: shift, option: parts.contains { ["option", "opt", "alt"].contains($0) }, odd: parts) { return s }
        if other { return nil }
        if cmd {
            // ⌘⇧G：打开文件的窗口里「前往文件夹」（上传文件时输完整路径用；只是换个地方看，不改、不发什么）
            if shift && last == "g" { return Spec(code: CGKeyCode(kVK_ANSI_G), flags: [.maskCommand, .maskShift], name: "Cmd+Shift+G") }
            guard !shift, let (code, name) = commandKeys[last] else { return nil }
            return Spec(code: code, flags: .maskCommand, name: name)
        }
        guard let (code, name) = plainKeys[last] else { return nil }
        if shift {
            // Shift 只配 Tab（往回一格）和方向键（选字）
            guard ["Tab", "Up", "Down", "Left", "Right"].contains(name) else { return nil }
            return Spec(code: code, flags: .maskShift, name: "Shift+" + name)
        }
        return Spec(code: code, flags: [], name: name)
    }

    private static let letters: [String: Int] = [
        "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "e": kVK_ANSI_E, "f": kVK_ANSI_F, "g": kVK_ANSI_G, "h": kVK_ANSI_H,
        "i": kVK_ANSI_I, "j": kVK_ANSI_J, "k": kVK_ANSI_K, "l": kVK_ANSI_L, "m": kVK_ANSI_M, "n": kVK_ANSI_N, "o": kVK_ANSI_O, "p": kVK_ANSI_P,
        "q": kVK_ANSI_Q, "r": kVK_ANSI_R, "s": kVK_ANSI_S, "t": kVK_ANSI_T, "u": kVK_ANSI_U, "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X,
        "y": kVK_ANSI_Y, "z": kVK_ANSI_Z, "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3, "4": kVK_ANSI_4, "5": kVK_ANSI_5,
        "6": kVK_ANSI_6, "7": kVK_ANSI_7, "8": kVK_ANSI_8, "9": kVK_ANSI_9, "[": kVK_ANSI_LeftBracket, "]": kVK_ANSI_RightBracket,
        ",": kVK_ANSI_Comma, ".": kVK_ANSI_Period, "/": kVK_ANSI_Slash, "=": kVK_ANSI_Equal,
        "f1": kVK_F1, "f2": kVK_F2, "f3": kVK_F3, "f4": kVK_F4, "f5": kVK_F5, "f6": kVK_F6, "f7": kVK_F7, "f8": kVK_F8, "f9": kVK_F9,
        "f10": kVK_F10, "f11": kVK_F11, "f12": kVK_F12,
    ]
    /// 「帮我做」全部放开时：什么组合都按（⌃ 在 Mac 上就是 ⌃）。只有清倒废纸篓 ⌘⇧⌫ 不按
    private static func freeKey(_ last: String, cmd: Bool, shift: Bool, option: Bool, odd parts: [String]) -> Spec? {
        let known = ["cmd", "command", "meta", "ctrl", "control", "shift", "option", "opt", "alt"]
        guard parts.allSatisfy(known.contains) else { return nil }
        let control = parts.contains("ctrl") || parts.contains("control"), command = parts.contains { ["cmd", "command", "meta"].contains($0) }
        let code: CGKeyCode, name: String
        if let (c, n) = plainKeys[last] { code = c; name = n } else if let c = letters[last] { code = CGKeyCode(c); name = last.uppercased() } else { return nil }
        // 光一个字母不是快捷键：打字用 type
        if parts.isEmpty && plainKeys[last] == nil && !last.hasPrefix("f") { return nil }
        if command && shift && name == "Delete" { return nil }
        var f: CGEventFlags = [], label = ""
        if control { f.insert(.maskControl); label += "Ctrl+" }
        if option { f.insert(.maskAlternate); label += "Option+" }
        if command { f.insert(.maskCommand); label += "Cmd+" }
        if shift { f.insert(.maskShift); label += "Shift+" }
        return Spec(code: code, flags: f, name: label + name)
    }

    /// 给你看的写法：回车、Tab、Esc、↑、⌘S
    static func display(_ raw: String) -> String {
        guard let s = parse(raw) else { return raw }
        switch s.name {
        case "Return": return String(localized: "回车")
        case "Escape": return "Esc"
        case "Up": return "↑"
        case "Down": return "↓"
        case "Left": return "←"
        case "Right": return "→"
        case "Space": return String(localized: "空格")
        case "Delete": return "⌫"
        default:
            return s.name.replacingOccurrences(of: "Cmd+", with: "⌘").replacingOccurrences(of: "Shift+", with: "⇧")
        }
    }

    /// 聊天、消息 App：回车就是发送
    private static let chatApps = ["微信", "WeChat", "LINE", "Slack", "Messages", "信息", "Telegram", "Discord", "WhatsApp", "QQ", "钉钉",
                                   "DingTalk", "飞书", "Lark", "Feishu", "Teams", "Messenger", "Signal", "Skype", "Chatwork", "Zoom", "企业微信",
                                   "Mail", "邮件", "Outlook", "Spark"]
    private static let messageWords = ["消息", "訊息", "留言", "评论", "評論", "回复", "回覆", "聊天", "私信", "发消息",
                                       "メッセージ", "コメント", "返信", "チャット", "message", "comment", "reply", "chat", "write a", "send a"]

    /// 这个回车会不会把东西发出去：聊天 App 里、写消息的框（多行的框、名字像「消息」「回复」的框）里按回车就是发送
    /// saidNo：AI 看着画面说不会发的，只有一行的框（多半是搜索）就信它，不看名字
    static func returnSends(app: String, item: ScreenItem?, saidNo: Bool = false) -> Bool {
        if chatApps.contains(where: { app.localizedCaseInsensitiveContains($0) }) { return true }
        guard let item else { return false }
        if item.kind == "text area" { return true }
        if saidNo { return false }
        let words = (item.name + " " + item.label).lowercased()
        return messageWords.contains { words.contains($0.lowercased()) }
    }
}

// MARK: - 常用后台的说明（和 Windows 版的 AppNotes 同一份）

/// 进到哪个网站就告诉 AI 那个网站的门道。只按窗口标题认，不记你去过哪里。写的是大概的样子：网站会改版，AI 以屏幕上看到的为准
enum AppNotes {
    private static let notes: [([String], String)] = [
        (["AutoCAD","Fusion 360","LibreCAD"], "CAD: distinguish model space from paper space. Confirm units, view and selection. Prefer exact numeric input in native fields. Never infer scale or coordinates from pixels; verify dimensions."),
        (["Final Cut","Premiere Pro","DaVinci Resolve","CapCut","剪映"], "Timeline: distinguish source viewer from timeline. Identify track, lock state, clip, timecode and frame rate. Use a native time field rather than guessing pixels. Check the resulting cut and do not overwrite originals."),
        (["Figma","Canva","Inkscape","Illustrator","Photoshop"], "Design: distinguish artboard from layer list. Confirm selected layer, lock state and zoom. Use exact transform fields. Never assume the canvas center selects the intended object."),
        (["Word","PowerPoint","Keynote"], "For new deliverables prefer save_file with the requested format. In an existing document verify document, slide and selected object before editing. Never assume a click succeeded."),
        (["メルカリ", "Mercari", "mercari"],
         "Mercari Shops product edit pages are one long form: 商品名, 商品の説明 (long text: change only the part asked, with find), 販売価格, and 在庫 / 数量 further down. Changes are kept only after the save button at the bottom (usually 更新する): scroll down to it."),
        (["Shopify"],
         "Shopify admin: after an edit, a bar at the top shows 保存 / Save and 破棄 / Discard: click Save, never Discard. Inventory quantities are in the product's Inventory section or the Inventory page (quantity boxes in the table)."),
        (["楽天", "Rakuten"],
         "Rakuten RMS: item and inventory pages are long forms; the save button is usually at the bottom (更新する, 変更する or 登録する); 在庫 is set in the inventory (在庫設定) part of the item."),
        (["Seller Central", "セラーセントラル", "卖家平台"],
         "Amazon Seller Central: on 在庫管理 / Manage inventory, price and quantity can be edited in the product's row; then that row's 保存 / Save (or すべて保存 / Save all)."),
        (["Google カレンダー", "Google Calendar", "Google 日历", "Google 日曆"],
         "Google Calendar: to move an event, open it, click the pencil (編集 / Edit event), change the date and time boxes (they accept typing), then 保存 / Save; no dragging needed."),
        (["Excel", "スプレッドシート", "Google Sheets", "Google 表格", "Numbers"],
         "Spreadsheet: click the cell (find it by the row label on the left and the column header on top), type the value, then press Return; verify the cell value and saved state; do not assume autosave."),
    ]

    // Hints only: they cannot authorize an action or change a window boundary.
    static func context(_ name: String, items: [ScreenItem]) -> String? {
        var hints = [String]()
        if let note = forWindow(name) { hints.append(note) }
        let bound = items.filter { $0.element != nil || $0.webRef != nil }
        let labels = bound.filter { $0.isControl && !$0.name.isEmpty }.map(\.name)
        if labels.count < 3 {
            hints.append("Few actionable controls are exposed. OCR labels do not identify objects. Use visible menus or exact numeric fields. If a canvas, board or timeline cannot be grounded, ask for the target; do not guess a position.")
        } else if Set(labels).count < labels.count {
            hints.append("Controls share labels. Disambiguate by row, column, state and current ID. Re-read after scrolling or a view change.")
        }
        if bound.contains(where: { $0.state.contains("selected") }) {
            hints.append("Check selection before opening or editing. A single selection is not a request to open.")
        }
        return hints.isEmpty ? nil : hints.joined(separator: " ")
    }

    static func forWindow(_ title: String) -> String? {
        guard !title.isEmpty else { return nil }
        return notes.first { $0.0.contains { title.contains($0) } }?.1
    }
}

// MARK: - 辅助功能：按键、按名字认单子里的一项、叫醒网页的辅助功能

extension AX {
    /// 按一个键：只送给任务窗口那个 App（光标不动）。在后台时，那个 App 当前的窗口得是任务窗口才送（不然键会跑到它别的窗口里）。
    /// target：要按给它的那一项（不在焦点上的先把焦点放过去；已经在焦点上的不再碰：网页里刚点出来的框，再设一次焦点会被收起来）
    /// anyKey：别的 AI 通过 MCP 按的（它自己决定按什么，和截图式的电脑控制一样什么组合都能按，只有清倒废纸篓不按）
    static func press(key raw: String, on target: AXUIElement?, in task: TaskWindow, front: Bool, anyKey: Bool = false) -> String {
        guard let spec = KeyPress.parse(raw, anyKey: anyKey) else { return "unknown key" }
        let app = AXUIElementCreateApplication(task.pid)
        AXUIElementSetMessagingTimeout(app, 1.0)
        if !front, let fw = element(app, kAXFocusedWindowAttribute), !isTask(fw, task), !isTaskSheet(fw, task) {
            return "another window of that app has the focus"
        }
        // 系统的打开、存储面板只在它的窗口在最前面时收键（0.9.15 实测：在后面时 ⌘⇧G、/、回车、Esc 送给谁都不收）
        if !front && FilePanel.focusInPanel(task.pid) { return FilePanel.behind }
        if let e = target, bool(e, kAXFocusedAttribute) != true || strayed(e), settable(e, kAXFocusedAttribute) {
            AXUIElementSetMessagingTimeout(e, 1.0)
            _ = AXUIElementSetAttributeValue(e, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            usleep(150_000)
        }
        postKey(spec.code, flags: spec.flags, to: task.pid)
        return "pressed"
    }

    /// 贴在任务窗口上的表单（网页上点上传弹出来的「打开」面板这类）：算任务窗口的一部分，键可以送（送给谁见 FilePanel）。
    /// 表单上还可以再贴一层（打开面板上 ⌘⇧G 出来的「前往文件夹」）：一层层往上找到任务窗口
    static func isTaskSheet(_ w: AXUIElement, _ task: TaskWindow) -> Bool {
        var e: AXUIElement? = w
        for _ in 0..<4 {
            guard let x = e, role(x) == "AXSheet", let parent = element(x, kAXParentAttribute) else { return false }
            if isTask(parent, task) { return true }
            e = parent
        }
        return false
    }

    /// 一个字一个字打进那个框（只送给那个 App，光标不动）：直接写值不认的框（日期框、只认打字的网页框）用。
    /// 先把焦点放进去、全选（盖掉原来的）。日期框只打数字（年四位、月日两位，按 AI 给的顺序），一段满了它自己跳到下一段
    static func typeInto(_ field: AXUIElement, _ text: String, pid: pid_t) {
        _ = focus(field)
        let isDate = ["AXDateField", "AXDateTimeArea", "AXTimeField"].contains(role(field))
        var typed = text
        if isDate {
            let parts = text.split(whereSeparator: { !$0.isNumber }).map(String.init)
            typed = parts.map { $0.count >= 3 ? $0 : String(repeating: "0", count: 2 - min(2, $0.count)) + $0 }.joined()
        } else {
            postKey(CGKeyCode(kVK_ANSI_A), flags: .maskCommand, to: pid)
            usleep(60_000)
        }
        // 日期框一格满了自己跳下一格，要慢一点
        typeString(typed, to: pid, gap: isDate ? 25_000 : 6_000)
    }

    private static let digitKeys: [Character: Int] = ["0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3, "4": kVK_ANSI_4,
                                                      "5": kVK_ANSI_5, "6": kVK_ANSI_6, "7": kVK_ANSI_7, "8": kVK_ANSI_8, "9": kVK_ANSI_9]

    /// 打字：每个字一次按下、松开，带着这个字（数字用数字键，别的字用字本身）
    static func typeString(_ s: String, to app: pid_t, gap: UInt32 = 6_000) {
        let pid = FilePanel.keyTarget(app)      // 焦点在系统的打开、存储面板里：打给替它画面板的服务
        for ch in s {
            let utf16 = Array(String(ch).utf16)
            let code = CGKeyCode(digitKeys[ch] ?? 0)
            for down in [true, false] {
                guard let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else { continue }
                e.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: utf16)
                e.setIntegerValueField(.eventSourceUserData, value: AutoClick.marker)
                e.postToPid(pid)
                usleep(gap)
            }
        }
    }

    /// 单子里的这一项是不是 AI 说的那个框：名字、旁边的说明字对得上；「行 / 列」（蓝色马克杯 / 价格）要行名、列名都对得上
    static func itemMatches(_ it: ScreenItem, _ want: String) -> Bool {
        let parts = want.components(separatedBy: " / ").map { plain($0) }.filter { !$0.isEmpty }
        guard !parts.isEmpty else { return false }
        func has(_ have: String, _ p: String) -> Bool { let h = plain(have); return !h.isEmpty && (h == p || h.contains(p) || p.contains(h)) }
        if parts.count >= 2 {
            let r = parts[0], c = parts[parts.count - 1]
            if has(it.row, r) && has(it.column, c) { return true }
            // 行名写在框的说明里、列名是表头（或者反过来）
            return (has(it.label, r) || has(it.name, r) || has(it.row, r)) && (has(it.column, c) || has(it.label, c) || has(it.name, c))
        }
        let p = parts[0]
        return has(it.name, p) || has(it.label, p) || has(it.column, p)
    }

    /// 已经叫醒过的 App（每个只叫一次）
    nonisolated(unsafe) private static var woken: Set<pid_t> = []

    /// 网页那一块读不到东西：叫那个 App 把网页的辅助功能打开。Electron、新版 Chromium 认 AXManualAccessibility；
    /// 不认的 Chrome 系浏览器（Chrome、Edge、Brave、ego……）才设 AXEnhancedUserInterface（它会让窗口动画变慢，只在需要时设）。
    /// 只设在任务窗口那个 App 上
    static func wakeWebTree(pid: pid_t) -> Bool {
        guard !woken.contains(pid) else { return false }
        woken.insert(pid)
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1)
        if AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue) == .success {
            guideLog.notice("web tree: AXManualAccessibility on")
            return true
        }
        guard isChromium(pid) else { return false }
        let ok = AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue) == .success
        guideLog.notice("web tree: AXEnhancedUserInterface \(ok ? "on" : "refused", privacy: .public)")
        return ok
    }

    /// Chrome 系的浏览器：App 里带着 Chromium 的框架
    static func isChromium(_ pid: pid_t) -> Bool {
        guard let url = NSRunningApplication(processIdentifier: pid)?.bundleURL else { return false }
        let frameworks = url.appendingPathComponent("Contents/Frameworks")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: frameworks.path)) ?? []
        return names.contains { $0.hasSuffix("Framework.framework") && !$0.hasPrefix("Electron") }
    }
}

// MARK: - 发给 AI 的单子

extension GuideBrain {
    /// 屏幕坐标（点，左上角原点）→ 发给 AI 的截图上的像素（左上角原点）
    static func pixelRect(_ r: CGRect, shot: GuideShot) -> CGRect {
        let f = shot.screenFrame
        let top = WindowList.mainHeight - f.maxY
        let sx = shot.aiSize.width / max(1, f.width), sy = shot.aiSize.height / max(1, f.height)
        return CGRect(x: (r.minX - f.minX) * sx, y: (r.minY - top) * sy, width: r.width * sx, height: r.height * sy)
    }

    /// 一项一行：id: 种类 "名字" [左, 上, 宽, 高] 状态 label: "…" row: "…" column: "…"
    static func itemLine(_ it: ScreenItem, shot: GuideShot) -> String {
        let r = pixelRect(it.frame, shot: shot)
        func q(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "'") + "\"" }
        var line = "\(it.id): \(it.kind) \(q(it.name)) [\(Int(r.minX)), \(Int(r.minY)), \(Int(r.width)), \(Int(r.height))]"
        if !it.state.isEmpty { line += " " + it.state }
        if !it.label.isEmpty { line += " label: " + q(it.label) }
        if !it.row.isEmpty { line += " row: " + q(it.row) }
        if !it.column.isEmpty { line += " column: " + q(it.column) }
        return line
    }

    /// 发给 AI 的单子：只要截图里的（在前面截整块屏幕时，任务窗口外面的只有认出来的字）
    static func itemsInShot(_ items: [ScreenItem], shot: GuideShot) -> [ScreenItem] {
        let f = shot.screenFrame
        let area = CGRect(x: f.minX, y: WindowList.mainHeight - f.maxY, width: f.width, height: f.height)
        return items.filter { area.contains($0.center) }
    }
}

// MARK: - 日期、时间框（网页的 date / time / datetime-local 框）：不认直接写值，一格一格（年、月、日、时、分）按「加一」「减一」调

extension AX {
    static let dateRoles: Set<String> = ["AXDateField", "AXDateTimeArea", "AXTimeField"]

    static func isDateField(_ e: AXUIElement) -> Bool { dateRoles.contains(role(e)) }

    enum DatePart: String { case year, month, day, hour, minute, second, meridiem }

    /// 框里的一格一格（按显示的顺序；同一种只要第一个）。认不出是哪一格的不要
    static func dateParts(_ field: AXUIElement) -> [(part: DatePart, element: AXUIElement)] {
        var out: [(part: DatePart, element: AXUIElement)] = []
        func walk(_ e: AXUIElement, _ depth: Int) {
            for k in children(e).prefix(40) {
                if role(k) == kAXIncrementorRole {
                    if let p = datePart(k), !out.contains(where: { $0.part == p }) { out.append((p, k)) }
                } else if depth < 4 {
                    walk(k, depth + 1)
                }
            }
        }
        walk(field, 0)
        return out
    }

    private static func datePart(_ e: AXUIElement) -> DatePart? {
        let n = ((string(e, kAXTitleAttribute) ?? "") + " " + (string(e, kAXDescriptionAttribute) ?? "")).lowercased()
        if n.contains("year") || n.contains("年") { return .year }
        if n.contains("month") || n.contains("月") { return .month }
        if n.contains("hour") || n.contains("时") || n.contains("時") { return .hour }
        if n.contains("minute") || n.contains("分") { return .minute }
        if n.contains("second") || n.contains("秒") { return .second }
        if n.contains("day") || n.contains("日") { return .day }
        if n.contains("am") || n.contains("pm") || n.contains("meridiem") || n.contains("午") { return .meridiem }
        return nil
    }

    /// 一格现在的数（空的是 0）；上午 / 下午那一格：0 上午，1 下午
    private static func partValue(_ e: AXUIElement, _ p: DatePart) -> Int {
        let v = attr(e, kAXValueAttribute)
        if p == .meridiem {
            if let n = v as? NSNumber { return n.intValue == 0 ? 0 : 1 }
            let s = (v as? String ?? "").lowercased()
            return s.contains("p") || s.contains("下午") || s.contains("午後") ? 1 : 0
        }
        if let n = v as? NSNumber { return n.intValue }
        if let s = v as? String { return Int(s.filter(\.isNumber)) ?? 0 }
        return 0
    }

    /// 日期框里现在是什么（「2027-02-01」「15:00」「2027-02-01 15:00」）；空的给 ""；不是日期框、认不出格子给 nil
    static func dateValue(_ field: AXUIElement) -> String? {
        let parts = dateParts(field)
        guard !parts.isEmpty else { return nil }
        var v: [DatePart: Int] = [:]
        for (p, e) in parts { v[p] = partValue(e, p) }
        let numbers = parts.filter { $0.part != .meridiem }.map { v[$0.part] ?? 0 }
        if numbers.allSatisfy({ $0 == 0 }) { return "" }
        func two(_ n: Int?) -> String { (n ?? 0) == 0 ? "--" : String(format: "%02d", n ?? 0) }
        var out: [String] = []
        if v[.year] != nil || v[.month] != nil || v[.day] != nil {
            var d: [String] = []
            if let y = v[.year] { d.append(y == 0 ? "----" : String(format: "%04d", y)) }
            if v[.month] != nil { d.append(two(v[.month])) }
            if v[.day] != nil { d.append(two(v[.day])) }
            out.append(d.joined(separator: "-"))
        }
        if var h = v[.hour] {
            if let m = v[.meridiem] { h = h % 12 + (m == 1 ? 12 : 0) }
            var t = [String(format: "%02d", h), String(format: "%02d", v[.minute] ?? 0)]
            if let s = v[.second] { t.append(String(format: "%02d", s)) }
            out.append(t.joined(separator: ":"))
        }
        return out.joined(separator: " ")
    }

    /// 给 AI 的写法：「YYYY-MM-DD」「HH:MM」「YYYY-MM-DD HH:MM」
    static func dateFormatHint(_ field: AXUIElement) -> String? {
        let parts = Set(dateParts(field).map(\.part))
        guard !parts.isEmpty else { return nil }
        var out: [String] = []
        if parts.contains(.year) && parts.contains(.month) && parts.contains(.day) { out.append("YYYY-MM-DD") }
        else if parts.contains(.year) && parts.contains(.month) { out.append("YYYY-MM") }
        if parts.contains(.hour) { out.append(parts.contains(.second) ? "HH:MM:SS" : "HH:MM") }
        return out.isEmpty ? nil : out.joined(separator: " ")
    }

    /// text 里要的年、月、日、时、分（按框有的格子）；看不懂给 nil。
    /// 2027-02-01、2027/2/1、2027年2月1日、15:00、下午3点、3:00 PM、2027-02-01 15:30 都行
    static func dateTarget(_ text: String, parts: [DatePart]) -> [DatePart: Int]? {
        let groups = text.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        let lower = text.lowercased()
        let pm = ["下午", "晚上", "傍晚", "午後", "pm", "p.m."].contains { lower.contains($0) }
        let am = ["上午", "早上", "凌晨", "午前", "am", "a.m."].contains { lower.contains($0) }
        let has = Set(parts)
        var want: [DatePart: Int] = [:]
        var rest = groups[...]
        if has.contains(.year) || has.contains(.month) || has.contains(.day) {
            guard groups.count >= (has.contains(.day) ? 3 : 2) || (!has.contains(.year) && groups.count >= 2) else { return nil }
            if has.contains(.year) {
                let date = Array(groups.prefix(3))
                if let y = date.first, y >= 1000 {
                    want[.year] = y
                    want[.month] = date.count > 1 ? date[1] : nil
                    if has.contains(.day) { want[.day] = date.count > 2 ? date[2] : nil }
                    rest = groups.dropFirst(has.contains(.day) ? 3 : 2)
                } else if date.count == 3, date[2] >= 1000 {
                    // 月/日/年 或 日/月/年：第一个大于 12 的是日
                    want[.year] = date[2]
                    if date[0] > 12 { want[.day] = date[0]; want[.month] = date[1] } else { want[.month] = date[0]; want[.day] = date[1] }
                    rest = groups.dropFirst(3)
                } else {
                    return nil
                }
            } else {
                want[.month] = groups[0]
                if has.contains(.day) { want[.day] = groups[1] }
                rest = groups.dropFirst(2)
            }
        }
        if has.contains(.hour), let h0 = rest.first {
            var h = h0
            if pm && h < 12 { h += 12 }
            if am && h == 12 { h = 0 }
            let r = Array(rest)
            want[.minute] = r.count > 1 ? r[1] : 0
            if has.contains(.second) { want[.second] = r.count > 2 ? r[2] : 0 }
            if has.contains(.meridiem) {
                want[.meridiem] = h >= 12 ? 1 : 0
                want[.hour] = h % 12 == 0 ? 12 : h % 12
            } else {
                want[.hour] = h
            }
        }
        if let m = want[.month], !(1...12).contains(m) { return nil }
        if let d = want[.day], !(1...31).contains(d) { return nil }
        if let h = want[.hour], !(0...23).contains(h) { return nil }
        if let m = want[.minute], !(0...59).contains(m) { return nil }
        if let s = want[.second], !(0...59).contains(s) { return nil }
        if let y = want[.year], !(1000...9999).contains(y) { return nil }
        return want.isEmpty ? nil : want
    }

    /// 日期框里现在是不是 text 说的日期、时间（一格一格比）；不是日期框、看不懂 text 给 nil
    static func dateIs(_ field: AXUIElement, _ text: String) -> Bool? {
        guard isDateField(field) else { return nil }
        let parts = dateParts(field)
        guard !parts.isEmpty, let want = dateTarget(text, parts: parts.map(\.part)) else { return nil }
        return parts.allSatisfy { p in want[p.part].map { $0 == partValue(p.element, p.part) } ?? true }
    }

    /// 把日期框调成 text 里的日期、时间：一格一格按「加一」「减一」，每按一下读回来（网页的日期框不认直接写值；窗口在后面也行）
    static func setDate(_ field: AXUIElement, _ text: String) -> Bool {
        let parts = dateParts(field)
        guard !parts.isEmpty, let want = dateTarget(text, parts: parts.map(\.part)) else { return false }
        for (p, e) in parts {
            guard let t = want[p] else { continue }
            if !stepPart(e, p, to: t) { return false }
        }
        return true
    }

    /// 一格调到 t：空的先「加一」（年变成今年，别的变成最小的那个），再朝 t 一步步按；按了不动就算调不了
    private static func stepPart(_ e: AXUIElement, _ p: DatePart, to t: Int) -> Bool {
        AXUIElementSetMessagingTimeout(e, 1.0)
        func act(_ up: Bool) -> Bool {
            AXUIElementPerformAction(e, (up ? kAXIncrementAction : kAXDecrementAction) as CFString) == .success
        }
        func changed(from v: Int) -> Int {
            for _ in 0..<4 {
                let n = partValue(e, p)
                if n != v { return n }
                usleep(30_000)
            }
            return v
        }
        var v = partValue(e, p)
        if p == .meridiem {
            for _ in 0..<3 where v != t {
                guard act(true) else { return false }
                v = changed(from: v)
            }
            return v == t
        }
        // 「时、分、秒」空着也是 0：先按一下「加一」再按「减一」，变成真的 0（不是空的）
        if v == 0 {
            guard act(true) else { return false }
            v = changed(from: 0)
            if v == 0 { return false }
        }
        for _ in 0..<600 {
            if v == t { return true }
            guard act(t > v) else { return false }
            let n = changed(from: v)
            if n == v { return false }
            v = n
        }
        return v == t
    }

    /// 只读的框：值改不了、能按（网页里点一下弹出日历、列表来选的那种框）
    static func isReadOnlyField(_ e: AXUIElement) -> Bool {
        let r = role(e)
        guard [kAXTextFieldRole, kAXComboBoxRole, "AXSearchField", kAXTextAreaRole].contains(r) else { return false }
        return !settable(e, kAXValueAttribute) && actions(e).contains(kAXPressAction)
    }
}
