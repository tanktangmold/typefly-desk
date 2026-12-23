import Foundation
import CoreGraphics

/// Literal, single-step requests only. Never derive an edit or recipient from screen text.
enum DesktopIntent: Equatable {
    enum Edit: String, CaseIterable {
        case copy = "复制", cut = "剪切", paste = "粘贴", crop = "裁剪", share = "分享"
    }
    enum Gesture: String {
        case click = "单击", select = "选中", open = "双击打开", drag = "拖动"
    }
    case edit(Edit)
    case pointer(Gesture, String, String?)
    case wheel(Int)
    case calculate(String)

    static func parse(_ raw: String) -> Self? {
        guard raw.count <= 160 else { return nil }
        var q = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["请", "帮我"] where q.hasPrefix(prefix) { q.removeFirst(prefix.count) }
        if q.hasSuffix("。") { q.removeLast() }
        switch q {
        case "复制","复制选中内容","复制选中文字","复制选中的文字": return .edit(.copy)
        case "剪切","剪切选中内容","剪切选中文字","剪切选中的文字": return .edit(.cut)
        case "粘贴","粘贴到这里","粘贴到当前输入框": return .edit(.paste)
        case "裁剪选区","裁剪选中区域","裁剪图片选区": return .edit(.crop)
        case "分享选中文字","分享选中的文字","分享选中内容","打开分享菜单": return .edit(.share)
        case "向下滚动","向下滚动一页","滚轮向下","滚轮往下拉": return .wheel(-1)
        case "向上滚动","向上滚动一页","滚轮向上": return .wheel(1)
        default: break
        }
        if q.hasPrefix("计算"), let result = arithmetic(String(q.dropFirst(2))) { return .calculate(result) }
        if let m = q.wholeMatch(of: #/(点击|单击|单选|选中|双击|双击打开)「([^「」\r\n]{1,64})」/#) {
            let type: Gesture = m.1.hasPrefix("双击") ? .open : ["单选","选中"].contains(String(m.1)) ? .select : .click
            return .pointer(type,String(m.2),nil)
        }
        if let m = q.wholeMatch(of: #/把?「([^「」\r\n]{1,64})」拖[动拽]?到「([^「」\r\n]{1,64})」/#), m.1 != m.2 {
            return .pointer(.drag,String(m.1),String(m.2))
        }
        return nil
    }

    /// Exact bounded decimal operations. No interpreter, shell, file access or implicit rounding.
    static func arithmetic(_ q: String) -> String? {
        guard let m = q.wholeMatch(of: #/ *(-?[0-9]{1,15}(?:\.[0-9]{1,6})?) *([+×÷*\/-]) *(-?[0-9]{1,15}(?:\.[0-9]{1,6})?) */#),
              var a = Decimal(string:String(m.1),locale: Locale(identifier:"en_US_POSIX")),
              var b = Decimal(string:String(m.3),locale: Locale(identifier:"en_US_POSIX")) else { return nil }
        var out = Decimal()
        let status: Decimal.CalculationError
        switch m.2 {
        case "+": status = NSDecimalAdd(&out,&a,&b,.plain)
        case "-": status = NSDecimalSubtract(&out,&a,&b,.plain)
        case "*","×": status = NSDecimalMultiply(&out,&a,&b,.plain)
        default:
            guard b != 0 else { return nil }
            status = NSDecimalDivide(&out,&a,&b,.plain)
            var check = Decimal()
            guard NSDecimalMultiply(&check,&out,&b,.plain) == .noError, check == a else { return nil }
        }
        return status == .noError ? NSDecimalNumber(decimal: out).stringValue : nil
    }
}

enum PointerSequence {
    enum Phase: Equatable { case down(Int), move, up(Int) }
    struct Sample: Equatable {
        var point: CGPoint
        var phase: Phase
    }
    static func plan(_ kind: DesktopIntent.Gesture, from a: CGPoint, to b: CGPoint?, bounds: CGRect) -> [Sample] {
        guard bounds.contains(a), a.x.isFinite, a.y.isFinite else { return [] }
        var seq = [Sample(point:a,phase:.down(1))]
        if kind == .drag {
            guard let b, bounds.contains(b), b.x.isFinite, b.y.isFinite else { return [] }
            let length = hypot(b.x-a.x,b.y-a.y)
            guard length >= 8, length <= 6000 else { return [] }
            let steps = min(48,max(10,Int(ceil(length/22))))
            for i in 1...steps {
                let t = CGFloat(i)/CGFloat(steps)
                let f = t*t*(3-2*t)
                seq.append(Sample(point:CGPoint(x:a.x+(b.x-a.x)*f,y:a.y+(b.y-a.y)*f),phase:.move))
            }
            seq.append(Sample(point:b,phase:.up(1)))
        } else {
            guard b == nil else { return [] }
            seq.append(Sample(point:a,phase:.up(1)))
            if kind == .open { seq += [Sample(point:a,phase:.down(2)),Sample(point:a,phase:.up(2))] }
        }
        return seq
    }

    /// Preallocate the release for each location. If interrupted, release at the last
    /// delivered position, never jump to the original destination or a new window.
    @MainActor static func play<Event>(_ samples: [Sample], make: (Sample)->Event?,
        live: (Sample)->Bool, send: (Event)->Void, wait: (Phase) async -> Void) async -> Bool {
        var events: [(Sample, Event, Event)] = []
        for s in samples {
            let click: Int
            switch s.phase { case .down(let n),.up(let n): click=n; case .move: click=1 }
            guard let e=make(s),let release=make(Sample(point:s.point,phase:.up(click))) else { return false }
            events.append((s,e,release))
        }
        var held: Event?
        defer { if let held { send(held) } }
        for (sample,event,release) in events {
            guard !Task.isCancelled,live(sample) else { return false }
            send(event)
            if case .up = sample.phase { held = nil } else { held = release }
            await wait(sample.phase)
        }
        return !events.isEmpty && !Task.isCancelled
    }
}
