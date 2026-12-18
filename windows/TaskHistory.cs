using System.Globalization;
using System.Text;
using System.Text.Json.Nodes;

namespace TypeflyGuide;

// MARK: 「做过的事」（0.7.3，和 Mac 0.9.18 一样）：向导做成的每个任务一条记录（你让它做了什么、什么时候、在哪个程序、做了哪几步、改了什么），
// 在一个窗口里看、搜、删，不用去文件夹里一个个打开文件。只存做成的：取消、结束、停下、关掉的、自己检查说「可能没做完」的不存
// （TaskRecord.Keeps）。记录只在这台电脑上（guide-tasks\年-月.jsonl），密码、验证码、卡号不记。入口：提问框还没提问时的「做过的事」

/// 一条做成的任务（从 guide-tasks 里读出来的一行）
internal sealed record TaskHistoryEntry(string File, string Line, DateTime? Time, string Goal, string Mode, string App,
                                        IReadOnlyList<string> Steps, IReadOnlyList<string> Changes, double Seconds, int Score, string Reason, string Name = "")
{
    /// 列表里写的：你起了名字就写名字（和 Mac 一样）
    public string Title => Name.Length > 0 ? Name : Goal;

    public string ModeName => Mode switch
    {
        "Point" => L.T("指给我看"),
        "Together" => L.T("一起做"),
        "Goal" => L.T("帮我做"),
        _ => Mode,
    };

    public string TimeText => Time is { } t ? t.ToString(t.Year == DateTime.Now.Year ? "M月d日 HH:mm" : "yyyy年M月d日 HH:mm") : "";

    public string Took
    {
        get
        {
            int s = (int)Math.Round(Seconds);
            return s <= 0 ? "" : s >= 60 ? L.F("用了 {0} 分 {1} 秒", s / 60, s % 60) : L.F("用了 {0} 秒", s);
        }
    }

    /// 下面那一栏：整条记录
    public string Detail()
    {
        var b = new StringBuilder();
        b.Append(Title).Append("\r\n");
        if (Name.Length > 0) b.Append(L.F("说「{0}」就再做一遍：", Name)).Append(Goal).Append("\r\n");
        var meta = new[] { TimeText, ModeName, App, Steps.Count > 0 ? L.F("{0} 步", Steps.Count) : "", Took }.Where(x => x.Length > 0);
        b.Append(string.Join(" · ", meta)).Append("\r\n");
        if (Changes.Count > 0)
        {
            b.Append("\r\n").Append(L.T("改了：")).Append("\r\n");
            foreach (var c in Changes) b.Append("• ").Append(c).Append("\r\n");
        }
        if (Reason.Length > 0) b.Append("\r\n").Append(L.T("自己检查：")).Append(Reason).Append("\r\n");
        if (Steps.Count > 0)
        {
            b.Append("\r\n").Append(L.T("步骤：")).Append("\r\n");
            for (int i = 0; i < Steps.Count; i++) b.Append(i + 1).Append(". ").Append(Steps[i]).Append("\r\n");
        }
        return b.ToString();
    }

    public bool Matches(string q) =>
        q.Length == 0 || new[] { Name, Goal, App, ModeName }.Concat(Changes).Concat(Steps).Any(x => x.Contains(q, StringComparison.OrdinalIgnoreCase));
}

internal static class TaskHistory
{
    private static IEnumerable<string> Files() =>
        Directory.Exists(TaskRecord.Folder) ? Directory.GetFiles(TaskRecord.Folder, "*.jsonl").OrderBy(f => f, StringComparer.Ordinal) : Enumerable.Empty<string>();

    /// 做成的任务，最近的在前面（以前存下的没做成的那几行不算）
    public static List<TaskHistoryEntry> Load()
    {
        var list = new List<TaskHistoryEntry>();
        foreach (var file in Files())
        {
            string[] lines;
            try { lines = File.ReadAllLines(file, Encoding.UTF8); } catch { continue; }
            foreach (var line in lines)
            {
                if (line.Length == 0) continue;
                JsonObject? o;
                try { o = JsonNode.Parse(line) as JsonObject; } catch { continue; }
                if (o == null) continue;
                static string S(JsonNode? n) => n is JsonValue v && v.TryGetValue<string>(out var s) ? s : "";
                int score = o["score"] is JsonValue sv && sv.TryGetValue<int>(out var n) ? n : -1;
                if (!TaskRecord.Keeps(S(o["end"]), score)) continue;
                var goal = S(o["goal"]).Trim();
                if (goal.Length == 0) continue;
                DateTime? time = DateTime.TryParseExact(S(o["time"]), "yyyy-MM-ddTHH:mm:ss", CultureInfo.InvariantCulture, DateTimeStyles.None, out var t) ? t : null;
                var steps = (o["steps"] as JsonArray ?? new JsonArray()).Select(x => S(x?["say"])).Where(x => x.Length > 0).ToList();
                var changes = (o["changes"] as JsonArray ?? new JsonArray()).Select(x => S(x)).Where(x => x.Length > 0).ToList();
                double secs = o["seconds"] is JsonValue dv && dv.TryGetValue<double>(out var d) ? d : 0;
                list.Add(new TaskHistoryEntry(file, line, time, goal, S(o["mode"]), S(o["app"]), steps, changes, secs, score, S(o["reason"]), S(o["name"]).Trim()));
            }
        }
        return list.OrderByDescending(e => e.Time ?? DateTime.MinValue).ToList();
    }

    /// 删掉一条（文件里那一行）；文件空了就整个删掉
    public static bool Delete(TaskHistoryEntry e)
    {
        try
        {
            var lines = File.ReadAllLines(e.File, Encoding.UTF8).Where(l => l.Length > 0).ToList();
            int i = lines.IndexOf(e.Line);
            if (i < 0) return false;
            lines.RemoveAt(i);
            if (lines.Count == 0) File.Delete(e.File);
            else
            {
                var tmp = e.File + ".tmp";
                File.WriteAllText(tmp, string.Join("\n", lines) + "\n", new UTF8Encoding(false));
                File.Move(tmp, e.File, true);
            }
            Log.Write($"做过的事：删了一条（这个月还剩 {lines.Count} 行）");
            return true;
        }
        catch (Exception ex) { Log.Write($"做过的事：删不了 0x{ex.HResult:X8}"); return false; }
    }

    /// 编辑…（和 Mac 的 TaskHistory.edit 一样）：改名称（说这个名字就再做一遍）和要做的事。名称空着 = 去掉名字；要做的事不能空
    public static bool Edit(TaskHistoryEntry e, string name, string goal)
    {
        var g = goal.Trim();
        var n = name.Trim();
        if (g.Length == 0) return false;
        try
        {
            var lines = File.ReadAllLines(e.File, Encoding.UTF8).Where(l => l.Length > 0).ToList();
            int i = lines.IndexOf(e.Line);
            if (i < 0 || JsonNode.Parse(lines[i]) is not JsonObject o) return false;
            o["goal"] = g;
            if (n.Length == 0) o.Remove("name"); else o["name"] = n;
            lines[i] = o.ToJsonString(new System.Text.Json.JsonSerializerOptions { Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping });
            var tmp = e.File + ".tmp";
            File.WriteAllText(tmp, string.Join("\n", lines) + "\n", new UTF8Encoding(false));
            File.Move(tmp, e.File, true);
            Log.Write("做过的事：编辑了一条");
            return true;
        }
        catch (Exception ex) { Log.Write($"做过的事：改不了 0x{ex.HResult:X8}"); return false; }
    }

    /// 你说的话是在叫哪条「做过的事」的名字（没有就 null）
    public static TaskHistoryEntry? Named(string said)
    {
        var named = Load().Where(e => e.Name.Length > 0).ToList();
        return NameMatch.Pick(said, named.Select(e => e.Name).ToList()) is int k ? named[k] : null;
    }

    /// 全部删掉（连以前存下的没做成的那几行）
    public static void DeleteAll()
    {
        int n = 0;
        foreach (var f in Files().ToList())
            try { File.Delete(f); n++; } catch { }
        Log.Write($"做过的事：全部删了（{n} 个文件）");
    }
}

/// 「做过的事」窗口：上面搜索、列表（时间、做了什么、怎么做的、在哪个程序），下面是选中那条的全部内容
internal sealed class TaskHistoryForm : Form
{
    public static TaskHistoryForm? Current { get; private set; }
    /// 测试用：不弹「真的删吗」
    public static bool QuietForTest;

    private readonly TextBox search = new();
    private readonly Label count = new(), empty = new(), note = new();
    private readonly ListView list = new() { View = View.Details, FullRowSelect = true, MultiSelect = false, HideSelection = false };
    private readonly TextBox detail = new() { Multiline = true, ReadOnly = true, ScrollBars = ScrollBars.Vertical, BorderStyle = BorderStyle.FixedSingle };
    private readonly Button delete = new(), deleteAll = new(), edit = new();
    private List<TaskHistoryEntry> all = new(), shown = new();

    public static void ShowNow()
    {
        Log.Write("做过的事：打开");
        if (Current is { IsDisposed: false } f) { f.Reload(); f.Show(); f.Activate(); return; }
        Current = new TaskHistoryForm();
        Current.Show();
        Current.Activate();
    }

    private TaskHistoryForm()
    {
        Text = L.T("做过的事 · Typefly Desk");
        AutoScaleMode = AutoScaleMode.Dpi;
        Font = new Font(L.T("Microsoft YaHei UI"), 10f);
        StartPosition = FormStartPosition.CenterScreen;
        ClientSize = new Size(780, 620);
        MinimumSize = new Size(600, 460);
        ShowInTaskbar = true;
        try { Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath); } catch { }

        search.PlaceholderText = L.T("搜：做了什么、哪个程序");
        count.AutoSize = true;
        count.ForeColor = SystemColors.GrayText;
        list.Columns.Add(L.T("时间"), 130);
        list.Columns.Add(L.T("让它做了什么"), 380);
        list.Columns.Add(L.T("怎么做的"), 90);
        list.Columns.Add(L.T("在哪个程序"), 140);
        empty.Text = L.T("还没有做成的任务。向导帮你做成一件事（指给我看、一起做、帮我做）以后，会自动记在这里。");
        empty.AutoSize = true;
        empty.ForeColor = SystemColors.GrayText;
        delete.Text = L.T("删除这条");
        edit.Text = L.T("编辑…");
        deleteAll.Text = L.T("全部删除");
        note.Text = L.T("向导做成一件事，就自动记在这里；取消、结束、没做完的不记。只存在这台电脑上，密码、验证码、卡号不记。");
        note.AutoSize = true;
        note.ForeColor = SystemColors.GrayText;
        Controls.AddRange(new Control[] { search, count, list, empty, detail, edit, delete, deleteAll, note });

        search.TextChanged += (_, _) => Fill();
        list.SelectedIndexChanged += (_, _) => ShowSelected();
        delete.Click += (_, _) => DeleteSelected();
        edit.Click += (_, _) => EditSelected();
        deleteAll.Click += (_, _) => DeleteEverything();
        list.KeyDown += (_, e) => { if (e.KeyCode == Keys.Delete) { e.Handled = true; DeleteSelected(); } };
        Resize += (_, _) => Layout2();
        FormClosed += (_, _) => { if (Current == this) Current = null; };
        Reload();
        Layout2();
    }

    public void Reload()
    {
        all = TaskHistory.Load();
        Fill();
    }

    private void Fill()
    {
        var q = search.Text.Trim();
        shown = all.Where(e => e.Matches(q)).ToList();
        list.BeginUpdate();
        list.Items.Clear();
        foreach (var e in shown) list.Items.Add(new ListViewItem(new[] { e.TimeText, e.Title, e.ModeName, e.App }));
        list.EndUpdate();
        count.Text = all.Count == 0 ? "" : L.F("共 {0} 条", all.Count);
        empty.Visible = all.Count == 0;
        if (all.Count > 0 && shown.Count == 0) { empty.Text = L.T("没有搜到。"); empty.Visible = true; }
        else empty.Text = L.T("还没有做成的任务。向导帮你做成一件事（指给我看、一起做、帮我做）以后，会自动记在这里。");
        deleteAll.Enabled = all.Count > 0;
        if (shown.Count > 0) list.Items[0].Selected = true;
        ShowSelected();
    }

    private TaskHistoryEntry? Selected() => list.SelectedIndices.Count > 0 && list.SelectedIndices[0] < shown.Count ? shown[list.SelectedIndices[0]] : null;

    private void ShowSelected()
    {
        var e = Selected();
        detail.Text = e?.Detail() ?? "";
        delete.Enabled = e != null;
        edit.Enabled = e != null;
    }

    /// 测试用：不弹窗，直接改
    public static (string Name, string Goal)? EditAnswerForTest;

    /// 「编辑…」：名称（说这个名字就再做一遍）+ 要做的事
    private void EditSelected()
    {
        if (Selected() is not { } e) return;
        string name, goal;
        if (EditAnswerForTest is { } a) (name, goal) = a;
        else
        {
            using var dlg = new Form
            {
                Text = L.T("编辑"), FormBorderStyle = FormBorderStyle.FixedDialog, MaximizeBox = false, MinimizeBox = false, ShowInTaskbar = false,
                StartPosition = FormStartPosition.CenterParent, AutoScaleMode = AutoScaleMode.Dpi, Font = Font, ClientSize = new Size(460, 250),
            };
            var nameLabel = new Label { Text = L.T("名称"), AutoSize = true, Location = new Point(14, 18) };
            var nameBox = new TextBox { Text = e.Name, PlaceholderText = L.T("比如：查东京机票"), Location = new Point(110, 14), Width = 330 };
            var nameNote = new Label { Text = L.T("起了名字，以后说这个名字就再做一遍。"), AutoSize = true, ForeColor = SystemColors.GrayText, Location = new Point(110, 44) };
            var goalLabel = new Label { Text = L.T("要做的事"), AutoSize = true, Location = new Point(14, 78) };
            var goalBox = new TextBox { Text = e.Goal, Multiline = true, ScrollBars = ScrollBars.Vertical, Location = new Point(110, 74), Size = new Size(330, 110) };
            var ok = new Button { Text = L.T("存好"), DialogResult = DialogResult.OK, Location = new Point(260, 200), Width = 86 };
            var cancel = new Button { Text = L.T("取消"), DialogResult = DialogResult.Cancel, Location = new Point(354, 200), Width = 86 };
            dlg.Controls.AddRange(new Control[] { nameLabel, nameBox, nameNote, goalLabel, goalBox, ok, cancel });
            dlg.AcceptButton = ok;
            dlg.CancelButton = cancel;
            if (dlg.ShowDialog(this) != DialogResult.OK) return;
            (name, goal) = (nameBox.Text, goalBox.Text);
        }
        if (goal.Trim().Length == 0) return;
        if (TaskHistory.Edit(e, name, goal)) Reload();
    }

    private bool Confirm(string text) =>
        QuietForTest || MessageBox.Show(this, text + "\n" + L.T("删了就找不回来了。"), Text, MessageBoxButtons.OKCancel, MessageBoxIcon.Question) == DialogResult.OK;

    private void DeleteSelected()
    {
        if (Selected() is not { } e || !Confirm(L.T("删掉这条记录？"))) return;
        TaskHistory.Delete(e);
        Reload();
    }

    private void DeleteEverything()
    {
        if (all.Count == 0 || !Confirm(L.F("删掉全部 {0} 条记录？", all.Count))) return;
        TaskHistory.DeleteAll();
        Reload();
    }

    private void Layout2()
    {
        int m = LogicalToDeviceUnits(14), gap = LogicalToDeviceUnits(8), bh = LogicalToDeviceUnits(32);
        int w = ClientSize.Width - 2 * m, y = m;
        deleteAll.AutoSize = true;
        deleteAll.Height = bh;
        deleteAll.Location = new Point(m + w - deleteAll.Width, y);
        search.Bounds = new Rectangle(m, y + (bh - search.Height) / 2, Math.Min(LogicalToDeviceUnits(320), w / 2), search.Height);
        count.Location = new Point(search.Right + gap, y + (bh - count.Height) / 2);
        y += bh + gap;
        int rest = ClientSize.Height - y - bh - note.Height - 3 * gap - m;
        int listH = Math.Max(LogicalToDeviceUnits(120), rest * 45 / 100);
        list.Bounds = new Rectangle(m, y, w, listH);
        empty.Location = new Point(m + gap, y + LogicalToDeviceUnits(30));
        empty.MaximumSize = new Size(w - 2 * gap, 0);
        empty.BringToFront();
        y += listH + gap;
        int detailH = Math.Max(LogicalToDeviceUnits(100), rest - listH);
        detail.Bounds = new Rectangle(m, y, w, detailH);
        y += detailH + gap;
        edit.AutoSize = true;
        edit.Height = bh;
        edit.Location = new Point(m, y);
        delete.AutoSize = true;
        delete.Height = bh;
        delete.Location = new Point(edit.Right + gap, y);
        y += bh + gap;
        note.MaximumSize = new Size(w, 0);
        note.Location = new Point(m, y);
    }

    // MARK: 测试用

    public string ListTextForTest => string.Join("\n", list.Items.Cast<ListViewItem>().Select(i => string.Join(" | ", i.SubItems.Cast<ListViewItem.ListViewSubItem>().Select(s => s.Text))));
    public string DetailTextForTest => detail.Text;
    public string EmptyTextForTest => all.Count == 0 || shown.Count == 0 ? empty.Text : "";
    public void SetSearchForTest(string s) => search.Text = s;
    public void DeleteSelectedForTest() => DeleteSelected();
    public void EditSelectedForTest(string name, string goal) { EditAnswerForTest = (name, goal); try { EditSelected(); } finally { EditAnswerForTest = null; } }
    public void DeleteAllForTest() => DeleteEverything();

    /// --history-test：临时文件夹里走一遍（不问 AI、不碰你自己的记录）：只存做成的、窗口里看得到、搜、看步骤、删一条、全部删除
    public static int RunTest(string? outFile)
    {
        int fails = 0;
        var outLines = new List<string>();
        void Check(string name, bool ok) { outLines.Add((ok ? "ok   " : "FAIL ") + name); if (!ok) fails++; }
        var tmp = Path.Combine(Path.GetTempPath(), "typefly-history-test-" + Guid.NewGuid().ToString("N"));
        TaskRecord.FolderOverride = tmp;
        try
        {
            void Make(string goal, string end, int score, string[]? steps = null, string[]? changes = null)
            {
                var r = new TaskRecord { Goal = goal, Mode = "Goal", App = "Chrome", Score = score };
                foreach (var s in steps ?? Array.Empty<string>()) r.Steps.Add(new TaskRecord.Step { Say = s });
                r.Changes = (changes ?? Array.Empty<string>()).ToList();
                r.Save(end);
            }
            Make("把价格改成 39", "done", 92, new[] { "点「编辑」", "在「价格」里输入 39", "点「保存」" }, new[] { "价格：45 → 39" });
            Make("改库存", "done", -1);
            Make("取消的任务", "user-ended", -1);
            Make("没做完的任务", "done", 50);
            Make("关掉的任务", "closed", -1);
            Make("停下的任务", "stopped", -1);
            var loaded = TaskHistory.Load();
            Check("只存做成的（2 条：做完 92 分、做完没评分；取消、关掉、停下、50 分的不存）",
                  loaded.Count == 2 && loaded.Select(e => e.Goal).OrderBy(x => x).SequenceEqual(new[] { "把价格改成 39", "改库存" }.OrderBy(x => x)));
            QuietForTest = true;
            var f = new TaskHistoryForm();
            // 没摆出来的窗口：先把列表真的建好（选中哪一行要靠它）
            _ = f.Handle;
            _ = f.list.Handle;
            f.Reload();
            var text = f.ListTextForTest;
            Check("列表里：做了什么、帮我做、Chrome；没做成的不在", text.Contains("把价格改成 39") && text.Contains("帮我做") && text.Contains("Chrome") && text.Contains("改库存") && !text.Contains("取消的任务"));
            f.SetSearchForTest("库存");
            Check("搜「库存」只剩那一条", f.ListTextForTest.Contains("改库存") && !f.ListTextForTest.Contains("把价格改成 39"));
            f.SetSearchForTest("价格");
            var d = f.DetailTextForTest;
            Check("下面那栏：步骤一步一行、改了什么、步数", d.Contains("1. 点「编辑」") && d.Contains("3. 点「保存」") && d.Contains("价格：45 → 39") && d.Contains("3 步"));
            f.EditSelectedForTest("改价格", "把价格改成 49");
            var edited = TaskHistory.Load().FirstOrDefault(e => e.Name == "改价格");
            Check("编辑…：名称和要做的事存进记录（name 字段），列表里写名称", edited != null && edited.Goal == "把价格改成 49" && f.ListTextForTest.Contains("改价格")
                  && File.ReadAllText(edited.File).Contains("\"name\":\"改价格\""));
            Check("叫名字：「帮我再做一下改价格」认得出，「价格多少」不算", TaskHistory.Named("帮我再做一下改价格")?.Goal == "把价格改成 49" && TaskHistory.Named("价格多少") == null);
            Check("叫名字（做法）：整句是名字、加「帮我」「跑一下」都算；名字长的先比；不相干的话不算",
                  NameMatch.Pick("下载账单", new[] { "下载账单", "下载账单 PDF" }) == 0 && NameMatch.Pick("帮我跑一下下载账单PDF", new[] { "下载账单", "下载账单 PDF" }) == 1 &&
                  NameMatch.Pick("用技能 东京机票 明天的", new[] { "东京机票" }) == 0 && NameMatch.Pick("东京天气怎么样", new[] { "东京机票" }) == null);
            f.SetSearchForTest("价格");
            f.DeleteSelectedForTest();
            var left = TaskHistory.Load();
            Check("删一条：剩 1 条，另一条还在", left.Count == 1 && left[0].Goal == "改库存");
            f.SetSearchForTest("");
            Check("删了以后列表里也没了", !f.ListTextForTest.Contains("把价格改成 39") && f.ListTextForTest.Contains("改库存"));
            f.DeleteAllForTest();
            Check("全部删除：没有记录、文件也删了", TaskHistory.Load().Count == 0 && (!Directory.Exists(tmp) || Directory.GetFiles(tmp, "*.jsonl").Length == 0));
            Check("空的时候写着怎么才会有", f.EmptyTextForTest.Contains("还没有做成的任务"));
            f.Dispose();
        }
        catch (Exception e) { Check("没有出错：" + e.GetType().Name + " " + e.Message, false); }
        finally
        {
            TaskRecord.FolderOverride = null;
            QuietForTest = false;
            try { if (Directory.Exists(tmp)) Directory.Delete(tmp, true); } catch { }
        }
        outLines.Add(fails == 0 ? "history test: all ok" : $"history test: {fails} failed");
        if (outFile != null) File.WriteAllLines(outFile, outLines, new UTF8Encoding(false));
        foreach (var l in outLines) Console.WriteLine(l);
        return fails == 0 ? 0 : 1;
    }
}
