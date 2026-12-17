using System.Collections.Concurrent;
using System.Runtime.InteropServices;
using Interop.UIAutomationClient;

namespace TypeflyGuide;

/// 屏幕上的一样东西：按钮、开关、下拉框、链接、文字……（位置是屏幕像素）。
/// Element 是读的时候拿到的那个控件（IUIAutomationElement）：自动做的时候直接叫它做，不用再按位置去找
internal sealed record Item(int Id, string Kind, string Name, Rectangle Box, string State, bool IsControl, IntPtr Window, object? Element = null);

/// Windows 的 UI Automation：读出窗口里每个按钮、开关、下拉框、列表项叫什么、在哪、现在是什么状态。
/// 在单独的 MTA 线程上调用（读别的程序要跨进程，不能卡住界面线程，也不能在 STA 里等自己的窗口回话）
internal static partial class Uia
{
    // 控件种类（UIA_*ControlTypeId）
    private const int Button = 50000, CheckBox = 50002, ComboBox = 50003, Edit = 50004, Hyperlink = 50005, Image = 50006,
        ListItem = 50007, List = 50008, Menu = 50009, MenuBar = 50010, MenuItem = 50011, ProgressBar = 50012, RadioButton = 50013,
        ScrollBar = 50014, Slider = 50015, Spinner = 50016, StatusBar = 50017, Tab = 50018, TabItem = 50019, Text = 50020,
        ToolBar = 50021, ToolTip = 50022, Tree = 50023, TreeItem = 50024, Custom = 50025, Group = 50026, Thumb = 50027,
        DataGrid = 50028, DataItem = 50029, Document = 50030, SplitButton = 50031, Window = 50032, Pane = 50033, Header = 50034,
        HeaderItem = 50035, Table = 50036, TitleBar = 50037, Separator = 50038, SemanticZoom = 50039, AppBar = 50040;

    // 属性（UIA_*PropertyId）
    private const int PBounds = 30001, PPid = 30002, PType = 30003, PName = 30005, PEnabled = 30010, POffscreen = 30022,
        PPassword = 30019, PValue = 30045, PExpand = 30070, PSelected = 30079, PToggle = 30086;
    private const int SelectionPattern = 10001;

    private static readonly HashSet<int> Controls = new()
    {
        Button, CheckBox, ComboBox, Edit, Hyperlink, ListItem, MenuItem, RadioButton, Slider, Spinner, TabItem, TreeItem,
        SplitButton, DataItem, HeaderItem,
    };

    private static readonly HashSet<int> Containers = new()
    {
        List, Menu, MenuBar, ProgressBar, ScrollBar, StatusBar, Tab, ToolBar, Tree, Thumb, DataGrid, Document, Window, Pane,
        Header, Table, TitleBar, Separator, SemanticZoom, AppBar,
    };

    private static readonly Dictionary<int, string> Kinds = new()
    {
        [Button] = "button", [CheckBox] = "checkbox", [ComboBox] = "drop-down", [Edit] = "text box", [Hyperlink] = "link",
        [Image] = "image", [ListItem] = "list item", [MenuItem] = "menu item", [RadioButton] = "radio button", [Slider] = "slider",
        [Spinner] = "spinner", [TabItem] = "tab", [Text] = "text", [TreeItem] = "tree item", [SplitButton] = "split button",
        [DataItem] = "row", [HeaderItem] = "column header", [Group] = "group", [Custom] = "item", [ToolTip] = "tooltip",
    };

    private static readonly BlockingCollection<Action> Queue = new();
    private static IUIAutomation? automation;
    private static IUIAutomationCacheRequest cache = null!;
    private static IUIAutomationCondition visible = null!;

    static Uia()
    {
        var t = new Thread(() => { foreach (var a in Queue.GetConsumingEnumerable()) a(); }) { IsBackground = true, Name = "uia" };
        t.SetApartmentState(ApartmentState.MTA);
        t.Start();
    }

    private static Task<T> Run<T>(Func<IUIAutomation, T> f)
    {
        var tcs = new TaskCompletionSource<T>(TaskCreationOptions.RunContinuationsAsynchronously);
        Queue.Add(() =>
        {
            try { tcs.SetResult(f(automation ??= Create())); }
            catch (Exception e) { tcs.SetException(e); }
        });
        return tcs.Task;
    }

    private static IUIAutomation Create()
    {
        var a = new CUIAutomation8();
        try
        {
            var a2 = (IUIAutomation2)a;
            a2.ConnectionTimeout = 2000;   // 没反应的程序最多等 2 秒，不能把向导卡住
            a2.TransactionTimeout = 4000;
        }
        catch { }
        cache = a.CreateCacheRequest();
        foreach (var id in new[] { PBounds, PPid, PType, PName, PEnabled, POffscreen, PPassword, PValue, PExpand, PSelected, PToggle })
            cache.AddProperty(id);
        visible = a.CreateAndCondition(a.ControlViewCondition, a.CreatePropertyCondition(POffscreen, false));
        return a;
    }

    /// 自测时读自己的测试窗口
    public static bool AllowOwnProcess;

    /// 打开提问框时先建好（第一次要几百毫秒）
    public static void Warm() => _ = Run(_ => 0);

    // MARK: 读屏幕上的东西

    /// area 里看得见的东西，从上到下、从左到右编号。scope 不是 0 时只读那个窗口（测试用）
    public static Task<List<Item>> ReadAsync(Rectangle area, IntPtr foreground, IntPtr scope, float scale) =>
        Run(a => Read(a, area, foreground, scope, scale));

    private sealed record Raw(string Kind, string Name, Rectangle Box, string State, bool IsControl, IntPtr Window, IUIAutomationElement El);

    private static List<Item> Read(IUIAutomation a, Rectangle area, IntPtr foreground, IntPtr scope, float scale)
    {
        uint me = (uint)Environment.ProcessId;
        var windows = scope != IntPtr.Zero ? new List<IntPtr> { scope } : WindowsToRead(area, foreground, me);
        if (scope != IntPtr.Zero) windows.AddRange(PopupsOf(scope, me, area));
        var raw = new List<Raw>();
        var deadline = DateTime.UtcNow.AddSeconds(6);
        foreach (var w in windows)
        {
            if (DateTime.UtcNow > deadline) { Log.Write("读控件超时，只读了一部分窗口"); break; }
            // 刚打开、刚换过去的窗口（资源管理器之类）有时第一次读会失败（80040201）：等一下再读一次
            for (int attempt = 0; attempt < 2; attempt++)
            {
                try
                {
                    var root = a.ElementFromHandleBuildCache(w, cache);
                    var all = root.FindAllBuildCache(TreeScope.TreeScope_Descendants, visible, cache);
                    for (int i = 0; i < all.Length; i++)
                        if (Convert(all.GetElement(i), w, area, scale) is { } r) raw.Add(r);
                    break;
                }
                catch (Exception e) when (e is COMException or InvalidCastException or ArgumentException)
                {
                    Log.Write($"读不出一个窗口的控件：{e.HResult:X8}{(attempt == 0 ? "，等一下再读" : "")}");
                    if (attempt == 0 && DateTime.UtcNow.AddMilliseconds(500) < deadline) Thread.Sleep(450);
                    else break;
                }
            }
        }
        // 被别的窗口挡住的不要：中心点上是别的窗口。只读一个窗口时（在后台帮你做）不管挡没挡住
        if (scope == IntPtr.Zero)
            raw = raw.Where(r =>
            {
                var c = new Point(r.Box.X + r.Box.Width / 2, r.Box.Y + r.Box.Height / 2);
                var root = Native.RootAt(c);
                return root == r.Window || root == IntPtr.Zero || Native.ProcessOf(root) == me;
            }).ToList();
        return Number(Dedup(raw), scale);
    }

    /// 要读哪些窗口：最前面的窗口，加上它上面的（菜单、弹出框、任务栏这类总在最前的）。挡在后面的不读
    private static List<IntPtr> WindowsToRead(Rectangle area, IntPtr foreground, uint me)
    {
        var stack = new List<(IntPtr Hwnd, string Class)>();
        Native.EnumWindows((h, _) =>
        {
            if (!Native.IsWindowVisible(h) || Native.IsIconic(h) || Native.IsCloaked(h) || Native.ProcessOf(h) == me) return true;
            var r = Native.VisibleBounds(h);
            if (r.Width < 8 || r.Height < 8 || !r.IntersectsWith(area)) return true;
            stack.Add((h, Native.ClassName(h)));
            return true;
        }, IntPtr.Zero);
        int front = stack.FindIndex(w => w.Hwnd == foreground);
        // 前台窗口不在这块屏幕上：用这块屏幕上最上面的普通窗口
        if (front < 0) front = stack.FindIndex(w => (Native.GetWindowLong(w.Hwnd, -20) & Native.WS_EX_TOPMOST) == 0);
        var list = new List<IntPtr>();
        for (int i = 0; i <= front && i < stack.Count && list.Count < 10; i++)
        {
            var (h, cls) = stack[i];
            if (cls is "Progman" or "WorkerW" && h != foreground) continue;   // 桌面：只有它在最前时才读
            list.Add(h);
        }
        foreach (var (h, cls) in stack)
            if (cls is "Shell_TrayWnd" or "Shell_SecondaryTrayWnd" && !list.Contains(h)) list.Add(h);   // 任务栏
        return list;
    }

    /// owner 弹出来的窗口（下拉列表、菜单、对话框）：同一个程序、归它管或者是没有标题栏的弹出窗口。
    /// 同一个程序的别的普通窗口（你开的另一个浏览器窗口）不算
    private static List<IntPtr> PopupsOf(IntPtr owner, uint me, Rectangle area)
    {
        var list = new List<IntPtr>();
        uint pid = Native.ProcessOf(owner);
        Native.EnumWindows((h, _) =>
        {
            if (h == owner || !Native.IsWindowVisible(h) || Native.IsCloaked(h)) return true;
            var p = Native.ProcessOf(h);
            if (p == me || p != pid) return true;
            int style = Native.GetWindowLong(h, -16);
            bool popup = (style & Native.WS_POPUP) != 0 && (style & Native.WS_CAPTION) != Native.WS_CAPTION;
            if (Native.GetWindow(h, Native.GW_OWNER) != owner && !popup) return true;
            var r = Native.VisibleBounds(h);
            if (r.Width >= 8 && r.Height >= 8 && r.IntersectsWith(area)) list.Add(h);
            return true;
        }, IntPtr.Zero);
        return list;
    }

    private static Raw? Convert(IUIAutomationElement e, IntPtr window, Rectangle area, float scale)
    {
        int type = e.CachedControlType;
        if (Containers.Contains(type)) return null;
        var rc = e.CachedBoundingRectangle;
        var box = Rectangle.Intersect(Rectangle.FromLTRB(rc.left, rc.top, rc.right, rc.bottom), area);
        if (box.Width < 3 || box.Height < 3) return null;
        var name = Clean(e.CachedName);
        bool control = Controls.Contains(type);
        // 输入框（文字框、数字框、下拉框）没有名字也要：网页里很多框的名字是旁边的一段字，框自己没名字（库存、数量、说明）
        bool input = type is Edit or Spinner or ComboBox;
        if (name.Length == 0 && !input && (!control || box.Width > 120 * scale || box.Height > 120 * scale)) return null;
        if (box.Width > area.Width * 0.9 && box.Height > area.Height * 0.6) return null;
        return new Raw(Kinds.TryGetValue(type, out var k) ? k : "item", name, box, State(e, type), control, window, e);
    }

    private static string State(IUIAutomationElement e, int type)
    {
        var parts = new List<string>();
        // 不是开关的控件也会读到默认值 2（半选中）：要忽略默认值，只认真的开关
        if (e.GetCachedPropertyValueEx(PToggle, 1) is int toggle) parts.Add(toggle switch { 0 => "off", 1 => "on", _ => "mixed" });
        if (type is ComboBox or MenuItem or TreeItem or SplitButton && e.GetCachedPropertyValue(PExpand) is int ex && ex is 0 or 1)
            parts.Add(ex == 1 ? "expanded" : "collapsed");
        if (e.GetCachedPropertyValue(PSelected) is bool sel && sel) parts.Add("selected");
        if (type is ComboBox or Slider or Spinner or Edit && e.GetCachedPropertyValue(PPassword) is not true
            && e.GetCachedPropertyValue(PValue) is string v && Clean(v) is { Length: > 0 } value)
            parts.Add("value: " + (value.Length > 40 ? value[..40] + "…" : value));
        if (e.CachedIsEnabled == 0) parts.Add("disabled");
        return string.Join(", ", parts);
    }

    /// 同一个东西读出两遍（列表项和它里面的字、弹出窗口和它的主人）：留下能点的那个
    private static List<Raw> Dedup(List<Raw> raw)
    {
        var kept = new List<Raw>();
        // 能点的（按钮、链接、框…）排在装着它的格子、行、组前面：表格里「编辑」按钮和它所在的那一格同名时，留按钮、去掉格子
        static bool Holder(string kind) => kind is "row" or "item" or "group";
        foreach (var r in raw.OrderByDescending(r => r.IsControl).ThenBy(r => Holder(r.Kind)).ThenByDescending(r => r.Box.Width * r.Box.Height))
        {
            var p = Plain(r.Name);
            var c = new Point(r.Box.X + r.Box.Width / 2, r.Box.Y + r.Box.Height / 2);
            bool dup = kept.Any(k =>
            {
                if (k.Box == r.Box && (p.Length == 0 || Plain(k.Name) == p)) return true;
                if (p.Length > 0 && Plain(k.Name) == p && Holder(r.Kind) && !Holder(k.Kind) &&
                    r.Box.Contains(new Point(k.Box.X + k.Box.Width / 2, k.Box.Y + k.Box.Height / 2))) return true;
                return p.Length > 0 && Plain(k.Name) == p && k.Box.Contains(c) && (k.IsControl || !r.IsControl);
            });
            if (!dup) kept.Add(r);
        }
        return kept;
    }

    /// 从上到下、从左到右编号；太多时先去掉没名字的
    private static List<Item> Number(List<Raw> raw, float scale)
    {
        var items = raw.Select(r => new Item(0, r.Kind, r.Name, r.Box, r.State, r.IsControl, r.Window, r.El));
        return Renumber(items, scale);
    }

    /// 从上到下（同一行的按左右）重新编号；超过 350 项先去掉没名字的
    public static List<Item> Renumber(IEnumerable<Item> items, float scale)
    {
        double row = Math.Max(1, 8 * scale);
        var list = items.OrderBy(r => Math.Round((r.Box.Y + r.Box.Height / 2.0) / row)).ThenBy(r => r.Box.X).ToList();
        if (list.Count > 350) list = list.Where(r => r.Name.Length > 0).ToList();
        if (list.Count > 350) list = list.Take(350).ToList();
        return list.Select((r, i) => r with { Id = i }).ToList();
    }

    // MARK: 文字

    public static string Clean(string? s)
    {
        if (string.IsNullOrWhiteSpace(s)) return "";
        var t = string.Join(" ", s.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries));
        t = t.Replace("‎", "").Replace("‏", "").Replace("‪", "").Replace("‬", "").Trim();
        return t.Length > 80 ? t[..80] + "…" : t;
    }

    /// 比较用：小写，去掉勾、空格
    public static string Plain(string? s) =>
        new string((s ?? "").ToLowerInvariant().Where(c => !"✓✔  　‎‏‪‬\t\r\n".Contains(c)).ToArray());
}
