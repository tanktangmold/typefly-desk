import AppKit

// MARK: - 本机核对（0.19.22）：做完一下，直接读那个控件；等画面变化；简单的事不再请 AI 检查第二遍
//
// 以前每勾一格都要问一次 AI「勾上了没有」，等别人出牌要干等 6 秒，做完了还要再看一眼、再打一次分。
// 能在这台 Mac 上直接读出来的，就不问 AI；读不准的、复杂的，照旧问。

/// 做完一下以后，本机读那个控件读出来的结果
enum Readback: Equatable {
    /// 读到了，是要的样子（现在的样子）
    case ok(String)
    /// 读到了，还是老样子
    case unchanged(String)
    /// 读不到（控件没了、不是能读的那种）：照旧看屏幕、问 AI
    case unknown

    static let kinds: Set<String> = ["checkbox", "switch", "toggle button", "radio button"]

    /// 开、关（控件单子上状态的第一个词）；读不出来是 nil
    static func onOff(_ state: String) -> String? {
        let first = state.split(separator: ",").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        return first == "on" || first == "off" ? first : nil
    }

    /// 点之前、点之后的状态比一比。单选只认「选上了」；开关、勾选要翻过来
    static func judge(kind: String, before: String, after: String?) -> Readback {
        guard kinds.contains(kind), let after, let now = onOff(after) else { return .unknown }
        if kind == "radio button" { return now == "on" ? .ok(now) : .unchanged(now) }
        guard let was = onOff(before) else { return .unknown }
        return now != was ? .ok(now) : .unchanged(now)
    }

    /// 写进 history 给 AI 看的
    var line: String {
        switch self {
        case .ok(let now): return " (read back from the control: it is \(now) now)"
        case .unchanged(let now): return " (read back from the control: it is still \(now), so that click did not take effect)"
        case .unknown: return ""
        }
    }
}

/// 等：别人出牌、页面加载、下载。最多等这么久，画面一变（或者要等的字出来了）就接着做
enum Waiting {
    static let most: Double = 60

    /// 整条命令只是 sleep（/bin/sleep 6、sleep 2.5）：几秒；夹着别的命令的照旧跑
    static func seconds(_ command: String) -> Double? {
        let s = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let r = s.range(of: #"^(/bin/)?sleep\s+\d+(\.\d+)?s?;?$"#, options: .regularExpression), r == s.startIndex..<s.endIndex,
              let n = s.range(of: #"\d+(\.\d+)?"#, options: .regularExpression), let v = Double(s[n]) else { return nil }
        return min(most, max(0, v))
    }

    /// 看着一个会变的东西：什么时候可以走了。变了、又安静了 quiet 秒才算（对手一张张出牌、列表一行行出来，等它停下来）
    struct Watch {
        let base: String
        let quiet: Double
        private var last: String
        private var changedAt: Double?

        init(base: String, quiet: Double) {
            self.base = base
            self.quiet = quiet
            last = base
        }

        /// now：现在的样子（空的是没读到，不算）；t：过了几秒
        mutating func ready(_ now: String, at t: Double) -> Bool {
            guard !now.isEmpty else { return false }
            if now != last { last = now; changedAt = t }
            // 又变回原来的样子（闪了一下）：不算变
            guard now != base, let changedAt else { return false }
            return t - changedAt >= quiet
        }
    }
}

/// 简单的一件事（开一个开关、改一个值、打开一页）：做完、核对过了，就直接给结果，不再请 AI 检查第二遍。
/// 宁可少算：拿不准的都不算简单，照旧检查（用户说过：没做完说做完了，就是忽悠）
enum QuickFinish {
    static let maxSteps = 3

    private static let doing = #"打开|开启|关闭|关掉|关上|切换|切到|换成|换到|改成|改为|调到|调成|设成|设为|设置成|静音|勾选|勾上|选中|选择|进入|開啟|關閉|關掉|切換|換成|改為|調到|設為|設成|靜音|勾選|選擇|を?開いて|開く|閉じて|オンに|オフに|つけて|消して|変えて|切り替え|\b(open|close|turn (on|off)|switch|set|mute|unmute|enable|disable|select|choose|check|uncheck)\b"#
    // 好几件、要读要想、要发出去的：都不算
    private static let many = #"所有|全部|每|都|各|一个个|逐|依次|剩下|其他|其余|几个|一些|列表|清单|整理|检查|确认|核对|总结|汇总|比较|分析|找出|找到|查|搜|看看|读|写|翻译|报名|申请|参加|活动|上架|商品|订单|提交|发送|发给|发布|回复|删除|付款|购买|下载|安装|上传|导出|玩|打一局|画|做一|设计|生成|然后|接着|之后|再|并|和|以及|同时|还有|直到|為止|为止|すべて|全て|全部|それぞれ|調べ|確認|まとめ|送って|送信|削除|そして|と.*と|してから|まで|\b(all|every|each|then|and|until|check that|make sure|list|find|search|read|write|summar\w*|compare|send|post|delete|buy|pay|download|install|upload|submit|draw|play|design|create)\b"#
    private static let polite = #"^(你好|您好|嗨|嘿|小飞|呃|额|嗯|啊|那个|这个|就是|请|麻烦|帮我|帮忙|给我|把那个|ねえ|すみません|please|hey|hi|ok|okay)+|(谢谢|谢了|好吗|可以吗|行吗|吧|一下子|ください|お願いします|please|thanks|thank you)+$"#

    static func simple(_ goal: String) -> Bool {
        func has(_ p: String, _ s: String) -> Bool { s.range(of: p, options: [.regularExpression, .caseInsensitive]) != nil }
        // 去掉招呼、客气话，只剩一句才算
        let parts = goal.components(separatedBy: CharacterSet(charactersIn: "，。,;；、！!？?\n")).map { raw -> String in
            var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            for _ in 0..<4 {
                let t = s.replacingOccurrences(of: polite, with: "", options: [.regularExpression, .caseInsensitive]).trimmingCharacters(in: .whitespacesAndNewlines)
                if t == s { break }
                s = t
            }
            return s
        }.filter { !$0.isEmpty }
        guard parts.count == 1, let one = parts.first, one.count <= 40 else { return false }
        return has(doing, one) && !has(many, one)
    }
}

/// 没做成的任务也在本机记一行（只在这台 Mac 上，不进「历史记录」）：卡在第几步、那一步要做什么、看到了什么。
/// 和做成的记录一样只记文字，密码、验证码、卡号不记；最多留最近 200 条
enum FailureLog {
    static let keep = 200
    static var folder: URL { GuideData.folder.appendingPathComponent("guide-failures") }
    static var file: URL { folder.appendingPathComponent("recent.jsonl") }

    private static let bad = ["nothing on the screen changed", "it was not done", "did not take effect", "the page changed before", "did not finish in", "does not show"]

    /// 卡在哪一步（从 1 数）：最后一个说了没成的；都没说就是最后一步；一步都没做是 0
    static func stuck(_ steps: [TaskRecord.Step]) -> Int {
        if let i = steps.lastIndex(where: { s in bad.contains { s.observed.contains($0) } }) { return i + 1 }
        return steps.count
    }

    static func add(_ rec: TaskRecord) {
        var o = rec.json()
        let n = stuck(rec.steps)
        o["stuck_step"] = n
        o["stuck_say"] = n > 0 ? rec.steps[n - 1].say : ""
        o["stuck_saw"] = n > 0 ? rec.steps[n - 1].observed : ""
        do {
            let line = String(decoding: try JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
            let old = ((try? String(contentsOf: file, encoding: .utf8)) ?? "").components(separatedBy: "\n").filter { !$0.isEmpty }
            try GuideData.write(Data(((old + [line]).suffix(keep).joined(separator: "\n") + "\n").utf8), to: file)
            guideLog.notice("failure log: noted one (\(rec.end, privacy: .public), stuck at step \(n) of \(rec.steps.count))")
        } catch {
            guideLog.error("failure log: could not save (\((error as NSError).code))")
        }
    }

    static func load() -> [[String: Any]] {
        ((try? String(contentsOf: file, encoding: .utf8)) ?? "").components(separatedBy: "\n").compactMap {
            (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any]
        }
    }

    static var any: Bool { FileManager.default.fileExists(atPath: file.path) }
    static func deleteAll() { try? FileManager.default.removeItem(at: file) }
}
