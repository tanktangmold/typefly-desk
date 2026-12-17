using System.Globalization;
using System.Text.RegularExpressions;

namespace TypeflyGuide;

/// 看我做：记下来的一步（你自己做的，或者「一起做」里向导替你做的）
internal sealed class WatchAction
{
    public string Kind = "";        // Open, Type, Change, Key
    public string Say = "", TargetKind = "", TargetName = "", Text = "", Choose = "";
    public double RelX = -1, RelY = -1;
    public bool Manual;             // 密码、验证码、卡号、发送、付款：每次轮到你，不记你打的字
    public DateTime At = DateTime.Now;
}

/// 看我做：你自己做一遍，向导记下每一步（点了哪个控件、在哪个框里填了什么、下拉框选了哪项、勾没勾、按了回车）。
/// 只记控件和最后填好的值，不记你按的每个键；密码框、验证码、卡号只记「这一步轮到你」，不记内容。
internal sealed class WatchRecorder
{
    public readonly List<WatchAction> Actions = new();
    public Action? Changed;
    public IntPtr FirstWindow { get; private set; }
    public string App = "", Window = "", StartUrl = "";
    public bool Running { get; private set; }

    private readonly Hooks hooks = new();
    private readonly System.Windows.Forms.Timer poll = new() { Interval = 350 };
    private TaskScheduler ui = TaskScheduler.Default;
    private Task chain = Task.CompletedTask;
    private bool polling;

    // 正在填的框：开始时的值、现在的值、什么时候开始的
    private Touched? field;
    private string fieldStart = "", fieldNow = "";
    private long fieldSince, fieldAt;   // fieldAt：真的开始填这个框的时间（密码框读不到字，只能看之后有没有按键）
    // 正在选的下拉框
    private Touched? combo;
    private string comboStart = "";
    private long comboSince;
    private long lastKey;           // 你最后一次按键的时间（只记时间，不记哪个键）

    public void Start()
    {
        if (Running) return;
        ui = TaskScheduler.FromCurrentSynchronizationContext();
        hooks.Clicked = p => Enqueue(() => ClickedAsync(p));
        hooks.KeyDown = KeyDown;
        hooks.Install();
        poll.Tick += (_, _) => { if (!polling && Running) Enqueue(PollAsync); };
        poll.Start();
        Running = true;
        Log.Write("看我做：开始记");
    }

    /// 停下：把还没记的（正在填的框、刚选的下拉框）记上
    public Task StopAsync()
    {
        if (!Running) return chain;
        Running = false;
        poll.Stop();
        hooks.Remove();
        Enqueue(async () => { await RefreshAsync(); FlushField(); FlushCombo(); });
        Log.Write($"看我做：停了（{Actions.Count} 步）");
        return chain;
    }

    private void Enqueue(Func<Task> f) =>
        chain = chain.ContinueWith(_ => f(), CancellationToken.None, TaskContinuationOptions.None, ui).Unwrap()
                     .ContinueWith(t => { if (t.Exception != null) Log.Write($"看我做：出错 {t.Exception.InnerException?.GetType().Name}"); }, ui);

    private void KeyDown(int vk)
    {
        if (!Running) return;
        lastKey = Environment.TickCount64;
        if (vk == 0x0D) Enqueue(EnterAsync);
    }

    private async Task EnterAsync()
    {
        await RefreshAsync();
        FlushField();
        FlushCombo();
        Add(new WatchAction { Kind = "Key", Say = L.T("按回车"), Text = "Enter" }, null);
    }

    /// 框里、下拉框里现在的值
    private async Task RefreshAsync()
    {
        if (field != null && await Uia.NowAsync(field.El) is { } f) fieldNow = f.Value;
        if (combo != null && await Uia.NowAsync(combo.El) is { } c && c.Value != comboStart && UserSince(comboSince)) RecordCombo(c.Value);
    }

    private bool UserSince(long since) => Hooks.LastUserInput >= since || lastKey >= since;

    private async Task PollAsync()
    {
        polling = true;
        try
        {
            await RefreshAsync();
            var (now, same) = await Uia.FocusedAsync(field?.El);
            if (now == null || same) return;
            if (now.IsEdit) { FlushField(); StartField(now); }
            else if (now.IsCombo)
            {
                FlushField();
                field = null;
                var (_, sameCombo) = await Uia.FocusedAsync(combo?.El);
                if (!sameCombo) StartCombo(now);
            }
        }
        finally { polling = false; }
    }

    private void StartField(Touched t)
    {
        field = t;
        fieldStart = fieldNow = t.Value;
        fieldAt = Environment.TickCount64;
        fieldSince = fieldAt - 1200;   // 焦点晚一点才看到：之前一点点按的键也算
        Remember(t.Root);
    }

    private void StartCombo(Touched t)
    {
        FlushCombo();
        combo = t;
        comboStart = t.Value;
        comboSince = Environment.TickCount64 - 1200;
        Remember(t.Root);
    }

    private async Task ClickedAsync(Point p)
    {
        // 停下以前点的都要记：电脑忙的时候排在后面还没轮到，停了也照记（停了以后钩子已经拿掉，不会再来新的）
        var t = await Uia.AtAsync(p);
        // 电脑忙的时候第一下可能读不到（偶尔漏记勾选框）：隔一下再读一次
        if (t == null || (t.Name.Length == 0 && !t.IsEdit && !t.IsCombo)) { await Task.Delay(200); t = await Uia.AtAsync(p) ?? t; }
        if (t == null) { Log.Write("看我做：点的地方读了两次都没读到是什么，这一下没记"); return; }
        if (t.IsEdit)
        {
            if (field == null || field.Box != t.Box || field.Name != t.Name) { await RefreshAsync(); FlushField(); StartField(t); }
            return;
        }
        if (t.IsCombo) { await RefreshAsync(); FlushField(); field = null; StartCombo(t); return; }
        // 点了别的：先把填好的框记上（先填后点）
        await RefreshAsync();
        FlushField();
        field = null;
        if (t.IsListPick && combo != null) return;   // 下拉列表里点的那一项：等下拉框的值变了一起记
        if (t.IsToggle)
        {
            await Task.Delay(250);
            var state = (await Uia.NowAsync(t.El))?.Toggle ?? "";
            if (state.Length == 0) state = t.Toggle == "on" ? "off" : "on";
            Add(new WatchAction
            {
                Kind = "Change", TargetKind = t.Kind, TargetName = t.Name, Choose = state,
                Say = state == "on" ? L.F("勾上「{0}」", t.Name) : L.F("取消勾选「{0}」", t.Name),
            }, t);
            return;
        }
        if (t.Name.Length == 0) { Log.Write($"看我做：点的东西没名字（{t.Kind}），没记"); return; }   // 没名字的东西记了也对不上
        bool risky = GuideStep.IsRisky(t.Name) || TaskRecord.Mask(t.Name, "x") == "•••";
        Add(new WatchAction
        {
            Kind = "Open", TargetKind = t.Kind, TargetName = t.Name, Manual = risky,
            Say = risky ? L.F("点「{0}」（每次轮到你）", t.Name) : L.F("点「{0}」", t.Name),
        }, t);
    }

    private void FlushField()
    {
        if (field is not { } f) return;
        // 密码框读不出字：点进去以后按过键就算填了（只记「轮到你」）
        if (f.Password ? lastKey <= fieldAt : fieldNow == fieldStart || !UserSince(fieldSince)) return;
        fieldAt = Environment.TickCount64;
        var label = f.Name.Length > 0 ? f.Name : L.T("输入框");
        bool secret = f.Password || TaskRecord.Mask(f.Name, "x") == "•••" || TaskRecord.Mask(f.Name, fieldNow) == "•••";
        // 同一个框接着改：改掉上一条，不另记一步
        if (Actions.Count > 0 && Actions[^1] is { Kind: "Type" } last && last.TargetName == f.Name && last.TargetKind == f.Kind && !last.Manual && !secret)
        {
            last.Text = fieldNow;
            last.Say = L.F("在「{0}」里填「{1}」", label, Short(fieldNow));
            fieldStart = fieldNow;
            Changed?.Invoke();
            return;
        }
        Add(new WatchAction
        {
            Kind = "Type", TargetKind = f.Kind, TargetName = f.Name, Manual = secret, Text = secret ? "" : fieldNow,
            Say = secret ? L.F("在「{0}」里输入（每次轮到你，不记内容）", label) : L.F("在「{0}」里填「{1}」", label, Short(fieldNow)),
        }, f);
        fieldStart = fieldNow;
    }

    private void FlushCombo() { combo = null; }

    private void RecordCombo(string value)
    {
        if (combo is not { } c) return;
        comboStart = value;
        // 下拉列表里点的那一项已经记成「点」了：去掉
        if (Actions.Count > 0 && Actions[^1] is { Kind: "Open" } prev && prev.TargetName == value && (DateTime.Now - prev.At).TotalSeconds < 8)
            Actions.RemoveAt(Actions.Count - 1);
        if (Actions.Count > 0 && Actions[^1] is { Kind: "Change" } last && last.TargetName == c.Name && last.TargetKind == c.Kind)
        {
            last.Choose = value;
            last.Say = L.F("在「{0}」里选「{1}」", c.Name, value);
            Changed?.Invoke();
            return;
        }
        Add(new WatchAction { Kind = "Change", TargetKind = c.Kind, TargetName = c.Name, Choose = value, Say = L.F("在「{0}」里选「{1}」", c.Name.Length > 0 ? c.Name : L.T("下拉框"), value) }, c);
    }

    private void Add(WatchAction a, Touched? t)
    {
        if (t != null)
        {
            Remember(t.Root);
            if (Native.GetWindowRect(t.Root, out var wr) && wr.Right > wr.Left && wr.Bottom > wr.Top)
            {
                a.RelX = Math.Clamp((t.Box.X + t.Box.Width / 2.0 - wr.Left) / (wr.Right - wr.Left), 0, 1);
                a.RelY = Math.Clamp((t.Box.Y + t.Box.Height / 2.0 - wr.Top) / (wr.Bottom - wr.Top), 0, 1);
            }
        }
        Actions.Add(a);
        Log.Write($"看我做：第 {Actions.Count} 步 {a.Kind}{(a.Manual ? "（你自己）" : "")}");
        Changed?.Invoke();
    }

    private void Remember(IntPtr root)
    {
        if (FirstWindow != IntPtr.Zero || root == IntPtr.Zero) return;
        FirstWindow = root;
        try { App = System.Diagnostics.Process.GetProcessById((int)Native.ProcessOf(root)).ProcessName; } catch { }
        var title = Native.WindowText(root);
        Window = title.Length > 80 ? title[..80] + "…" : title;
    }

    private static string Short(string s) => s.Length > 40 ? s[..40] + "…" : s;
}

/// 看我做存成做法：哪些值每次会变（日期、月份），怎么变
internal static class WatchRecipe
{
    /// 一个值像日期、月份、年份时：猜它下次怎么变（规则、格式）；不像：null
    public static (string Rule, string Format, string Kind)? Guess(string value, DateTime now)
    {
        var v = value.Trim();
        var today = now.Date;
        var lastMonth = today.AddMonths(-1);
        Match m;
        if ((m = Regex.Match(v, @"^(\d{4})([-/.])(\d{1,2})\2(\d{1,2})$")).Success)
            return Date(int.Parse(m.Groups[1].Value), int.Parse(m.Groups[3].Value), int.Parse(m.Groups[4].Value),
                        $"yyyy{m.Groups[2].Value}{(m.Groups[3].Length == 2 ? "MM" : "M")}{m.Groups[2].Value}{(m.Groups[4].Length == 2 ? "dd" : "d")}");
        if ((m = Regex.Match(v, @"^(\d{4})年(\d{1,2})月(\d{1,2})日$")).Success)
            return Date(int.Parse(m.Groups[1].Value), int.Parse(m.Groups[2].Value), int.Parse(m.Groups[3].Value),
                        $"yyyy年{(m.Groups[2].Value.StartsWith('0') ? "MM" : "M")}月{(m.Groups[3].Value.StartsWith('0') ? "dd" : "d")}日");
        if ((m = Regex.Match(v, @"^(\d{4})年(\d{1,2})月$")).Success)
            return Month(int.Parse(m.Groups[1].Value), int.Parse(m.Groups[2].Value), $"yyyy年{(m.Groups[2].Value.StartsWith('0') ? "MM" : "M")}月");
        if ((m = Regex.Match(v, @"^(\d{4})([-/])(\d{1,2})$")).Success)
            return Month(int.Parse(m.Groups[1].Value), int.Parse(m.Groups[3].Value), $"yyyy{m.Groups[2].Value}{(m.Groups[3].Length == 2 ? "MM" : "M")}");
        if ((m = Regex.Match(v, @"^(\d{1,2})月$")).Success)
        {
            int mo = int.Parse(m.Groups[1].Value);
            if (mo < 1 || mo > 12) return null;
            return (mo == today.Month ? "this_month" : mo == lastMonth.Month ? "last_month" : "fixed", "M月", "month");
        }
        if ((m = Regex.Match(v, @"^(\d{4})年?$")).Success && int.Parse(m.Groups[1].Value) is var y && y >= 2000 && y <= 2100)
            return (y == today.Year ? "this_year" : y == today.Year - 1 ? "last_year" : "fixed", v.EndsWith("年") ? "yyyy年" : "yyyy", "year");
        return null;

        (string, string, string)? Date(int y, int mo, int d, string format)
        {
            if (mo < 1 || mo > 12 || d < 1 || d > DateTime.DaysInMonth(Math.Clamp(y, 1, 9999), mo)) return null;
            var x = new DateTime(y, mo, d);
            var lastWeekStart = today.AddDays(-((int)today.DayOfWeek + 6) % 7 - 7);
            string rule = x == today ? "today" : x == today.AddDays(-1) ? "yesterday"
                : x == new DateTime(today.Year, today.Month, 1) ? "this_month_start"
                : x == new DateTime(lastMonth.Year, lastMonth.Month, 1) ? "last_month_start"
                : x == new DateTime(today.Year, today.Month, 1).AddDays(-1) ? "last_month_end"
                : x == lastWeekStart ? "last_week_start" : x == lastWeekStart.AddDays(6) ? "last_week_end" : "fixed";
            return (rule, format, "date");
        }
        (string, string, string)? Month(int y, int mo, string format)
        {
            if (mo < 1 || mo > 12) return null;
            var x = new DateTime(y, mo, 1);
            string rule = x == new DateTime(today.Year, today.Month, 1) ? "this_month" : x == new DateTime(lastMonth.Year, lastMonth.Month, 1) ? "last_month" : "fixed";
            return (rule, format, "month");
        }
    }

    /// 这一种值可以选的变法
    public static string[] RulesFor(string kind) => kind switch
    {
        "date" => new[] { "fixed", "ask", "today", "yesterday", "this_month_start", "last_month_start", "last_month_end", "last_week_start", "last_week_end" },
        "month" => new[] { "fixed", "ask", "this_month", "last_month" },
        "year" => new[] { "fixed", "ask", "this_year", "last_year" },
        _ => new[] { "fixed", "ask" },
    };

    /// 要问你「下次变不变」的值：填的字、下拉框选的项、点的日期链接（去重，密码那步没有值）
    public sealed record Candidate(string Value, string Where, string Kind, string Rule, string Format);

    public static List<Candidate> Candidates(IReadOnlyList<WatchAction> actions, DateTime now)
    {
        var list = new List<Candidate>();
        foreach (var a in actions)
        {
            if (a.Manual) continue;
            var (value, where) = a.Kind switch
            {
                "Type" => (a.Text, a.TargetName),
                "Change" when a.TargetKind != "checkbox" => (a.Choose, a.TargetName),
                "Open" => (a.TargetName, ""),
                _ => ("", ""),
            };
            if (value.Length == 0 || value.Length > 60 || list.Any(c => c.Value == value)) continue;
            var g = Guess(value, now);
            if (a.Kind == "Open" && g == null) continue;   // 点的按钮、链接：只有日期样子的才问
            list.Add(new Candidate(value, where, g?.Kind ?? "text", g?.Rule ?? "fixed", g?.Format ?? ""));
        }
        return list;
    }

    /// 用记下的步骤做成做法。rules：每个值下次怎么变（没给的不变）
    public static Recipe Build(string name, IReadOnlyList<WatchAction> actions, IReadOnlyDictionary<string, string> rules, DateTime now,
        string app = "", string window = "", string startUrl = "")
    {
        var r = new Recipe { Name = name, App = app, Window = window, StartUrl = startUrl, Created = now.ToString("yyyy-MM-dd HH:mm") };
        var cands = Candidates(actions, now);
        var names = new HashSet<string>();
        var swap = new List<(string Value, string Token)>();
        foreach (var c in cands)
        {
            var rule = rules.TryGetValue(c.Value, out var x) ? x : "fixed";
            if (rule == "fixed") continue;
            var pn = ParamName(c, names);
            names.Add(pn);
            r.Params.Add(new RecipeParam { Name = pn, Rule = rule, Format = c.Format, Example = c.Value, Value = c.Value });
            swap.Add((c.Value, "{" + pn + "}"));
        }
        string Sub(string s)
        {
            foreach (var (v, token) in swap) if (s == v) return token;
            foreach (var (v, token) in swap.OrderByDescending(p => p.Value.Length)) if (v.Length >= 2) s = s.Replace(v, token);
            return s;
        }
        foreach (var a in actions)
        {
            r.Steps.Add(new RecipeStep
            {
                Kind = a.Kind, Say = Sub(a.Say), TargetKind = a.TargetKind, TargetName = a.Kind == "Type" ? a.TargetName : Sub(a.TargetName),
                Text = Sub(a.Text), Choose = Sub(a.Choose), Field = a.Kind is "Type" or "Change" ? a.TargetName : "",
                RelX = a.RelX, RelY = a.RelY, Manual = a.Manual,
            });
        }
        var says = string.Join(L.T("；"), r.Steps.Take(12).Select(s => s.Say));
        r.Goal = L.F("{0}：照着记下的步骤做（{1}）", name, says.Length > 400 ? says[..400] + "…" : says);
        return r;
    }

    private static string ParamName(Candidate c, HashSet<string> taken)
    {
        string baseName = c.Kind switch { "month" => L.T("月份"), "year" => L.T("年份"), "date" => L.T("日期"), _ => "" };
        var where = Regex.Replace(c.Where, @"[{}\s]+", " ").Trim();
        if (where.Length is > 0 and <= 12) baseName = baseName.Length > 0 && !where.Contains(baseName) ? where + baseName : where;
        if (baseName.Length == 0) baseName = L.T("值");
        var n = baseName;
        for (int i = 2; taken.Contains(n); i++) n = baseName + i.ToString(CultureInfo.InvariantCulture);
        return n;
    }
}
