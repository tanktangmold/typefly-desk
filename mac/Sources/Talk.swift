import AVFoundation
import AppKit

// MARK: - 语音对话（0.12.0）：说完一停就去做，不用按回车；向导也开口说话；做的过程中麦克风一直开着，能插话、能喊停
//
// 以前是「说完按回车」，做起来以后就听不见你了。现在从打开到做完是一段对话：
// 你说一句 → 停一下 → 向导安静做事，只读需要回答的问题和最后的结果；你可以随时打断。
// 说话用系统自带的声音（AVSpeechSynthesizer，选哪个见 Voices），在本机合成，不联网，不改音调和语速。打字问的：不开口，也不开麦克风。
// 它自己说的话会从扬声器传回麦克风：和刚说过的话对一对（Echo），是自己的话就不当成你说的。

// MARK: 开口说话

final class Speaker: NSObject, AVSpeechSynthesizerDelegate {
    static let shared = Speaker()
    enum Kind { case ack, step, important, report }

    /// 语音回复开着没有（提问框里的小喇叭）
    static var on: Bool {
        get { enabledForTest ?? (UserDefaults.standard.object(forKey: "voiceReply") as? Bool ?? true) }
        set { UserDefaults.standard.set(newValue, forKey: "voiceReply"); if !newValue { shared.stop() } }
    }
    /// 测试用：不出声，只记下说了什么（按字数算要说多久）
    static var enabledForTest: Bool?
    static var silentForTest = false
    static var saidForTest: [String] = []
    static var onSayForTest: ((String) -> Void)?
    static var onStopForTest: (() -> Void)?
    /// 它开口、闭嘴了（语音图标换样子）
    var onChange: (() -> Void)?
    /// 测试用：把一句话念成声音（不出声），单声道、转到 rate
    static func samples(_ text: String, rate: Double) async -> [Float] {
        let s = AVSpeechSynthesizer(), u = AVSpeechUtterance(string: text)
        u.voice = voice(for: text)
        var out: [Float] = [], from = rate, ended = false
        s.write(u) { b in
            guard let p = b as? AVAudioPCMBuffer, p.frameLength > 0 else { ended = true; return }
            from = p.format.sampleRate
            let n = Int(p.frameLength)
            if let f = p.floatChannelData { out += UnsafeBufferPointer(start: f[0], count: n) }
            else if let i = p.int16ChannelData { out += UnsafeBufferPointer(start: i[0], count: n).map { Float($0) / 32768 } }
        }
        var same = 0, last = 0
        while !ended && same < 25 { try? await Task.sleep(nanoseconds: 20_000_000); same = out.count == last && last > 0 ? same + 1 : 0; last = out.count }
        _ = s
        guard from != rate, !out.isEmpty else { return out }
        return (0..<Int(Double(out.count) * rate / from)).map { out[min(out.count - 1, Int(Double($0) * from / rate))] }
    }

    private let synth = AVSpeechSynthesizer()
    private var now: (text: String, kind: Kind)?
    /// 排着的：一句重要的、一句步骤（新的一步来了就换掉旧的，不念过时的）
    private var nextImportant: [(text: String, kind: Kind)] = []
    private var nextStep: String?
    /// 最近说过的（对回声用）：说完 3 秒后就不算了
    private var recent: [(text: String, until: Date)] = []
    private var fakeEnd: Task<Void, Never>?

    override init() {
        super.init()
        synth.delegate = self
        // 在系统设置里下载、删除了声音：重新读
        NotificationCenter.default.addObserver(forName: AVSpeechSynthesizer.availableVoicesDidChangeNotification, object: nil, queue: .main) { _ in Voices.reload() }
    }

    var speaking: Bool { now != nil }
    /// 上一句是什么时候说完的
    private(set) var quietAt = Date.distantPast
    /// 正在说的、刚说完的：麦克风可能听得到的
    var audible: String {
        recent.removeAll { $0.until < Date() }
        return (recent.map(\.text) + [now?.text ?? ""]).joined(separator: " ")
    }

    func say(_ text: String, _ kind: Kind) {
        guard Self.on else { return }
        let s = kind == .report ? text : Self.spoken(text, kind)
        // 「…」这种没有字的不念
        guard s.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }), s != now?.text else { return }
        switch kind {
        case .step: nextStep = s
        case .ack: nextStep = nil; nextImportant.append((s, kind))
        case .important, .report:
            // 重要的（问你、做完了、要你来）：正在念步骤就念到这个词为止，先说重要的
            nextStep = nil
            nextImportant.append((s, kind))
            if now?.kind == .step { cut(.word) }
        }
        pump()
    }

    /// 马上闭嘴（你开口了、喊停了、关掉向导了）
    func stop() {
        nextImportant = []
        nextStep = nil
        cut(.immediate)
    }

    private func cut(_ at: AVSpeechBoundary) {
        guard now != nil else { return }
        if Self.silentForTest { fakeEnd?.cancel(); Self.onStopForTest?(); ended(); return }
        synth.stopSpeaking(at: at)
        // 马上停的：不等系统回话（它回得晚，会算到下一句头上）
        if at == .immediate { speakingNow = nil; ended() }
    }

    private func pump() {
        guard now == nil else { return }
        let text: String, kind: Kind
        if !nextImportant.isEmpty { (text, kind) = nextImportant.removeFirst() }
        else if let s = nextStep { nextStep = nil; text = s; kind = .step }
        else { return }
        now = (text, kind)
        onChange?()
        VoiceLight.shared.spokeWord()
        Self.saidForTest.append(text)
        Self.onSayForTest?(text)
        if Self.silentForTest {
            fakeEnd = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(Double(text.count) * 0.17 * 1_000_000_000))
                if !Task.isCancelled { self?.ended() }
            }
            return
        }
        // 0.18.1：整句用你说话的语言的声音；外文按钮名不念（见 UserLanguage）
        let u = AVSpeechUtterance(string: sampling == nil && kind != .report ? UserLanguage.speakable(text) : text)
        u.voice = sampling.flatMap { Voices.voice(for: $0) } ?? Voices.voice(for: UserLanguage.current)
        sampling = nil
        if let v = Self.volumeForTest { u.volume = v }
        speakingNow = u
        synth.speak(u)
    }
    /// 正在念的这一句（系统说「念完了」「停了」的时候对一对是不是它）
    private var speakingNow: AVSpeechUtterance?
    private func done(_ u: AVSpeechUtterance) { if u === speakingNow { speakingNow = nil; ended() } }
    /// 开发用：真的开口，用这个音量；出声的那一刻
    static var volumeForTest: Float?
    static var onSoundForTest: (() -> Void)?
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didStart u: AVSpeechUtterance) { Task { @MainActor in if u === self.speakingNow { Self.onSoundForTest?() } } }
    /// 试听：这一句用这种语言的声音念（「Typefly」这样的字按字认不出是哪种语言）
    private var sampling: String?
    /// 先让系统把声音装进内存（开始听的时候就叫）：第一句「好的」不用等
    func warmUp() {
        guard Self.on, !Self.silentForTest, now == nil else { return }
        let u = AVSpeechUtterance(string: Self.readyPhrases[0])
        u.voice = Voices.voice(for: Voices.main)
        u.volume = 0
        warm.speak(u)
    }
    private let warm = AVSpeechSynthesizer()
    /// 选了一个声音：马上用它说一句给你听听
    func sample(language: String) {
        stop()
        Voices.reload()
        guard Self.on else { return }
        sampling = language
        nextImportant.append((Voices.sample(language: language), .important))
        pump()
    }
    /// 常说的短句
    static var readyPhrases: [String] { [String(localized: "好的"), String(localized: "在呢，你说")] }

    private func ended() {
        if let t = now?.text { recent.append((t, Date().addingTimeInterval(3))) }
        now = nil
        quietAt = Date()
        onChange?()
        pump()
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) { Task { @MainActor in self.done(u) } }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, willSpeakRangeOfSpeechString r: NSRange, utterance u: AVSpeechUtterance) {
        Task { @MainActor in VoiceLight.shared.spokeWord() }
    }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) { Task { @MainActor in self.done(u) } }

    /// 屏幕上的字 → 念得出来的一句：去掉引号、对勾、括号里的说明、网址和路径；步骤只念第一行，太长的在标点处断开
    static func spoken(_ text: String, _ kind: Kind) -> String {
        var s = text.replacingOccurrences(of: "✓", with: "")
        if kind == .step, let nl = s.firstIndex(of: "\n") { s = String(s[..<nl]) }
        func cut(_ pattern: String, _ with: String) { s = s.replacingOccurrences(of: pattern, with: with, options: .regularExpression) }
        cut(#"https?://[^\s，。、）)]+"#, "")
        cut(#"~?(/[^\s/，。、）)」]+){2,}/?"#, "")
        cut(#"（[^）]*）|\([^)]*\)"#, "")
        cut(#"[「」『』“”"*`_•🎙]"#, "")
        cut(#"\s*\n+\s*"#, "。")
        cut(#"[。\s]*。"#, "。")
        s = s.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "。：:，,")))
        let most = kind == .step ? 40 : 110
        if s.count > most {
            let head = String(s.prefix(most))
            s = head.lastIndex(where: { "。！？；，.!?;,".contains($0) }).map { String(head[..<$0]) } ?? head
        }
        return s
    }

    /// 这句话用哪个声音：按字认语言，那种语言用你选的（没选的见 Voices）
    static func voice(for text: String) -> AVSpeechSynthesisVoice? { Voices.voice(for: language(of: text)) }

    static func language(of text: String) -> String {
        let u = text.unicodeScalars
        if u.contains(where: { (0x3041...0x30FF).contains($0.value) }) { return "ja-JP" }
        if u.contains(where: { (0xAC00...0xD7A3).contains($0.value) }) { return "ko-KR" }
        if u.contains(where: { (0x0E00...0x0E7F).contains($0.value) }) { return "th-TH" }
        if u.contains(where: { (0x0400...0x04FF).contains($0.value) }) { return "ru-RU" }
        if u.contains(where: { (0x4E00...0x9FFF).contains($0.value) }) {
            if Voices.main.hasPrefix("ja") { return "ja-JP" }
            let zh = Locale.preferredLanguages.first { $0.hasPrefix("zh") } ?? "zh-Hans"
            return zh.contains("Hant") ? "zh-TW" : "zh-CN"
        }
        let first = Locale.preferredLanguages.first { !$0.hasPrefix("zh") && !$0.hasPrefix("ja") && !$0.hasPrefix("ko") } ?? "en-US"
        return String(first.prefix(2))
    }
}

// MARK: 是不是自己刚说的话（扬声器传回麦克风的）

enum Echo {
    /// 这台电脑的麦克风真的听到过它自己的声音（外放、麦克风离得近）。戴耳机、麦克风远的听不到
    nonisolated(unsafe) static var seen = false

    private static func plain(_ s: String) -> [Character] {
        let digits: [Character: Character] = ["零": "0", "一": "1", "二": "2", "两": "2", "三": "3", "四": "4", "五": "5", "六": "6", "七": "7", "八": "8", "九": "9"]
        return s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map { digits[Character($0)] ?? Character($0) }
    }

    /// 听到的字里，去掉自己刚说的那一段，剩下你说的（全是自己的：""）。听写会认错几个字，所以按「两个字两个字」顺着对：
    /// 连着 3 处以上对得上才算回声（你的话里也会有「改成」「保存」这种它刚说过的词），回声前面、后面的都是你说的
    static func yours(_ heard: String, spoken: String) -> String {
        let h = plain(heard), s = plain(spoken)
        guard !h.isEmpty, s.count >= 2 else { return heard }
        if h.count == 1 { return s.contains(h[0]) ? "" : heard }
        let n = h.count - 1, m = s.count - 1
        func same(_ i: Int, _ k: Int) -> Bool { h[i] == s[k] && h[i + 1] == s[k + 1] }
        // 一两个词（它问「中文还是英文？」，你答「中文」）：只有整句就是它说的那句、或者这台电脑真的会听到自己的声音，才当成回声
        if h.count <= 4 {
            let whole = spoken.components(separatedBy: CharacterSet(charactersIn: "。？！.?!\n ")).contains { plain($0) == h }
            return whole || seen && (0..<n).allSatisfy { i in (0..<m).contains { same(i, $0) } } ? "" : heard
        }
        var i = 0, pos = 0, first = -1, last = -1, miss = 0
        while i < n {
            var best = 0, at = 0
            for k in pos..<max(pos, m) {
                var r = 0
                while i + r < n && k + r < m && same(i + r, k + r) { r += 1 }
                if r > best { best = r; at = k }
            }
            if best >= (last >= 0 && miss <= 2 ? 1 : 3) {
                if first < 0 { first = i }
                if best >= 5 { seen = true }
                last = i + best
                i += best
                pos = at + best
                miss = 0
            } else { i += 1; miss += 1 }
        }
        guard first >= 0 else { return heard }
        // 第 a 到第 b 个字（只数字和字母）在原话里是哪一段
        func part(_ a: Int, _ b: Int) -> String {
            var k = 0
            var out = ""
            for c in heard {
                let real = c.unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) }
                if k >= a && k < b && (real || !out.isEmpty) { out.append(c) }
                if real { k += 1 }
            }
            return out
        }
        // 头尾上一两个字多半是认错的；是「停」这种口令才算你说的
        func mine(_ t: String) -> String { plain(t).count >= 4 || TalkWords.command(t) != nil ? t : "" }
        return mine(part(0, first)) + mine(part(last + 1, h.count))
    }
}

// MARK: 对话里的几句口令，和「说完了没有」

enum TalkWords {
    enum Command { case stop, goOn, quit }

    private static let fillers = #"^(嗯+|呃+|啊+|哎+|诶+|喂+|那个|好了?|好的|你|请|先|给我|uh|um|ok(ay)?|please|えっと|あの)+"#
    static func core(_ text: String) -> String {
        let s = text.lowercased().filter { c in c.unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) } }
        let t = s.replacingOccurrences(of: fillers, with: "", options: .regularExpression)
        return (t.isEmpty ? s : t).replacingOccurrences(of: #"(吧|啊|了|一下|呀|哦|please)$"#, with: "", options: .regularExpression)
    }

    /// 「停」常被听写成同音的「听」「挺」。整句就是一个口令才算：「停」「继续」「结束」。「停止共享」「继续上次的订单」是要做的事
    static func command(_ text: String) -> Command? {
        let s = core(text)
        if s.range(of: #"^([停听挺亭庭]+|[停听挺]下|停止|[停听挺]一[停听挺]?|[停听挺]住|暂[停听]|先[停听挺]|等一等|别动|别做|不要动|等等|等一?|慢着|打住|stop|pause|wait|holdon|止めて|ストップ|待って|멈춰|정지|잠깐|기다려|dừng|dừnglại|chờ|đợi|หยุด|รอ|para|pare|parar|detente|alto|espera|arrête|arrete|attends|stopp|halt|warte|стоп|стой|подожди|хватит|中止|정지|멈춰)+$"#, options: .regularExpression) != nil { return .stop }
        if s.range(of: #"^(继续|接着做?|接着来|往下|往下做|下一步|做好|我?弄好|我?点好|我?点完|可以|goon|continue|next|resume|続けて|次|계속|다음|tiếptục|tiếp|ต่อ|ทำต่อ|sigue|continúa|continua|siguiente|suivant|continuez|weiter|fortsetzen|дальше|продолжай|continue|próximo|繼續|接著做?)+$"#, options: .regularExpression) != nil { return .goOn }
        if s.range(of: #"^(结束|关掉|关闭|退出|算|取消|不用|不做|不要做|没事|没有|再见|拜拜|quit|cancel|nevermind|bye|終了|やめて|キャンセル|취소|끝|종료|그만|kếtthúc|hủy|thôi|จบ|ยกเลิก|เลิก|termina|cancela|salir|sair|annule|termine|quitte|beenden|abbrechen|ende|отмена|закончи|выход|結束|關掉|取消)+$"#, options: .regularExpression) != nil { return .quit }
        return nil
    }

    /// A partial transcript may only pause, never resume, cancel or execute a task.
    /// Use a narrow exact allowlist; homophones are only considered after finalization.
    static func earlyPause(_ text: String) -> Bool {
        ["stop", "pause", "holdon", "wait", "等", "等一等", "等等", "停", "停下", "暂停", "先停", "别动", "停止", "止めて", "ストップ", "待って"].contains(core(text))
    }

    /// 话还没说完的样子：停在「然后」「把」「就是」「嗯」、逗号上
    static func unfinished(_ text: String) -> Bool {
        let s = text.lowercased().trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "。.…")))
        if let c = s.last, "，、,：:；".contains(c) { return true }
        return s.range(of: #"(然后|接着|而且|还有|以及|并且|或者|但是|因为|所以|如果|就是|那个|这个|比如|比如说|帮我|请|把|给|在|到|和|跟|用|从|向|对|让|改成|换成|叫|嗯|呃|额|啊|and|then|the|a|to|with|of|in|for|but|or|uh|um|を|に|が|は|と|で|の|から|それから|あと)$"#,
                       options: .regularExpression) != nil
    }

    /// 停了多久算说完：一般 1.1 秒；口令 0.35 秒；像没说完的 2.4 秒。声音一直不小（周围吵）的，字停 3 秒也算
    static func ended(_ text: String, textIdle: Double, soundIdle: Double) -> Bool {
        if command(text) != nil { return textIdle > 0.35 && soundIdle > 0.3 }
        if unfinished(text) { return textIdle > 1.6 && soundIdle > 2.4 || textIdle > 5 }
        return textIdle > 0.7 && soundIdle > 1.1 || textIdle > 3
    }

    /// 「嗯」「啊」这种不算：至少两个字
    static func worthAsking(_ text: String) -> Bool {
        core(text).count >= 2 && text.range(of: #"^[嗯呃啊哦哎诶额，。、\s]+$"#, options: .regularExpression) == nil
    }
}

// MARK: 一直开着的麦克风，一句一句交出来

final class Talk {
    private(set) var on = false
    /// 麦克风真的在收音了
    private(set) var liveAt: Date?
    /// 正在说的这一句（去掉了回声）
    private(set) var heard = ""
    /// 按住说话：松开以前不管停多久都不算说完
    var held = false
    /// 多久没人说话就关麦克风；nil：一直开着（正在做任务）
    var idleLimit: Double? { didSet { if idleLimit != oldValue { quietSince = Date() } } }

    var onPartial: ((String) -> Void)?
    var onUtterance: ((String) -> Void)?
    var onLevel: ((Float) -> Void)?
    var onLive: (() -> Void)?
    var onDownloading: (() -> Void)?
    var onFailed: ((Error) -> Void)?
    /// 自己关了：true 是麦克风一点声音都没有，false 是好一会儿没人说话
    var onIdle: ((Bool) -> Void)?

    private var voice = VoiceInput()
    private var raw = ""
    private var changedAt = Date.distantPast
    private var quietSince = Date()
    private var timer: Timer?
    private var cutting = false
    private var starting: Task<Void, Never>?
    private var run = 0
    /// 这一句从什么时候开始听到字的
    private var startedAt: Date?
    /// 现在可能混进来的、它自己的话：按住键说的、它说完 0.7 秒以后才开始的，都是你说的
    private var echoNow: String {
        if held { return "" }
        if let s = startedAt, !Speaker.shared.speaking, s > Speaker.shared.quietAt.addingTimeInterval(0.7) { return "" }
        return Speaker.shared.audible
    }
    static var onRawForTest: ((String) -> Void)?
    /// 等着被叫名字的那一个（WakeWord）：安静时不认字，听到了什么也不写日志
    var quiet = false
    var buffers: Int { voice.stats.buffers }

    func start() {
        guard !on else { return }
        on = true
        run += 1
        let id = run
        raw = ""
        heard = ""
        liveAt = nil
        cutting = false
        quietSince = Date()
        let v = VoiceInput()
        voice = v
        v.gated = quiet
        v.onText = { [weak self] t in if let self, self.run == id, self.on { self.got(t) } }
        v.onLevel = { [weak self] l in if let self, self.run == id, self.on { self.onLevel?(l) } }
        v.onDownloading = { [weak self] in if let self, self.run == id, self.on { self.onDownloading?() } }
        starting = Task { @MainActor [weak self] in
            do {
                try await v.start(keepGoing: true)
                guard let self, self.run == id, self.on else { await v.cancel(); return }
                self.liveAt = Date()
                self.quietSince = Date()
                self.onLive?()
            } catch {
                guard let self, self.run == id else { return }
                guideLog.error("voice did not start: \(error.localizedDescription, privacy: .public)")
                self.stop()
                self.onFailed?(error)
            }
        }
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        guard on else { return }
        on = false
        run += 1
        held = false
        heard = ""
        raw = ""
        liveAt = nil
        timer?.invalidate()
        timer = nil
        let v = voice
        Task { await v.cancel() }
    }

    private func got(_ text: String) {
        guard text != raw else { return }
        if raw.isEmpty || startedAt == nil { startedAt = Date() }
        raw = text
        changedAt = Date()
        Self.onRawForTest?(text)
        let mine = echoNow
        let now = mine.trimmingCharacters(in: .whitespaces).isEmpty ? text : Echo.yours(text, spoken: mine)
        guard now != heard else { return }
        heard = now
        if !now.isEmpty {
            quietSince = Date()
            onPartial?(now)
        }
    }

    private func tick() {
        guard on, let live = liveAt, !cutting else { return }
        let s = voice.stats
        let since = Date().timeIntervalSince(live)
        if since > 3 && (s.buffers == 0 || s.peakDB < VoiceInput.deadDB) { stop(); onIdle?(true); return }
        if held { return }
        let textIdle = Date().timeIntervalSince(changedAt)
        let soundIdle = s.lastLoud.map { Date().timeIntervalSince($0) } ?? .infinity
        if !raw.isEmpty {
            // 只听到自己的回声：等自己说完，把这一段扔掉
            if heard.isEmpty { if !Speaker.shared.speaking && textIdle > 0.5 { finish(drop: true) }; return }
            if TalkWords.ended(heard, textIdle: textIdle, soundIdle: soundIdle) { finish(drop: false) }
            return
        }
        if Speaker.shared.speaking { quietSince = Date() }
        if let m = idleLimit, Date().timeIntervalSince(quietSince) > m { stop(); onIdle?(false) }
    }

    /// 说完了（停下来了、松手了、按了回车、双击了 Control）
    func flush() {
        defer { held = false }
        guard on, !cutting else { return }
        if liveAt != nil { finish(drop: false) }
    }

    /// 这一句到此为止：转完最后几个字交出去，麦克风接着开着
    private func finish(drop: Bool) {
        cutting = true
        let id = run
        let before = heard
        let v = voice
        let mine = echoNow
        startedAt = nil
        Task { @MainActor [weak self] in
            let whole = await v.cut()
            guard let self, self.run == id, self.on else { return }
            self.cutting = false
            self.raw = ""
            self.heard = ""
            self.quietSince = Date()
            guard !drop else { return }
            let clean = mine.trimmingCharacters(in: .whitespaces).isEmpty ? whole : Echo.yours(whole, spoken: mine)
            let text = (clean.isEmpty ? before : clean).trimmingCharacters(in: .whitespacesAndNewlines)
            if !self.quiet { guideLog.notice("heard one sentence: \(text.count) chars") }
            self.onUtterance?(text)
        }
    }

    /// 不要这一句了（你开始打字）
    func dropWords() { if on, !raw.isEmpty, !cutting { finish(drop: true) } }
}
