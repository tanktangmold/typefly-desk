using Interop.UIAutomationClient;

namespace TypeflyGuide;

/// 长任务（LongTask.cs）要用的几样：只露出字的「展开」、浏览器上面那一排标签、地址栏里的网址、滚到百分之几。
/// 都是叫控件自己做（不动鼠标、不抢前台），窗口在后面、被挡住也一样
internal static partial class Uia
{
    private static bool IsChromeWindow(IntPtr w) => Native.ClassName(w).StartsWith("Chrome_WidgetWin", StringComparison.Ordinal);

    /// 窗口里的网页（浏览器窗口只在网页里找，不碰浏览器自己的工具栏）；别的程序就是整个窗口
    private static List<IUIAutomationElement> ContentRoots(IUIAutomation a, IntPtr window)
    {
        var root = a.ElementFromHandle(window);
        var list = new List<IUIAutomationElement>();
        if (!IsChromeWindow(window)) { list.Add(root); return list; }
        var docs = root.FindAll(TreeScope.TreeScope_Descendants, a.CreatePropertyCondition(PType, Document));
        for (int i = 0; i < Math.Min(docs.Length, 4); i++) list.Add(docs.GetElement(i));
        return list;
    }

    /// 能按的、只露出字的：名字是「展开」「もっと見る」「Read more」这类的按钮（链接只认没有网址、只是 # 的）。
    /// 名字里有危险的词的不按；最多按 6 个，最多 2.5 秒。回来按了哪些
    public static Task<List<string>> ExpandOnlyAsync(IntPtr window) => Run(a =>
    {
        var pressed = new List<string>();
        var deadline = DateTime.UtcNow.AddSeconds(2.5);
        try
        {
            var cond = a.CreateOrCondition(a.CreatePropertyCondition(PType, Button), a.CreatePropertyCondition(PType, Hyperlink));
            foreach (var root in ContentRoots(a, window))
            {
                var all = root.FindAll(TreeScope.TreeScope_Descendants, cond);
                for (int i = 0; i < all.Length && i < 4000 && pressed.Count < 6 && DateTime.UtcNow < deadline; i++)
                {
                    try
                    {
                        var e = all.GetElement(i);
                        var name = (e.CurrentName ?? "").Trim();
                        if (name.Length == 0 || name.Length > 24 || GuideStep.IsRisky(name)) continue;
                        // 只认名字就是「展开」「もっと見る」这类的（和 Mac 一样）：别的没展开的按钮可能是菜单、下拉框，不碰
                        if (!LongGather.IsExpandWord(name)) continue;
                        var ex = e.GetCurrentPattern(ExpandP) as IUIAutomationExpandCollapsePattern;
                        bool collapsed = ex != null && ex.CurrentExpandCollapseState == ExpandCollapseState.ExpandCollapseState_Collapsed;
                        // 已经展开的不再按（再按就收起来了）
                        if (ex != null && !collapsed) continue;
                        if (e.CurrentControlType == Hyperlink)
                        {
                            // 会跳到别的页的链接不按：只按没有网址、只是 #、javascript: 的
                            var href = e.GetCurrentPattern(ValueP) is IUIAutomationValuePattern v ? v.CurrentValue ?? "" : "";
                            if (!(href.Length == 0 || href.EndsWith('#') || href.StartsWith("javascript", StringComparison.OrdinalIgnoreCase))) continue;
                        }
                        if (ex != null && collapsed) ex.Expand();
                        else if (e.GetCurrentPattern(InvokeP) is IUIAutomationInvokePattern inv) inv.Invoke();
                        else if (e.GetCurrentPattern(LegacyP) is IUIAutomationLegacyIAccessiblePattern acc) acc.DoDefaultAction();
                        else continue;
                        pressed.Add(name);
                    }
                    catch (Exception x) when (Fails(x)) { }
                }
            }
        }
        catch (Exception x) when (Fails(x)) { Log.Write("长任务：按「展开」：" + Hr(x)); }
        return pressed;
    });

    /// 浏览器窗口上面那一排标签：标题对上的按一下（只按标签本身，网页里的标签不算）
    public static Task<bool> PressTabAsync(IntPtr window, string title) => Run(a =>
    {
        if (title.Length == 0 || !IsChromeWindow(window)) return false;
        try
        {
            var all = a.ElementFromHandle(window).FindAll(TreeScope.TreeScope_Descendants, a.CreatePropertyCondition(PType, TabItem));
            var walker = a.ControlViewWalker;
            for (int i = 0; i < all.Length && i < 300; i++)
            {
                try
                {
                    var e = all.GetElement(i);
                    var n = (e.CurrentName ?? "").Trim();
                    if (n.Length < 2 || !(n == title || n.StartsWith(title, StringComparison.Ordinal) || title.StartsWith(n, StringComparison.Ordinal))) continue;
                    bool inPage = false;
                    var up = walker.GetParentElement(e);
                    for (int k = 0; k < 10 && up != null && !inPage; k++)
                    {
                        if (up.CurrentControlType == Document) inPage = true;
                        up = walker.GetParentElement(up);
                    }
                    if (inPage) continue;
                    if (e.GetCurrentPattern(SelItemP) is IUIAutomationSelectionItemPattern s) { s.Select(); return true; }
                    if (e.GetCurrentPattern(InvokeP) is IUIAutomationInvokePattern inv) { inv.Invoke(); return true; }
                    if (e.GetCurrentPattern(LegacyP) is IUIAutomationLegacyIAccessiblePattern acc) { acc.DoDefaultAction(); return true; }
                }
                catch (Exception x) when (Fails(x)) { }
            }
        }
        catch (Exception x) when (Fails(x)) { Log.Write("长任务：按标签：" + Hr(x)); }
        return false;
    });

    private static readonly System.Text.RegularExpressions.Regex AddressBar = new(
        @"Address and search bar|地址和搜索栏|地址和搜尋列|アドレスと検索バー|Address bar|地址栏|アドレスバー", System.Text.RegularExpressions.RegexOptions.IgnoreCase);

    /// 浏览器地址栏里的字（没有就是空的）
    public static Task<string> AddressAsync(IntPtr window) => Run(a =>
    {
        if (!IsChromeWindow(window)) return "";
        try
        {
            var all = a.ElementFromHandle(window).FindAll(TreeScope.TreeScope_Descendants, a.CreatePropertyCondition(PType, Edit));
            for (int i = 0; i < all.Length && i < 40; i++)
            {
                try
                {
                    var e = all.GetElement(i);
                    if (!AddressBar.IsMatch(e.CurrentName ?? "")) continue;
                    return e.GetCurrentPattern(ValueP) is IUIAutomationValuePattern v ? v.CurrentValue ?? "" : "";
                }
                catch (Exception x) when (Fails(x)) { }
            }
        }
        catch (Exception x) when (Fails(x)) { }
        return "";
    });

    /// 窗口里能上下滚的最大的那一块（网页、文档、长列表）
    private static IUIAutomationScrollPattern? MainScroll(IUIAutomation a, IntPtr window)
    {
        var all = a.ElementFromHandle(window).FindAll(TreeScope.TreeScope_Subtree, a.CreatePropertyCondition(PScrollAvailable, true));
        IUIAutomationScrollPattern? best = null;
        long bestArea = 0;
        for (int i = 0; i < all.Length && i < 200; i++)
        {
            try
            {
                var e = all.GetElement(i);
                if (e.GetCurrentPattern(ScrollP) is not IUIAutomationScrollPattern s || s.CurrentVerticallyScrollable == 0) continue;
                var rc = e.CurrentBoundingRectangle;
                long area = (long)(rc.right - rc.left) * (rc.bottom - rc.top);
                if (area > bestArea) { best = s; bestArea = area; }
            }
            catch (Exception x) when (Fails(x)) { }
        }
        return best;
    }

    /// 滚到百分之几（0…1；读不出来是 -1）
    public static Task<double> ScrollFractionAsync(IntPtr window) => Run(a =>
    {
        try
        {
            if (MainScroll(a, window) is { } s && s.CurrentVerticalScrollPercent is var p and >= 0) return p / 100.0;
        }
        catch (Exception x) when (Fails(x)) { }
        return -1.0;
    });

    /// 滚回百分之几（只滚动）
    public static Task<bool> SetScrollFractionAsync(IntPtr window, double fraction) => Run(a =>
    {
        if (fraction < 0) return false;
        try
        {
            if (MainScroll(a, window) is not { } s) return false;
            s.SetScrollPercent(-1, Math.Clamp(fraction, 0, 1) * 100);
            return true;
        }
        catch (Exception x) when (Fails(x)) { return false; }
    });
}
