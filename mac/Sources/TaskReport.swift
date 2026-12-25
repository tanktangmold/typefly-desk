import Foundation

/// The same compact, plain text is shown and read. Explanations, links, scores and the
/// recorded actions stay below the summary; none of those can enqueue a second report.
struct TaskReport {
    enum Outcome: Equatable { case answer, complete, partial, stopped }

    let outcome: Outcome
    let text: String
    /// 去掉「做完了。」这几个字以后剩下的（大字里单独写一行）
    var detail = ""

    static func afterCheck(_ proposed: Outcome, score: Int?, missing: String) -> Outcome {
        guard proposed == .complete else { return proposed }
        // 70–89 means the existing scorer still has a doubt. Sent clicks and a
        // missing/failed check aren't evidence that the user's goal was fulfilled.
        guard let score, score >= 90, missing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .partial }
        return .complete
    }

    static func concise(_ value: String) -> String {
        // Don't dictate links, local paths or the checklist that follows the summary.
        var s = value.components(separatedBy: .newlines).first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) ?? ""
        s = s.replacingOccurrences(of: #"https?://[^\s，。、）)]+"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"~?(/[^\s/，。、）)」]+){2,}/?"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        if let tick = s.firstIndex(of: "✓"), s.distance(from: s.startIndex, to: tick) < 9 {
            s = String(s[s.index(after: tick)...])
        }
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.unicodeScalars.contains(where: CharacterSet.alphanumerics.contains) else { return "" }
        if s.count > 180 { return String(s.prefix(179)) + "…" }
        return s
    }
}

/// Reset at new task, not on redraw, retry within the same task, or pause.
struct TaskReportVoice {
    private var reported = false
    mutating func take(_ report: TaskReport, enabled: Bool) -> String? {
        guard !reported, enabled, !report.text.isEmpty else { return nil }
        reported = true
        return report.text
    }
}
