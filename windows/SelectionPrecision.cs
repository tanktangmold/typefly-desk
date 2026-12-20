using System.Drawing;

namespace TypeflyGuide;

/// Policy only. Has no UIA, OS input, process access, or network dependencies.
internal static class SelectionPrecision
{
    internal readonly record struct Target(IntPtr Window, uint Pid, string Kind, string Name, Rectangle Box);

    internal static bool KindAllowed(string kind) => kind is "list item" or "tree item" or "tab" or "row";
    // Only simple, user-authored single-item selection requests opt into the new route.
    // "Open", compound instructions, and model-generated action descriptions are not permission.
    internal static string? RequestedItem(string goal)
    {
        if (goal.Length is < 2 or > 165 || goal.Contains('\n') || goal.Contains('\r')) return null;
        goal = goal.Trim().TrimEnd('。');
        string? wanted = null;
        foreach (string prefix in new[] { "select ", "选中", "選中", "選取", "请选中", "請選取" })
        {
            if (goal.StartsWith(prefix, StringComparison.OrdinalIgnoreCase))
            { wanted = goal[prefix.Length..].Trim(); break; }
        }
        if (wanted == null && goal.EndsWith("を選択", StringComparison.Ordinal)) wanted = goal[..^3].Trim();
        wanted = wanted?.TrimStart('"', '\'', '「', '“').TrimEnd('"', '\'', '」', '”').Trim();
        if (string.IsNullOrEmpty(wanted) || wanted.Contains(';') || wanted.Contains('；')
            || wanted.Contains(" then ", StringComparison.OrdinalIgnoreCase)
            || new[] { "all", "everything", "全部", "所有", "すべて" }.Contains(wanted, StringComparer.OrdinalIgnoreCase)) return null;
        return wanted;
    }

    internal static bool IsRequestedItem(string wanted, string actual) =>
        !string.IsNullOrWhiteSpace(wanted) && string.Equals(wanted, actual, StringComparison.OrdinalIgnoreCase);

    internal static bool WindowAllowed(IntPtr expected, uint expectedPid, IntPtr foreground, IntPtr hitRoot, uint livePid) =>
        expected != IntPtr.Zero && expectedPid != 0 && expectedPid == livePid && foreground == expected && hitRoot == expected;

    internal static bool Same(Target before, Target now, bool sameNativeObject) =>
        sameNativeObject && before.Window == now.Window && before.Pid == now.Pid
        && before.Kind == now.Kind && KindAllowed(before.Kind)
        && !string.IsNullOrWhiteSpace(before.Name) && string.Equals(before.Name, now.Name, StringComparison.Ordinal)
        && SameBounds(before.Box, now.Box, 2);

    private static bool SameBounds(Rectangle a, Rectangle b, int tolerance) =>
        a.Width >= 3 && a.Height >= 3 && b.Width >= 3 && b.Height >= 3
        && Math.Abs((long)a.X - b.X) <= tolerance && Math.Abs((long)a.Y - b.Y) <= tolerance
        && Math.Abs((long)a.Width - b.Width) <= tolerance && Math.Abs((long)a.Height - b.Height) <= tolerance;

    internal static bool Verified(bool liveIdentity, bool itemSelected, int selectedCount, bool containerSelectedThisItem) =>
        liveIdentity && itemSelected && selectedCount == 1 && containerSelectedThisItem;

    internal sealed class Attempts
    {
        private readonly List<Target> recent = new();
        private readonly object sync = new();

        internal bool Begin(Target candidate)
        {
            lock (sync)
            {
                if (recent.Any(t => t.Window == candidate.Window && t.Pid == candidate.Pid && t.Kind == candidate.Kind
                    && t.Name == candidate.Name && SameBounds(t.Box, candidate.Box, 8))) return false;
                recent.Add(candidate);
                if (recent.Count > 32) recent.RemoveAt(0);
                return true;
            }
        }

        internal void Confirm(Target target) { lock (sync) recent.Remove(target); }
    }
}
