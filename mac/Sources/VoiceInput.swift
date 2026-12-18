import AVFoundation
import CoreAudio
import Speech
import os

// MARK: - 语音提问：按住 ⌃⌥G 说话，或点提问框里的麦克风
//
// 声音交给这台 Mac 上的听写模型（Speech 框架的 DictationTranscriber，和系统听写同一套），在本机转成文字：
// 不上传、不保存。只要「麦克风」权限（只给这个扩展），不要「语音识别」权限。
// 用的是 系统设置 › 声音 › 输入 里选的那个麦克风；它一点声音都没有（没插好、选错了）时，提问框里直接说出来、给去哪换。
// 语言跟系统的首选语言走（简体中文、繁体中文、粤语、日语、英语……）；第一次用某个语言时，系统会先下载它的听写模型。
// 日志只记麦克风、格式、音量、字数和花了多久，不记说了什么：
// log stream --predicate 'subsystem == "com.tank.Typefly.Guide"'

let voiceLog = Logger(subsystem: "com.tank.Typefly.Guide", category: "voice")

final class VoiceInput: @unchecked Sendable {
    enum Failure: LocalizedError {
        case micDenied, noMic, noLanguage, failed(String)
        var errorDescription: String? {
            switch self {
            case .micDenied: return String(localized: "要先允许「Typefly Desk」用麦克风：系统设置 › 隐私与安全性 › 麦克风 › 打开它。")
            case .noMic: return String(localized: "找不到麦克风：插上带麦克风的耳机，或者连上 AirPods 再试。")
            case .noLanguage: return String(localized: "这台 Mac 的听写还不支持系统的首选语言。")
            case .failed(let m): return m
            }
        }
    }

    static let micSettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!
    /// 系统设置 › 声音 › 输入：用哪个麦克风
    static let soundInputURL = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension?input")!

    /// 比屋里的底噪（最近 5 秒最安静的一段）高 9 dB 以上、并且高过 -50 dB，算有人在说话。
    /// 底噪各家差很多：这台 Mac mini 的耳机麦克风光是底噪就有 -45 dB 上下，安静的房间里 -70 dB
    static let speechAboveNoiseDB: Float = 9
    static let quietestSpeechDB: Float = -50
    /// 一直低于这个：麦克风根本没有声音进来（没插好、选错了）
    static let deadDB: Float = -90

    /// 还没问过麦克风权限：这次开始听会先弹系统的提示
    static var needsPermission: Bool { fakeSpeech == nil && AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined }

    /// 边说边出字（在主线程上调用）
    var onText: ((String) -> Void)?
    /// 声音大小 0…1，大约每秒 20 次（在主线程上调用）
    var onLevel: ((Float) -> Void)?
    /// 第一次用这个语言，正在下载听写模型（在主线程上调用）
    var onDownloading: (() -> Void)?

    private var engine: AVAudioEngine?

    /// 开发用：open -n -a "Typefly Guide" --args --echo-test 结果.txt —— 真的出声、真的用麦克风：它自己说的话会被听成多少字（念两遍）
    static func runEchoTest(output: String) async {
        var lines = ["mic: \(micName()), permission \(AVCaptureDevice.authorizationStatus(for: .audio).rawValue)"] {
            didSet { try? lines.joined(separator: "\n").write(toFile: output + ".part", atomically: true, encoding: .utf8) }
        }
        lines.append("begin")
        for round in 1...2 {
            let v = VoiceInput()
            do {
                let t0 = Date()
                try await v.start(keepGoing: true)
                let took = Date().timeIntervalSince(t0)
                lines.append("mic on (\(round))")
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                let quiet = v.stats
                let synth = AVSpeechSynthesizer(), u = AVSpeechUtterance(string: "好的，我把库存改成二十，然后点保存。")
                u.voice = Speaker.voice(for: u.speechString)
                await MainActor.run { synth.speak(u) }
                try? await Task.sleep(nanoseconds: 5_500_000_000)
                let s = v.stats
                lines.append("spoken, cutting")
                let heard = await v.cut()
                let left = Echo.yours(heard, spoken: u.speechString)
                lines.append(String(format: "round %d: started in %.2f s, noise %.0f dB, peak %.0f dB (before speaking %.0f), heard %d chars of its own 15, after the echo filter %d",
                                    round, took, s.noiseDB, s.peakDB, quiet.peakDB, heard.count, left.count))
                await v.cancel()
            } catch { lines.append("\(round): \(error)") }
            try? await Task.sleep(nanoseconds: 800_000_000)
        }
        try? lines.joined(separator: "\n").write(toFile: output, atomically: true, encoding: .utf8)
    }
    private var analyzer: SpeechAnalyzer?
    private var results: Task<String, Never>?
    private let lock = NSLock()
    private var _feeder: Feeder?
    private var feeder: Feeder? {
        get { lock.lock(); defer { lock.unlock() }; return _feeder }
        set { lock.lock(); _feeder = newValue; lock.unlock() }
    }

    /// 这次开始听以后收到的声音（主线程上随时可以看）
    var stats: Feeder.Stats {
        if Self.fakeSpeech != nil {
            return Feeder.Stats(buffers: Self.fakeMicOn ? 20 : 0, peakDB: -30, lastDB: -40, noiseDB: -60, lastLoud: fakeHeard.isEmpty ? nil : Date())
        }
        return feeder?.stats ?? Feeder.Stats()
    }

    // 开发用（--auto-voice-test）：假的麦克风
    /// 设了就不开麦克风：开始听以后一点一点「听到」这句话（"" 是一直没人说话）
    static var fakeSpeech: String?
    /// 假的麦克风现在开着没有
    private(set) static var fakeMicOn = false
    private var fakeTimer: Timer?
    private var fakeHeard = ""

    @MainActor private func startFake(_ text: String) {
        Self.fakeMicOn = true
        fakeHeard = ""
        var chars = Array(text), said = text
        var n = 0
        let onText = self.onText, onLevel = self.onLevel
        fakeTimer?.invalidate()
        fakeTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
            guard let self else { return }
            onLevel?(0.5)
            // 连续听：换了一句，就接着「说」那一句
            if let next = Self.fakeSpeech, next != said { said = next; chars = Array(next); n = 0; self.fakeHeard = "" }
            guard n < chars.count else { return }
            n = min(chars.count, n + 2)
            self.fakeHeard = String(chars[..<n])
            onText?(self.fakeHeard)
        }
    }

    @MainActor private func stopFake() {
        fakeTimer?.invalidate()
        fakeTimer = nil
        Self.fakeMicOn = false
    }

    /// 已经认定的字、还在变的字（连续听的时候一句一句地清）
    private final class Words: @unchecked Sendable {
        let lock = NSLock()
        var settled = "", pending = ""
        var text: String { (settled + pending).trimmingCharacters(in: .whitespacesAndNewlines) }
    }
    private var words = Words()

    /// 没人说话时不往听写里送声音（一直等着被叫名字时用：省电）
    var gated = false

    /// 连续听：这一句说完了，把最后几个字转完交出来，麦克风接着开着，下一句从头算。最多等 0.8 秒
    func cut() async -> String {
        if Self.fakeSpeech != nil { let t = fakeHeard; fakeHeard = ""; return t }
        let w = words
        guard let analyzer else { return "" }
        _ = await Self.wait(atMost: 0.8) { try? await analyzer.finalize(through: nil); return true }
        try? await Task.sleep(nanoseconds: 60_000_000)
        w.lock.lock()
        defer { w.lock.unlock() }
        let t = w.text
        w.settled = ""
        w.pending = ""
        return t
    }

    /// 开发用（--talk-live）：假的麦克风里放的录音。一直有很轻的底噪，play 进来的按真实速度放
    static var fakeClips: FakeMic?
    final class FakeMic: @unchecked Sendable {
        let lock = NSLock()
        private var queue: [Float] = []
        let rate: Double
        init(rate: Double) { self.rate = rate }
        /// 和正在放的混在一起（它的回声、你的话会同时响）
        func play(_ s: [Float]) {
            lock.lock()
            if queue.count < s.count { queue += [Float](repeating: 0, count: s.count - queue.count) }
            for (i, v) in s.enumerated() { queue[i] += v }
            lock.unlock()
        }
        /// 它自己的声音从扬声器传回来：一句顶一句，它闭嘴就没有了
        var echo: [Float] {
            get { lock.lock(); defer { lock.unlock() }; return back }
            set { lock.lock(); back = newValue; lock.unlock() }
        }
        private var back: [Float] = []
        var left: Int { lock.lock(); defer { lock.unlock() }; return queue.count }
        func next(_ n: Int) -> [Float] {
            lock.lock()
            let take = min(n, queue.count)
            var out = Array(queue[..<take])
            queue.removeFirst(take)
            out += [Float](repeating: 0, count: n - take)
            let e = min(n, back.count)
            for i in 0..<e { out[i] += back[i] }
            back.removeFirst(e)
            lock.unlock()
            for i in 0..<n { out[i] += Float.random(in: -0.001...0.001) }
            return out
        }
    }
    private var fakeFeed: Task<Void, Never>?

    /// 开始听麦克风。返回时麦克风已经在收音了：等你点「允许」、下载听写模型的时间都在这之前。
    /// keepGoing：一句接一句地听（每句用 cut 交出来）
    func start(keepGoing: Bool = false) async throws {
        if let fake = Self.fakeSpeech { await startFake(fake); return }
        if let mic = Self.fakeClips, let format = AVAudioFormat(standardFormatWithSampleRate: mic.rate, channels: 1) {
            let feeder = try await begin(inputFormat: format)
            fakeFeed = Task.detached {
                let n = Int(mic.rate / 20)
                while !Task.isCancelled {
                    if let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)) {
                        b.frameLength = AVAudioFrameCount(n)
                        for (i, v) in mic.next(n).enumerated() { b.floatChannelData![0][i] = v }
                        feeder.feed(b)
                    }
                    try? await Task.sleep(nanoseconds: 50_000_000)
                }
            }
            return
        }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: break
        case .notDetermined:
            voiceLog.notice("asking for the microphone")
            guard await AVCaptureDevice.requestAccess(for: .audio) else { throw Failure.micDenied }
        default: throw Failure.micDenied
        }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        // 按麦克风自己的采样率收，只要第一个声道：中间少转一次
        let hw = input.inputFormat(forBus: 0)
        voiceLog.notice("mic \(Self.micName(), privacy: .public): \(hw.channelCount) ch, \(Int(hw.sampleRate)) Hz")
        guard hw.sampleRate > 0, hw.channelCount > 0,
              let format = AVAudioFormat(standardFormatWithSampleRate: hw.sampleRate, channels: 1) else { throw Failure.noMic }
        let feeder = try await begin(inputFormat: format)
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { buffer, _ in feeder.feed(buffer) }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            voiceLog.error("audio engine did not start: \(error.localizedDescription, privacy: .public)")
            input.removeTap(onBus: 0)
            await cancel()
            throw Failure.noMic
        }
        self.engine = engine
        voiceLog.notice("listening")
    }

    /// 准备好本机的听写模型，返回往里送声音的入口（麦克风和开发测试共用）
    func begin(inputFormat: AVAudioFormat) async throws -> Feeder {
        guard let locale = await Self.language() else { throw Failure.noLanguage }
        let transcriber = DictationTranscriber(locale: locale, contentHints: [.shortForm], transcriptionOptions: [.punctuation],
                                               reportingOptions: [.volatileResults], attributeOptions: [])
        if let install = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            voiceLog.notice("downloading the dictation model for \(locale.identifier, privacy: .public)")
            let downloading = onDownloading
            DispatchQueue.main.async { downloading?() }
            try await install.downloadAndInstall()
        }
        guard let target = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber], considering: inputFormat),
              let converter = AVAudioConverter(from: inputFormat, to: target) else {
            throw Failure.failed(String(localized: "麦克风的声音格式转不过来。"))
        }
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        // 「小飞」是名字：告诉听写，免得写成别的字
        let hints = AnalysisContext()
        hints.contextualStrings[.general] = ["呼叫小飞", "小飞", "Typefly", "Hey Typefly"]
        try? await analyzer.setContext(hints)
        try await analyzer.start(inputSequence: stream)
        let level = onLevel
        let feeder = Feeder(converter: converter, target: target, continuation: continuation) { value in
            DispatchQueue.main.async { level?(value) }
        }
        feeder.gated = gated
        // 已经认定的字 + 还在变的字；说完（stop）时这个任务结束，交回整句
        let onText = self.onText
        let began = Date()
        let w = Words()
        words = w
        results = Task {
            var updates = 0
            do {
                for try await r in transcriber.results {
                    updates += 1
                    if updates == 1 {
                        voiceLog.notice("first words \(Date().timeIntervalSince(began), format: .fixed(precision: 2)) s after start")
                    }
                    let s = String(r.text.characters)
                    w.lock.lock()
                    if r.isFinal { w.settled += s; w.pending = "" } else { w.pending = s }
                    let now = w.text
                    w.lock.unlock()
                    DispatchQueue.main.async { onText?(now) }
                }
            } catch {
                voiceLog.error("transcription failed: \(error.localizedDescription, privacy: .public)")
            }
            w.lock.lock()
            defer { w.lock.unlock() }
            return w.text
        }
        voiceLog.notice("dictation \(locale.identifier, privacy: .public): \(Int(inputFormat.sampleRate)) Hz in, \(Int(target.sampleRate)) Hz to the model")
        self.analyzer = analyzer
        self.feeder = feeder
        return feeder
    }

    /// 说完了：把最后一点转完，交回整句。最多等 3 秒；转不完就交回 ""（调用的地方用边说边出的字）
    func stop() async -> String {
        if Self.fakeSpeech != nil { await stopFake(); return fakeHeard }
        let t0 = Date()
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
        feeder?.finish()
        feeder = nil
        let analyzer = self.analyzer, results = self.results
        self.analyzer = nil
        self.results = nil
        let text = await Self.wait(atMost: 3) {
            if let analyzer { try? await analyzer.finalizeAndFinishThroughEndOfInput() }
            return await results?.value ?? ""
        }
        guard let text else {
            voiceLog.error("finishing the transcription took too long")
            results?.cancel()
            if let analyzer { Task { await analyzer.cancelAndFinishNow() } }
            return ""
        }
        voiceLog.notice("finished in \(Date().timeIntervalSince(t0), format: .fixed(precision: 2)) s: \(text.count) chars")
        return text
    }

    /// 不要了（关掉向导时）
    func cancel() async {
        if Self.fakeSpeech != nil { await stopFake(); return }
        fakeFeed?.cancel()
        fakeFeed = nil
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
        feeder?.finish()
        feeder = nil
        results?.cancel()
        results = nil
        if let analyzer { await analyzer.cancelAndFinishNow() }
        analyzer = nil
    }

    /// 等 work 做完，最多等 seconds 秒；超时返回 nil（work 在后台自己做完，不再等它）
    private static func wait<T: Sendable>(atMost seconds: Double, _ work: @escaping @Sendable () async -> T) async -> T? {
        let gate = Gate<T>()
        return await withCheckedContinuation { (c: CheckedContinuation<T?, Never>) in
            gate.hold(c)
            Task { gate.open(await work()) }
            Task {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                gate.open(nil)
            }
        }
    }

    /// 系统首选语言里第一个这台 Mac 能听写的。zh-Hans-JP 这类（中文、地区是日本）按简体中文听
    static func language() async -> Locale? {
        var candidates: [Locale] = []
        for id in Locale.preferredLanguages {
            let l = Locale(identifier: id)
            candidates.append(l)
            let code = l.language.languageCode?.identifier ?? ""
            if code == "zh" {
                let hant = l.language.script?.identifier == "Hant"
                candidates.append(Locale(identifier: hant ? "zh-TW" : "zh-CN"))
            } else if !code.isEmpty {
                candidates.append(Locale(identifier: code))
            }
        }
        // 你的语言这台 Mac 听不了：先英文，再中文
        candidates += [Locale(identifier: "en-US"), Locale(identifier: "zh-CN")]
        for c in candidates {
            if let l = await DictationTranscriber.supportedLocale(equivalentTo: c) { return l }
        }
        return nil
    }

    // MARK: 用的是哪个麦克风（系统设置 › 声音 › 输入 里选的那个）

    static func micName() -> String {
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id) == noErr, id != 0
        else { return "" }
        return deviceName(id)
    }

    private static func deviceName(_ id: AudioDeviceID) -> String {
        var address = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &name) == noErr, let name else { return "" }
        return name.takeRetainedValue() as String
    }

    /// 能收音的设备：名字、连接方式（usb / bltn 内建 / virt 虚拟 …）、是不是现在选的那个
    static func inputDevices() -> [(name: String, transport: String, isDefault: Bool)] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        let current = micName()
        return ids.compactMap { id in
            var streams = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                                     mScope: kAudioObjectPropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
            var bytes: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &bytes) == noErr, bytes > 0 else { return nil }
            var kind = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType,
                                                  mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var transport: UInt32 = 0
            var tsize = UInt32(MemoryLayout<UInt32>.size)
            AudioObjectGetPropertyData(id, &kind, 0, nil, &tsize, &transport)
            let code = String(bytes: withUnsafeBytes(of: transport.bigEndian) { Array($0) }, encoding: .ascii) ?? "?"
            let name = deviceName(id)
            return (name, code.trimmingCharacters(in: .whitespaces), name == current)
        }
    }

    // MARK: 开发用

    /// TypeflyGuide --voice-test 录音.aiff：不用麦克风，按真实速度一小段一小段送进去，边认边打印，最后打印整句
    static func runTest(file path: String) async {
        let voice = VoiceInput()
        voice.onText = { print("  …", $0) }
        do {
            let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
            let format = file.processingFormat
            print("language:", (await language())?.identifier(.bcp47) ?? "none", " file:", Int(format.sampleRate), "Hz,", format.channelCount, "ch")
            let t0 = Date()
            let feeder = try await voice.begin(inputFormat: format)
            let chunk = AVAudioFrameCount(format.sampleRate / 10)
            while file.framePosition < file.length {
                guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else { break }
                try file.read(into: buffer, frameCount: chunk)
                feeder.feed(buffer)
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            let t1 = Date()
            let text = await voice.stop()
            print(String(format: "text: %@  (%.2fs after the end of speech, %.1fs total)", text, Date().timeIntervalSince(t1), Date().timeIntervalSince(t0)))
        } catch {
            print("error:", (error as? LocalizedError)?.errorDescription ?? "\(error)")
        }
    }

    /// open -n -a "Typefly Guide" --args --mic-test 结果.txt [秒数]：用真的麦克风听几秒（权限算在向导头上），
    /// 走和提问框一样的路。结果里只有麦克风、格式、音量和认出了几个字 —— 不写说了什么，也不存声音
    static func runMicTest(output path: String, seconds: Double) async {
        var lines: [String] = []
        for d in inputDevices() { lines.append("input: \(d.name) [\(d.transport)]\(d.isDefault ? "  <- in use" : "")") }
        lines.append("microphone permission: \(AVCaptureDevice.authorizationStatus(for: .audio) == .authorized ? "allowed" : "not allowed")")
        let voice = VoiceInput()
        let counter = TextCounter()
        voice.onText = { counter.update($0) }
        let t0 = Date()
        do {
            try await voice.start()
            lines.append(String(format: "mic live after %.2f s", Date().timeIntervalSince(t0)))
            let ticks = max(1, Int(seconds * 2))
            for _ in 0..<ticks {
                try? await Task.sleep(nanoseconds: 500_000_000)
                let s = voice.stats
                let loud = s.lastLoud.map { String(format: "%.1f s ago", Date().timeIntervalSince($0)) } ?? "never"
                lines.append(String(format: "  %4.1f s: %3d buffers, now %6.1f dB, noise %6.1f dB, peak %6.1f dB, last speech-level sound %@",
                                    Date().timeIntervalSince(t0), s.buffers, s.lastDB, s.noiseDB, s.peakDB, loud))
            }
            let t1 = Date()
            let text = await voice.stop()
            lines.append(String(format: "stopped in %.2f s; %d live updates; %d chars heard (words not recorded)",
                                Date().timeIntervalSince(t1), counter.updates, text.count))
        } catch {
            lines.append("error: " + ((error as? LocalizedError)?.errorDescription ?? "\(error)"))
        }
        try? (lines.joined(separator: "\n") + "\n").write(toFile: path, atomically: true, encoding: .utf8)
    }
}

extension VoiceInput {
    /// 开发用：TypeflyGuide --pause-test 第一句.aiff 第二句.aiff 停顿秒数 —— 不用麦克风，检查「点麦克风说的，什么时候算说完」：
    /// 两句中间停一下，前后和中间都混进 -45 dB 的底噪（这台 Mac mini 的耳机麦克风就这么吵），按真实速度送进去，
    /// 打印中间停顿时有没有被当成说完、最后说完后多久停下来
    @MainActor static func runPauseTest(first: String, second: String, gap: Double) async {
        func samples(_ path: String) throws -> (rate: Double, data: [Float]) {
            let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
            let format = file.processingFormat
            guard let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length)) else { return (format.sampleRate, []) }
            try file.read(into: b)
            return (format.sampleRate, Array(UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength))))
        }
        do {
            let a = try samples(first), b = try samples(second)
            let rate = a.rate
            let noise = { (n: Int) in (0..<n).map { _ in Float.random(in: -0.00974...0.00974) } }   // RMS ≈ -45 dB
            let silence = { (seconds: Double) in [Float](repeating: 0, count: Int(seconds * rate)) }
            let speechA = a.data.count, gapCount = Int(gap * rate), speechB = b.data.count
            var track = silence(0.5) + a.data + silence(gap) + b.data + silence(3.5)
            for (i, n) in noise(track.count).enumerated() { track[i] += n }
            let gapStart = Double(Int(0.5 * rate) + speechA) / rate
            let gapEnd = gapStart + Double(gapCount) / rate
            let speechEnd = gapEnd + Double(speechB) / rate
            guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1) else { return }
            let voice = VoiceInput()
            var heard = "", heardAt: Double?
            let t0 = Date()
            voice.onText = { t in if t != heard { heard = t; heardAt = Date().timeIntervalSince(t0) } }
            let feeder = try await voice.begin(inputFormat: format)
            let chunk = Int(rate / 10)
            var pos = 0, stoppedAt: Double?
            while pos < track.count {
                let n = min(chunk, track.count - pos)
                guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)) else { break }
                buf.frameLength = AVAudioFrameCount(n)
                for i in 0..<n { buf.floatChannelData![0][i] = track[pos + i] }
                feeder.feed(buf)
                pos += n
                try await Task.sleep(nanoseconds: 100_000_000)
                let now = Date().timeIntervalSince(t0)
                let st = voice.stats
                let soundIdle = st.lastLoud.map { Date().timeIntervalSince($0) } ?? .infinity
                if stoppedAt == nil, let h = heardAt, TalkWords.ended(heard, textIdle: now - h, soundIdle: soundIdle) {
                    stoppedAt = now
                    print(String(format: "would stop at %.2f s (noise %.0f dB)", now, st.noiseDB))
                }
            }
            let text = await voice.stop()
            print(String(format: "pause %.2f–%.2f s, speech ends %.2f s", gapStart, gapEnd, speechEnd))
            if let s = stoppedAt {
                print(s < gapEnd + 0.5 ? String(format: "CUT OFF during the pause (%.2f s)", s)
                                       : String(format: "ok: stopped %.2f s after the end of speech", s - speechEnd))
            } else {
                print("never stopped")
            }
            print("text:", text)
        } catch {
            print("error:", error)
        }
    }
}

/// 开发用：只数出了几次字
private final class TextCounter: @unchecked Sendable {
    private(set) var updates = 0
    func update(_ text: String) { updates += 1 }
}

/// 两个任务谁先到用谁，只放行一次
private final class Gate<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: CheckedContinuation<T?, Never>?
    func hold(_ c: CheckedContinuation<T?, Never>) { lock.lock(); waiting = c; lock.unlock() }
    func open(_ value: T?) {
        lock.lock()
        let c = waiting
        waiting = nil
        lock.unlock()
        c?.resume(returning: value)
    }
}

/// 在声音线程上跑：量一下音量，转成听写模型要的格式送进去
final class Feeder: @unchecked Sendable {
    struct Stats {
        var buffers = 0                 // 收到了几段声音
        var peakDB: Float = -160        // 最响的一段
        var lastDB: Float = -160        // 刚收到的一段
        var noiseDB: Float = -160       // 底噪：最近 5 秒里最安静的一段
        var lastLoud: Date?             // 上一次有人在说话（比底噪响得多）
    }

    private let converter: AVAudioConverter
    private let target: AVAudioFormat
    private let continuation: AsyncStream<AnalyzerInput>.Continuation
    private let level: (Float) -> Void
    private var lastLevel = Date.distantPast
    private var convertFailed = false
    var gated = false
    private var waiting: [AVAudioPCMBuffer] = []
    private var waitingFrames = 0
    private var recent: [Float] = []     // 最近 5 秒每一段的音量（只在声音线程上用）
    private let lock = NSLock()
    private var current = Stats()

    var stats: Stats { lock.lock(); defer { lock.unlock() }; return current }

    init(converter: AVAudioConverter, target: AVAudioFormat, continuation: AsyncStream<AnalyzerInput>.Continuation,
         level: @escaping (Float) -> Void) {
        self.converter = converter
        self.target = target
        self.continuation = continuation
        self.level = level
    }

    func feed(_ buffer: AVAudioPCMBuffer) {
        measure(buffer)
        let ratio = target.sampleRate / buffer.format.sampleRate
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64)
        else { return }
        var used = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if used { status.pointee = .noDataNow; return nil }
            used = true
            status.pointee = .haveData
            return buffer
        }
        if let error, !convertFailed {
            convertFailed = true
            voiceLog.error("audio conversion failed: \(error.localizedDescription, privacy: .public)")
        }
        guard error == nil, out.frameLength > 0 else { return }
        // 安静 2 秒以后不再送；留着最近 1 秒，一有人说话连同这 1 秒一起送（开头的字不丢）
        if gated, (stats.lastLoud.map { Date().timeIntervalSince($0) } ?? 99) > 2 {
            waiting.append(out)
            waitingFrames += Int(out.frameLength)
            while waitingFrames > Int(target.sampleRate), let f = waiting.first { waitingFrames -= Int(f.frameLength); waiting.removeFirst() }
            return
        }
        for b in waiting { continuation.yield(AnalyzerInput(buffer: b)) }
        waiting = []
        waitingFrames = 0
        continuation.yield(AnalyzerInput(buffer: out))
    }

    func finish() { continuation.finish() }

    /// 这一段的音量（dBFS，一点声音都没有是 -160）。给小圆点和麦克风按钮的：-50 dB 算没声音，-10 dB 算很大声
    private func measure(_ buffer: AVAudioPCMBuffer) {
        guard let data = buffer.floatChannelData, buffer.frameLength > 0 else { return }
        let n = Int(buffer.frameLength)
        var sum: Float = 0
        for i in 0..<n { sum += data[0][i] * data[0][i] }
        let db = 20 * log10(max(sqrt(sum / Float(n)), 1e-8))
        let now = Date()
        let seconds = Double(buffer.frameLength) / buffer.format.sampleRate
        recent.append(db)
        let keep = max(10, Int(5 / max(seconds, 0.01)))
        if recent.count > keep { recent.removeFirst(recent.count - keep) }
        let noise = recent.lazy.filter { $0 > VoiceInput.deadDB }.min() ?? db
        let loud = db > max(noise + VoiceInput.speechAboveNoiseDB, VoiceInput.quietestSpeechDB)
        lock.lock()
        current.buffers += 1
        current.peakDB = max(current.peakDB, db)
        current.lastDB = db
        current.noiseDB = noise
        if loud { current.lastLoud = now }
        lock.unlock()
        if now.timeIntervalSince(lastLevel) > 0.05 {
            lastLevel = now
            level(min(1, max(0, (db + 50) / 40)))
        }
    }
}
