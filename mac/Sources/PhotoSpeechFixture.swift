import Foundation
import AVFoundation

/// Developer test only. Synthesized speech traverses the production on-device
/// decoder. No user microphone or model credentials are touched.
enum PhotoSpeechFixture {
    @MainActor static func transcribe(_ phrase:String) async throws -> String {
        let rate = 16_000.0
        guard let locale = await VoiceInput.language(), locale.identifier.hasPrefix("en"),
              let fmt = AVAudioFormat(standardFormatWithSampleRate:rate,channels:1) else { throw VoiceInput.Failure.noLanguage }
        let spoken = await Speaker.samples(phrase,rate:rate)
        guard !spoken.isEmpty else { throw PhotoEditError.unverified }
        let v = VoiceInput(), feeder = try await v.begin(inputFormat:fmt)
        let samples = [Float](repeating:0,count:3200) + spoken + [Float](repeating:0,count:12_800)
        var at = 0
        while at < samples.count {
            let count = min(1600,samples.count-at)
            guard let b = AVAudioPCMBuffer(pcmFormat:fmt,frameCapacity:AVAudioFrameCount(count)), let dst = b.floatChannelData?[0] else { await v.cancel(); throw PhotoEditError.unverified }
            b.frameLength = AVAudioFrameCount(count)
            samples.withUnsafeBufferPointer { src in if let p = src.baseAddress { dst.update(from:p+at,count:count) } }
            feeder.feed(b); at += count
            try? await Task.sleep(nanoseconds:90_000_000)
        }
        let result = await v.stop()
        guard !result.isEmpty else { throw PhotoEditError.unverified }
        return result
    }
}
