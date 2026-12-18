import AppKit
import AVFoundation

// MARK: - 说话的声音（0.16.0）：系统自带的声音，原样念
//
// 每种语言各选各的：你选了哪个就用哪个。没选：
//   · 你的语言是中文 —— 按 瀚、彬彬、黎潋、月 的顺序用第一个装着的；一个都没有，用装着的音质最好的。
//   · 别的语言 —— 用和你的语言的声音同为男声／女声里音质最好的一个。
// 不改音调和语速。好听的「高音质」「优化音质」系统默认没下载：设置里写着去哪下载，下载完回来就能选。
// （以前自己带的六个人的声音（Kokoro）整套去掉了：用户听着机械。）

struct VoiceInfo: Equatable {
    let id: String, name: String, language: String
    /// 3 高音质，2 优化音质，1 标准
    let quality: Int
    /// 1 男，2 女，0 没写
    let gender: Int
}

enum Voices {
    /// 测试用：当成这台 Mac 上装着这些声音
    static var listForTest: [VoiceInfo]?
    static var mainForTest: String?
    private static var cache: [VoiceInfo]?
    private static var picked: [String: AVSpeechSynthesisVoice] = [:]

    /// 装着的声音（不要搞笑的、老式合成的）
    static func all() -> [VoiceInfo] {
        if let l = listForTest { return l }
        if let c = cache { return c }
        let l = AVSpeechSynthesisVoice.speechVoices().filter {
            !$0.identifier.contains("eloquence") && !$0.identifier.contains("speech.synthesis") && !$0.voiceTraits.contains(.isNoveltyVoice)
        }.map {
            VoiceInfo(id: $0.identifier, name: $0.name, language: $0.language,
                      quality: $0.quality == .premium ? 3 : $0.quality == .enhanced ? 2 : 1, gender: $0.gender == .male ? 1 : $0.gender == .female ? 2 : 0)
        }
        cache = l
        return l
    }
    /// 系统里的声音变了（下载、删除）、换了选择：重新读
    static func reload() { cache = nil; picked = [:] }

    // MARK: 选了哪个

    private static func key(_ language: String) -> String { "voice.chosen.\(language.prefix(2))" }
    /// 你给这种语言选的声音（删掉了就当没选）
    static func chosen(language: String) -> VoiceInfo? {
        guard let id = UserDefaults.standard.string(forKey: key(language)) else { return nil }
        return all().first { $0.id == id }
    }
    static func choose(_ id: String?, language: String) {
        if let id, !id.isEmpty { UserDefaults.standard.set(id, forKey: key(language)) } else { UserDefaults.standard.removeObject(forKey: key(language)) }
        picked = [:]
    }

    // MARK: 没选的时候用哪个

    /// 中文按这个顺序挑（名字按系统显示的；iPhone 上叫「翰」，Mac 上叫「瀚」）
    static let preferredChinese: [(names: [String], key: String)] = [
        (["月"], "Yue"), (["瀚", "翰"], "Han"), (["彬彬"], "Binbin"), (["黎潋", "黎"], "Lilian"),
    ]
    /// 「月（高音质）」→「月」
    static func baseName(_ name: String) -> String {
        name.components(separatedBy: CharacterSet(charactersIn: "（(")).first?.trimmingCharacters(in: .whitespaces) ?? name
    }
    static func preferredRank(_ v: VoiceInfo) -> Int? {
        guard v.language.hasPrefix("zh") else { return nil }
        let id = v.id.lowercased(), name = baseName(v.name)
        return preferredChinese.firstIndex { e in
            let k = e.key.lowercased()
            return e.names.contains(name) || name.lowercased() == k || id.hasSuffix(".\(k)") || id.contains("_\(k)_")
        }
    }
    /// 一种语言装着的声音，最好的在前：瀚、彬彬、黎潋、月，然后高音质、优化音质、标准
    static func installed(language: String) -> [VoiceInfo] {
        let p = String(language.prefix(2))
        return all().filter { $0.language.hasPrefix(p) }.sorted {
            let a = preferredRank($0) ?? 99, b = preferredRank($1) ?? 99
            if a != b { return a < b }
            return $0.quality == $1.quality ? $0.name < $1.name : $0.quality > $1.quality
        }
    }
    /// 「zh」「ja」→ 带地区的写法
    static func speechLanguage(_ code: String) -> String {
        if code.contains("-"), !code.hasPrefix("zh-Han") { return code }
        if code.hasPrefix("zh-Hant") { return code.contains("HK") ? "zh-HK" : "zh-TW" }
        let map = ["ja": "ja-JP", "en": "en-US", "ko": "ko-KR", "zh": "zh-CN", "yue": "zh-HK", "th": "th-TH", "fr": "fr-FR", "de": "de-DE",
                   "es": "es-ES", "pt": "pt-BR", "vi": "vi-VN", "it": "it-IT", "ru": "ru-RU"]
        return map[String(code.prefix(2))] ?? code
    }
    /// 你的语言（系统语言的第一个）
    static var main: String { mainForTest ?? speechLanguage(Locale.preferredLanguages.first ?? "en-US") }
    /// 设置里列出来的语言：系统里排着的语言，再加上英语（外文软件、网址常是英文）
    static var languages: [String] {
        var seen = Set<String>()
        return ((mainForTest.map { [$0] } ?? Locale.preferredLanguages.map(speechLanguage)) + ["en-US"]).filter { seen.insert(String($0.prefix(2))).inserted }
    }
    /// 没选的时候，你的语言用哪个
    static func defaultMain() -> VoiceInfo? {
        let l = main, exact = installed(language: l).filter { $0.language == l }
        if l.hasPrefix("zh"), let v = exact.first(where: { preferredRank($0) != nil }) { return v }
        return exact.max { $0.quality < $1.quality } ?? installed(language: l).first
    }
    /// 这种语言现在用哪个声音
    static func info(for code: String) -> VoiceInfo? {
        let l = speechLanguage(code), same = l.prefix(2) == main.prefix(2)
        // 普通话的声音念粤语不对：粤语用它自己的
        if let c = chosen(language: l), l != "zh-HK" || c.language == "zh-HK" { return c }
        if same, l == main || !l.hasPrefix("zh") { return defaultMain() }
        let all = installed(language: l), exact = all.filter { $0.language == l }
        // 先看一模一样的地区（美国英语在英国英语前面；台湾和大陆分开）
        let pool = l.hasPrefix("zh") || !exact.isEmpty ? exact : all
        let gender = (chosen(language: main) ?? defaultMain())?.gender ?? 0
        if gender != 0, let v = pool.first(where: { $0.gender == gender }) { return v }
        return pool.max { $0.quality < $1.quality }
    }
    static func voice(for code: String) -> AVSpeechSynthesisVoice? {
        let l = speechLanguage(code)
        if let v = picked[l] { return v }
        let v = info(for: l).flatMap { AVSpeechSynthesisVoice(identifier: $0.id) } ?? AVSpeechSynthesisVoice(language: l)
        picked[l] = v
        return v
    }

    // MARK: 给人看的字

    /// 「日语」「英语」
    static func languageName(_ language: String) -> String {
        Locale.current.localizedString(forLanguageCode: String(language.prefix(2))) ?? language
    }
    /// 「高音质 · 女声 · 普通话」（名字里已经写了音质的不再写一遍）
    static func detail(_ v: VoiceInfo) -> String {
        let quality = v.quality == 3 ? String(localized: "高音质") : v.quality == 2 ? String(localized: "优化音质") : String(localized: "标准")
        let gender = v.gender == 1 ? String(localized: "男声") : v.gender == 2 ? String(localized: "女声") : ""
        let region: String
        switch v.language {
        case "zh-CN": region = String(localized: "普通话")
        case "zh-TW": region = String(localized: "台湾")
        case "zh-HK": region = String(localized: "粤语")
        default: region = Locale.current.localizedString(forRegionCode: String(v.language.suffix(2))) ?? ""
        }
        return [v.name.contains(quality) ? "" : quality, gender, region].filter { !$0.isEmpty }.joined(separator: " · ")
    }
    /// 这种语言有没有比「标准」好的声音
    static func hasBetter(language: String) -> Bool { installed(language: language).contains { $0.quality > 1 } }

    /// 选了以后说给你听的一句（那种语言的）
    static func sample(language: String) -> String {
        let s = ["zh": "你好，我是小飞。有什么事，说一声就好。", "ja": "こんにちは、小飛です。何でも言ってください。", "en": "Hi, I'm Typefly. Just tell me what you need.",
                 "ko": "안녕하세요, 타이프플라이입니다. 무엇이든 말씀하세요.", "es": "Hola, soy Typefly. Dime lo que necesitas.", "fr": "Bonjour, je suis Typefly. Dites-moi ce qu'il vous faut.",
                 "de": "Hallo, ich bin Typefly. Sag mir einfach, was du brauchst.", "pt": "Olá, eu sou o Typefly. É só dizer o que você precisa.",
                 "it": "Ciao, sono Typefly. Dimmi di cosa hai bisogno.", "ru": "Привет, я Typefly. Просто скажите, что нужно.",
                 "th": "สวัสดี ฉันคือ Typefly บอกได้เลยว่าต้องการอะไร", "vi": "Xin chào, mình là Typefly. Cần gì cứ nói nhé."]
        return s[String(language.prefix(2))] ?? "Typefly"
    }

    /// 打开系统设置里下载声音的那一页（辅助功能 › 阅读与朗读）
    static func openSystemVoices() {
        if let u = URL(string: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension?SpokenContent") { NSWorkspace.shared.open(u) }
    }

    /// 升级后收拾：以前下载的自然声音包（约 370 MB）用不上了，放进废纸篓；旧的选择也不留
    static func cleanUpOld() {
        let d = UserDefaults.standard
        d.removeObject(forKey: "voicePerson")
        let old = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Typefly Guide/Voices", isDirectory: true)
        guard FileManager.default.fileExists(atPath: old.path) else { return }
        DispatchQueue.global(qos: .utility).async {
            do { try FileManager.default.trashItem(at: old, resultingItemURL: nil); guideLog.notice("old voice pack moved to the Trash") }
            catch { guideLog.error("old voice pack not removed: \(error.localizedDescription, privacy: .public)") }
        }
    }
}
