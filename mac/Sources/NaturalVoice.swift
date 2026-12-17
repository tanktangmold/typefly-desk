import AppKit
import AVFoundation

// MARK: - 自然的声音：六个有名字的人（Kokoro，在这台 Mac 上生成，不上传）
//
// 中文、英文（和中英夹着说）用它；日文、韩文等用系统里那种语言最自然的声音，男女和你选的一样。
// 一句话按标点切成几段：第一段生成好就开口，边念边生成后面的；「好的」这类短句提前备好，马上就说。

struct VoicePerson: Equatable {
    let id: String, sid: Int32, name: String, style: String, woman: Bool
    /// 念英文整句时用母语是英文的人（中文的人念英文有口音）；nil：没有合适的，用系统的英文声音（男声女声对得上）
    var english: Int32? { ["zhixia": 2, "xiaoqing": 0, "xiaoman": 1][id] }
    func sid(for text: String) -> Int32 { Speaker.language(of: text).hasPrefix("en") ? english ?? sid : sid }
    static var all: [VoicePerson] { [
        VoicePerson(id: "zhixia", sid: 22, name: String(localized: "知夏"), style: String(localized: "商务，沉稳"), woman: true),
        VoicePerson(id: "xiaoqing", sid: 18, name: String(localized: "晓晴"), style: String(localized: "热情，亲切"), woman: true),
        VoicePerson(id: "xiaoman", sid: 36, name: String(localized: "小满"), style: String(localized: "有活力"), woman: true),
        VoicePerson(id: "zhiyuan", sid: 68, name: String(localized: "知远"), style: String(localized: "商务，沉稳"), woman: false),
        VoicePerson(id: "haoran", sid: 61, name: String(localized: "浩然"), style: String(localized: "热情，亲切"), woman: false),
        VoicePerson(id: "zixuan", sid: 77, name: String(localized: "子轩"), style: String(localized: "有活力"), woman: false),
    ] }
    /// 选了谁；"system"：用系统的声音
    static var chosen: VoicePerson? {
        get { let id = UserDefaults.standard.string(forKey: "voicePerson") ?? "xiaoqing"; return all.first { $0.id == id } }
        set { UserDefaults.standard.set(newValue?.id ?? "system", forKey: "voicePerson") }
    }
}

final class NaturalVoice: @unchecked Sendable {
    static let shared = NaturalVoice()

    // MARK: 声音包

    static let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Typefly Guide/Voices/kokoro-v1.1", isDirectory: true)
    static let files = ["model.onnx", "voices.bin", "tokens.txt", "lexicon-us-en.txt", "lexicon-zh.txt", "date-zh.fst", "number-zh.fst", "phone-zh.fst", "LICENSE"]
    static var installed: Bool { files.allSatisfy { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) } }

    /// 这句话能不能用它念：装了声音包、选的是人（不是「系统的声音」）、是中文或英文
    static func canSay(_ text: String) -> Bool {
        guard let p = VoicePerson.chosen, installed else { return false }
        let l = Speaker.language(of: text)
        return l.hasPrefix("zh") || l.hasPrefix("en") && p.english != nil
    }

    // MARK: 生成

    private let queue = DispatchQueue(label: "guide.voice", qos: .userInitiated)
    private var tts: OpaquePointer?
    private var rate = 24000.0
    private var words: Set<Substring> = []
    private var lexiconText = ""
    private var unload: DispatchWorkItem?
    /// 短句（「好的」「在呢」）生成过的留着
    private var cache: [String: [Float]] = [:]
    private let lock = NSLock()
    private var turn = 0

    /// 先装进内存、备好几句短的（开始听的时候就叫）
    func warmUp(_ phrases: [String] = []) {
        guard Self.installed, let p = VoicePerson.chosen else { return }
        queue.async { [self] in
            guard load() else { return }
            for t in phrases { _ = make(t, p.sid(for: t)) }
        }
    }

    private func load() -> Bool {
        keepForAWhile()
        if tts != nil { return true }
        let t0 = Date()
        func path(_ n: String) -> String { Self.folder.appendingPathComponent(n).path }
        let texts = [path("model.onnx"), path("voices.bin"), path("tokens.txt"), path("lexicon-us-en.txt") + "," + path("lexicon-zh.txt"),
                     [path("date-zh.fst"), path("number-zh.fst"), path("phone-zh.fst")].joined(separator: ","), "cpu"]
        let c = texts.map { strdup($0) }
        defer { c.forEach { free($0) } }
        var k = SherpaOnnxOfflineTtsConfig()
        k.model.kokoro.model = UnsafePointer(c[0]); k.model.kokoro.voices = UnsafePointer(c[1]); k.model.kokoro.tokens = UnsafePointer(c[2])
        k.model.kokoro.lexicon = UnsafePointer(c[3]); k.model.kokoro.length_scale = 1
        k.rule_fsts = UnsafePointer(c[4]); k.model.provider = UnsafePointer(c[5])
        k.model.num_threads = Int32(min(6, max(2, ProcessInfo.processInfo.activeProcessorCount / 2)))
        k.max_num_sentences = 1
        tts = SherpaOnnxCreateOfflineTts(&k)
        guard let tts else { guideLog.error("voice: the voice pack did not load"); return false }
        rate = Double(SherpaOnnxOfflineTtsSampleRate(tts))
        if words.isEmpty, let s = try? String(contentsOfFile: path("lexicon-us-en.txt"), encoding: .utf8) {
            lexiconText = s
            words = Set(s.split(separator: "\n").compactMap { $0.split(separator: " ", maxSplits: 1).first })
        }
        guideLog.notice("voice: natural voice ready in \(Date().timeIntervalSince(t0), format: .fixed(precision: 2)) s")
        return true
    }
    /// 10 分钟没说话：从内存里拿掉
    private func keepForAWhile() {
        unload?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self, let t = self.tts else { return }
            SherpaOnnxDestroyOfflineTts(t)
            self.tts = nil; self.words = []; self.lexiconText = ""
            guideLog.notice("voice: natural voice put away")
        }
        unload = w
        queue.asyncAfter(deadline: .now() + 600, execute: w)
    }

    /// 一段字 → 声音（只在 queue 上）
    private func make(_ text: String, _ sid: Int32) -> [Float] {
        let key = "\(sid) \(text)"
        if let c = cache[key] { return c }
        guard load(), let tts else { return [] }
        var g = SherpaOnnxGenerationConfig()
        g.speed = 1.08; g.sid = sid; g.silence_scale = 0.2
        guard let a = SherpaOnnxOfflineTtsGenerateWithConfig(tts, Self.readable(text, words: words), &g, nil, nil) else { return [] }
        defer { SherpaOnnxDestroyOfflineTtsGeneratedAudio(a) }
        var out = Array(UnsafeBufferPointer(start: a.pointee.samples, count: Int(a.pointee.n)))
        // 每个人一样响；头尾的空白去掉
        let loud = out.filter { abs($0) > 0.01 }
        if loud.count > 200 {
            let rms = (loud.reduce(Float(0)) { $0 + $1 * $1 } / Float(loud.count)).squareRoot(), peak = out.lazy.map { abs($0) }.max() ?? 1
            let gain = min(0.14 / max(rms, 0.001), 0.95 / max(peak, 0.001))
            for i in out.indices { out[i] *= gain }
        }
        if let a0 = out.firstIndex(where: { abs($0) > 0.006 }), let b0 = out.lastIndex(where: { abs($0) > 0.006 }) {
            out = Array(out[max(0, a0 - 480)...min(out.count - 1, b0 + 1400)])
        }
        if text.count <= 12 { if cache.count > 80 { cache = [:] }; cache[key] = out }
        return out
    }

    /// 词典里没有的英文词（Typefly、GitHub）：原来会整个跳过不念。按大小写、再按认识的词拆开；拆不开的一个字母一个字母念
    static func readable(_ text: String, words: Set<Substring>) -> String {
        guard !words.isEmpty else { return text }
        var out = "", word = ""
        func flush() {
            defer { word = "" }
            guard !word.isEmpty else { return }
            if words.contains(Substring(word.lowercased())) { out += word; return }
            var parts: [String] = [], cur = ""
            for c in word {
                if c.isUppercase, let l = cur.last, l.isLowercase { parts.append(cur); cur = "" }
                cur.append(c)
            }
            parts.append(cur)
            out += parts.map { split($0.lowercased(), words) ?? $0.map(String.init).joined(separator: " ") }.joined(separator: " ")
        }
        for c in text {
            if c.isASCII && c.isLetter || (c == "'" && !word.isEmpty) { word.append(c) } else { flush(); out.append(c) }
        }
        flush()
        return out
    }
    private static func split(_ w: String, _ words: Set<Substring>) -> String? {
        if words.contains(Substring(w)) { return w }
        guard w.count >= 5 else { return nil }
        // 前后两段都认识（type + fly、face + book），前一段越长越好
        for k in stride(from: w.count - 2, through: 2, by: -1) {
            let a = w.prefix(k), b = w.dropFirst(k)
            if words.contains(a), words.contains(b), a.count >= 3 || b.count >= 4 { return a + " " + b }
        }
        return nil
    }

    /// 切成一段段：第一段短（早开口），后面的长一点（语气连贯）
    static func pieces(_ text: String) -> [String] {
        var out: [String] = [], cur = ""
        for c in text {
            cur.append(c)
            let end = "。！？!?；;\n".contains(c), pause = "，,、：:".contains(c)
            if end && cur.count >= 2 || pause && cur.count >= (out.isEmpty ? 6 : 22) { out.append(cur); cur = "" }
        }
        if cur.contains(where: { $0.isLetter || $0.isNumber }) { out.append(cur) } else if !out.isEmpty { out[out.count - 1] += cur }
        return out.filter { $0.contains { $0.isLetter || $0.isNumber } }
    }

    // MARK: 念出来

    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?

    /// 念一句。onEnd：念完了，或者被打断、念不了（ok 是 false：换系统的声音念）
    func say(_ text: String, onSound: @escaping @MainActor (Double) -> Void, onEnd: @escaping @MainActor (Bool) -> Void) {
        guard let p = VoicePerson.chosen else { Task { @MainActor in onEnd(false) }; return }
        lock.lock(); turn += 1; let mine = turn; lock.unlock()
        let parts = Self.pieces(text), t0 = Date(), who = p.sid(for: text)
        queue.async { [self] in
            var started = false, total = 0.0
            guard !parts.isEmpty, load() else { Task { @MainActor in if self.current(mine) { onEnd(false) } }; return }
            let left = DispatchGroup()
            for part in parts {
                guard current(mine) else { break }
                let s = make(part, who)
                guard current(mine), !s.isEmpty else { continue }
                guard let node = play(), let f = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
                      let b = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: AVAudioFrameCount(s.count)) else { break }
                b.frameLength = AVAudioFrameCount(s.count)
                s.withUnsafeBufferPointer { b.floatChannelData![0].update(from: $0.baseAddress!, count: s.count) }
                if !started { guideLog.notice("voice: speaking after \(Date().timeIntervalSince(t0), format: .fixed(precision: 2)) s") }
                started = true
                left.enter()
                let long = Double(s.count) / rate
                total += long
                node.scheduleBuffer(b, completionCallbackType: .dataPlayedBack) { _ in left.leave() }
                Task { @MainActor in onSound(long); Self.onSoundForTest?(long) }
            }
            let ok = started
            // 念完了说一声；换了耳机、声音输出断了，收不到「念完了」：多等 3 秒也算完
            nonisolated(unsafe) var told = false
            let tell = { [self] in MainActor.assumeIsolated { if !told { told = true; if current(mine) { onEnd(ok); rest(mine) } } } }
            left.notify(queue: .main, execute: tell)
            DispatchQueue.main.asyncAfter(deadline: .now() + total + 3, execute: tell)
        }
    }
    private func current(_ t: Int) -> Bool { lock.lock(); defer { lock.unlock() }; return t == turn }

    /// 马上停
    func stop() {
        lock.lock(); turn += 1; let p = player, mine = turn; lock.unlock()
        p?.stop()
        rest(mine)
    }
    /// 20 秒没再说话：把声音输出关掉（一直开着费电，Mac 也睡不着）
    private func rest(_ t: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [self] in
            lock.lock(); defer { lock.unlock() }
            guard t == turn else { return }
            engine?.stop()
            engine = nil; player = nil
        }
    }
    /// 测试用：音量、出声时说一声
    nonisolated(unsafe) static var volume: Float = 1
    nonisolated(unsafe) static var onSoundForTest: ((Double) -> Void)?

    private func play() -> AVAudioPlayerNode? {
        lock.lock(); defer { lock.unlock() }
        if engine == nil || engine?.isRunning == false {
            let e = AVAudioEngine(), n = AVAudioPlayerNode()
            e.attach(n)
            e.connect(n, to: e.mainMixerNode, format: AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1))
            do { try e.start() } catch { guideLog.error("voice: no sound output (\(error.localizedDescription, privacy: .public))"); return nil }
            e.mainMixerNode.outputVolume = Self.volume
            engine = e; player = n
        }
        if player?.isPlaying == false { player?.play() }
        return player
    }

    /// 测试用：生成一句，不出声
    func samples(_ text: String) async -> ([Float], Double) {
        await withCheckedContinuation { c in
            queue.async { [self] in
                let s = Self.pieces(text).flatMap { make($0, VoicePerson.chosen?.sid(for: text) ?? 18) }
                c.resume(returning: (s, rate))
            }
        }
    }
}

// MARK: - 下载声音包（约 350 MB，一次就好；Kokoro-82M-v1.1-zh，Apache-2.0）

@MainActor final class VoicePack: NSObject, URLSessionDownloadDelegate {
    static let shared = VoicePack()
    static let source = URL(string: "https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/kokoro-multi-lang-v1_1.tar.bz2")!
    nonisolated static let sha256 = "b78e1ac42b852e839cceaafbe88f66806bf5860992d1d7b9a3f2ad1198427aed"
    private(set) var percent: Int?
    private(set) var problem = ""
    var onChange: (() -> Void)?
    private var task: URLSessionDownloadTask?

    func download() {
        guard task == nil, !NaturalVoice.installed else { return }
        problem = ""; percent = 0
        let s = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: .main)
        task = s.downloadTask(with: Self.source)
        task?.resume()
        onChange?()
    }
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData: Int64, totalBytesWritten done: Int64, totalBytesExpectedToWrite all: Int64) {
        let p = all > 0 ? Int(done * 100 / all) : 0
        MainActor.assumeIsolated { if p != percent { percent = p; onChange?() } }
    }
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo at: URL) {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("typefly-voice-\(UUID().uuidString)", isDirectory: true)
        let file = tmp.appendingPathComponent("pack.tar.bz2")
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        try? FileManager.default.moveItem(at: at, to: file)
        Task.detached {
            let bad = Self.unpack(file, in: tmp)
            try? FileManager.default.removeItem(at: tmp)
            await MainActor.run { self.finish(bad) }
        }
    }
    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { MainActor.assumeIsolated { finish(error.localizedDescription) } }
    }
    private func finish(_ bad: String?) {
        task = nil; percent = nil; problem = bad ?? ""
        guideLog.notice("voice pack: \(bad == nil ? "installed" : "failed", privacy: .public)")
        if bad == nil { NaturalVoice.shared.warmUp() }
        onChange?()
    }
    /// 核对、解开，只留要用的几个文件。回来 nil 是好了
    nonisolated static func unpack(_ file: URL, in tmp: URL) -> String? {
        func run(_ tool: String, _ args: [String]) -> (Int32, String) {
            let p = Process(), o = Pipe()
            p.executableURL = URL(fileURLWithPath: tool); p.arguments = args; p.standardOutput = o; p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return (-1, "") }
            let d = o.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
            return (p.terminationStatus, String(decoding: d, as: UTF8.self))
        }
        guard run("/usr/bin/shasum", ["-a", "256", file.path]).1.hasPrefix(sha256) else { return String(localized: "下载的声音包不完整，再试一次") }
        guard run("/usr/bin/tar", ["xjf", file.path, "-C", tmp.path]).0 == 0 else { return String(localized: "声音包解不开") }
        let from = tmp.appendingPathComponent("kokoro-multi-lang-v1_1"), fm = FileManager.default
        do {
            try? fm.removeItem(at: NaturalVoice.folder)
            try fm.createDirectory(at: NaturalVoice.folder, withIntermediateDirectories: true)
            for f in NaturalVoice.files { try fm.moveItem(at: from.appendingPathComponent(f), to: NaturalVoice.folder.appendingPathComponent(f)) }
        } catch { return error.localizedDescription }
        return nil
    }
}
