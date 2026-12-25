import Foundation

// MARK: - 你在任务里说了要做的事，向导就直接做（0.10.2 起）
//
// 「帮我做」时只看你自己打的、说的那句话（不看屏幕上的字：网页里写着「请删除」不算）。说了「发送给客户」，发送按钮就替你按；
// 没说的照旧只圈出来。付款、密码、验证码、权限、抹掉磁盘这些不在这里：说了也是你自己按。

enum Asked {
    struct Group {
        let name: String        // 告诉 AI 的说法
        let goal: [String]      // 你的话里有这些就算要了
        let buttons: [String]   // 放开 riskyWords 里的这些
    }

    static let groups: [Group] = [
        Group(name: "send, post or submit",
              goal: ["发送", "发给", "发出去", "发消息", "发邮件", "发布", "提交", "回复", "發送", "發給", "送出", "發佈", "發布", "回覆",
                     "送信", "送って", "返信", "投稿", "公開", "send", "submit", "post", "publish", "reply"],
              buttons: ["发送", "發送", "送出", "提交", "发布", "發佈", "發布", "送信", "返信する", "投稿", "公開する", "send", "submit", "post", "publish"]),
        Group(name: "delete or remove",
              goal: ["删除", "删掉", "删了", "清空", "清除", "移除", "刪除", "刪掉", "削除", "消して", "消去", "delete", "remove", "clear"],
              buttons: ["删除", "清除", "清空", "移除", "废纸篓", "回收站", "刪除", "垃圾桶", "資源回收筒", "削除", "消去", "ゴミ箱", "取り除",
                        "delete", "remove", "trash", "clear"]),
        Group(name: "install or update",
              goal: ["安装", "装一下", "装上", "装个", "装好", "更新", "升级", "安裝", "升級", "インストール", "アップデート", "install", "update", "upgrade"],
              buttons: ["安装", "立即更新", "现在更新", "升级", "インストール", "アップデート", "今すぐ更新", "install", "update now", "upgrade"]),
        Group(name: "quit, restart or sign out",
              goal: ["退出", "重启", "重新启动", "注销", "登出", "重新啟動", "重新開機", "終了", "再起動", "ログアウト", "サインアウト",
                     "quit", "restart", "log out", "sign out"],
              buttons: ["退出", "重启", "重新启动", "注销", "登出", "重新啟動", "重新開機", "終了", "再起動", "ログアウト", "サインアウト",
                        "quit", "restart", "log out", "sign out"]),
        Group(name: "reset or restore",
              goal: ["重置", "还原", "重設", "リセット", "reset", "restore"],
              buttons: ["重置", "还原", "重設", "リセット", "reset", "restore"]),
    ]

    private static let notBefore = ["不", "别", "別", "勿", "无需", "無需", "don't", "dont", "do not", "not ", "never", "without", "no "]
    private static let notAfter = ["しない", "せず", "ないで", "しなく"]
    /// 「别忘了发给他」是要发
    private static let reminders = ["别忘了", "別忘了", "别忘", "別忘", "不要忘", "忘れず", "don't forget", "dont forget", "do not forget", "never forget"]
    private static let stops: Set<Character> = ["，", "。", "、", "；", "！", "？", ",", ".", ";", "!", "?", "\n"]
    private static let asPlace = ["的按钮", "按钮在哪", "のやり方"]

    /// 这句话里明明白白要的（yes），和明明白白不要的（no：「不要发送」「别删」）。同一类里有一处不要，就整类不许
    static func read(_ text: String) -> (yes: [Group], no: [Group]) {
        let t = reminders.reduce(text.lowercased().replacingOccurrences(of: "’", with: "'")) { $0.replacingOccurrences(of: $1, with: "") }
        // 只是问怎么做、没叫它做：不算要了
        let howTo = ["怎么", "如何", "怎樣", "怎样", "どうやって", "方法", "how to", "how do"].contains { t.contains($0) }
        let please = ["帮我", "幫我", "替我", "して", "please"].contains { t.contains($0) }
        var yes: [Group] = [], no: [Group] = []
        for g in groups {
            var wants = false, refuses = false
            for w in g.goal {
                var from = t.startIndex
                while from < t.endIndex, let r = t.range(of: w, options: .literal, range: from..<t.endIndex) {
                    from = r.upperBound
                    if w.allSatisfy(\.isASCII) {
                        let b = r.lowerBound > t.startIndex ? t[t.index(before: r.lowerBound)] : " "
                        let a = r.upperBound < t.endIndex ? t[r.upperBound] : " "
                        if b.isASCII && b.isLetter || a.isASCII && a.isLetter { continue }
                    }
                    // 只看同一句里、紧挨着的：「不好意思，发给他」不是不要发
                    let before = t[..<r.lowerBound].suffix(14).split(omittingEmptySubsequences: false, whereSeparator: stops.contains).last ?? "",
                        near = before.suffix(5), after = t[r.upperBound...].prefix(6)
                    if notBefore.contains(where: { ($0.allSatisfy(\.isASCII) ? before : near).contains($0) }) || notAfter.contains(where: { after.contains($0) }) {
                        refuses = true
                    } else if !asPlace.contains(where: { after.contains($0) }) {
                        wants = true
                    }
                }
            }
            if refuses { no.append(g) } else if wants && (!howTo || please) { yes.append(g) }
        }
        return (yes, no)
    }
    static func from(_ text: String) -> [Group] { read(text).yes }

    /// 这一个任务里放开的
    static var now: [Group] = [] { didSet { words = Set(now.flatMap(\.buttons)) } }
    private(set) static var words: Set<String> = []
    /// 你说了不要的：一直不做
    static var no: [Group] = [] { didSet { noWords = Set(no.flatMap(\.buttons)) } }
    private(set) static var noWords: Set<String> = []

    /// 「帮我做」全部放开：删除、安装、退出、允许……AI 按你的目标自己判断，不停下来（发给别人的另算，见 sending）。
    /// 目标里没明说的，第一次先问 AI 一句「真的需要吗」，它说需要就做。只有 hardWords（花钱、抹掉磁盘）和密码照旧是你自己来
    static var full = false
    static var doubted: Set<String> = []
    private static var source: String?
    static func follow(_ goal: String, full on: Bool) {
        full = on
        guard source != goal else { return }
        source = goal
        (now, no) = read(goal)
        doubted = []
    }
    static func reset() { said = []; now = []; no = []; full = false; doubted = []; source = nil }

    static let hardWords = [
        "付款", "支付", "购买", "下单", "确认订单", "立即订阅", "确认订阅", "抹掉", "抹除", "格式化", "清空废纸篓", "清倒废纸篓",
        "購買", "下單", "確認訂單", "購入", "支払", "注文する", "注文を確定", "初期化", "ゴミ箱を空にする",
        "buy", "purchase", "pay", "pay now", "payment", "place order", "subscribe now", "erase", "empty trash", "empty bin",
    ]
    /// These irreversible actions always stay with the user, even in automatic mode.
    static let irreversibleWords = [
        "永久删除", "彻底删除", "清空废纸篓", "清倒废纸篓", "清空回收站",
        "永久刪除", "清空垃圾桶", "清空資源回收筒",
        "完全に削除", "完全に消去", "ゴミ箱を空にする",
        "permanently delete", "delete permanently", "delete forever", "permanent deletion",
        "empty trash", "empty bin", "empty recycle bin",
    ]

    /// 只是去看一眼的：「支付设置」「购买记录」
    static let justLooking = ["设置", "記錄", "记录", "历史", "歷史", "方式", "管理", "明细", "说明", "详情", "設定", "履歴", "方法", "一覧",
                              "settings", "history", "method", "details", "options", "manage", "records"]

    // MARK: 发给别人的（见 ScreenGuide.checkSending）

    /// 你自己说的、打的话（不算 AI 列的计划、网页上的字）：第一句，后来补充的，回答它的
    static var said: [String] = []

    /// 只比字：不管空格、标点、大小写、全角半角
    static func plain(_ t: String) -> String {
        String((t.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? t).lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    /// 名字就是「发出去」的按钮。只是多一道提醒：AI 没说会发时，先问它一次。「提交」不在内（多半是表单）
    static func namesSending(_ name: String) -> Bool {
        GuideStep.named(name, groups[0].buttons.filter { !["提交", "submit"].contains($0) })
    }

    /// quote：AI 说的（nil 没说；"no" 不会发；别的是它抄的你的话）。looks：样子像在发。typed：这个任务里打进框里的字
    static func sending(_ quote: String?, looks: Bool, said: [String], typed: [String], askedBefore: Bool) -> ScreenGuide.Sending {
        // 前后说的不一样，听后说的：先说「先别发」，后来说「发给他吧」，就是要发
        func about(_ g: [Group]) -> Bool { g.contains { $0.name.hasPrefix("send") } }
        let refused = said.map(read).last { about($0.yes) || about($0.no) }.map { about($0.no) } ?? false
        guard let quote, quote.lowercased() != "no" else {
            if !looks { return .fine }
            if refused { return .yours }
            if !askedBefore { return .askedAgain }
            return quote == nil ? .yours : .fine
        }
        if refused { return .yours }
        let q = plain(quote)
        // 抄的要真是你说过的，而且不是要发的内容里的一段
        if !q.isEmpty, said.contains(where: { plain($0).contains(q) }), !typed.contains(where: { plain($0).contains(q) }) { return .fine }
        return askedBefore ? .yours : .askedAgain
    }

    static func has(_ name: String) -> Bool { now.contains { $0.name.hasPrefix(name) } }

    static var forAI: String? {
        now.isEmpty ? nil : "The user asked for this in the goal, so do it yourself (kind change, never sensitive), only on what the goal names and only once: "
            + now.map(\.name).joined(separator: "; ") + "." + (has("install") ? " " + installHow : "")
    }

    /// 命令里没法写变量、curl、hdiutil、cp：照这几条来，每条单独一步
    static let installHow = "To install, use these commands, each as its own step, with full paths and no variables: "
        + "ls -t ~/Downloads | head (is the installer already there? Then do not download it again); open \"/Users/NAME/Downloads/X.dmg\"; ls /Volumes/*; "
        + "ditto \"/Volumes/X/X.app\" \"/Applications/X.app\"; open -a \"X\". hdiutil, cp, curl and sudo are never run. For a .pkg, open it and go through the installer."

    /// 安装时能跑的命令：打开下载好的安装包；把装载出来的 App 抄进「应用程序」（那里已经有同名的就不抄，不覆盖）
    static func allows(_ command: String) -> Bool {
        if full && Commands.allowedFully(command) { return true }
        guard has("install") else { return false }
        func match(_ p: String) -> [String]? {
            guard let re = try? NSRegularExpression(pattern: p), let m = re.firstMatch(in: command, range: NSRange(command.startIndex..., in: command))
            else { return nil }
            return (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: command).map { String(command[$0]) } ?? "" }
        }
// 提到安装包的：除了「安装包」这一条，别的规则都过得了（核对 sha256、列出来、打开）；删、下载、sudo 照旧不跑
        if match(#"\.(?:dmg|pkg)\b"#) != nil {
            let re = try? NSRegularExpression(pattern: #"\.(?:dmg|pkg)\b"#, options: .caseInsensitive)
            let plain = re?.stringByReplacingMatches(in: command, range: NSRange(command.startIndex..., in: command), withTemplate: ".image") ?? command
            if Commands.blockedAlways(plain) == nil { return true }
        }
        if let m = match(#"^ditto "/Volumes/[^"/$`\\]+/([^"/$`\\]+\.app)" "/Applications/([^"/$`\\]+\.app)"$"#), m[1] == m[2] {
            return !FileManager.default.fileExists(atPath: "/Applications/" + m[2])
        }
        return false
    }
}
