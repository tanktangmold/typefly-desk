import AppKit
import ApplicationServices

// MARK: - 读整页（read_page；和 Windows 0.6.6 的 Uia.PageTextAsync、Uia.Tidy 一样）
//
// 向导正在帮的那个窗口里全部的字，滚到下面看不见的也算：不滚、不截图，一次读完。
// 网页：浏览器里的网页（AXWebArea），整块要它的字（和读屏软件一样：AXTextMarkerRangeForUIElement + AXStringForTextMarkerRange，
// 一次就回来）。Chrome 给的整块字段落之间不换行（「批发价 ¥89」「3 档温度」连成「批发价 ¥893 档温度」）：那就一块块读，
// 按在页面上的位置分行。要不出来再按顺序把里面的字连起来。别的 App：把窗口里所有的字、名字按顺序连起来。
// 只读，不点、不改；只读任务窗口。密码框不读

enum PageText {
    /// 测试用：当成读到了这些字（不去读辅助功能）
    static var readForTest: ((TaskWindow) -> String)?

    /// 读来的字收拾一下（和 Windows 的 Tidy 一样）：每行的空白并成一个空格，去掉空行、一个字的行、重复的行，最多 max 个字（多了加「…」）。
    /// Mac 多的：带数字的行（价格、销量、评分、尺码）只去掉紧挨着的重复，几件商品价格一样也都留着
    /// keepRepeats：扩展读来的字（document.body.innerText，没有辅助功能那种同一个东西读两遍的重复）：只去掉紧挨着的重复行，
    /// 别的重复都留着（名单里同名的人、表格里一样的状态、价格都是不同行的数据），一个字的格子（男、A、3）也留着（和 Windows 0.7.x 一样）
    static func tidy(_ text: String, max: Int, keepRepeats: Bool = false) -> String {
        var seen = Set<String>()
        var lines: [String] = []
        var count = 0
        var last = ""
        let plain = text.replacingOccurrences(of: "\r", with: "\n").replacingOccurrences(of: "\u{FFFC}", with: "\n")
            .replacingOccurrences(of: "\u{2028}", with: "\n").replacingOccurrences(of: "\u{2029}", with: "\n")
        for raw in plain.components(separatedBy: "\n") {
            let line = raw.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            guard line.count >= (keepRepeats ? 1 : 2), line != last else { continue }
            if !keepRepeats && !line.contains(where: { $0.isNumber }) && !seen.insert(line).inserted { continue }
            last = line
            if count + line.count + 1 > max {
                lines.append("…")
                break
            }
            lines.append(line)
            count += line.count + 1
        }
        return lines.joined(separator: "\n")
    }

    /// 一块块读网页时，两块字之间放什么（按页面的结构，不按位置：Chrome 给滚出去看不见的字的位置不准）：
    /// 不在同一块（标题、一段、一格卡片、表格的一行）里：换行；同一块里、挨着的（同一个上级，像「¥」「39」「.00」）：什么都不放；
    /// 同一块里、隔着一层（一段里的链接、并排的链接、一行里的几格）：一个空格（交界处本来有空白就不放）
    static func joiner(sameBlock: Bool, sameParent: Bool, before: Character?, next: Character?) -> String {
        guard sameBlock else { return "\n" }
        if sameParent || before?.isWhitespace == true || next?.isWhitespace == true { return "" }
        return " "
    }
}

extension AX {
    /// 任务窗口里全部的字（最多 max 个字，还没收拾）。读不到是 ""
    static func pageText(of task: TaskWindow, max: Int) -> String {
        if let f = PageText.readForTest { return f(task) }
        guard let win = window(task) else { return "" }
        let webs = webAreas(in: win)
        // 1. 网页：整块要字（最长的那块；浏览器里一般只有一块）
        var best = "", bestWeb: AXUIElement?
        for w in webs {
            if let s = markerText(w), s.count > best.count { best = s; bestWeb = w }
        }
        if best.trimmingCharacters(in: .whitespacesAndNewlines).count >= 40 {
            // Chrome 系（Chrome、Edge、Brave、ego、Electron 的 App）给的整块字，段落之间不换行（「¥39.00」「月销 100+ 件」连在一起）：
            // 一块块读、按页面的结构分行（读不完的，后面接整块字里剩下的）。Safari 给的整块字本来就分好行了
            if let w = bestWeb, attr(w, "ChromeAXNodeId") != nil { return leafText(w, whole: best, max: max) }
            return String(best.prefix(max))
        }
        // 2. 按顺序连起来：最大的那块网页里的，没有网页就是整个窗口里的
        let root = webs.max { area($0) < area($1) } ?? win
        let walked = treeText(root, max: max)
        return walked.count >= best.count ? walked : best
    }

    /// 窗口里的网页（AXWebArea，最多 8 块）：只在外框里找，不往网页里面找
    static func webAreas(in win: AXUIElement) -> [AXUIElement] {
        var found: [AXUIElement] = []
        var queue = [win], seen = 0
        while !queue.isEmpty && seen < 600 && found.count < 8 {
            let e = queue.removeFirst()
            seen += 1
            let r = role(e)
            if r == "AXWebArea" { found.append(e); continue }
            if notWeb.contains(r) { continue }
            queue += children(e)
        }
        return found
    }
    private static let notWeb: Set<String> = ["AXToolbar", "AXTabGroup", "AXButton", "AXMenuButton", "AXPopUpButton", "AXTextField",
                                              "AXComboBox", "AXStaticText", "AXImage", "AXCheckBox", "AXRadioButton", "AXMenuBar", "AXMenu",
                                              "AXScrollBar", "AXTable", "AXOutline", "AXList"]

    /// 整块网页的字（读屏软件用的那个办法）：Chrome 系、Safari 都认；不认的是 nil
    static func markerText(_ web: AXUIElement) -> String? {
        AXUIElementSetMessagingTimeout(web, 5)
        var range: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(web, "AXTextMarkerRangeForUIElement" as CFString, web, &range) == .success,
              let range else { return nil }
        var text: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(web, "AXStringForTextMarkerRange" as CFString, range, &text) == .success else { return nil }
        return text as? String
    }

    private static func area(_ e: AXUIElement) -> CGFloat { frame(e).map { $0.width * $0.height } ?? 0 }

    /// 网页里一块块的字（AXStaticText、框里的字）按顺序连起来，按页面的结构分行（PageText.joiner）：标题、一段、一格卡片、
    /// 表格的一行……各自一行；链接、表格里的一格跟着它所在的那一块。表格只走一行行（Chrome 的表格下面还挂着一列列、表头，走了会重复）。
    /// 最多看 maxNodes 项、seconds 秒、读到 max 个字为止；没读完的：后面接 whole（整块要来的字）里还没读到的那些。
    /// 读出来的字太少（不到整块字的一半，网页的结构还没准备好）：还用整块的。密码框不读
    static func leafText(_ root: AXUIElement, whole: String, max: Int, maxNodes: Int = 30_000, seconds: Double = 3) -> String {
        let names = [kAXRoleAttribute, kAXSubroleAttribute, kAXValueAttribute, kAXChildrenAttribute] as CFArray
        var out = "", total = 0, visited = 0, complete = true
        var lastBlock = -1, lastParent = -1
        var lineBreak = false   // 中间隔着一个换行（<br>）
        // 读到的字在 whole 里到哪了（往后找）：没读完时从这里接着
        let all = whole as NSString
        var cursor = 0
        let start = Date()
        // (这一项, 它在哪一块里, 它的上级)
        var stack: [(e: AXUIElement, block: Int, parent: Int)] = [(root, 0, 0)]
        while let (e, block, parent) = stack.popLast() {
            if visited >= maxNodes || total >= max || (visited % 100 == 99 && Date().timeIntervalSince(start) > seconds) {
                complete = false
                break
            }
            visited += 1
            let me = visited
            AXUIElementSetMessagingTimeout(e, 1)
            var values: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(e, names, AXCopyMultipleAttributeOptions(rawValue: 0), &values) == .success,
                  let list = values as? [AnyObject], list.count == 4 else { continue }
            let r = list[0] as? String ?? "", sr = list[1] as? String ?? ""
            if r == "AXStaticText", let s = list[2] as? String, s.contains("\n"), !s.contains(where: { !$0.isWhitespace }) { lineBreak = true }
            if leafRoles.contains(r), sr != "AXSecureTextField", let s = list[2] as? String, s.contains(where: { !$0.isWhitespace }) {
                if !out.isEmpty {
                    out += lineBreak ? "\n" : PageText.joiner(sameBlock: block == lastBlock, sameParent: parent == lastParent, before: out.last, next: s.first)
                }
                lineBreak = false
                out += s
                total += s.count + 1
                lastBlock = block
                lastParent = parent
                let window = min(all.length - cursor, 3000 + (s as NSString).length)
                if window > 0 {
                    let found = all.range(of: s, options: .literal, range: NSRange(location: cursor, length: window))
                    if found.location != NSNotFound { cursor = found.location + found.length }
                }
            }
            if r == "AXStaticText" { continue }
            guard let kids = list[3] as? [AnyObject] else { continue }
            // 链接、表格里的一格：跟着上面那一块；别的（一段、标题、卡片、表格的一行……）自己是一块
            let inner = inlineRoles.contains(r) ? block : me
            for k in kids.reversed() where CFGetTypeID(k) == AXUIElementGetTypeID() {
                let c = k as! AXUIElement
                if r == "AXTable" || r == "AXGrid", role(c) != "AXRow" { continue }
                stack.append((c, inner, me))
            }
        }
        let solid = { (t: String) in t.reduce(0) { $1.isWhitespace ? $0 : $0 + 1 } }
        if complete && solid(out) * 2 < solid(whole) { return String(whole.prefix(max)) }
        if !complete, total < max, cursor < all.length { out += "\n" + all.substring(from: cursor) }
        return String(out.prefix(max))
    }
    private static let leafRoles: Set<String> = ["AXStaticText", "AXTextField", "AXTextArea", "AXComboBox"]
    private static let inlineRoles: Set<String> = ["AXLink", "AXCell"]

    /// 按顺序（从上到下、从里到外）把字连起来：字的内容、标题、说明，一项一行。最多看 maxNodes 项、读到 max 个字为止；
    /// 菜单、滚动条不读，密码框不读（只读名字，不读里面的字）
    static func treeText(_ root: AXUIElement, max: Int, maxNodes: Int = 8000) -> String {
        let names = [kAXRoleAttribute, kAXSubroleAttribute, kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
                     kAXChildrenAttribute] as CFArray
        var out: [String] = []
        var total = 0, visited = 0
        var stack = [root]
        while let e = stack.popLast(), visited < maxNodes, total < max {
            visited += 1
            AXUIElementSetMessagingTimeout(e, 1.5)
            var values: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(e, names, AXCopyMultipleAttributeOptions(rawValue: 0), &values) == .success,
                  let list = values as? [AnyObject], list.count == 6 else { continue }
            let r = list[0] as? String ?? ""
            let sr = list[1] as? String ?? ""
            if ["AXMenuBar", "AXMenu", "AXScrollBar"].contains(r) { continue }
            let secret = sr == "AXSecureTextField" || r == "AXSecureTextField"
            for i in (secret ? 3 : 2)...4 {
                guard let s = list[i] as? String else { continue }
                let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                if t.isEmpty { continue }
                out.append(t)
                total += t.count + 1
            }
            if let kids = list[5] as? [AnyObject] {
                // 倒着放进去：先拿出来的是第一个（保持从上到下的顺序）
                for k in kids.reversed() where CFGetTypeID(k) == AXUIElementGetTypeID() { stack.append(k as! AXUIElement) }
            }
        }
        return out.joined(separator: "\n")
    }
}
