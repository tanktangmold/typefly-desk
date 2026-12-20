import AppKit
import AVFoundation
import Foundation
import Speech

/// Exercise TypeFly's actual local PCM -> SpeechAnalyzer -> Talk partial recognizer.
/// A synthetic input device is installed before Talk.start(). No real microphone,
/// microphone authorization prompt, model-provider connection, or speech asset install.
@main struct LiveVoicePauseProbe {
    @MainActor static func main() {
        let app = NSApplication.shared; app.setActivationPolicy(.accessory); app.finishLaunching()
        Task { @MainActor in
            guard let locale = await VoiceInput.language(), locale.language.languageCode?.identifier == "en" else {
                print("BLOCKED: run with -AppleLanguages '(en-US)' and a supported local English dictation locale"); exit(75)
            }
            let module = DictationTranscriber(locale: locale, contentHints: [.shortForm], transcriptionOptions: [.punctuation],
                                              reportingOptions: [.volatileResults], attributeOptions: [])
            do {
                guard try await AssetInventory.assetInstallationRequest(supporting: [module]) == nil else {
                    print("BLOCKED: English on-device dictation model not installed; no download initiated"); exit(75)
                }
            } catch { print("BLOCKED: cannot inspect on-device dictation availability"); exit(75) }
            let mic = VoiceInput.FakeMic(rate: 22050)
            let pcm = await Speaker.samples("Wait.", rate: mic.rate)
            guard pcm.count > 1000 && pcm.contains(where: { abs($0) > 0.01 }) else { print("BLOCKED: no synthetic voice samples"); exit(75) }
            VoiceInput.fakeSpeech = nil; VoiceInput.fakeClips = mic
            let talk = Talk(); talk.idleLimit = nil
            var paused = false, sawPartial = false, ended = false
            talk.onPartial = { text in
                sawPartial = true
                if TalkWords.earlyPause(text) { paused = true }
            }
            talk.onUtterance = { text in if TalkWords.command(text) == .stop { ended = true } }
            talk.onFailed = { _ in print("BLOCKED: native speech pipeline failed to start"); exit(75) }
            talk.start()
            for _ in 0..<100 where talk.liveAt == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
            guard talk.liveAt != nil else { print("BLOCKED: real SpeechAnalyzer never started on synthetic input"); exit(75) }
            try? await Task.sleep(nanoseconds: 500_000_000)
            mic.play(pcm)
            for _ in 0..<120 where !(paused && ended) { try? await Task.sleep(nanoseconds: 100_000_000) }
            let buffers = talk.buffers
            talk.stop(); VoiceInput.fakeClips = nil
            guard buffers > 1 && sawPartial && paused && ended else {
                print("FAIL: expected real decoded stop at partial AND final callbacks; got buffers=\(buffers) partial=\(sawPartial) pause=\(paused) final=\(ended)"); exit(1)
            }
            print("PASS: real local speech decoder recognized synthesized PCM as stop before and at utterance end. No physical microphone or live editor tested.")
            exit(0)
        }
        app.run()
    }
}
