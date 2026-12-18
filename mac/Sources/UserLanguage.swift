import Foundation
import NaturalLanguage

// 你用什么语言问，小飞就用什么语言回答、朗读（0.18.1）。
// 屏幕、网页、任务原文是外文（比如在日本工作的人看日文公告）也不跟着换：只有你自己换了语言说话，回答才换。
// 按钮、标签名照原文放在「」里给你找，但念的时候不念外文那一段，整句用你的语言的声音念。
enum UserLanguage {
    /// 最近一次你说的、打的话是什么语言（BCP-47，如 zh-CN、ja-JP、en-US）；还没说过就按声音设置里的主语言
    static var current: String { said ?? Voices.main }
    private(set) static var said: String?

    /// 你说了一句、打了一句：认出语言就记下（太短、认不出就不改）
    static func note(_ text: String) {
        if let l = detect(text) { said = l }
    }

    static func resetForTest() { said = nil }

    /// 认语言：先看文字（假名＝日、谚文＝韩、泰、俄），只有汉字＝中文，拉丁字母交给系统的语言识别
    static func detect(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let u = t.unicodeScalars
        let letters = u.filter { CharacterSet.letters.contains($0) }.count
        guard letters >= 2 else { return nil }
        // 平假名（の、を、は…）才算日语；中文句子里夹着片假名的名字（「参加ポイント原資キャンペーン的活动」）仍是中文
        let hira = u.contains { (0x3041...0x309F).contains($0.value) }, kata = u.contains { (0x30A0...0x30FF).contains($0.value) }
        let han = u.contains { (0x4E00...0x9FFF).contains($0.value) }
        if hira || kata && !han { return "ja-JP" }
        if u.contains(where: { (0xAC00...0xD7A3).contains($0.value) }) { return "ko-KR" }
        if u.contains(where: { (0x0E00...0x0E7F).contains($0.value) }) { return "th-TH" }
        if u.contains(where: { (0x0400...0x04FF).contains($0.value) }) { return "ru-RU" }
        if u.contains(where: { (0x4E00...0x9FFF).contains($0.value) }) {
            let zh = Locale.preferredLanguages.first { $0.hasPrefix("zh") } ?? "zh-Hans"
            return zh.contains("Hant") || zh.contains("TW") || zh.contains("HK") ? "zh-TW" : "zh-CN"
        }
        // 拉丁字母：「ok」「yes」这种一两个词不算换语言（中国人也常这么回）
        guard t.split(whereSeparator: { $0 == " " }).count >= 2, letters >= 6 else { return nil }
        let r = NLLanguageRecognizer()
        r.languageConstraints = [.english, .spanish, .french, .german, .portuguese, .vietnamese, .italian, .indonesian]
        r.processString(t)
        guard let l = r.dominantLanguage else { return "en-US" }
        switch l {
        case .english: return "en-US"
        case .spanish: return "es-ES"
        case .french: return "fr-FR"
        case .german: return "de-DE"
        case .portuguese: return "pt-BR"
        case .vietnamese: return "vi-VN"
        case .italian: return "it-IT"
        case .indonesian: return "id-ID"
        default: return "en-US"
        }
    }

    /// 给 AI 的语言名（英文写，AI 最不会看错）
    static var name: String {
        let c = current
        let table: [(String, String)] = [("zh-TW", "Traditional Chinese"), ("zh-HK", "Traditional Chinese"), ("zh", "Simplified Chinese"),
            ("ja", "Japanese"), ("ko", "Korean"), ("th", "Thai"), ("ru", "Russian"), ("es", "Spanish"), ("fr", "French"),
            ("de", "German"), ("pt", "Portuguese"), ("vi", "Vietnamese"), ("it", "Italian"), ("id", "Indonesian"), ("en", "English")]
        return table.first { c.hasPrefix($0.0) }?.1 ?? "English"
    }

    /// 每次问 AI 都加上（HostAI.look、HostAI.lines 里加，已经有了不重复加）
    static func withRule(_ system: String) -> String { system.contains("Language: the user speaks") ? system : system + rule }

    /// 加在每次给 AI 的要求最后：回答一律用你的语言
    static var rule: String {
        "\n\nLanguage: the user speaks \(name). Write everything meant for the user (say, message, question, choices, plan, checklist, summary, results) in \(name), "
        + "even when the screen, the web page, a file, the task text or the checklist is in another language. "
        + "Keep on-screen button and label names in their original form inside 「」 so the user can find them, but write the sentence around them in \(name). "
        + "Text you type into the app's fields is different: it uses the language that field needs."
    }

    // MARK: 朗读：外文那一段不念

    /// 一段文字里是不是有不属于这种语言的字
    private static func foreign(_ s: Substring, for lang: String) -> Bool {
        let u = s.unicodeScalars
        let kana = u.contains { (0x3041...0x30FF).contains($0.value) }
        let hangul = u.contains { (0xAC00...0xD7A3).contains($0.value) }
        let han = u.contains { (0x4E00...0x9FFF).contains($0.value) }
        if lang.hasPrefix("zh") { return kana || hangul }
        if lang.hasPrefix("ja") { return hangul }
        if lang.hasPrefix("ko") { return kana || han }
        // 拉丁字母的语言：念不了汉字、假名、谚文；拉丁文的外文名字（几个词）照念
        return kana || hangul || han
    }

    /// 念给你听之前：引号里是外文的按钮名换成「这个」，句子里夹着的外文字也去掉
    static func speakable(_ text: String, _ lang: String = current) -> String {
        let this: String = lang.hasPrefix("zh") ? "这个" : lang.hasPrefix("ja") ? "これ" : lang.hasPrefix("ko") ? "이것" : "this"
        var s = text
        // 「…」『…』“…”"…"：整段是外文就换成「这个」
        let quoted = try! NSRegularExpression(pattern: #"「[^」]*」|『[^』]*』|“[^”]*”|"[^"]*""#)
        for m in quoted.matches(in: s, range: NSRange(s.startIndex..., in: s)).reversed() {
            guard let r = Range(m.range, in: s) else { continue }
            if foreign(s[r], for: lang) { s.replaceSubrange(r, with: this) }
        }
        // 引号外夹着的外文字（一连串假名、谚文，或者英文句子里的汉字）：去掉
        var out = ""
        for ch in s {
            let one = Substring(String(ch))
            if foreign(one, for: lang) && !(lang.hasPrefix("ja") && ch.unicodeScalars.allSatisfy { (0x4E00...0x9FFF).contains($0.value) }) { continue }
            out.append(ch)
        }
        // 去掉以后留下的空括号、重复空格
        out = out.replacingOccurrences(of: #"\(\s*\)|（\s*）|「\s*」"#, with: "", options: .regularExpression)
        out = out.replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
        return out
    }
}

// MARK: 自测：--lang-test（不连网、不出声、不占屏幕）
enum UserLanguageTest {
    @MainActor static func run() -> Bool {
        var bad = 0
        func check(_ name: String, _ ok: Bool, _ got: String = "") { print((ok ? "ok   " : "FAIL ") + name + (ok || got.isEmpty ? "" : "  → " + got)); if !ok { bad += 1 } }
        let cases: [(String, String?)] = [
            ("参加楽天原資的活动", "zh-CN"), ("帮我把音量调小一点", "zh-CN"), ("参加ポイント原資キャンペーン的活动", "zh-CN"), ("エントリーボタン", "ja-JP"), ("音量を少し下げて", "ja-JP"), ("このお知らせの通りに参加して", "ja-JP"),
            ("Turn the volume down a little", "en-US"), ("볼륨 좀 줄여 줘", "ko-KR"), ("Baja el volumen, por favor", "es-ES"), ("好", nil), ("ok", nil)]
        for (t, want) in cases { let got = UserLanguage.detect(t); check("detect \(t)", got == want, got ?? "nil") }
        // 中国人看日文页面：用中文问 → 一直是中文，屏幕上的日文不改它
        UserLanguage.resetForTest()
        UserLanguage.note("参加楽天原資的活动")
        check("Chinese asker stays Chinese", UserLanguage.current == "zh-CN", UserLanguage.current)
        check("rule says Simplified Chinese", UserLanguage.rule.contains("Simplified Chinese"))
        let s1 = UserLanguage.speakable("点「エントリーはこちら」，打开申请页面")
        check("zh: Japanese button name not read", !s1.contains("エ") && s1.contains("点这个"), s1)
        let s2 = UserLanguage.speakable("在お知らせ一覧里找到活动")
        check("zh: stray kana dropped", !s2.unicodeScalars.contains { (0x3041...0x30FF).contains($0.value) }, s2)
        let s3 = UserLanguage.speakable("点「参加条件」看要求")
        check("zh: kanji-only label kept", s3.contains("参加条件"), s3)
        // 日本人：全程日语
        UserLanguage.note("このお知らせの通りに参加して")
        check("Japanese asker → Japanese", UserLanguage.current == "ja-JP" && UserLanguage.rule.contains("speaks Japanese"))
        let s4 = UserLanguage.speakable("「エントリーはこちら」を押します")
        check("ja: Japanese label read", s4.contains("エントリー"), s4)
        // 英语：中文按钮名不念
        UserLanguage.note("Join the campaign in this announcement")
        check("English asker → English", UserLanguage.current == "en-US")
        let s5 = UserLanguage.speakable("Click 「申请」 to open the form")
        check("en: Chinese label → this", !s5.contains("申") && s5.contains("this"), s5)
        // 短的「好」「ok」不改语言
        UserLanguage.note("好")
        check("short reply keeps language", UserLanguage.current == "en-US")
        check("rule added once", UserLanguage.withRule(UserLanguage.withRule("x")).components(separatedBy: "Language: the user speaks").count == 2)
        UserLanguage.resetForTest()
        print(bad == 0 ? "LANG TEST PASS" : "LANG TEST: \(bad) FAILED")
        return bad == 0
    }
}
