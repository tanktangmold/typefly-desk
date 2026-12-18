using System.Text.Json.Nodes;

namespace TypeflyGuide;

/// 扩展读到的网页里的一样东西：哪个标签页、哪个框架、页面里的编号（这一页里不变）
internal sealed record WebRef(long TabId, int FrameId, int N, string Kind, string Name, bool Secret = false);

/// 试验（12-17 前）：任务窗口是装了 Typefly 扩展的浏览器窗口时，网页里的东西不靠 UI Automation 读、不靠位置点，
/// 而是叫扩展按编号读、点、填、选、滚。不动鼠标、不抢前台；网页被挡住、在后面也一样做。
/// 发送、付款、删除、提交、登录照旧留给你（向导这边的规则不变）；密码框扩展那边也不读不填
internal static class Web
{
    /// 打开了「网页扩展试验」：e2e 用 --ext，或者设置里打开
    public static bool Trial;

    private static IntPtr lastWindow;
    private static readonly Dictionary<IntPtr, bool> browsers = new();

    /// 真的浏览器（Edge、Chrome、Brave…），不是同样用 Chrome 外壳的应用（VS Code、Teams…）
    public static bool IsRealBrowser(IntPtr hwnd)
    {
        if (hwnd == IntPtr.Zero || !Native.ClassName(hwnd).StartsWith("Chrome_WidgetWin", StringComparison.Ordinal)) return false;
        lock (browsers)
            if (browsers.TryGetValue(hwnd, out var known)) return known;
        bool yes = false;
        try
        {
            Native.GetWindowThreadProcessId(hwnd, out var pid);
            using var p = System.Diagnostics.Process.GetProcessById((int)pid);
            yes = p.ProcessName.ToLowerInvariant() is "msedge" or "chrome" or "brave" or "vivaldi" or "opera" or "chromium";
        }
        catch { }
        lock (browsers) browsers[hwnd] = yes;
        return yes;
    }
    public static IntPtr LastTabWindow => Trial && WebBridge.Connected ? lastWindow : IntPtr.Zero;   // 最近一次认出是扩展标签页的窗口

    /// 在 nearTab 所在的窗口里新开一个标签页（那个窗口不拉到前面），等它加载完
    public static async Task<bool> OpenTabAsync(string url, long nearTab)
    {
        if (!Uri.TryCreate(url, UriKind.Absolute, out var u) || u.Scheme is not ("http" or "https")) return false;
        var r = await WebBridge.CallAsync("open", new JsonObject { ["url"] = url, ["nearTab"] = nearTab, ["timeout"] = 15000 }, 25000);
        lastTabTicks = 0;
        return r is JsonObject o && o["tabId"] != null;
    }
    private static long lastTab;
    private static long lastTabTicks;

    /// 这个窗口是扩展认识的浏览器窗口吗：是的话给出它正在显示的标签页
    public static async Task<long?> TabForWindowAsync(IntPtr hwnd)
    {
        if (!Trial || !WebBridge.Connected || hwnd == IntPtr.Zero || !Native.ClassName(hwnd).StartsWith("Chrome_WidgetWin", StringComparison.Ordinal)) return null;
        if (hwnd == lastWindow && Environment.TickCount64 - lastTabTicks < 800) return lastTab;
        // 扩展刚醒、浏览器刚启动时第一下可能慢：等 6 秒，不行再问一次
        var tabs = await WebBridge.CallAsync("tabs", new JsonObject(), 6000) as JsonArray ?? await WebBridge.CallAsync("tabs", new JsonObject(), 6000) as JsonArray;
        if (tabs == null) return null;
        var title = Native.WindowText(hwnd);
        long best = 0;
        int bestLen = -1;
        foreach (var t in tabs)
        {
            if (t?["active"]?.GetValue<bool>() != true) continue;
            var tt = t["title"]?.GetValue<string>() ?? "";
            var url = t["url"]?.GetValue<string>() ?? "";
            // Edge、Chrome 的窗口标题 = 正在看的标签页标题 + 「 - Microsoft Edge」之类
            int len = tt.Length > 0 && title.StartsWith(tt, StringComparison.Ordinal) ? tt.Length
                    : tt.Length == 0 && url.Length > 0 && title.StartsWith(url, StringComparison.Ordinal) ? 1 : -1;
            if (len > bestLen) { bestLen = len; best = t["id"]!.GetValue<long>(); }
        }
        if (bestLen < 0) return null;
        lastWindow = hwnd; lastTab = best; lastTabTicks = Environment.TickCount64;
        return best;
    }

    /// 网页显示区域（Chrome_RenderWidgetHostHWND）在屏幕上的位置；找不到就用窗口减去标题栏、工具栏的估计
    public static Rectangle RenderArea(IntPtr hwnd)
    {
        Rectangle best = Rectangle.Empty;
        Native.EnumChildWindows(hwnd, (h, _) =>
        {
            if (Native.IsWindowVisible(h) && Native.ClassName(h) == "Chrome_RenderWidgetHostHWND" && Native.GetWindowRect(h, out var r))
            {
                var box = Rectangle.FromLTRB(r.Left, r.Top, r.Right, r.Bottom);
                if ((long)box.Width * box.Height > (long)best.Width * best.Height) best = box;
            }
            return true;
        }, IntPtr.Zero);
        return best;
    }

    private static readonly Dictionary<string, string> Kinds = new()
    {
        ["check box"] = "checkbox", ["switch"] = "checkbox", ["clickable"] = "item", ["cell"] = "text", ["heading"] = "heading",
        ["label"] = "text", ["date field"] = "text box",
    };

    /// 读这个标签页里看得到的东西，换算成屏幕上的位置（截图上对得上），每样带着 WebRef
    public static async Task<List<Item>?> ReadAsync(IntPtr hwnd, long tab, Rectangle area)
    {
        await WebBridge.CallAsync("wait", new JsonObject { ["tabId"] = tab, ["ms"] = 300, ["quietTimeout"] = 2500, ["timeout"] = 6000 }, 12000);
        if (await WebBridge.CallAsync("snapshot", new JsonObject { ["tabId"] = tab }, 12000) is not JsonObject snap) return null;
        var render = RenderArea(hwnd);
        double dpr = snap["vp"]?["dpr"]?.GetValue<double>() ?? 1;
        if (render.IsEmpty)
        {
            var wb = Native.VisibleBounds(hwnd);
            double vh = (snap["vp"]?["h"]?.GetValue<double>() ?? 0) * dpr;
            render = new Rectangle(wb.X, (int)Math.Max(wb.Y, wb.Bottom - vh), wb.Width, (int)vh);
        }
        var list = new List<Item>();
        foreach (var n in snap["items"] as JsonArray ?? new JsonArray())
        {
            if (n is not JsonObject it) continue;
            var kind = it["kind"]?.GetValue<string>() ?? "item";
            kind = Kinds.TryGetValue(kind, out var k) ? k : kind;
            var name = it["name"]?.GetValue<string>() ?? "";
            var value = it["value"]?.GetValue<string>() ?? "";
            var state = it["state"]?.GetValue<string>() ?? "";
            if (value.Length > 0) state = state.Length > 0 ? state + ", value: " + value : "value: " + value;
            var box = new Rectangle(render.X + (int)Math.Round(it["x"]!.GetValue<double>() * dpr), render.Y + (int)Math.Round(it["y"]!.GetValue<double>() * dpr),
                                    (int)Math.Round(it["w"]!.GetValue<double>() * dpr), (int)Math.Round(it["h"]!.GetValue<double>() * dpr));
            box = Rectangle.Intersect(box, render);
            if (box.Width < 2 || box.Height < 2) continue;
            bool control = it["control"]?.GetValue<bool>() == true;
            var r = new WebRef(tab, it["frameId"]?.GetValue<int>() ?? 0, it["n"]!.GetValue<int>(), kind, name, state.Contains("password"));
            list.Add(new Item(0, kind, name, box, state, control, hwnd, r));
        }
        Log.Write($"网页扩展：读到 {list.Count} 项（{snap["frames"]?.GetValue<int>() ?? 1} 个框架）");
        return list;
    }

    public static int Calls;   // 测试记数：叫扩展在网页里做了几次事

    private static async Task<JsonObject?> ActAsync(WebRef w, string action, JsonNode? value = null, bool settle = true)
    {
        Interlocked.Increment(ref Calls);
        var args = new JsonObject { ["tabId"] = w.TabId, ["frameId"] = w.FrameId, ["n"] = w.N, ["action"] = action };
        if (value != null) args["value"] = value;
        var r = await WebBridge.CallAsync("act", args, 15000) as JsonObject;
        // 等网页反应过来（跳转、弹出、加载）再往下看
        if (settle) await WebBridge.CallAsync("wait", new JsonObject { ["tabId"] = w.TabId, ["ms"] = 400, ["quietTimeout"] = 4000 }, 20000);
        return r;
    }

    private static Acted ToActed(JsonObject? r, string what)
    {
        if (r == null) return new Acted(Did.Gone, "web: no answer");
        if (r["ok"]?.GetValue<bool>() == true) return new Acted(Did.Done, "web " + (r["how"]?.GetValue<string>() ?? what));
        var why = r["why"]?.GetValue<string>() ?? "";
        return why == "gone" ? new Acted(Did.Gone, "web: gone") : why.StartsWith("password") ? new Acted(Did.Refused, "web: password") : new Acted(Did.NoWay, "web: " + why);
    }

    public static async Task<Acted> ClickAsync(WebRef w) => ToActed(await ActAsync(w, "click"), "click");

    public static async Task<Acted> ToggleAsync(WebRef w) => w.Kind is "checkbox" or "radio button"
        ? ToActed(await ActAsync(w, "check"), "toggle")
        : await ClickAsync(w);

    public static async Task<Acted> PickAsync(WebRef w, string choose) => ToActed(await ActAsync(w, "select", choose), "select");

    public static async Task<bool> FillAsync(WebRef w, string text) => (await ActAsync(w, "fill", text))?["ok"]?.GetValue<bool>() == true;

    public static async Task<string?> ValueAsync(WebRef w)
    {
        var r = await ActAsync(w, "read", null, settle: false);
        if (r == null) return null;
        var v = r["value"]?.GetValue<string>() ?? "";
        return v.Length > 0 ? v : r["name"]?.GetValue<string>() ?? "";
    }

    public static async Task<(Acted, double, double)> ScrollAsync(WebRef? w, long tab, string dir)
    {
        Interlocked.Increment(ref Calls);
        var args = new JsonObject { ["tabId"] = w?.TabId ?? tab, ["frameId"] = w?.FrameId ?? 0, ["n"] = w?.N ?? 0, ["action"] = "scroll", ["value"] = dir };
        var r = await WebBridge.CallAsync("act", args, 15000) as JsonObject;
        await WebBridge.CallAsync("wait", new JsonObject { ["tabId"] = w?.TabId ?? tab, ["ms"] = 400, ["quietTimeout"] = 3000 }, 15000);
        if (r == null) return (new Acted(Did.Gone, "web: no answer"), -1, -1);
        bool moved = r["moved"]?.GetValue<bool>() == true;
        double at = r["at"]?.GetValue<double>() ?? 0;
        return (new Acted(Did.Done, "web scroll " + (r["how"]?.GetValue<string>() ?? "")), moved ? at - 1 : at, at);
    }

    public static async Task<bool> KeyAsync(WebRef? w, long tab, string key)
    {
        Interlocked.Increment(ref Calls);
        var args = new JsonObject { ["tabId"] = w?.TabId ?? tab, ["frameId"] = w?.FrameId ?? 0, ["n"] = w?.N ?? 0, ["action"] = "key", ["value"] = key };
        var r = await WebBridge.CallAsync("act", args, 15000) as JsonObject;
        await WebBridge.CallAsync("wait", new JsonObject { ["tabId"] = w?.TabId ?? tab, ["ms"] = 500, ["quietTimeout"] = 5000 }, 20000);
        return r?["ok"]?.GetValue<bool>() == true;
    }

    /// 上传：把你给的文件（只限你放进来、或者在问题里给了路径的）交给网页上的「选择文件」框。不按上传、提交
    public static async Task<Acted> FilesAsync(WebRef w, IEnumerable<string> paths)
    {
        var arr = new JsonArray();
        foreach (var p in paths.Take(5))
        {
            var fi = new FileInfo(p);
            if (!fi.Exists || fi.Length > 20 * 1024 * 1024) continue;
            arr.Add(new JsonObject { ["name"] = fi.Name, ["type"] = Mime(fi.Extension), ["data"] = Convert.ToBase64String(await File.ReadAllBytesAsync(p)) });
        }
        if (arr.Count == 0) return new Acted(Did.NoWay, "web: no file");
        return ToActed(await ActAsync(w, "files", arr), "files");
    }

    private static string Mime(string ext) => ext.ToLowerInvariant() switch
    {
        ".png" => "image/png", ".jpg" or ".jpeg" => "image/jpeg", ".gif" => "image/gif", ".webp" => "image/webp", ".pdf" => "application/pdf",
        ".xlsx" => "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", ".docx" => "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        ".pptx" => "application/vnd.openxmlformats-officedocument.presentationml.presentation", ".csv" => "text/csv", ".txt" => "text/plain", _ => "",
    };

    /// 整页的字（所有框架），给 read_page
    public static async Task<string?> PageTextAsync(long tab, int max)
    {
        if (await WebBridge.CallAsync("text", new JsonObject { ["tabId"] = tab, ["limit"] = max }, 15000) is not JsonArray frames) return null;
        var parts = frames.OfType<JsonObject>().OrderBy(f => f["frameId"]?.GetValue<int>() ?? 0)
            .Select(f => f["text"]?.GetValue<string>() ?? "").Where(t => t.Trim().Length > 0);
        var all = string.Join("\n\n", parts);
        return all.Length > max ? all[..max] : all;
    }

    // MARK: 长任务（LongTask.cs）：这个窗口现在这一页的网址；按网址在所有标签里找

    /// 这个浏览器窗口正显示的标签页的网址（没连上扩展、不认识这个窗口就是 null）
    public static async Task<string?> TabUrlAsync(IntPtr hwnd)
    {
        if (await TabForWindowAsync(hwnd) is not long tab) return null;
        if (await WebBridge.CallAsync("tabs", new JsonObject(), 6000) is not JsonArray tabs) return null;
        foreach (var t in tabs)
            if (t?["id"]?.GetValue<long>() == tab) return t["url"]?.GetValue<string>();
        return null;
    }

    /// 这个网址开在哪个标签里（哪个窗口都算，没显示着的也算）：换到那个标签（只换标签，不抢前台），回来它的标题；没有就是 null
    public static async Task<string?> ActivateByUrlAsync(string url)
    {
        if (!Trial || !WebBridge.Connected) return null;
        if (await WebBridge.CallAsync("tabs", new JsonObject(), 6000) is not JsonArray tabs) return null;
        foreach (var t in tabs)
        {
            if (t == null || !LongPages.SameUrl(t["url"]?.GetValue<string>() ?? "", url)) continue;
            if (t["id"]?.GetValue<long>() is not long id) continue;
            if (await WebBridge.CallAsync("activate", new JsonObject { ["tabId"] = id }, 6000) is not JsonObject) return null;
            lastTabTicks = 0;
            return t["title"]?.GetValue<string>() ?? "";
        }
        return null;
    }
}
