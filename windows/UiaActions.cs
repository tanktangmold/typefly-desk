using System.Runtime.InteropServices;
using Interop.UIAutomationClient;

namespace TypeflyGuide;

/// 自动做一步的结果：Done 做到了；NoWay 这个控件不接受这种做法（就圈出来让你点）；
/// Gone 控件不在了、那个位置上是别的窗口；Refused 不该替你做（看起来要删东西、是密码框）。How 是写日志用的几个英文词。
/// CanPost：UI Automation 叫不动，但那个位置上看过了（没有危险的按钮、没有开关），可以往窗口里送一下点击
internal enum Did { Done, NoWay, Gone, Refused }

internal sealed record Acted(Did Did, string How, bool CanPost = false)
{
    /// 送点击时该点的位置（里面的字、链接正中）；空的就点 AI 给的那个位置
    public Point At { get; init; }
    public bool Ok => Did == Did.Done;
}

/// 要填字的那个框：找到没有、光标放进去没有、框里原来有几个字
internal sealed record Field(Did Did, string How, object? Element, bool Focused, int Length);

/// 不动鼠标：直接叫控件自己做（点、选、展开、打勾、选下拉框里的一项、填字、滚动）。
/// 鼠标一直是你的；那个窗口在后面、被别的窗口挡住也照样做（最小化了不行）。控件不接受的，圈出来让你自己点
internal static partial class Uia
{
    private const int InvokeP = 10000, ValueP = 10002, RangeP = 10003, ScrollP = 10004, ExpandP = 10005, SelItemP = 10010, TextP = 10014,
        ToggleP = 10015, LegacyP = 10018;
    private const int PScrollAvailable = 30034;
    private const int Timeout = unchecked((int)0x80131505);   // UIA_E_TIMEOUT：程序太久没回话（按钮点开了一个对话框，常有的事）

    private static bool Fails(Exception e) => e is COMException or InvalidOperationException or UnauthorizedAccessException
        or ArgumentException or InvalidCastException or NotImplementedException or TimeoutException;

    private static string Hr(Exception e) => $"{e.GetType().Name} {e.HResult:X8}";

    private enum Way { Focus, Ready, Invoke, Select, Expand, Toggle, Default }

    // MARK: 找到要做事的那个控件

    /// AI 挑的那一项（读屏幕时拿到的控件）；没有、或者已经不在了，就看那个位置上是什么（只认 window 那个窗口里的）
    private static IUIAutomationElement? Resolve(IUIAutomation a, object? element, Point p, IntPtr window)
    {
        if (element is IUIAutomationElement e)
        {
            try { _ = e.CurrentControlType; return e; }
            catch (Exception x) when (Fails(x)) { }   // 页面变了，原来那个控件没了
        }
        if (p.IsEmpty) return null;
        try
        {
            // 那个位置上挡着别的窗口（你正在用的那个）：不在屏幕的那一点上找（会找到你的窗口），
            // 从任务窗口自己的控件里一层层往里找包住那一点的
            if (window != IntPtr.Zero && !Native.BelongsTo(Native.RootAt(p), window))
            {
                var root = a.ElementFromHandle(window);
                var inside = root != null ? PathTo(a, root, p) : null;
                return inside is { Count: > 1 } ? inside[^1] : null;
            }
            var at = a.ElementFromPoint(new tagPOINT { x = p.X, y = p.Y });
            if (at == null) return null;
            if ((uint)at.CurrentProcessId == (uint)Environment.ProcessId && !AllowOwnProcess) return null;
            return at;
        }
        catch (Exception x) when (Fails(x)) { return null; }
    }

    /// 字、图标本身做不了什么：往外找能做的那一层（链接、按钮、列表项），最多往外 4 层，不到整个窗口、整个页面。
    /// 也不到占了半个窗口的一大块：很多网页把点击事件挂在最外面那一层，叫它「点」一下，点到的是整页，不是你要的那一项
    private static (IUIAutomationElement, Way)? Actionable(IUIAutomation a, IUIAutomationElement e, bool change, bool canFocus, IntPtr window)
    {
        var walker = a.ControlViewWalker;
        var start = Box(e);
        long startArea = Math.Max(1L, (long)start.Width * start.Height);
        var win = window != IntPtr.Zero ? Native.VisibleBounds(window) : Rectangle.Empty;
        long winArea = (long)win.Width * win.Height;
        IUIAutomationElement? el = e;
        for (int depth = 0; depth < 5 && el != null; depth++)
        {
            int type = el.CurrentControlType;
            if (depth > 0 && type is Window or Pane or Document or AppBar or TitleBar or MenuBar or ToolBar or StatusBar or Tab or List or Tree or Table or DataGrid)
                return null;
            if (depth > 0 && winArea > 0)
            {
                var b = Box(el);
                long area = (long)b.Width * b.Height;
                if (area * 2 > winArea && area > startArea * 4) return null;
            }
            // 网页里很大的一块（没有自己的角色，比如整页、整个左栏）也有「点」的动作：多半是整页统一接点击事件（React 就这样）。
            // 叫它「点」等于点在它正中间、点不到你要的那一行：不叫它，往你要点的那个位置送点击
            if (type is Group or Custom or Document && winArea > 0)
            {
                var b = Box(el);
                if ((long)b.Width * b.Height * 4 > winArea) return null;
            }
            if (el.CurrentIsEnabled == 0) return null;
            if (WayFor(el, type, change, canFocus) is { } way) return (el, way);
            // 「打开」这一步点到了开关、单选：那是改设置，要先问你
            if (!change && (Has(el, ToggleP) || type is CheckBox or RadioButton or Slider)) return null;
            el = walker.GetParentElement(el);
        }
        return null;
    }

    private static bool Has(IUIAutomationElement e, int pattern) => e.GetCurrentPattern(pattern) != null;

    /// 网页里没指定哪一块：叫扩展滚整页（不动鼠标）
    private static async Task<(Acted Acted, double Before, double After)> WebPageScroll(IntPtr window, string dir)
    {
        if (await Web.TabForWindowAsync(window) is long tab) return await Web.ScrollAsync(null, tab, dir);
        return (new Acted(Did.Gone, "web: no tab"), -1, -1);
    }

    /// 网页里（扩展读的）：那个框、下拉框现在的值里有没有这段字
    private static async Task<bool> WebShows(WebRef w, string text)
    {
        var now = await Web.ValueAsync(w);
        return now != null && Squash(now).Contains(Squash(text), StringComparison.Ordinal);
    }

    /// 测试用：照旧的做法点一大块（不找里面的链接），看是不是真的点不开
    internal static bool NoInnerForTest;

    /// 一块地方（不是按钮、链接本身）：列表项、表格行、组、自定义的一块、字、图、面板
    private static bool IsBlock(int type) => type is ListItem or DataItem or TreeItem or Group or Custom or Text or Image or Pane;

    /// 一块地方里真正能点的：先挑你要点的那个位置上的链接、按钮，没有就挑第一个链接，再没有挑第一个按钮（看不见的、灰的不算）
    private static IUIAutomationElement? InnerClickable(IUIAutomation a, IUIAutomationElement e, Point p)
    {
        try
        {
            var cond = a.CreateOrCondition(a.CreatePropertyCondition(30003, Hyperlink),
                a.CreateOrCondition(a.CreatePropertyCondition(30003, Button), a.CreatePropertyCondition(30003, MenuItem)));
            var all = e.FindAll(TreeScope.TreeScope_Descendants, cond);
            IUIAutomationElement? link = null, button = null;
            for (int i = 0; i < all.Length && i < 80; i++)
            {
                var k = all.GetElement(i);
                if (k.CurrentIsEnabled == 0 || k.CurrentIsOffscreen != 0) continue;
                var b = Box(k);
                if (b.Width <= 0 || b.Height <= 0) continue;
                if (!p.IsEmpty && b.Contains(p)) return k;
                if (k.CurrentControlType == Hyperlink) link ??= k; else button ??= k;
            }
            return link ?? button;
        }
        catch (Exception x) when (Fails(x)) { return null; }
    }

    /// 一块地方里第一段有字的正中（没有能点的链接、按钮时，往字上送点击，不往空白处送）
    private static Point? InnerText(IUIAutomation a, IUIAutomationElement e)
    {
        try
        {
            var all = e.FindAll(TreeScope.TreeScope_Descendants, a.CreatePropertyCondition(30003, Text));
            for (int i = 0; i < all.Length && i < 80; i++)
            {
                var k = all.GetElement(i);
                if (k.CurrentIsOffscreen != 0 || string.IsNullOrWhiteSpace(k.CurrentName)) continue;
                var b = Box(k);
                if (b.Width > 0 && b.Height > 0) return new Point(b.X + b.Width / 2, b.Y + b.Height / 2);
            }
        }
        catch (Exception x) when (Fails(x)) { }
        return null;
    }

    /// 日志里写做在了哪种控件上（只写种类和大小，不写名字）
    private static string What(IUIAutomationElement e)
    {
        try
        {
            int type = e.CurrentControlType;
            var b = Box(e);
            return $"{(Kinds.TryGetValue(type, out var k) ? k : "type " + type)} {b.Width}×{b.Height}";
        }
        catch (Exception x) when (Fails(x)) { return "?"; }
    }

    private static Way? WayFor(IUIAutomationElement e, int type, bool change, bool canFocus)
    {
        if (!change && IsField(e, type)) return canFocus ? Way.Focus : Way.Ready;
        if (change && Has(e, ToggleP)) return Way.Toggle;
        if (!change && Has(e, ToggleP)) return null;
        if (Has(e, InvokeP)) return Way.Invoke;
        if (Has(e, SelItemP)) return Way.Select;
        if (!change && e.GetCurrentPattern(ExpandP) is IUIAutomationExpandCollapsePattern ex &&
            ex.CurrentExpandCollapseState != ExpandCollapseState.ExpandCollapseState_LeafNode) return Way.Expand;
        if (e.GetCurrentPattern(LegacyP) is IUIAutomationLegacyIAccessiblePattern acc && !string.IsNullOrEmpty(acc.CurrentDefaultAction))
            return Way.Default;
        return null;
    }

    private static string Do(IUIAutomationElement e, Way way)
    {
        try
        {
            switch (way)
            {
                case Way.Focus: e.SetFocus(); return "focus";
                case Way.Ready: return "ready";
                case Way.Invoke: ((IUIAutomationInvokePattern)e.GetCurrentPattern(InvokeP)).Invoke(); return "invoke";
                case Way.Select: ((IUIAutomationSelectionItemPattern)e.GetCurrentPattern(SelItemP)).Select(); return "select";
                case Way.Expand:
                    var ex = (IUIAutomationExpandCollapsePattern)e.GetCurrentPattern(ExpandP);
                    if (ex.CurrentExpandCollapseState != ExpandCollapseState.ExpandCollapseState_Expanded) ex.Expand();
                    return "expand";
                case Way.Toggle: ((IUIAutomationTogglePattern)e.GetCurrentPattern(ToggleP)).Toggle(); return "toggle";
                default: ((IUIAutomationLegacyIAccessiblePattern)e.GetCurrentPattern(LegacyP)).DoDefaultAction(); return "default action";
            }
        }
        catch (COMException x) when (x.HResult == Timeout)
        {
            return way.ToString().ToLowerInvariant() + " (slow)";   // 多半已经做了，只是那个程序在忙（比如弹出了对话框）
        }
    }

    /// 点了就会做事的控件，名字里有「删除」「付款」「发送」这类词：不替你点。
    /// 链接、菜单项名字很长时是一段内容（一条消息、一个标题），里面有「购买」也只是打开它；字、图标只看短的（画出来的按钮）
    private static bool Risky(int type, string? name)
    {
        var n = Clean(name);
        return type switch
        {
            Button or SplitButton or CheckBox or RadioButton => GuideStep.IsRisky(n),
            Hyperlink or MenuItem => n.Length <= 24 && GuideStep.IsRisky(n),
            Text or Image => n.Length <= 16 && GuideStep.IsRisky(n),
            _ => false,
        };
    }

    private static bool Risky(IUIAutomationElement e) => Risky(e.CurrentControlType, e.CurrentName);

    /// 从 root 往里，一层层找包住 p 的那一项（同一层有几个就取最小的）：点 p 时真正点到的东西
    private static List<IUIAutomationElement> PathTo(IUIAutomation a, IUIAutomationElement root, Point p)
    {
        var path = new List<IUIAutomationElement> { root };
        var el = root;
        for (int depth = 0; depth < 40; depth++)
        {
            // 先看控件；这一层没有包住 p 的（网页里没名字的一层 div 常常不算控件），再看全部
            var best = SmallestAt(a, el, p, a.ControlViewCondition) ?? SmallestAt(a, el, p, a.RawViewCondition);
            if (best == null) break;
            path.Add(best);
            el = best;
        }
        return path;
    }

    private static IUIAutomationElement? SmallestAt(IUIAutomation a, IUIAutomationElement parent, Point p, IUIAutomationCondition condition)
    {
        IUIAutomationElementArray? kids;
        try { kids = parent.FindAllBuildCache(TreeScope.TreeScope_Children, condition, cache); }
        catch (Exception x) when (Fails(x)) { return null; }
        if (kids == null) return null;
        IUIAutomationElement? best = null;
        long bestArea = long.MaxValue;
        for (int i = 0; i < kids.Length; i++)
        {
            var k = kids.GetElement(i);
            var rc = k.CachedBoundingRectangle;
            var r = Rectangle.FromLTRB(rc.left, rc.top, rc.right, rc.bottom);
            if (!r.Contains(p)) continue;
            long area = (long)r.Width * r.Height;
            if (area < bestArea) { best = k; bestArea = area; }
        }
        return best;
    }

    private static Rectangle Box(IUIAutomationElement e)
    {
        var rc = e.CurrentBoundingRectangle;
        return Rectangle.FromLTRB(rc.left, rc.top, rc.right, rc.bottom);
    }

    // MARK: 打开、改设置

    /// 「打开」这一步：链接、按钮、菜单项、标签页、列表项、展开项……叫它自己做。
    /// 输入框：在前台时把光标放进去；在后台时什么都不做（下一步填字时直接填）
    public static Task<Acted> OpenAsync(object? element, Point p, IntPtr window, bool canFocus, bool inner = false) => element is WebRef w ? Web.ClickAsync(w) : Act(element, p, window, false, canFocus, inner);

    /// 「改设置」这一步（你说了「改」以后）：开关打勾、选单选、点「应用」「保存」这类按钮
    public static Task<Acted> ChangeAsync(object? element, Point p, IntPtr window) => element is WebRef w ? Web.ToggleAsync(w) : Act(element, p, window, true, false);

    private static Task<Acted> Act(object? element, Point p, IntPtr window, bool change, bool canFocus, bool inner = false) => Run(a =>
    {
        try
        {
            var e = Resolve(a, element, p, window);
            if (e == null) return new Acted(Did.Gone, "nothing there");
            // 上一次点这一块屏幕没变（点在了空白处）：这次点里面真正能点的链接、按钮；没有就往里面的字正中送一下点击
            if (inner && !change && IsBlock(e.CurrentControlType))
            {
                if (InnerClickable(a, e, p) is { } ic && WayFor(ic, ic.CurrentControlType, change, canFocus) is { } iw)
                    return Risky(ic) ? new Acted(Did.Refused, "risky label inside") : new Acted(Did.Done, $"{Do(ic, iw)} {What(ic)} (inside {What(e)}, retry)");
                if (InnerText(a, e) is { } tc) return new Acted(Did.NoWay, "retry on the text", CanPost: true) { At = tc };
            }
            if (Actionable(a, e, change, canFocus, window) is { } found)
            {
                var (el, way) = found;
                if (Risky(el)) return new Acted(Did.Refused, "risky label");
                // 一大块（列表里的一张卡片、一行、一组）自己只有「默认动作」：那等于点在它正中间，常常是空白处，点了没反应。
                // 里面有真正能点的链接、按钮，就点那个
                if (!change && !NoInnerForTest && way is Way.Default or Way.Select && IsBlock(el.CurrentControlType) && InnerClickable(a, el, p) is { } ic2
                    && WayFor(ic2, ic2.CurrentControlType, change, canFocus) is { } iw2)
                    return Risky(ic2) ? new Acted(Did.Refused, "risky label inside") : new Acted(Did.Done, $"{Do(ic2, iw2)} {What(ic2)} (inside {What(el)})");
                return new Acted(Did.Done, $"{Do(el, way)} {What(el)}");
            }
            // 它自己、外面几层都叫不动（很多网页的「按钮」只是一块有点击事件的区域）：看点那个位置时真正点到的是什么
            var box = Box(e);
            var at = p.IsEmpty || !box.Contains(p) ? new Point(box.X + box.Width / 2, box.Y + box.Height / 2) : p;
            if (box.Width <= 0 || box.Height <= 0) return new Acted(Did.NoWay, "no pattern, no box");
            var path = PathTo(a, e, at);
            foreach (var x in path)
            {
                int type = x.CurrentControlType;
                if (Risky(type, x.CurrentName)) return new Acted(Did.Refused, "risky label inside");
                // 「打开」这一步点到开关、单选上：那是改设置，要先问你
                if (!change && (type is CheckBox or RadioButton or Slider || Has(x, ToggleP))) return new Acted(Did.NoWay, "toggle inside");
            }
            for (int i = path.Count - 1; i >= 1; i--)
            {
                var x = path[i];
                if (x.CurrentIsEnabled == 0) continue;
                if (WayFor(x, x.CurrentControlType, change, canFocus) is { } way) return new Acted(Did.Done, $"{Do(x, way)} {What(x)} (inside)");
            }
            return new Acted(Did.NoWay, "no pattern", CanPost: true);
        }
        catch (Exception x) when (Fails(x)) { return new Acted(Did.Gone, "failed: " + Hr(x)); }
    });

    // MARK: 下拉框：选一项

    /// 改下拉框：选项一直在里面的（网页、Windows 自己的下拉框）直接选；不在的先展开，再在列表（或者弹出来的窗口）里找，选好收起来
    public static Task<Acted> PickAsync(object? element, Point p, IntPtr window, string choose) => element is WebRef w ? Web.PickAsync(w, choose) : Run(a =>
    {
        try
        {
            var e = Resolve(a, element, p, window);
            if (e == null) return new Acted(Did.Gone, "nothing there");
            var combo = UpTo(a, e, ComboBox) ?? e;
            var want = Plain(choose);
            if (want.Length == 0) return new Acted(Did.NoWay, "no choice");
            if (ShowsNow(a, combo, want)) return new Acted(Did.Done, "already");
            if (ChooseAmong(a, combo, want)) { Close(combo); return new Acted(Did.Done, "select"); }
            // 老式下拉框（Win32、WinForms）：用它自己的消息选，不展开（叫它展开会先把焦点放进去，把它的窗口拉到最前面）
            if (PickByMessage(combo, want))
            {
                Thread.Sleep(150);
                if (ShowsNow(a, combo, want)) return new Acted(Did.Done, "select by message");
            }
            if (combo.GetCurrentPattern(ExpandP) is not IUIAutomationExpandCollapsePattern ex) return new Acted(Did.NoWay, "no list");
            ex.Expand();
            Thread.Sleep(450);
            bool ok = ChooseAmong(a, combo, want) || ChooseInPopups(a, combo, want);
            Thread.Sleep(200);
            Close(combo);
            return ok ? new Acted(Did.Done, "expand and select") : new Acted(Did.NoWay, "choice not found");
        }
        catch (Exception x) when (Fails(x)) { return new Acted(Did.Gone, "failed: " + Hr(x)); }
    });

    private const uint CB_GETCOUNT = 0x0146, CB_GETLBTEXT = 0x0148, CB_GETLBTEXTLEN = 0x0149, CB_SETCURSEL = 0x014E, WM_COMMAND = 0x0111;
    private const int CBN_SELCHANGE = 1, CBN_SELENDOK = 9;

    /// 老式下拉框（Win32、WinForms 的 ComboBox）：一项项读出它的字，找到就用 CB_SETCURSEL 选上，
    /// 再像你自己选的时候那样告诉它的父窗口（CBN_SELCHANGE、CBN_SELENDOK）。不展开、不碰焦点和前台窗口
    private static bool PickByMessage(IUIAutomationElement combo, string want)
    {
        IntPtr h;
        try { h = (IntPtr)combo.CurrentNativeWindowHandle; }
        catch (Exception x) when (Fails(x)) { return false; }
        if (h == IntPtr.Zero || Native.ClassName(h).IndexOf("ComboBox", StringComparison.OrdinalIgnoreCase) < 0) return false;
        long n = Native.Send(h, CB_GETCOUNT, 0, IntPtr.Zero);
        if (n <= 0 || n > 5000) return false;
        for (int i = 0; i < n; i++)
        {
            long len = Native.Send(h, CB_GETLBTEXTLEN, i, IntPtr.Zero);
            if (len <= 0 || len > 1024) continue;
            if (Plain(Native.SendText(h, CB_GETLBTEXT, i, (int)len)) != want) continue;
            if (Native.Send(h, CB_SETCURSEL, i, IntPtr.Zero) != i) return false;
            var parent = Native.GetParent(h);
            long id = Native.GetDlgCtrlID(h) & 0xFFFF;
            Native.Send(parent, WM_COMMAND, id | (CBN_SELCHANGE << 16), h);
            Native.Send(parent, WM_COMMAND, id | (CBN_SELENDOK << 16), h);
            return true;
        }
        return false;
    }

    private static IUIAutomationElement? UpTo(IUIAutomation a, IUIAutomationElement e, int type)
    {
        var walker = a.ControlViewWalker;
        IUIAutomationElement? el = e;
        for (int i = 0; i < 5 && el != null; i++)
        {
            if (el.CurrentControlType == type) return el;
            el = walker.GetParentElement(el);
        }
        return null;
    }

    private static bool ChooseAmong(IUIAutomation a, IUIAutomationElement root, string want)
    {
        IUIAutomationElementArray all;
        try { all = root.FindAllBuildCache(TreeScope.TreeScope_Descendants, a.ControlViewCondition, cache); }
        catch (Exception x) when (Fails(x)) { return false; }
        for (int i = 0; i < all.Length; i++)
        {
            var it = all.GetElement(i);
            if (it.CachedControlType is not (ListItem or MenuItem or DataItem or RadioButton or TreeItem)) continue;
            if (Plain(it.CachedName) != want) continue;
            if (it.GetCurrentPattern(SelItemP) is IUIAutomationSelectionItemPattern s) { s.Select(); return true; }
            if (it.GetCurrentPattern(InvokeP) is IUIAutomationInvokePattern inv) { inv.Invoke(); return true; }
        }
        return false;
    }

    private static bool ChooseInPopups(IUIAutomation a, IUIAutomationElement combo, string want)
    {
        var owner = Native.RootOf((IntPtr)combo.CurrentNativeWindowHandle);
        if (owner == IntPtr.Zero) owner = Native.RootAt(Center(combo));
        if (owner == IntPtr.Zero) return false;
        var screen = Screen.FromPoint(Center(combo)).Bounds;
        foreach (var h in PopupsOf(owner, (uint)Environment.ProcessId, screen))
        {
            try { if (ChooseAmong(a, a.ElementFromHandle(h), want)) return true; }
            catch (Exception x) when (Fails(x)) { }
        }
        return false;
    }

    private static Point Center(IUIAutomationElement e)
    {
        var rc = e.CurrentBoundingRectangle;
        return new Point((rc.left + rc.right) / 2, (rc.top + rc.bottom) / 2);
    }

    private static void Close(IUIAutomationElement combo)
    {
        try
        {
            if (combo.GetCurrentPattern(ExpandP) is IUIAutomationExpandCollapsePattern ex &&
                ex.CurrentExpandCollapseState == ExpandCollapseState.ExpandCollapseState_Expanded) ex.Collapse();
        }
        catch (Exception x) when (Fails(x)) { }
    }

    /// 下拉框现在显示的是不是 choose（列表已经收起来）
    public static Task<bool> ShowsAsync(string choose, object? element, Point p, IntPtr window) => element is WebRef w ? WebShows(w, choose) : Run(a =>
    {
        try
        {
            var e = Resolve(a, element, p, window);
            if (e == null) return false;
            return ShowsNow(a, UpTo(a, e, ComboBox) ?? e, Plain(choose));
        }
        catch (Exception x) when (Fails(x)) { return false; }
    });

    private static bool ShowsNow(IUIAutomation a, IUIAutomationElement c, string want)
    {
        if (c.GetCurrentPattern(ExpandP) is IUIAutomationExpandCollapsePattern ex &&
            ex.CurrentExpandCollapseState == ExpandCollapseState.ExpandCollapseState_Expanded) return false;
        if (c.GetCurrentPattern(ValueP) is IUIAutomationValuePattern v && Plain(v.CurrentValue) == want) return true;
        if (c.GetCurrentPattern(SelectionPattern) is IUIAutomationSelectionPattern sel)
        {
            var arr = sel.GetCurrentSelection();
            for (int i = 0; i < arr.Length; i++)
                if (Plain(arr.GetElement(i).CurrentName) == want) return true;
        }
        if (Plain(c.CurrentName).Contains(want) && c.CurrentControlType == ComboBox) return true;
        return false;
    }

    // MARK: 填字

    /// 填字之前：找到那个框（AI 指的可能是框里的提示字、框外面那一层）；canFocus 时把光标放进去（粘贴要用）
    public static Task<Field> FieldAsync(object? element, Point p, IntPtr window, bool canFocus) => element is WebRef w
        ? Task.FromResult(w.Secret ? new Field(Did.Refused, "web: password", null, false, 0) : new Field(Did.Done, "web", w, false, 0)) : Run(a =>
    {
        try
        {
            var e = Resolve(a, element, p, window);
            if (e == null) return new Field(Did.Gone, "nothing there", null, false, 0);
            var f = FieldFrom(a, e);
            if (f == null) return new Field(Did.NoWay, "no text box", null, false, 0);
            if (f.CurrentIsPassword != 0) return new Field(Did.Refused, "password box", null, false, 0);
            int length = TextOf(f).Length;
            bool focused = false;
            if (canFocus)
            {
                f.SetFocus();
                Thread.Sleep(150);
                focused = FocusIsIn(a, f);
            }
            return new Field(Did.Done, focused ? "focused" : "found", f, focused, length);
        }
        catch (Exception x) when (Fails(x)) { return new Field(Did.Gone, "failed: " + Hr(x), null, false, 0); }
    });

    /// 直接把框里的字换成 text（不用光标、不用剪贴板；窗口在后面也行）
    public static Task<bool> SetTextAsync(object field, string text) => field is WebRef w ? Web.FillAsync(w, text) : Run(a =>
    {
        try
        {
            if (field is not IUIAutomationElement f) return false;
            if (f.GetCurrentPattern(ValueP) is not IUIAutomationValuePattern v)
            {
                // 数字框（库存、数量）有的只认「范围值」
                if (f.GetCurrentPattern(RangeP) is IUIAutomationRangeValuePattern rv && rv.CurrentIsReadOnly == 0 &&
                    double.TryParse(text.Trim(), System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out var number))
                {
                    rv.SetValue(number);
                    return true;
                }
                Log.Write("填字：这个框不让直接设字（没有 Value）");
                return false;
            }
            if (v.CurrentIsReadOnly != 0) { Log.Write("填字：这个框是只读的"); return false; }
            v.SetValue(text);
            return true;
        }
        catch (Exception x) when (Fails(x)) { Log.Write($"填字：设值失败 {Hr(x)}"); }
        return false;
    });

    /// 填字之前记下窗口里其他框的字：填完核对一遍，没有别的框被改到
    public static Task<List<(object Element, string Value)>> SnapshotFieldsAsync(IntPtr window, object? except) => except is WebRef
        ? Task.FromResult(new List<(object Element, string Value)>()) : Run(a =>
    {
        var list = new List<(object, string)>();
        try
        {
            if (window == IntPtr.Zero) return list;
            var root = a.ElementFromHandle(window);
            if (root == null) return list;
            var cond = a.CreateOrCondition(a.CreatePropertyCondition(30003, Edit), a.CreatePropertyCondition(30003, Spinner));
            var all = root.FindAll(TreeScope.TreeScope_Descendants, cond);
            for (int i = 0; i < all.Length && i < 300; i++)
            {
                var e = all.GetElement(i);
                if (except is IUIAutomationElement x && a.CompareElements(e, x) != 0) continue;
                if (e.CurrentIsPassword != 0) continue;
                list.Add((e, TextOf(e)));
            }
        }
        catch (Exception x) when (Fails(x)) { Log.Write($"填字：记不下其他框 {Hr(x)}"); }
        return list;
    });

    /// 填完以后：别的框里冒出了要填的字（填错了地方）→ 改回原来的字。返回改回去的框的名字
    public static Task<List<string>> UndoStrayAsync(List<(object Element, string Value)> before, string text) => before.Count == 0 ? Task.FromResult(new List<string>()) : Run(a =>
    {
        var fixedNames = new List<string>();
        var want = Squash(text);
        if (want.Length == 0) return fixedNames;
        foreach (var (o, old) in before)
        {
            try
            {
                if (o is not IUIAutomationElement e) continue;
                var now = TextOf(e);
                if (now == old || !Squash(now).Contains(want, StringComparison.Ordinal) || Squash(old).Contains(want, StringComparison.Ordinal)) continue;
                if (e.GetCurrentPattern(ValueP) is IUIAutomationValuePattern v && v.CurrentIsReadOnly == 0) v.SetValue(old);
                fixedNames.Add(e.CurrentName is { Length: > 0 } n ? n : "?");
            }
            catch (Exception x) when (Fails(x)) { }
        }
        return fixedNames;
    });

    /// 框里现在的字
    public static Task<string?> TextOfAsync(object field) => field is WebRef w ? Web.ValueAsync(w) : Run(a =>
    {
        try { return field is IUIAutomationElement f ? TextOf(f) : null; }
        catch (Exception x) when (Fails(x)) { return (string?)null; }
    });

    /// 框里现在有没有 text（不管空格、换行）。网页（Edge、Chrome）的控件过一会儿才跟上：最多等 1.5 秒
    public static Task<bool> HasTextAsync(object field, string text) => field is WebRef w ? WebShows(w, text) : Run(a =>
    {
        if (field is not IUIAutomationElement f) return false;
        var want = Squash(text);
        for (int i = 0; i < 10; i++)
        {
            try { if (Squash(TextOf(f)).Contains(want, StringComparison.Ordinal)) return true; }
            catch (Exception x) when (Fails(x)) { return false; }
            Thread.Sleep(150);
        }
        return false;
    });

    private static IUIAutomationElement? FieldFrom(IUIAutomation a, IUIAutomationElement e)
    {
        // 能打字的下拉框（打开文件窗口的「文件名」、地址栏一类）：字其实在里面那个编辑框里，给下拉框设值不一定进得去
        if (e.CurrentControlType == ComboBox && e.FindFirst(TreeScope.TreeScope_Children, a.CreatePropertyCondition(30003, Edit)) is { } inner
            && IsField(inner, Edit)) return inner;
        if (IsField(e, e.CurrentControlType)) return e;
        var walker = a.ControlViewWalker;
        IUIAutomationElement? up = e;
        for (int i = 0; i < 3; i++)
        {
            up = walker.GetParentElement(up);
            if (up == null) break;
            int type = up.CurrentControlType;
            if (IsField(up, type)) return up;
            if (type is Window or Pane or Document) break;
        }
        // 指的是一块地方（一组、一段字）：里面只有一个框才用它；有好几个框不猜（猜错了会改到别的框，比如标题）
        var kids = e.FindAll(TreeScope.TreeScope_Descendants, a.ControlViewCondition);
        IUIAutomationElement? only = null;
        for (int i = 0; i < kids.Length && i < 200; i++)
        {
            var k = kids.GetElement(i);
            if (!IsField(k, k.CurrentControlType)) continue;
            if (only != null) { Log.Write("填字：那块地方里有好几个框，不猜是哪个"); return null; }
            only = k;
        }
        return only;
    }

    /// 能打字的框：有能改的值（网页的输入框、多行框、可编辑区域，Windows 的编辑框）
    private static bool IsField(IUIAutomationElement e, int type)
    {
        if (type is not (Edit or Spinner or Document or ComboBox or Group or Custom or Pane)) return false;
        if (e.GetCurrentPattern(ValueP) is IUIAutomationValuePattern v) return v.CurrentIsReadOnly == 0 && e.CurrentIsEnabled != 0;
        if (type == Spinner && e.GetCurrentPattern(RangeP) is IUIAutomationRangeValuePattern rv) return rv.CurrentIsReadOnly == 0 && e.CurrentIsEnabled != 0;
        return type == Edit && e.CurrentIsKeyboardFocusable != 0;
    }

    private static string TextOf(IUIAutomationElement f)
    {
        if (f.GetCurrentPattern(ValueP) is IUIAutomationValuePattern v && v.CurrentValue is { Length: > 0 } s) return s;
        if (f.GetCurrentPattern(TextP) is IUIAutomationTextPattern t) return t.DocumentRange.GetText(20000) ?? "";
        if (f.GetCurrentPattern(RangeP) is IUIAutomationRangeValuePattern rv)
            return rv.CurrentValue.ToString(System.Globalization.CultureInfo.InvariantCulture);
        return "";
    }

    private static bool FocusIsIn(IUIAutomation a, IUIAutomationElement f)
    {
        var focused = a.GetFocusedElement();
        var walker = a.ControlViewWalker;
        for (int i = 0; i < 4 && focused != null; i++)
        {
            if (a.CompareElements(focused, f) != 0) return true;
            focused = walker.GetParentElement(focused);
        }
        return false;
    }

    /// 设置页上要找的那一行在下面、没露出来：叫它自己滚到看得见的地方（只滚动，不碰开关）。滚到了回来 true
    public static Task<bool> RevealAsync(IntPtr window, IReadOnlyList<string> labels) => Run(a =>
    {
        const int ScrollItemP = 10017;
        static string N(string s) => new string(s.Where(ch => !char.IsWhiteSpace(ch)).ToArray()).ToLowerInvariant();
        try
        {
            var all = a.ElementFromHandle(window).FindAll(TreeScope.TreeScope_Descendants, a.CreateTrueCondition());
            var keys = labels.Select(N).Where(k => k.Length > 0).ToList();
            var walker = a.ControlViewWalker;
            for (int i = 0; i < all.Length && i < 3000; i++)
            {
                var e = all.GetElement(i);
                string name;
                try { name = N(e.CurrentName ?? ""); } catch (Exception x) when (Fails(x)) { continue; }
                if (name.Length == 0 || !keys.Any(k => name.Contains(k))) continue;
                IUIAutomationElement? el = e;
                for (int up = 0; up < 6 && el != null; up++)
                {
                    if (el.GetCurrentPattern(ScrollItemP) is IUIAutomationScrollItemPattern si)
                    {
                        si.ScrollIntoView();
                        Thread.Sleep(300);
                        return true;
                    }
                    el = walker.GetParentElement(el);
                }
            }
        }
        catch (Exception x) when (Fails(x)) { Log.Write("滚到那个开关：" + Hr(x)); }
        return false;
    });

    /// 把光标放进这个框（窗口在最前面时用，按键前）
    public static Task<bool> FocusAsync(object element) => element is WebRef ? Task.FromResult(true) : Run(a =>
    {
        try { if (element is IUIAutomationElement e) { e.SetFocus(); return true; } }
        catch (Exception x) when (Fails(x)) { Log.Write("放光标：" + Hr(x)); }
        return false;
    });

    /// 测试用：一个窗口（控件）自己的那一项
    public static Task<object?> ElementOfAsync(IntPtr hwnd) => Run(a => (object?)a.ElementFromHandle(hwnd));

    public static string Squash(string? s) => new((s ?? "").Where(c => !char.IsWhiteSpace(c)).ToArray());

    // MARK: 滚动

    /// 滚一页：找到那个位置上能往这个方向滚的那一块（网页、列表、侧边栏），叫它自己滚（不用滚轮，鼠标不动）。
    /// 回来滚动前后的位置（0…100，读不出来是 -1）
    public static Task<(Acted Acted, double Before, double After)> ScrollAsync(object? element, Point p, IntPtr window, string dir) => element is WebRef w
        ? Web.ScrollAsync(w, w.TabId, dir)
        : element == null && Web.LastTabWindow == window && window != IntPtr.Zero ? WebPageScroll(window, dir) : Run(a =>
    {
        bool horizontal = dir is "left" or "right";
        try
        {
            var e = Resolve(a, element, p, window);
            var sc = (e != null ? ScrollableFrom(a, e, horizontal) : null) ?? ScrollableAt(a, window, p, horizontal);
            if (sc == null) return (new Acted(Did.NoWay, "no scroll pattern"), -1.0, -1.0);
            var pat = (IUIAutomationScrollPattern)sc.GetCurrentPattern(ScrollP);
            double Percent() => horizontal ? pat.CurrentHorizontalScrollPercent : pat.CurrentVerticalScrollPercent;
            double before = Percent();
            var amount = dir is "down" or "right" ? ScrollAmount.ScrollAmount_LargeIncrement : ScrollAmount.ScrollAmount_LargeDecrement;
            try
            {
                if (horizontal) pat.Scroll(amount, ScrollAmount.ScrollAmount_NoAmount);
                else pat.Scroll(ScrollAmount.ScrollAmount_NoAmount, amount);
            }
            catch (Exception x) when (Fails(x))
            {
                return (new Acted(Did.Done, "at the end: " + Hr(x)), before, before);   // 已经到头了，有的程序会报错
            }
            // 网页滚完，位置过一会儿才更新：最多等 1 秒
            double after = before;
            for (int i = 0; i < 7; i++)
            {
                Thread.Sleep(150);
                after = Percent();
                if (Math.Abs(after - before) > 0.01) break;
            }
            return (new Acted(Did.Done, "scroll pattern"), before, after);
        }
        catch (Exception x) when (Fails(x)) { return (new Acted(Did.Gone, "failed: " + Hr(x)), -1.0, -1.0); }
    });

    private static bool CanScroll(IUIAutomationElement e, bool horizontal) =>
        e.GetCurrentPattern(ScrollP) is IUIAutomationScrollPattern s &&
        (horizontal ? s.CurrentHorizontallyScrollable : s.CurrentVerticallyScrollable) != 0;

    private static IUIAutomationElement? ScrollableFrom(IUIAutomation a, IUIAutomationElement e, bool horizontal)
    {
        var walker = a.ControlViewWalker;
        IUIAutomationElement? el = e;
        for (int i = 0; i < 25 && el != null; i++)
        {
            if (CanScroll(el, horizontal)) return el;
            el = walker.GetParentElement(el);
        }
        return null;
    }

    /// 窗口里包住这个位置、能往这个方向滚的最小那一块（那个位置上挡着别的窗口时用）
    private static IUIAutomationElement? ScrollableAt(IUIAutomation a, IntPtr window, Point p, bool horizontal)
    {
        if (window == IntPtr.Zero) return null;
        var all = a.ElementFromHandle(window).FindAll(TreeScope.TreeScope_Subtree, a.CreatePropertyCondition(PScrollAvailable, true));
        IUIAutomationElement? best = null;
        long bestArea = long.MaxValue;
        for (int i = 0; i < all.Length; i++)
        {
            var e = all.GetElement(i);
            if (!CanScroll(e, horizontal)) continue;
            var rc = e.CurrentBoundingRectangle;
            var r = Rectangle.FromLTRB(rc.left, rc.top, rc.right, rc.bottom);
            if (!p.IsEmpty && !r.Contains(p)) continue;
            long area = (long)r.Width * r.Height;
            if (area < bestArea) { best = e; bestArea = area; }
        }
        return best;
    }
}
