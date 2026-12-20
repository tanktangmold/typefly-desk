import Foundation

@main
enum TaskReportTests {
    static func main() {
        let result = TaskReport(outcome: .complete, text: "Saved a new copy.")
        func expect(_ condition: @autoclosure () -> Bool, _ caseName: String) {
            guard condition() else { fatalError(caseName) }
            print("PASS: \(caseName)")
        }
        expect(TaskReport.afterCheck(.complete, score: 95, missing: "") == .complete, "confirmed")
        expect(TaskReport.afterCheck(.complete, score: 85, missing: "") == .partial, "doubt remains")
        expect(TaskReport.afterCheck(.complete, score: 98, missing: " not saved ") == .partial, "missing action beats numerical score")
        expect(TaskReport.afterCheck(.complete, score: nil, missing: "") == .partial, "timeout or absent check is not complete")
        expect(TaskReport.afterCheck(.partial, score: 100, missing: "") == .partial, "skipped checklist item cannot turn green")
        expect(TaskReport.afterCheck(.stopped, score: 100, missing: "") == .stopped, "stop is irreversible in this run")
        expect(TaskReport.afterCheck(.answer, score: nil, missing: "") == .answer, "direct answer is not a claim about execution")
        expect(TaskReport.concise("好了 ✓   蓝色已应用。\n后续步骤") == "蓝色已应用。", "summary excludes initial boilerplate and following checklist")
        expect(TaskReport.concise("Details https://example.test/secret\nNever say this") == "Details", "summary excludes links and later lines")
        expect(TaskReport.concise("Saved /Users/example/private.svg") == "Saved", "summary excludes local paths")
        expect(TaskReport.concise("…") == "", "empty result has no audible text")
        expect(TaskReport.concise(String(repeating: "中", count: 240)).count == 180, "bounded summary")
        var voice = TaskReportVoice()
        expect(voice.take(result, enabled: false) == nil, "typed or muted")
        expect(voice.take(result, enabled: true) == result.text, "exact shared text")
        expect(voice.take(result, enabled: true) == nil, "late audit or redraw cannot replay the report")
        voice = TaskReportVoice()
        expect(voice.take(result, enabled: true) == result.text, "next task gets one report")
        print("TASK REPORT POLICY: ALL PASSED")
    }
}
