import AppKit

// MARK: - 「改这个」「在这里输入」（0.12.0）：你说话时指的是哪里
//
// 你开口那一刻记下三样：鼠标停在什么东西上、选中了哪段字、光标在哪个框里。话里有「这个」「这里」「选中的」时才告诉 AI。
// 密码框里的字不读。

struct Pointed {
    var mouse = NSPoint.zero
    var under = ""              // 鼠标下面的东西：角色和名字
    var value = ""
    var selected = ""
    var field = ""              // 光标在的框
    var window: TaskWindow?     // 鼠标下面的窗口

    /// 测试用：当成鼠标停在这里（全局坐标）
    nonisolated(unsafe) static var mouseForTest: NSPoint?
    nonisolated(unsafe) static var appForTest: pid_t?

    /// 话里在指着什么（「那个」多半是口头禅，不算）
    static func wanted(_ q: String) -> Bool {
        q.range(of: #"这个|这里|这儿|这边|这段|这句|这行|这张|这几|这些|这一|这格|这框|把这|此处|选中|选的|光标|鼠标|我指|這|ここ|これ|この|こっち|選択|여기|이거|이것|(?<!\w)(here|this|these|selected|selection|highlighted)(?!\w)"#,
                options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// 现在指着哪里（读辅助功能，不在主线程上做）
    static func look(front: pid_t?) async -> Pointed {
        var p = Pointed()
        p.mouse = mouseForTest ?? NSEvent.mouseLocation
        let at = p.mouse
        let pid = appForTest ?? front
        return await AX.run {
            if let top = WindowList.top(at: at), top.pid != getpid() || mouseForTest != nil {
                p.window = TaskWindow(id: top.id, pid: top.pid)
                let c = AX.cg(at)
                var e: AXUIElement?
                if AXUIElementCopyElementAtPosition(AXUIElementCreateApplication(top.pid), Float(c.x), Float(c.y), &e) == .success, let e {
                    p.under = what(e)
                    p.value = text(e)
                }
            }
            if let pid, let f = AX.element(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute) {
                let secure = AX.string(f, kAXSubroleAttribute) == "AXSecureTextField"
                if !secure { p.selected = String((AX.string(f, kAXSelectedTextAttribute) ?? "").prefix(1500)) }
                if ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(AX.role(f)) { p.field = what(f) }
            }
            return p
        }
    }
    private static func what(_ e: AXUIElement) -> String {
        let role = AX.role(e).replacingOccurrences(of: "AX", with: "")
        let name = AX.label(e).prefix(80)
        return name.isEmpty ? role : "\(role) \"\(name)\""
    }
    private static func text(_ e: AXUIElement) -> String {
        guard AX.string(e, kAXSubroleAttribute) != "AXSecureTextField" else { return "" }
        return String((AX.string(e, kAXValueAttribute) ?? "").prefix(300))
    }

    /// 告诉 AI 的话。shot、items：这一屏（画面还没变过时才给位置和编号）
    func line(shot: GuideShot?, items: [ScreenItem]) -> String {
        var out: [String] = []
        if !selected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out.append("selected text: \"\(selected)\"") }
        if let shot, shot.screenFrame.contains(mouse) {
            let f = shot.screenFrame
            let x = Int((mouse.x - f.minX) / f.width * shot.aiSize.width), y = Int((f.maxY - mouse.y) / f.height * shot.aiSize.height)
            let hit = items.filter { $0.appKitFrame.insetBy(dx: -3, dy: -3).contains(mouse) }
                .min { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
            out.append("mouse pointer at [\(x), \(y)] in the screenshot" + (hit.map { ", on item \($0.id) \($0.kind) \"\(($0.name.isEmpty ? $0.label : $0.name).prefix(60))\"" } ?? ""))
        }
        if !under.isEmpty { out.append("under the pointer: \(under)" + (value.isEmpty ? "" : ", now \"\(value)\"")) }
        if !field.isEmpty { out.append("the text cursor is in: \(field)") }
        guard !out.isEmpty else { return "" }
        return "\n(When the user said \"this\" or \"here\", they were pointing: " + out.joined(separator: "; ")
            + ". Selected text comes first, then what is under the pointer, then the text cursor. To change selected text: kind type, find = that text, text = the new version.)"
    }
}
