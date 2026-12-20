using System.Text.Json.Nodes;

namespace TypeflyGuide;

internal sealed partial class Guide
{
    private Action? pauseResumeFixture;
    private Func<IntPtr, Point, CancellationToken, Task<bool>>? postPauseFixture;

    // No visible window, browser, AI, input, capture, or microphone. Use the
    // existing panel click handler and await deliberately stale synthetic replies.
    internal static async Task<int> TaskPauseUiTest(string[] args)
    {
        string dir = args.Length > 1 ? args[1] : Path.Combine(Path.GetTempPath(), "typefly-pause-test");
        Directory.CreateDirectory(dir);
        var lines = new List<string>();
        int failures = 0, resumes = 0, posts = 0, timedWork = 0;
        void Check(bool ok, string name)
        {
            if (!ok) failures++;
            lines.Add($"{(ok ? "PASS" : "FAIL")}: {name}");
        }

        L.UseForTest("zh-Hans");
        var g = new Guide { AutoVoice = false, ModeOverride = GuideMode.Together, taskWindow = new IntPtr(123) };
        g.panel.OffscreenReportFixture = true;
        g.pauseResumeFixture = () => resumes++;
        g.postPauseFixture = (_, _, _) => { posts++; return Task.FromResult(true); };
        g.Active = true;
        g.goal = g.goalShown = "One synthetic recording-free task";
        g.doneSays.Add("One action previously issued");
        g.panel.SetRun(true, 1, 4);
        g.panel.ShowBusy("synthetic task in flight");
        var priorInputs = Native.BlockedInputs;
        var priorKeys = AutoClick.RealKeys;
        var priorSends = HostAI.Sends;
        var priorWeb = Web.Calls;
        var siblings = new GuideStep { Kind = StepKind.Type, Then = { new JsonObject { ["kind"] = "type", ["target_id"] = 13 } } };
        var canPost = new Acted(Did.NoWay, "synthetic UIA miss", CanPost: true);

        async Task<bool> PrimaryThenFallback(Task<Acted> primary, CancellationToken ct)
        {
            try { return (await g.PostIfNeeded(await primary, new Point(40, 40), ct)).Ok; }
            catch (OperationCanceledException) { return false; }
        }

        try
        {
            var pauseFile = new PausedTask { Goal = g.goal, Steps = 7, Summary = "synthetic saved checkpoint" };
            pauseFile.Save();
            g.pausedTask = pauseFile;
            bool CheckpointIntact() => PausedTask.Load() is { } saved && saved.Goal == pauseFile.Goal
                && saved.Steps == pauseFile.Steps && saved.Summary == pauseFile.Summary;
            var initial = g.Restart();
            g.QueueSiblings(siblings, new(), initial);
            Check(g.queued.Count == 1 && await PrimaryThenFallback(Task.FromResult(canPost), initial) && posts == 1,
                  "positive controls: current queue and synthetic fallback are admitted");
            var primary = new TaskCompletionSource<Acted>(TaskCreationOptions.RunContinuationsAsynchronously);
            var late = PrimaryThenFallback(primary.Task, initial);
            g.panel.ClickTaskPauseForFixture();
            Check(g.paused && g.pauseGate.Held && g.panel.Paused && initial.IsCancellationRequested
                && g.queued.Count == 0 && g.queuedItems.Count == 0, "visible pause invalidates the current work and all queued siblings");
            Check(g.panel.TaskMicDisabledForFixture && !g.voice.Listening && !g.yieldTimer.Enabled && !g.wheelTimer.Enabled,
                  "manual hold disables legacy dictation and delayed resume");
            g.HotkeyPressed();
            g.MicPressed();
            g.Ask("synthetic adjustment that must remain paused");
            g.Resume();
            g.ContinueTask();
            Check(g.goal == pauseFile.Goal && g.pausedTask == pauseFile && CheckpointIntact()
                && g.doneSays.Count == 1 && !g.holdTimer.Enabled && resumes == 0,
                  "pending voice, typed and automatic paths do not resume or replace the task or saved checkpoint");
            primary.SetResult(canPost);
            Check(!await late && posts == 1, "late native miss did not dispatch a fallback");
            g.QueueSiblings(siblings, new(), initial);
            g.Later(0, () => timedWork++);
            Check(g.queued.Count == 0 && timedWork == 0, "late planner siblings and delay are refused even if attempted");

            g.panel.ClickTaskPauseForFixture();
            Check(!g.paused && !g.pauseGate.Held && resumes == 1 && !g.panel.TaskMicDisabledForFixture
                && !g.CurrentWork(initial), "explicit Continue requests fresh work without revalidating old work");
            var fresh = g.Restart();
            g.QueueSiblings(siblings, new(), fresh);
            Check(g.queued.Count == 1 && await PrimaryThenFallback(Task.FromResult(canPost), fresh) && posts == 2
                && !await PrimaryThenFallback(Task.FromResult(canPost), initial),
                  "fresh generation can progress while pre-pause continuations remain fenced");

            g.panel.ShowBusy("Pause or automatic yield");
            g.Pause(byInput: true);
            var yielded = g.pauseGate.Version;
            Check(g.CanAutoResume(yielded) && g.queued.Count == 0, "normal user-input yielding still allowed but drops cached siblings");
            g.panel.ClickTaskPauseForFixture(hold: true);
            await g.YieldTick();
            Check(g.pauseGate.Held && !g.CanAutoResume(yielded) && !g.yieldTimer.Enabled && resumes == 1,
                  "visible Pause overrides a pending automatic yield");

            // The user must still manually answer this question after resuming.
            g.asking = new GuideStep { Kind = StepKind.Ask, Say = "Explicit visible approval", Options = { "yes", "no" } };
            g.panel.ClickTaskPauseForFixture();
            Check(g.asking != null && g.panel.OptionsForReportTest && g.panel.CurrentMessage.Contains("Explicit visible approval", StringComparison.Ordinal)
                && resumes == 1 && g.pausedTask == pauseFile, "pending user decision returns without auto-answer or discarded checkpoint");

            g.panel.ShowBusy("another simulated task stage");
            g.Restart();
            g.Later(0.05, () => timedWork++);
            g.panel.ClickTaskPauseForFixture();
            await Task.Delay(100);
            Check(timedWork == 0 && g.paused, "already scheduled next-step timer cannot restart the task during a pause");
            Check(HostAI.Sends == priorSends && Web.Calls == priorWeb && AutoClick.RealKeys == priorKeys
                && Native.BlockedInputs == priorInputs && !g.voice.Listening && !g.panel.Visible && Log.IsTestCopy,
                  "no media, network request or native-input dispatch");
        }
        catch (Exception e) { failures++; lines.Add($"FAIL: {e}"); }
        finally
        {
            g.Close();
            g.panel.Dispose();
            if (Program.FixtureDataPath is { } f) { try { Directory.Delete(f, true); } catch (IOException) { } }
        }
        lines.Add(failures == 0 ? "TASK PAUSE UI: ALL PASSED" : $"TASK PAUSE UI: {failures} FAILED");
        File.WriteAllLines(Path.Combine(dir, "taskpause.txt"), lines);
        return failures == 0 ? 0 : 1;
    }
}
