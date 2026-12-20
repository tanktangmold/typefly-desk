using System.Diagnostics;

namespace TypeflyGuide;

internal sealed partial class Guide
{
    /// Read only the requested File Explorer window. One clear single-item request can
    /// finish locally without a screenshot, OCR, a planner action, or a coordinate click.
    private async Task<bool> TryLocalExplorerSelection(CancellationToken ct)
    {
        if (!AutoWanted || FakeWindowsForTest || recipeRun != null || longTask != null || fixing != null
            || lookingAt != null || !Uia.IsExplorerDocument(taskWindow)
            || SelectionPrecision.RequestedItem(goalShown) is not { } want) return false;

        var window = taskWindow;
        var watch = Stopwatch.StartNew();
        Acted result;
        if (Native.GetForegroundWindow() != window || Refusal(false) != null
            || !Uia.GenuineExplorer(window, Native.ProcessOf(window)))
            result = new(Did.NoWay, "Explorer selection: original foreground scope not available");
        else
        {
            var bounds = Native.VisibleBounds(window);
            var items = await Uia.ReadExplorerItemsAsync(window, bounds, Native.ScaleAt(Mid(bounds)), ct);
            ct.ThrowIfCancellationRequested();
            if (!Active || paused || taskWindow != window) return true;
            var matches = items.Where(i => i.Window == window && i.IsControl && SelectionPrecision.KindAllowed(i.Kind)
                && SelectionPrecision.IsRequestedItem(want, i.Name)).Take(2).ToArray();
            result = await Uia.SelectExplorerItemAsync(window, want, matches.Length == 1 ? matches[0] : null,
                                                       items, explorerSelectionAttempts, ct);
        }
        ct.ThrowIfCancellationRequested();
        if (!Active || paused || taskWindow != window) return true;
        looking = doing = false;
        current = null;
        queued.Clear();
        ClearPoint();
        buddy.State = CursorBuddy.Mood.Idle;
        Log.Write($"{result.How}; local preflight/action/readback {watch.ElapsedMilliseconds} ms");
        if (!result.Ok)
        {
            stepCount = Math.Max(0, stepCount - 1);
            totalSteps = Math.Max(0, totalSteps - 1);
            runSteps = Math.Max(0, runSteps - 1);
            // Next asks for a fresh read. It does not clear the no-redispatch ledger,
            // claim success, or call the model to guess a nearby target.
            panel.ShowMessage(L.T("（这里向导点不了，你自己点一下）"), GuidePanel.Kind.Info, true);
        }
        else
        {
            lastActionTicks = Environment.TickCount64;
            history.Add("The intended File Explorer item was verified selected using its accessibility provider.");
            doneSays.Add(goalShown);
            SaveRecord("done");
            Finish(L.F("「{0}」", want), outcome: ReportOutcome.Complete, allowReview: false);
            return true;
        }
        Waiting?.Invoke(panel.CurrentMessage);
        return true;
    }
}
