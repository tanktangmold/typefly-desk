namespace TypeflyGuide;

internal sealed partial class Guide
{
    /// Real WinForms/Guide entry paths, synthetic answers and injected sink. No visible
    /// desktop UI, mic, Windows audio, screen capture, model or actual actions.
    internal static int TaskReportUiTest(string[] args)
    {
        string dir = args.Length > 1 ? args[1] : Path.Combine(Path.GetTempPath(), "typefly-report-test");
        Directory.CreateDirectory(dir);
        var lines = new List<string>();
        var spoken = new List<string>();
        int failures = 0;
        void Check(bool ok, string label)
        {
            if (!ok) failures++;
            lines.Add($"{(ok ? "PASS" : "FAIL")}: {label}");
        }
        L.UseForTest("zh-Hans");
        var g = new Guide { AutoVoice = false, ModeOverride = GuideMode.Goal };
        g.panel.OffscreenReportFixture = true;
        var sends = HostAI.Sends;
        void NewFixture(bool voice, bool enable = true)
        {
            g.Close();
            g.Active = true;
            g.goal = g.goalShown = "one synthetic task";
            g.taskReport = new TaskEndReport(voice);
            g.record = null;
            g.reportSpeechFixture = enable ? text => spoken.Add(text) : null;
            g.reportReviewFixture = _ => { };
            spoken.Clear();
        }
        string FirstLine() => g.panel.CurrentMessage.Split('\n')[0];
        void Resolve(int? score, string? missing = null)
        {
            var report = g.taskReport!;
            report.Resolve(TaskEndReport.Checked(score, missing));
            g.DrawTaskReport(report);
        }
        try
        {
            Check(TaskEndReport.Checked(96, "") == ReportOutcome.Complete, "observed completion");
            Check(TaskEndReport.Checked(75, "") == ReportOutcome.Partial, "doubt reported as partial");
            Check(TaskEndReport.Checked(100, "No save indicator") == ReportOutcome.Partial, "explicit missing result overrides score");
            Check(TaskEndReport.Checked(null, null) == ReportOutcome.Partial, "unavailable verification not success");
            var policy = new TaskEndReport(true);
            Check(!policy.OfferSpeech(true), "pending is never spoken");
            policy.Resolve(ReportOutcome.Partial);
            policy.Resolve(ReportOutcome.Complete);
            Check(policy.Outcome == ReportOutcome.Partial && !policy.OfferSpeech(false) && !policy.OfferSpeech(true),
                  "late audit and enabling speech do not replay a terminal report");
            NewFixture(voice: true);
            g.panel.ShowAuto(1, "Looking at synthetic input");
            g.panel.ShowQuestion(2, "Which color?", new[] { "Blue", "Red" });
            Check(spoken.Count == 0 && g.panel.CurrentMessage.Contains("Which color?") && g.panel.OptionsForReportTest,
                  "no progress speech; clarification remains visible");
            g.panel.ShowConfirm(2, "Explicit safety confirmation");
            Check(spoken.Count == 0 && g.panel.CurrentMessage.Contains("Explicit safety confirmation") && g.panel.ConfirmButtonsForReportTest,
                  "explicit safety confirmation remains actionable");
            g.doneSays.Add("Sent a synthetic click");
            g.Finish("Saved draft with private-only example A1B2C3");
            Check(spoken.Count == 0 && g.panel.TaskReportContrastForTest && g.taskReport?.Outcome == ReportOutcome.Checking,
                  "black-and-white pending card; no premature spoken result");
            Resolve(98);
            Check(g.panel.TaskReportCloseForTest && g.panel.TaskReportContrastForTest && spoken.SequenceEqual(new[] { FirstLine() })
                && g.panel.CurrentMessage.Contains("A1B2C3") && !spoken.Any(x => x.Contains("A1B2C3")),
                "one exact spoken status and private detail stays visual");
            g.DrawTaskReport(g.taskReport!);
            Check(spoken.Count == 1, "result redraw does not repeat");
            NewFixture(voice: true);
            g.doneSays.Add("Sent a click, no reported effect");
            g.Finish("Unchecked planner output");
            Resolve(40, "Missing saved state");
            Check(spoken.SequenceEqual(new[] { FirstLine() }) && g.taskReport?.Outcome == ReportOutcome.Partial
                && g.panel.CurrentMessage.Contains("不等于已核实"),
                "partial result never treats click delivery as completion");
            Resolve(100);
            Check(spoken.Count == 1 && g.taskReport?.Outcome == ReportOutcome.Partial, "late audit cannot reclassify or speak twice");
            NewFixture(voice: true);
            g.panel.ShowBusy("Working on fixture");
            g.doneSays.Add("Started one synthetic step");
            g.Pause(false);
            Check(spoken.Count == 0 && g.paused, "pause is resumable and silent");
            g.End();
            Check(spoken.SequenceEqual(new[] { FirstLine() }) && FirstLine().StartsWith("已停止", StringComparison.Ordinal)
                && g.panel.TaskReportContrastForTest && g.panel.TaskReportCloseForTest, "explicit End reads one truthful stopped status");
            g.panel.AppendEnded("optional note");
            Check(spoken.Count == 1 && g.panel.TaskReportContrastForTest, "a stopped card update stays quiet and high contrast");
            NewFixture(voice: false);
            g.Finish("Typed response");
            Check(g.panel.TaskReportContrastForTest && g.panel.CurrentMessage.Contains("Typed response") && spoken.Count == 0, "typed request is silent");
            NewFixture(voice: true, enable: false);
            g.Finish("Muted response");
            Check(g.panel.TaskReportContrastForTest && g.panel.CurrentMessage.Contains("Muted response") && spoken.Count == 0, "disabled audio stays silent");
            NewFixture(voice: true);
            g.Finish("Skipped checklist item", outcome: ReportOutcome.Partial);
            Check(spoken.SequenceEqual(new[] { FirstLine() }) && g.taskReport?.Outcome == ReportOutcome.Partial, "skipped checklist item has a partial report");
            Check(HostAI.Sends == sends && !g.voice.Listening && !g.panel.Visible && Program.FixtureMode && Log.IsTestCopy,
                "no AI request, physical microphone, public desktop window or production audio");
        }
        catch (Exception e) { failures++; lines.Add($"FAIL: {e}"); }
        finally
        {
            g.Close();
            g.panel.Dispose();
            if (Program.FixtureDataPath is { } f) { try { Directory.Delete(f, true); } catch (IOException) { } }
        }
        lines.Add(failures == 0 ? "TASK REPORT UI: ALL PASSED" : $"TASK REPORT UI: {failures} FAILED");
        File.WriteAllLines(Path.Combine(dir, "taskreport.txt"), lines);
        return failures == 0 ? 0 : 1;
    }
}
