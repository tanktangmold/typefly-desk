import Foundation
import FoundationModels

enum LocalIntent {
    // Only send a short navigation instruction to the on-device session.
    // A model response cannot supply a URL, text to type or an action.
    static func candidate(_ q: String) -> SettingsDestination? {
        guard q.count <= 48, SettingsDestination.requested(q) == nil else { return nil }
        let text = q.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        return SettingsDestination.allCases.first { p in
            let zh = "^(?:麻烦你|能不能|请你|请|帮忙|麻烦)?(?:帮我|给我|替我|带我)?(?:打开|调出|进入|跳到|转到|找到|去)(?:一下)?(?:系统设置(?:里|中)?的?)?[「“]?"+p.chinese+"[」”]?(?:的)?(?:设置页面|设置页|偏好设置|设置|面板)(?:吧|好吗|可以吗)?[。？?]?$"
            let en = "^(?:please |can you |could you )?(?:open|show me|take me to|go to) (?:the )?"+p.rawValue.lowercased()+" settings(?: page| panel)?(?: please)?[.?]?$"
            return text.range(of: zh, options: .regularExpression) != nil || text.range(of: en, options: .regularExpression) != nil
        }
    }

    static func resolve(_ q: String) async -> SettingsDestination? {
        guard let candidate = candidate(q), SystemLanguageModel.default.isAvailable,
              SystemLanguageModel.default.supportsLocale(Locale(identifier: q.contains(candidate.chinese) ? "zh-Hans" : "en")),
              !Task.isCancelled else { return nil }
        do {
            let session = LanguageModelSession(model: .default, instructions:
                "Classify a request to open a Mac settings pane. Reply with exactly one word: Keyboard, Displays, Mouse, Sound, Trackpad. Reply Other for changes, questions, multiple actions or uncertainty.")
            let response = try await session.respond(to: q, options: GenerationOptions(sampling: .greedy, maximumResponseTokens: 8))
            guard !Task.isCancelled, response.content.trimmingCharacters(in: .whitespacesAndNewlines) == candidate.rawValue else { return nil }
            return candidate
        } catch { return nil }
    }
}
