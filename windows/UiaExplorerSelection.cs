using System.Diagnostics;
using Interop.UIAutomationClient;

namespace TypeflyGuide;

internal static partial class Uia
{
    // This stricter path deliberately applies only to ordinary File Explorer document
    // windows. Do not change UI automation in browser, shell, permission or admin UI.
    internal static bool IsExplorerDocument(IntPtr window) =>
        window != IntPtr.Zero && (Native.ClassName(window) is "CabinetWClass" or "ExploreWClass");

    internal static bool GenuineExplorer(IntPtr window, uint pid)
    {
        if (pid == 0 || pid == Environment.ProcessId || !Native.IsWindowVisible(window)
            || Native.IsIconic(window) || Native.IsCloaked(window)) return false;
        try
        {
            using var process = Process.GetProcessById((int)pid);
            var system = Environment.GetFolderPath(Environment.SpecialFolder.Windows);
            return system.Length > 0 && string.Equals(process.MainModule?.FileName, Path.Combine(system, "explorer.exe"),
                                                       StringComparison.OrdinalIgnoreCase);
        }
        catch (Exception e) when (e is ArgumentException or InvalidOperationException
                                       or System.ComponentModel.Win32Exception or NotSupportedException) { return false; }
    }

    internal static Task<List<Item>> ReadExplorerItemsAsync(IntPtr window, Rectangle bounds, float scale, CancellationToken ct) => Run(a =>
    {
        ct.ThrowIfCancellationRequested();
        uint pid = Native.ProcessOf(window);
        if (Native.GetForegroundWindow() != window || !GenuineExplorer(window, pid) || bounds.IsEmpty) return new List<Item>();
        try
        {
            var root = a.ElementFromHandleBuildCache(window, cache);
            if (root == null || root.CachedProcessId != (int)pid) return new List<Item>();
            var controls = root.FindAllBuildCache(TreeScope.TreeScope_Descendants, visible, cache);
            if (controls == null || controls.Length > 650) return new List<Item>();
            var raw = new List<Raw>();
            for (int i = 0; i < controls.Length; i++)
            {
                ct.ThrowIfCancellationRequested();
                var e = controls.GetElement(i);
                if (e.CachedProcessId != (int)pid || e.CachedControlType is not (ListItem or TreeItem or TabItem or DataItem)) continue;
                if (Convert(e, window, bounds, scale) is { } item) raw.Add(item);
            }
            // Keep duplicates. A filtered/partial snapshot or an overlapping same-name
            // item must not be treated as the only candidate.
            return Number(raw, scale);
        }
        catch (Exception e) when (Fails(e)) { return new List<Item>(); }
    });

    // A coordinate here is read-only hit evidence. There is deliberately no PostMessage,
    // SendInput, focus-stealing, menu search, or fallback from a failed selection.
    private static bool LiveExplorerItem(IUIAutomation a, IUIAutomationElement original, SelectionPrecision.Target target)
    {
        var p = new Point(target.Box.X + target.Box.Width / 2, target.Box.Y + target.Box.Height / 2);
        if (!SelectionPrecision.WindowAllowed(target.Window, target.Pid, Native.GetForegroundWindow(),
                                              Native.RootAt(p), Native.ProcessOf(target.Window))
            || !Native.VisibleBounds(target.Window).Contains(target.Box)) return false;
        var hit = a.ElementFromPoint(new tagPOINT { x = p.X, y = p.Y });
        if (hit == null || hit.CurrentProcessId != (int)target.Pid) return false;
        for (int i = 0; i < 3; i++)
        {
            if (a.CompareElements(original, hit) != 0)
            {
                int type = hit.CurrentControlType;
                if (!Kinds.TryGetValue(type, out var kind) || hit.CurrentIsEnabled == 0 || hit.CurrentIsOffscreen != 0
                    || hit.CurrentIsPassword != 0 || Risky(hit) || GuideStep.IsRisky(Clean(hit.CurrentName))) return false;
                var current = new SelectionPrecision.Target(target.Window, (uint)hit.CurrentProcessId,
                                                            kind, Clean(hit.CurrentName), Box(hit));
                return SelectionPrecision.Same(target, current, sameNativeObject: true);
            }
            // Allow only the intended item's descriptive text/icon as the actual hit.
            if (hit.CurrentControlType is not (Text or Image) || Risky(hit)) return false;
            var parent = a.ControlViewWalker.GetParentElement(hit);
            if (parent == null || parent.CurrentProcessId != (int)target.Pid) return false;
            hit = parent;
        }
        return false;
    }

    private static bool ExplorerReadback(IUIAutomation a, IUIAutomationSelectionItemPattern pattern,
                                         IUIAutomationElement container, IUIAutomationElement original)
    {
        var current = pattern.CurrentSelectionContainer;
        if (current == null || a.CompareElements(container, current) == 0
            || current.GetCurrentPattern(SelectionPattern) is not IUIAutomationSelectionPattern selection) return false;
        var selected = selection.GetCurrentSelection();
        return SelectionPrecision.Verified(true, pattern.CurrentIsSelected != 0, selected?.Length ?? 0,
            selected is { Length: 1 } && a.CompareElements(selected.GetElement(0), original) != 0);
    }

    /// Every unsuccessful strict selection returns noWay/gone and may not fall through.
    internal static Task<Acted> SelectExplorerItemAsync(IntPtr window, string requested, Item? observed, IReadOnlyList<Item> screen,
                                                         SelectionPrecision.Attempts attempts, CancellationToken ct) => Run(a =>
    {
        try
        {
            uint pid = Native.ProcessOf(window);
            if (observed is not { IsControl: true, Element: IUIAutomationElement element } || observed.Window != window
                || !SelectionPrecision.KindAllowed(observed.Kind) || !SelectionPrecision.IsRequestedItem(requested, observed.Name)
                || !GenuineExplorer(window, pid)
                || screen.Count(i => i.Window == window && i.IsControl && SelectionPrecision.KindAllowed(i.Kind)
                    && SelectionPrecision.IsRequestedItem(requested, i.Name)) != 1)
                return new Acted(Did.NoWay, "Explorer selection: no unique observed UIA item");
            var target = new SelectionPrecision.Target(window, pid, observed.Kind, observed.Name, observed.Box);
            if (!LiveExplorerItem(a, element, target))
                return new Acted(Did.Gone, "Explorer selection: item or foreground window changed");
            if (element.GetCurrentPattern(SelItemP) is not IUIAutomationSelectionItemPattern selection
                || selection.CurrentSelectionContainer is not IUIAutomationElement container
                || container.CurrentProcessId != (int)pid
                || container.GetCurrentPattern(SelectionPattern) is not IUIAutomationSelectionPattern parent)
                return new Acted(Did.NoWay, "Explorer selection: provider has no verifiable selection pattern");
            if (ExplorerReadback(a, selection, container, element))
                return new Acted(Did.Done, "Explorer selection: exact item already selected");
            // Don't replace a user's multi-selection, and don't reissue an unverified
            // action just because the next model reply jitters or changes the proposal.
            if (parent.GetCurrentSelection() is not { Length: <= 1 } || !attempts.Begin(target))
                return new Acted(Did.NoWay, "Explorer selection: existing multi-selection or unchanged retry");
            if (!LiveExplorerItem(a, element, target) || !GenuineExplorer(window, pid))
                return new Acted(Did.Gone, "Explorer selection: scope changed before action");
            ct.ThrowIfCancellationRequested();
            selection.Select();
            for (int i = 0; i < 3; i++)
            {
                if (i != 0 && ct.WaitHandle.WaitOne(70)) ct.ThrowIfCancellationRequested();
                ct.ThrowIfCancellationRequested();
                if (!LiveExplorerItem(a, element, target))
                    return new Acted(Did.Gone, "Explorer selection: scope changed after request");
                if (!ExplorerReadback(a, selection, container, element)) continue;
                attempts.Confirm(target);
                return new Acted(Did.Done, "Explorer selection: exact readback verified");
            }
            return new Acted(Did.NoWay, "Explorer selection: no readback; not retried");
        }
        catch (Exception e) when (Fails(e))
        {
            // A timeout can mean partial delivery, not success and not permission to retry.
            return new Acted(Did.NoWay, "Explorer selection: provider did not verify " + Hr(e));
        }
    });
}
