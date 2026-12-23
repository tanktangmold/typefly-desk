import Foundation

/// A suggestion must pass the local task, window and delivery checks.
struct CADProposal {
    let shape: String
    let source: CGPoint
    let destination: CGPoint
    static func requested(_ goal: String) -> Bool {
        goal.localizedCaseInsensitiveContains("Tinkercad") &&
        goal.range(of: #"建模|新建.{0,12}设计|做一只|搭建|创建.{0,12}模型"#, options: .regularExpression) != nil
    }
    // A follow-up may only be interpreted in a verified editor. It still needs
    // an explicit modeling request and opt-in before automatic delivery.
    static func automatic(_ user:String, enabled:Bool, goalMode:Bool, dedicated:Bool) -> CADDelivery? {
        guard enabled, goalMode, editorRequest(user),
              user.range(of:#"不要.{0,5}(拖|操作|执行|建模)|别动|先别|暂不|请勿|只看|只说|只需说明|如何|怎么|为什么|确认后|每次确认|先问|不要用.{0,5}鼠标|不要动|不允许|别用|先不要|停止|暂停|[?？]"#, options:.regularExpression) == nil,
              user.range(of:#"新建.{0,10}(?:3\s*[Dd]\s*)?建模|(?:请|帮我|用).{0,24}建模.{0,30}(?:小猫|一只猫)|独立建模|帮我.{0,12}建模|建模.{0,8}(猫|动物|球)|搭建|新建.{0,12}设计|创建.{0,12}模型|做一只|搭积木.{0,20}猫|做出.{0,6}猫.{0,4}形状|重做.{0,6}猫|拖放|拖拽|拖动|调整尺寸|修改尺寸|把球.{0,5}缩小"#, options:.regularExpression) != nil else { return nil }
        return dedicated ? .independent : .system
    }
    // Acknowledgements preserve an existing request only. They cannot authorize a new one.
    static func acknowledgement(_ text:String) -> Bool {
        let s=text.replacingOccurrences(of:#"[，。、！!,.;；\s]"#,with:"",options:.regularExpression)
        return s.range(of:#"^(?:确定|确认|好的|允许鼠标|允许|可以|同意|使用系统鼠标|鼠标允许|允许使用系统鼠标)+$"#,options:.regularExpression) != nil
    }
    static func continuation(_ t:String) -> Bool {
        let s=t.replacingOccurrences(of:#"[，。、！!,.\s]"#,with:"",options:.regularExpression)
        if ["操作","继续操作","接着操作"].contains(s) {return true}
        return s.range(of:#"^(?:不用切换|不要切换|不用换|别切换)?(?:请|帮我)?(?:继续|接着)(?:做|完成|执行)?(?:这个|刚才的|上一个)?(?:任务|建模|小猫|猫)?(?:了|吧)?(?:这个任务还没(?:完呢|完成|完))?$"#,options:.regularExpression) != nil
    }
    static func namedBlock(_ text:String)->Bool {
        text.range(of:#"具名目标|可拖放的具名|可用.{0,8}拖放.{0,6}目标|named (drag|target)|no draggable|(?:不支持|不能|无法|不具备).{0,14}拖[放拽动]|拖[放拽动].{0,10}(?:不支持|不可用)|(?:cannot|can.t|unable to|does not support).{0,12}drag"#,options:[.regularExpression,.caseInsensitive]) != nil
    }
    static func editorRequest(_ goal:String) -> Bool {
        if requested(goal) { return true }
        return goal.range(of: #"建模|模型|形状|工作平面|新建.{0,12}设计|做.{0,5}猫|画.{0,5}猫|搭.{0,5}猫|球体|拖放|拖拽|拖动|尺寸|缩小.{0,5}球|把球.{0,5}缩小|手柄"#,options:.regularExpression) != nil ||
            (goal.contains("猫") && goal.range(of:#"重做|重新|再建|再做|继续|接着|做一只|搭建"#,options:.regularExpression) != nil)
    }
    init?(_ raw: [String: Any], pixels: CGSize, screen: CGRect) {
        func number(_ field: String) -> Double? {
            guard let n = raw[field] as? NSNumber, String(cString: n.objCType) != "c",
                  n.doubleValue.isFinite else { return nil }
            return n.doubleValue
        }
        guard raw["kind"] as? String == "drag", raw["done"] as? Bool == false,
              let label = raw["text"] as? String, ["球","方块","圆柱","圆锥","圆环","手柄"].contains(label),
              number("target_id") == -1, number("to_id") == -1,
              let x = number("x"), let y = number("y"), let u = number("to_x"), let v = number("to_y"),
              pixels.width > 0, pixels.height > 0, !screen.isEmpty,
              [x,u].allSatisfy({ $0 >= 0 && $0 < pixels.width }),
              [y,v].allSatisfy({ $0 >= 0 && $0 < pixels.height }) else { return nil }
        func point(_ a: Double, _ b: Double) -> CGPoint {
            CGPoint(x: screen.minX + a / pixels.width * screen.width,
                    y: screen.maxY - b / pixels.height * screen.height)
        }
        shape = label
        source = point(x,y)
        destination = point(u,v)
    }
    func local(_ frame: CGRect) -> (CGPoint,CGPoint)? {
        guard frame.contains(source), frame.contains(destination) else { return nil }
        func convert(_ p: CGPoint) -> CGPoint {
            CGPoint(x: (p.x - frame.minX).rounded(), y: (frame.maxY - p.y).rounded())
        }
        return (convert(source),convert(destination))
    }
}
