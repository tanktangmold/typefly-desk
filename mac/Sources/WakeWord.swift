import AppKit
import AVFoundation

// MARK: - 「呼叫小飞，帮我……」：不用按键，一叫就来
//
// 打开以后，向导没在用的时候麦克风一直开着，只在这台 Mac 上认字，不上传、不保存，没叫它的话听完就扔。
// 安静的时候不认字（只看音量），几乎不占电脑；锁屏、合上盖子时不听。向导打开以后交给平常的语音对话。

@MainActor final class WakeWord {
    static let shared = WakeWord()
    static var on: Bool {
        get { UserDefaults.standard.bool(forKey: "wakeWord") }
        set { UserDefaults.standard.set(newValue, forKey: "wakeWord"); shared.refresh() }
    }
    /// 开发用：当成打开了（不改你的设置）
    static var forTest = false

    private let talk = Talk()
    private var locked = false
    private var begun = false
    /// 已经叫了名字，后面的话还没说完
    private var called = false
    private var retry: Task<Void, Never>?
    private var watch: Timer?
    private var lastBuffers = -1
    var listening: Bool { talk.on && talk.liveAt != nil }

    func begin() {
        guard !begun else { refresh(); return }
        begun = true
        talk.quiet = true
        talk.onPartial = { [weak self] t in
            guard let self, let rest = Self.rest(of: t) else { return }
            if !self.called { self.called = true; guideLog.notice("wake word: called") }
            ScreenGuide.shared.calledByName(rest)
        }
        talk.onUtterance = { [weak self] t in
            guard let self else { return }
            let rest = Self.rest(of: t), was = self.called
            self.called = false
            guard rest != nil || was else { return }
            self.talk.stop()
            ScreenGuide.shared.wokenUp(rest ?? "")
        }
        talk.onIdle = { [weak self] _ in self?.again(after: 60) }
        talk.onFailed = { [weak self] _ in self?.again(after: 60) }
        let d = DistributedNotificationCenter.default()
        d.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { _ in MainActor.assumeIsolated { WakeWord.shared.locked = true; WakeWord.shared.refresh() } }
        d.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { _ in MainActor.assumeIsolated { WakeWord.shared.locked = false; WakeWord.shared.refresh() } }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { WakeWord.shared.talk.stop(); WakeWord.shared.again(after: 2) }
        }
        // 换了麦克风、拔了耳机：声音不再进来了，重新开
        watch = Timer.scheduledTimer(withTimeInterval: 8, repeats: true) { _ in
            MainActor.assumeIsolated {
                let w = WakeWord.shared
                guard w.listening else { w.lastBuffers = -1; return }
                let n = w.talk.buffers
                if n == w.lastBuffers { guideLog.notice("wake word: the microphone went quiet, starting again"); w.talk.stop(); w.again(after: 1) }
                w.lastBuffers = n
            }
        }
        refresh()
    }

    /// 该听就听，不该听就关（开关、向导开着没有、锁没锁屏）
    func refresh() {
        guard begun else { return }
        if called && talk.on { return }
        let want = (Self.on || Self.forTest) && !locked && !ScreenGuide.shared.active && (Self.forTest || !VoiceInput.needsPermission)
        if want && !talk.on { talk.start(); guideLog.notice("wake word: listening") }
        if !want && talk.on { talk.stop(); guideLog.notice("wake word: not listening") }
    }
    private func again(after s: Double) {
        retry?.cancel()
        retry = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000))
            if !Task.isCancelled { self?.refresh() }
        }
    }

    // MARK: 叫的是不是它

    /// 叫了它的名字：回来名字后面的话（只叫了名字是 ""）；没叫它是 nil。
    /// 听写常把名字写成同音字（呼叫小菲、胡椒小飞、呼叫晓非），所以按读音对
    nonisolated static func rest(of text: String) -> String? {
        let chars = Array(text)
        let sound = chars.map(reading)
        let real = sound.indices.filter { !sound[$0].isEmpty }
        func match(_ want: [Set<String>]) -> Int? {
            guard real.count >= want.count else { return nil }
            for s in stride(from: real.count - want.count, through: 0, by: -1) where want.indices.allSatisfy({ want[$0].contains(sound[real[s + $0]]) }) {
                return real[s + want.count - 1]
            }
            return nil
        }
        let xiao: Set<String> = ["xiao", "shao"], fei: Set<String> = ["fei", "hui"]
        for want in [[["hu", "fu", "wu"], ["jiao", "qiao", "jie"], xiao, fei], [xiao, ["fei"], xiao, ["fei"]], [["hei", "hai", "wei"], xiao, ["fei"]]] as [[Set<String>]] {
            if let end = match(want) { return after(chars, end + 1) }
        }
        if let r = text.range(of: #"\b(hey|hi|ok|okay|call|oye|hola|eh|hé|hallo|ei|oi|olá)[, ]+(type ?fly|xiao ?fei|shao ?fei|faye?)\b|(ヘイ|ねえ|ねぇ)?[、 ]?タイプ ?フライ|シャオフェイ|小飛|(헤이|해이) ?타(입|이프) ?플라이|(эй|хей) ?тайп ?флай|(เฮ้|เฮ) ?ไทป์ ?ฟลาย"#, options: [.regularExpression, .caseInsensitive]) {
            return after(Array(text[r.upperBound...]), 0)
        }
        return nil
    }
    nonisolated private static func after(_ c: [Character], _ i: Int) -> String {
        var s = String(c[min(i, c.count)...])
        let skip = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "，。、！？,.!?：:~…"))
        s = s.trimmingCharacters(in: skip)
        // 「小飞啊，帮我……」
        while let f = s.first, "啊呀哦嗯呢吧".contains(f) { s = String(s.dropFirst()).trimmingCharacters(in: skip) }
        return s
    }
    nonisolated(unsafe) private static var known: [Character: String] = [:]
    nonisolated private static func reading(_ c: Character) -> String {
        if let k = known[c] { return k }
        guard let u = c.unicodeScalars.first, (0x4E00...0x9FFF).contains(u.value) else { return "" }
        let p = String(c).applyingTransform(.mandarinToLatin, reverse: false)?.applyingTransform(.stripDiacritics, reverse: false)?.lowercased() ?? ""
        known[c] = p
        return p
    }
}
