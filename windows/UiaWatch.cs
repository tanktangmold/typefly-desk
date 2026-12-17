using Interop.UIAutomationClient;

namespace TypeflyGuide;

/// 看我做：你点到的、正在打字的那个控件（种类和名字跟读屏幕时的一样，做法回放时才对得上）
internal sealed record Touched(int Type, string Kind, string Name, Rectangle Box, string Value, bool Password, string Toggle, IntPtr Root, object El)
{
    public bool IsEdit => Type is 50004 or 50016;     // 文字框、数字框
    public bool IsCombo => Type == 50003;             // 下拉框
    public bool IsToggle => Type == 50002;            // 勾选框
    public bool IsListPick => Type is 50007 or 50011; // 下拉列表里的一项、菜单项
}

internal static partial class Uia
{
    /// 点在 p 上的那个控件（点在按钮里的字上，就往上找到按钮）；点在空白处、向导自己的窗口上：null
    public static Task<Touched?> AtAsync(Point p) => Run(a =>
    {
        try { return Touch(a, a.ElementFromPoint(new tagPOINT { x = p.X, y = p.Y }), p); }
        catch { return null; }
    });

    /// 现在有键盘焦点的控件；same：是不是 current 那一个
    public static Task<(Touched? Now, bool Same)> FocusedAsync(object? current) => Run(a =>
    {
        try
        {
            var e = a.GetFocusedElement();
            if (e == null) return ((Touched?)null, false);
            bool same = current is IUIAutomationElement c && a.CompareElements(c, e) != 0;
            return (Touch(a, e, null), same);
        }
        catch { return ((Touched?)null, false); }
    });

    /// 这个控件现在的值和勾选状态（控件没了：null）
    public static Task<(string Value, string Toggle)?> NowAsync(object el) => Run(a =>
    {
        try
        {
            var e = (IUIAutomationElement)el;
            return ((string Value, string Toggle)?)(ValueOf(e), ToggleOf(e));
        }
        catch { return null; }
    });

    private static Touched? Touch(IUIAutomation a, IUIAutomationElement? e, Point? p)
    {
        var walker = a.ControlViewWalker;
        var el = e;
        for (int i = 0; el != null && i < 5; i++)
        {
            int type = el.CurrentControlType;
            if (Controls.Contains(type)) break;
            if (type is Window or Document or Pane or Table or DataGrid or List or Tree or ToolBar or MenuBar) { el = null; break; }
            el = walker.GetParentElement(el);
        }
        if (el == null) return null;
        // 点在下拉框右边的小箭头上：算点了下拉框
        if (el.CurrentControlType == Button && walker.GetParentElement(el) is { } parent && parent.CurrentControlType == ComboBox) el = parent;
        if (!AllowOwnProcess && el.CurrentProcessId == Environment.ProcessId) return null;
        int t = el.CurrentControlType;
        var rc = el.CurrentBoundingRectangle;
        var box = Rectangle.FromLTRB(rc.left, rc.top, rc.right, rc.bottom);
        var name = Clean(el.CurrentName);
        if (name.Length == 0)
            try { if (el.CurrentLabeledBy is { } lb) name = Clean(lb.CurrentName); } catch { }
        bool pw = el.CurrentIsPassword != 0;
        var at = p ?? new Point(box.X + box.Width / 2, box.Y + box.Height / 2);
        return new Touched(t, Kinds.TryGetValue(t, out var k) ? k : "item", name, box, pw ? "" : ValueOf(el), pw, ToggleOf(el), Native.RootAt(at), el);
    }

    private static string ValueOf(IUIAutomationElement e)
    {
        if (e.CurrentIsPassword != 0) return "";
        if (e.GetCurrentPropertyValue(PValue) is string v && v.Trim().Length > 0) return v.Replace("\r", "").Trim();
        // 老式下拉框没有「值」：读它的辅助功能值（选中的那一项）
        return e.CurrentControlType == ComboBox && e.GetCurrentPropertyValue(30093) is string lv ? lv.Trim() : "";
    }

    private static string ToggleOf(IUIAutomationElement e) =>
        e.GetCurrentPropertyValueEx(PToggle, 1) is int t ? t switch { 1 => "on", 0 => "off", _ => "" } : "";
}
