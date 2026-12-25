import AppKit
import ApplicationServices

// MARK: - 屏幕上的东西（给 AI 的那张单子）
//
// 和 Windows 版的 Uia.ReadAsync 一样：任务窗口里看得见的按钮、开关、下拉菜单、输入框、链接、行、格子和字，用辅助功能读出来，
// 每一项有编号、种类、名字、位置和状态（开/关、值、选中、展开、不能点）。输入框没有自己的名字时，带上旁边的说明字；
// 在表格里的再带上它那一行、那一列的名字。AI 回 target_id 就是这一项：向导按这一项做，不靠认字、不靠猜位置。
// 辅助功能读不到东西的地方（画出来的、图片里的字），补上认出来的字（text (OCR)）。

struct ScreenItem {
    var id = 0
    var kind: String          // button, text box, checkbox, switch, radio button, pop-up menu, link, tab, row, cell, text, text (OCR)…
    var name: String
    var frame: CGRect         // 屏幕坐标（点，左上角原点）
    var state = ""
    var label = ""            // 框旁边的说明字（框自己没有名字、或者名字不一样时）
    var row = ""              // 表格里：这一行最左边的字
    var column = ""           // 表格里：这一列最上面的字（表头）
    var web = false
    var element: AXUIElement?
    var role = ""
    var axIdentifier = ""    // optional stable AX identity captured with this observation
    /// 试验（--ext）：扩展读到的网页里的东西，按它在网页里的编号做（没有辅助功能元素）
    var webRef: WebRef?

    /// 能点、能改的（不是一段字）
    var isControl: Bool { kind != "text" && kind != "text (OCR)" }
    /// 能往里填字、选值的框
    var isInput: Bool { ScreenItem.inputKinds.contains(kind) }
    static let inputKinds: Set<String> = ["text box", "text area", "search field", "combo box", "number box", "date field", "time field",
                                          "password box", "pop-up menu", "slider", "stepper"]
    var center: CGPoint { CGPoint(x: frame.midX, y: frame.midY) }

    /// 在全局坐标里（AppKit：左下角原点）
    var appKitFrame: NSRect { NSRect(x: frame.minX, y: WindowList.mainHeight - frame.maxY, width: frame.width, height: frame.height) }
}

extension AX {
    /// 窗口标题栏上的按钮：不给 AI（关窗口、最小化这些不在任务里）
    private static let chromeSubroles: Set<String> = ["AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton"]

    /// 这个元素给 AI 时叫什么种类；nil：不是能点能改的东西（容器、一段字另算）
    static func itemKind(role r: String, subrole sr: String, web: Bool, actions: () -> [String]) -> String? {
        switch r {
        case kAXButtonRole: return chromeSubroles.contains(sr) ? nil : "button"
        case kAXCheckBoxRole: return sr == "AXSwitch" ? "switch" : sr == "AXToggle" ? "toggle button" : "checkbox"
        case "AXSwitch": return "switch"
        case kAXRadioButtonRole: return sr == "AXTabButton" ? "tab" : "radio button"
        case kAXPopUpButtonRole: return "pop-up menu"
        case kAXMenuButtonRole: return "menu button"
        case kAXComboBoxRole: return "combo box"
        case kAXTextFieldRole:
            if sr == kAXSecureTextFieldSubrole { return "password box" }
            return sr == "AXSearchField" ? "search field" : "text box"
        case "AXSearchField": return "search field"
        case kAXTextAreaRole: return "text area"
        case kAXIncrementorRole: return web ? "number box" : "stepper"
        case kAXSliderRole: return "slider"
        case "AXLink": return "link"
        case kAXMenuItemRole: return "menu item"
        case kAXDisclosureTriangleRole: return "disclosure triangle"
        case "AXDateField", "AXDateTimeArea": return "date field"
        case "AXTimeField": return "time field"
        case kAXColorWellRole: return "color well"
        case kAXRowRole: return web ? nil : "row"
        case kAXCellRole: return web && actions().contains(kAXPressAction) ? "cell" : nil
        case kAXImageRole: return actions().contains(kAXPressAction) ? "image button" : nil
        case kAXGroupRole, "AXGenericElement", kAXListRole, "AXHeading":
            // 网页里自己做的按钮（div 加了点击）：能按的才算
            return actions().contains(kAXPressAction) ? "item" : nil
        default: return nil
        }
    }

    /// 里面的东西不用再往下看了（按钮、框里面的字就是它的名字）
    private static let leafKinds: Set<String> = ["button", "checkbox", "switch", "toggle button", "radio button", "tab", "pop-up menu",
                                                 "menu button", "text box", "text area", "search field", "password box", "number box",
                                                 "stepper", "slider", "link", "menu item", "date field", "time field", "color well",
                                                 "image button", "disclosure triangle"]

    /// 状态：开 / 关、选中、展开、值、不能点、光标在里面
    static func itemState(_ e: AXUIElement, kind: String) -> String {
        var parts: [String] = []
        if ["checkbox", "switch", "toggle button", "radio button"].contains(kind), let v = number(e, kAXValueAttribute) {
            parts.append(v == 1 ? "on" : v == 0 ? "off" : "mixed")
        }
        if bool(e, kAXSelectedAttribute) == true { parts.append("selected") }
        if ["pop-up menu", "combo box", "menu button", "disclosure triangle", "row", "item"].contains(kind), let ex = bool(e, kAXExpandedAttribute) {
            parts.append(ex ? "expanded" : "collapsed")
        }
        if kind != "password box", inputKinds(kind) {
            var v = kind == "slider" ? SystemBar.percent(e) ?? value(e) : value(e)
            if v.isEmpty, kind == "pop-up menu" { v = string(e, kAXTitleAttribute) ?? "" }
            let t = v.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            parts.append("value: \"" + (t.count > 40 ? String(t.prefix(40)) + "…" : t) + "\"")
            // 日期、时间框：告诉 AI 用什么写法填；只读的框：点它弹出来再选
            if kind == "date field" || kind == "time field", let f = dateFormatHint(e) { parts.append("type it as " + f) }
            if ["text box", "search field", "combo box", "text area"].contains(kind), isReadOnlyField(e) {
                parts.append("read-only (click it to open its picker)")
            }
        }
        if bool(e, kAXEnabledAttribute) == false { parts.append("disabled") }
        if ScreenItem.inputKinds.contains(kind), bool(e, kAXFocusedAttribute) == true { parts.append("focused") }
        return parts.joined(separator: ", ")
    }

    private static func inputKinds(_ kind: String) -> Bool { ScreenItem.inputKinds.contains(kind) }

    /// 名字：标题、说明；输入框再加提示字；按钮、链接、格子没有标题时用里面的字。太长的截短
    static func itemName(_ e: AXUIElement, kind: String) -> String {
        var n = name(e)
        if n.isEmpty, ScreenItem.inputKinds.contains(kind) { n = string(e, kAXPlaceholderValueAttribute) ?? "" }
        if n.isEmpty, kind == "slide object" { n = value(e) }
        if n.isEmpty, kind == "cell" || kind == "item" || kind == "image button" || kind == "row" || kind == "slide object" {
            n = textsBelow(e, limit: 4).joined(separator: " ")
        }
        return clean(n)
    }

    /// 一段字：去掉换行和多余的空格，最多 80 字
    static func clean(_ s: String) -> String {
        let t = s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            .replacingOccurrences(of: "\u{200E}", with: "").replacingOccurrences(of: "\u{200F}", with: "")
        return t.count > 80 ? String(t.prefix(80)) + "…" : t
    }

    /// 里面的字（最多 limit 段，往下看两层）
    static func textsBelow(_ e: AXUIElement, limit: Int) -> [String] {
        var out: [String] = []
        var queue = children(e).prefix(12).map { ($0, 0) }
        while !queue.isEmpty && out.count < limit {
            let (x, depth) = queue.removeFirst()
            if role(x) == kAXStaticTextRole, let v = string(x, kAXValueAttribute)?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty {
                out.append(v)
                continue
            }
            if depth < 2 { queue += children(x).prefix(12).map { ($0, depth + 1) } }
        }
        return out
    }

    static func collect(in w: AXUIElement, frame: CGRect) -> [ScreenItem] { labelled(collectItems(in: w, windowFrame: frame, budget: 0.8).items) }

    /// 任务窗口里看得见的东西（窗口里、没被滚出去的）：控件和字。最多看 4000 项、1.5 秒；超过 350 项先去掉没名字的
    static func readItems(in task: TaskWindow, includeKeynoteObjects: Bool = false) -> [ScreenItem] {
        guard let w = FilePanel.layer(task)?.root ?? window(task), let wf = frame(w) else { return [] }
        AXUIElementSetMessagingTimeout(w, 1.0)
        let keynote = includeKeynoteObjects && isKeynote(task)
        var items = collectItems(in: w, windowFrame: wf, keynote: keynote)
        // 网页刚打开时第一次问，网页那一块常常还是空的：等一下再读一次
        // 还是空的：Chrome 系、Electron 的网页要叫一声才把辅助功能打开（只叫任务窗口那个 App）
        if items.webEmpty {
            usleep(400_000)
            items = collectItems(in: w, windowFrame: wf, keynote: keynote)
            if items.webEmpty && wakeWebTree(pid: task.pid) {
                usleep(800_000)
                items = collectItems(in: w, windowFrame: wf, keynote: keynote)
            }
        }
        return number(labelled(items.items))
    }

    /// 网页把一句话拆成一个字一项（逐字上色、做动画用）：同一行里紧挨着的单个字拼回一项，读得懂，也不占地方。
    /// 隔得开的（键盘上的键、格子里的数字）不拼
    static func joined(_ items: [ScreenItem]) -> [ScreenItem] {
        let one: (ScreenItem) -> Bool = { $0.kind == "text" && $0.web && $0.name.count <= 2 && $0.state.isEmpty }
        var ones = items.filter(one)
        ones.sort { a, b in abs(a.frame.minY - b.frame.minY) > 2 ? a.frame.minY < b.frame.minY
            : a.frame.minX != b.frame.minX ? a.frame.minX < b.frame.minX : a.frame.width < b.frame.width }
        var out: [ScreenItem] = [], end = CGRect.null
        for it in ones {
            let gap = it.frame.minX - end.maxX, tall = it.frame.height
            if var last = out.last, abs(it.frame.minY - end.minY) <= 2, abs(tall - end.height) <= 2, gap >= -2, gap <= tall * 0.45 {
                // 中间空出一截就是空格；中文、日文的字本来就挨着
                last.name += (gap > tall * 0.12 ? " " : "") + it.name
                last.frame = last.frame.union(it.frame)
                out[out.count - 1] = last
            } else { out.append(it) }
            end = it.frame
        }
        return items.filter { !one($0) } + out.filter { $0.frame.width >= 2 }
    }

    /// One bounded, non-deduplicated read for a precise Keynote action. If reading the
    /// document was incomplete, don't infer that an object is the only matching object.
    static func keynoteVisibleTargets(in task: TaskWindow) -> [ScreenItem]? {
        guard isKeynote(task), let w = window(task), windowID(w) == task.id, let wf = frame(w) else { return nil }
        let snapshot = collectItems(in: w, windowFrame: wf, budget: 0.8, keynote: true, keepDuplicates: true)
        return snapshot.truncated ? nil : snapshot.items
    }

    /// 试验（--ext）：浏览器窗口里网页外面的那一条（标签页、地址栏、按钮）：不往网页里面读（网页里的叫扩展读）
    static func browserBarItems(in task: TaskWindow) -> [ScreenItem] {
        guard let w = window(task), let wf = frame(w) else { return [] }
        AXUIElementSetMessagingTimeout(w, 1.0)
        return collectItems(in: w, windowFrame: wf, skipWeb: true).items
    }

    /// Freefall 本地直指：读不完整（大型列表、网页没加载、层数或时间用完）就不判定“唯一”，交回原来的看屏流程。
    static func directPoint(goal: String, in task: TaskWindow) -> ScreenItem? {
        guard let window = window(task), let wf = frame(window) else { return nil }
        AXUIElementSetMessagingTimeout(window, 0.3)
        let result = collectItems(in: window, windowFrame: wf, budget: 0.30)
        guard !result.webEmpty, !result.truncated,
              let item = FreefallGrounding.directItem(goal: goal, items: result.items),
              FreefallGrounding.isCurrent(item, in: task) else { return nil }
        return item
    }

    private static func collectItems(in w: AXUIElement, windowFrame wf: CGRect, skipWeb: Bool = false,
                                     budget: TimeInterval = 1.5, keynote: Bool = false,
                                     keepDuplicates: Bool = false) -> (items: [ScreenItem], webEmpty: Bool, truncated: Bool) {
        var out: [ScreenItem] = []
        var queue: [(AXUIElement, Int, Bool, CGRect)] = [(w, 0, false, wf)]
        var seen = 0
        var webAreas = 0
        var webItems = 0
        let deadline = Date().addingTimeInterval(budget)
        var clippedDepth = false
        // 按下标取队头，不在大型网页上反复搬动后面所有元素。
        while seen < queue.count && seen < 4000 && Date() < deadline {
            let (x, depth, parentWeb, clip) = queue[seen]
            seen += 1
            let r = role(x)
            let sr = subrole(x)
            if r == kAXScrollBarRole || r == kAXValueIndicatorRole || r == kAXSplitterRole || r == kAXGrowAreaRole { continue }
            if skipWeb && r == "AXWebArea" { continue }
            let web = parentWeb || r == "AXWebArea"
            if r == "AXWebArea" { webAreas += 1 }
            let f = frame(x)
            // 整块都在看得见的地方外面（网页滚出去的部分）：里面的也看不见，不往里读（大网页快很多）。
            // 没有大小的一层（包着弹出来的东西的空壳）照样往里读
            if depth > 2, let f, f.width >= 1, f.height >= 1, !f.intersects(clip) { continue }
            // 滚动区、网页：里面的东西只算露出来的那一块
            var inner = clip
            if let f, r == kAXScrollAreaRole || r == "AXWebArea" || keynote && r == "AXLayoutArea" { inner = clip.intersection(f) }
            let visible = f.map { $0.width >= 2 && $0.height >= 2 && clip.contains(CGPoint(x: $0.midX, y: $0.midY)) } ?? false
            let kind = keynote && !web && r == KeynotePrecision.canvasObject
                ? "slide object" : itemKind(role: r, subrole: sr, web: web, actions: { actions(x) })
            if let kind {
                // 网页里自己做的按钮：太大的一块（半个窗口）是整个区域，不算
                let huge = f.map { $0.width * $0.height > wf.width * wf.height / 4 } ?? false
                if visible, let f, !(kind == "item" && huge) {
                    let name = itemName(x, kind: kind)
                    if !((kind == "item" || kind == "slide object") && name.isEmpty) {
                        let identifier = keynote ? string(x, KeynotePrecision.identifierAttribute) ?? "" : ""
                        out.append(ScreenItem(kind: kind, name: name, frame: f, state: itemState(x, kind: kind),
                                              web: web, element: x, role: r, axIdentifier: identifier))
                        if web { webItems += 1 }
                    }
                }
                if leafKinds.contains(kind) { continue }
            } else if r == kAXStaticTextRole {
                if visible, let f, let v = string(x, kAXValueAttribute), !clean(v).isEmpty {
                    out.append(ScreenItem(kind: "text", name: clean(v), frame: f, web: web, element: x, role: r))
                    if web { webItems += 1 }
                }
                // 连字（fi、fl）里后一个字的宽度是 0，报的高低也不准：放在刚读到的前一个字后面，拼回那个词里（见 joined）
                else if web, let f, f.width < 2, let last = out.last, last.kind == "text", last.name.count <= 2, abs(last.frame.maxX - f.minX) <= 1.5,
                        let v = string(x, kAXValueAttribute), !clean(v).isEmpty, clean(v).count <= 2 {
                    out.append(ScreenItem(kind: "text", name: clean(v),
                                          frame: CGRect(x: f.minX, y: last.frame.minY, width: 0, height: last.frame.height),
                                          web: web, element: x, role: r))
                }
                continue
            }
            if !inner.isEmpty {
                if depth < 40 { queue += children(x).map { ($0, depth + 1, web, inner) } }
                else { clippedDepth = true }
            }
        }
        return (keepDuplicates ? out : joined(dedup(out)), webAreas > 0 && webItems == 0, clippedDepth || seen < queue.count)
    }

    /// 同一个东西读出两遍（格子和它里面的字、按钮和它的字）：留下能点的那个
    private static func dedup(_ items: [ScreenItem]) -> [ScreenItem] {
        var kept: [ScreenItem] = []
        for it in items.sorted(by: { ($0.isControl ? 1 : 0, $0.frame.width * $0.frame.height) > ($1.isControl ? 1 : 0, $1.frame.width * $1.frame.height) }) {
            let p = plain(it.name)
            let dup = kept.contains { k in
                if k.frame == it.frame && (p.isEmpty || plain(k.name) == p) { return true }
                // 一段字就是旁边那个控件的名字、在它里面：不另外列
                return !it.isControl && !p.isEmpty && k.isControl && k.frame.insetBy(dx: -2, dy: -2).contains(it.center)
                    && (plain(k.name).contains(p) || plain(k.label).contains(p) || plain(k.state).contains(p))
            }
            if !dup { kept.append(it) }
        }
        return kept
    }

    /// 输入框旁边的说明字（nearLabels），表格里的行名、列名
    static func labelled(_ items: [ScreenItem]) -> [ScreenItem] {
        var items = items
        let texts = items.filter { !$0.isControl && !$0.name.isEmpty && $0.name.count <= 40 }
        let boxes = items.indices.filter { items[$0].isInput }
        let near = nearLabels(boxes: boxes.map { (items[$0].frame, items[$0].web) }, texts: texts.map { ($0.name, $0.frame, $0.web) })
        // 最近的那段说明字（和框自己的名字一样就不再写一遍）
        for (k, i) in boxes.enumerated() {
            if let l = near[k].first, plain(l) != plain(items[i].name) { items[i].label = l }
        }
        for i in items.indices where items[i].isInput || items[i].kind == "cell" {
            let g = gridLabels(of: items[i], among: items, texts: texts)
            items[i].row = g.row
            items[i].column = g.column
        }
        return items
    }

    /// 表格里：这一行最左边的字（行名）、这一列的表头（这一列上面最上面那段短字）。和 Windows 版的 GridLabels 差不多；
    /// 只给在表格里的（同一行还有别的框、格子）：表单里一行一个框的，上面的字是它的说明，已经在 label 里了
    static func gridLabels(of it: ScreenItem, among items: [ScreenItem], texts: [ScreenItem]) -> (row: String, column: String) {
        let b = it.frame
        let tol = max(4, b.height / 3)
        let peers = items.contains { o in
            (o.isInput || o.kind == "cell") && o.frame != b && abs(o.frame.midY - b.midY) <= tol && o.web == it.web
        }
        guard peers else { return ("", "") }
        let row = texts.filter { $0.web == it.web && $0.frame.maxX <= b.minX + 4 && $0.frame.minY <= b.midY && $0.frame.maxY >= b.midY && b.minX - $0.frame.maxX < 1400 }
            .min { $0.frame.minX < $1.frame.minX }
        // 表头：在这一列的正上方（字的中间落在这一格的左右之间），不比这一列宽太多（不是标题、说明那种长长一行）
        let column = texts.filter {
            $0.web == it.web && $0.frame.maxY <= b.minY + 4 && b.minY - $0.frame.maxY < 900
                && $0.frame.midX >= b.minX - 4 && $0.frame.midX <= b.maxX + 4 && $0.frame.width <= max(b.width * 1.5, 80)
        }.min { $0.frame.minY < $1.frame.minY }
        guard let row, let column else { return ("", "") }
        return (row.name, column.name)
    }

    /// 从上到下（同一行的按左右）编号；超过 350 项先去掉没名字的
    static func number(_ items: [ScreenItem]) -> [ScreenItem] {
        var list = items.sorted {
            let a = (($0.frame.midY) / 8).rounded(), b = (($1.frame.midY) / 8).rounded()
            return a != b ? a < b : $0.frame.minX < $1.frame.minX
        }
        if list.count > 350 { list = list.filter { !$0.name.isEmpty || $0.isInput } }
        if list.count > 350 { list = Array(list.prefix(350)) }
        for i in list.indices { list[i].id = i }
        return list
    }

    /// 认出来的字里，辅助功能没读到的（画出来的、图片里的）：补进单子，再重新编号。frameOf：字在屏幕上的位置（左上角原点）
    static func withOCR(_ items: [ScreenItem], texts: [FoundText], frameOf: (FoundText) -> CGRect) -> [ScreenItem] {
        guard !items.isEmpty else {
            return number(texts.map { ScreenItem(kind: "text (OCR)", name: clean($0.text), frame: frameOf($0)) })
        }
        var out = items
        for t in texts {
            let f = frameOf(t)
            let c = CGPoint(x: f.midX, y: f.midY)
            if items.contains(where: { $0.frame.insetBy(dx: -3, dy: -3).contains(c) }) { continue }
            out.append(ScreenItem(kind: "text (OCR)", name: clean(t.text), frame: f))
        }
        return number(out)
    }

    /// 一眼看到的样子（每一项的种类、名字、状态、位置）：动手前后一样，就是什么都没变
    static func signature(_ items: [ScreenItem]) -> String {
        items.map { "\($0.kind)|\($0.name)|\($0.state)|\(Int($0.frame.minX / 4)),\(Int($0.frame.minY / 4)),\(Int($0.frame.width / 4)),\(Int($0.frame.height / 4))" }
            .joined(separator: "\n")
    }

    /// 动手前再看一眼：AI 选的那一项还在原来的地方、还是那个东西（种类、名字对得上）。对不上就是页面变了
    static func stillThere(_ it: ScreenItem) -> Bool {
        guard let e = it.element, let f = frame(e) else { return it.element == nil }
        guard role(e) == it.role else { return false }
        if !f.contains(it.center) || abs(f.midX - it.frame.midX) > min(8,it.frame.width/4) || abs(f.midY - it.frame.midY) > min(8,it.frame.height/4) { return false }
        // 右上角的图标、弹出来的开关：名字里带着状态（「Wi-Fi，3 格」），会变，位置对就行
        if it.isControl && !it.name.isEmpty && !it.isInput && it.kind != barKind {
            let now = plain(itemName(e, kind: it.kind))
            // 字藏起来了（名字空了，或者只剩一个点）：还是它。换成别的字的不算（「取消」变成「删除」）
            if !now.allSatisfy({ ".·•…".contains($0) }) && now != plain(it.name) { return false }
        }
        return true
    }
}
