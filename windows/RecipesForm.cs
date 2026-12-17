namespace TypeflyGuide;

/// 「我的做法」：存好的做法（再跑、定时、打开文件夹、改名、删除）和定时、提醒（一句话就能设）
internal sealed class RecipesForm : Form
{
    public static RecipesForm? Current { get; private set; }

    private readonly Guide guide;
    private readonly ListView recipes = new() { View = View.Details, FullRowSelect = true, MultiSelect = false, HideSelection = false };
    private readonly ListView schedule = new() { View = View.Details, FullRowSelect = true, MultiSelect = false, HideSelection = false };
    private readonly Button run = new(), timer = new(), folder = new(), rename = new(), delete = new();
    private readonly Button newReminder = new(), removeItem = new(), pauseItem = new(), parse = new();
    private readonly TextBox sentence = new();
    private readonly Label recipesTitle = new(), scheduleTitle = new(), empty = new(), sentenceHint = new();
    private List<Recipe> list = new();
    private List<ScheduleItem> items = new();

    public static void ShowFor(Guide guide)
    {
        if (Current is { IsDisposed: false } f) { f.Reload(); f.Show(); f.Activate(); return; }
        Current = new RecipesForm(guide);
        Current.Show();
        Current.Activate();
    }

    private RecipesForm(Guide guide)
    {
        this.guide = guide;
        Text = L.T("我的做法 · Typefly Desk");
        AutoScaleMode = AutoScaleMode.Dpi;
        Font = new Font(L.T("Microsoft YaHei UI"), 10f);
        StartPosition = FormStartPosition.CenterScreen;
        ClientSize = new Size(760, 600);
        MinimumSize = new Size(620, 480);
        ShowInTaskbar = true;
        try { Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath); } catch { }

        recipesTitle.Text = L.T("存好的做法（做完一件事后点「存成做法」就会出现在这里）");
        recipesTitle.AutoSize = true;
        recipes.Columns.Add(L.T("名字"), 200);
        recipes.Columns.Add(L.T("每次会变的"), 210);
        recipes.Columns.Add(L.T("定时"), 160);
        recipes.Columns.Add(L.T("上次"), 150);
        empty.Text = L.T("还没有做法。用「一起做」或「帮我做」做完一件事，结果下面点「存成做法」。");
        empty.AutoSize = true;
        empty.ForeColor = SystemColors.GrayText;

        run.Text = L.T("运行");
        timer.Text = L.T("定时…");
        folder.Text = L.T("打开文件夹");
        rename.Text = L.T("改名");
        delete.Text = L.T("删除");

        scheduleTitle.Text = L.T("定时和提醒（到时间向导会叫你；电脑锁着时等你回来）");
        scheduleTitle.AutoSize = true;
        schedule.Columns.Add(L.T("什么时候 · 做什么"), 470);
        schedule.Columns.Add(L.T("下一次"), 150);
        schedule.Columns.Add(L.T("状态"), 90);
        newReminder.Text = L.T("新提醒…");
        removeItem.Text = L.T("删除这条");
        pauseItem.Text = L.T("停 / 恢复");

        sentenceHint.Text = L.T("用一句话设：「每月 3 号早上 9 点跑下载账单」「每周五下午 5 点提醒我交周报」");
        sentenceHint.AutoSize = true;
        sentenceHint.ForeColor = SystemColors.GrayText;
        sentence.PlaceholderText = L.T("说一句什么时候做什么");
        parse.Text = L.T("设好");

        Controls.AddRange(new Control[] { recipesTitle, recipes, empty, run, timer, folder, rename, delete, scheduleTitle, schedule, newReminder, removeItem, pauseItem, sentenceHint, sentence, parse });

        run.Click += (_, _) => RunSelected();
        recipes.DoubleClick += (_, _) => RunSelected();
        timer.Click += (_, _) => { if (Selected() is { } r && ScheduleDialog.Ask(this, r.Name, null) is { } x) { Schedule.Add(x); Reload(); } };
        folder.Click += (_, _) => { if (Selected() is { } r) Outputs.OpenFolder(r.Folder); };
        rename.Click += (_, _) => RenameSelected();
        delete.Click += (_, _) =>
        {
            if (Selected() is not { } r) return;
            if (MessageBox.Show(this, L.F("删掉做法「{0}」？整个文件夹（说明、运行记录、成果）会放进回收站，它的定时也一起删掉。", r.Name), Text,
                                MessageBoxButtons.OKCancel, MessageBoxIcon.Question) != DialogResult.OK) return;
            Recipes.Delete(r);
            Reload();
        };
        newReminder.Click += (_, _) => { if (ScheduleDialog.Ask(this, null, null) is { } x) { Schedule.Add(x); Reload(); } };
        removeItem.Click += (_, _) => { if (SelectedItem() is { } x) { Schedule.Remove(x.Id); Reload(); } };
        pauseItem.Click += (_, _) =>
        {
            if (SelectedItem() is not { } x) return;
            x.Paused = !x.Paused;
            if (!x.Paused) { x.FailsInRow = 0; x.Next = x.Repeat == "once" ? x.Next : Schedule.NextAfter(x, DateTime.Now); }
            Schedule.Update(x);
            Reload();
        };
        parse.Click += async (_, _) => await ParseSentence();
        sentence.KeyDown += async (_, e) => { if (e.KeyCode == Keys.Enter) { e.SuppressKeyPress = true; await ParseSentence(); } };
        recipes.SelectedIndexChanged += (_, _) => SyncButtons();
        schedule.SelectedIndexChanged += (_, _) => SyncButtons();
        Resize += (_, _) => Layout2();
        FormClosed += (_, _) => { if (Current == this) Current = null; };
        Reload();
        Layout2();
    }

    private Recipe? Selected() => recipes.SelectedIndices.Count > 0 && recipes.SelectedIndices[0] < list.Count ? list[recipes.SelectedIndices[0]] : null;
    private ScheduleItem? SelectedItem() => schedule.SelectedIndices.Count > 0 && schedule.SelectedIndices[0] < items.Count ? items[schedule.SelectedIndices[0]] : null;

    public IReadOnlyList<string> RecipeNamesForTest => list.Select(r => r.Name).ToList();
    public IReadOnlyList<string> ScheduleTextsForTest => items.Select(x => x.Describe()).ToList();

    public void Reload()
    {
        list = Recipes.All();
        items = Schedule.All().OrderBy(x => x.Paused).ThenBy(x => x.Next).ToList();
        recipes.BeginUpdate();
        recipes.Items.Clear();
        foreach (var r in list)
        {
            var vals = r.Params.Count == 0 ? L.T("（没有）") : string.Join(L.T("，"), r.Params.Select(p => $"{p.Name}：{ParamRules.Label(p.Rule)}"));
            var sch = string.Join(L.T("；"), items.Where(x => x.Recipe == r.Name).Select(x => x.Describe().Split(" · ")[0]));
            recipes.Items.Add(new ListViewItem(new[] { r.Name, vals, sch.Length > 0 ? sch : "—", LastRun(r) }));
        }
        recipes.EndUpdate();
        schedule.BeginUpdate();
        schedule.Items.Clear();
        foreach (var x in items)
            schedule.Items.Add(new ListViewItem(new[]
            {
                x.Describe(), x.Next == default ? "" : x.Next.ToString("M/d HH:mm"),
                x.Paused ? (x.FailsInRow >= 3 ? L.T("连着没做成，停了") : L.T("停了")) : L.T("在等"),
            }));
        schedule.EndUpdate();
        empty.Visible = list.Count == 0;
        SyncButtons();
    }

    private static string LastRun(Recipe r)
    {
        try
        {
            var f = Path.Combine(r.Folder, "运行记录.md");
            if (!File.Exists(f)) return L.T("还没跑过");
            var last = File.ReadLines(f).LastOrDefault(l => l.StartsWith("- "));
            return last == null ? L.T("还没跑过") : last[2..Math.Min(last.Length, 20)].Trim();
        }
        catch { return ""; }
    }

    private void SyncButtons()
    {
        bool r = Selected() != null;
        run.Enabled = timer.Enabled = folder.Enabled = rename.Enabled = delete.Enabled = r;
        removeItem.Enabled = pauseItem.Enabled = SelectedItem() != null;
    }

    private void RunSelected()
    {
        if (Selected() is not { } r) return;
        if (guide.Active && guide.Busy) { MessageBox.Show(this, L.T("向导正在做别的事：做完或者点「结束」以后再运行。"), Text); return; }
        Hide();
        guide.StartRecipe(r);
    }

    private void RenameSelected()
    {
        if (Selected() is not { } r) return;
        var name = TextPrompt.Ask(this, L.T("改名"), L.T("新名字："), r.Name);
        if (name == null) return;
        Recipes.Rename(r, name);
        Reload();
    }

    private async Task ParseSentence()
    {
        var s = sentence.Text.Trim();
        if (s.Length == 0) return;
        parse.Enabled = false;
        sentence.Enabled = false;
        var old = parse.Text;
        parse.Text = L.T("在想…");
        try
        {
            using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(60));
            var x = await ScheduleParser.ParseAsync(s, list.Select(r => r.Name).ToList(), cts.Token);
            if (x == null)
            {
                MessageBox.Show(this, L.T("没看懂这一句是什么时候做什么。换个说法试试，比如：每月 3 号早上 9 点跑「下载账单」；或者用「定时…」「新提醒…」按钮。"), Text);
                return;
            }
            if (MessageBox.Show(this, L.F("这样对吗？\n\n{0}\n下一次：{1:M/d HH:mm}", x.Describe(), x.Next), Text,
                                MessageBoxButtons.OKCancel, MessageBoxIcon.Question) != DialogResult.OK) return;
            Schedule.Add(x);
            sentence.Text = "";
            Reload();
        }
        catch (Exception e)
        {
            MessageBox.Show(this, e is GuideException g ? g.Message : L.T("出错了，再试一次？"), Text);
        }
        finally
        {
            parse.Text = old;
            parse.Enabled = true;
            sentence.Enabled = true;
            sentence.Focus();
        }
    }

    private void Layout2()
    {
        int m = LogicalToDeviceUnits(14), gap = LogicalToDeviceUnits(8), bh = LogicalToDeviceUnits(32);
        int w = ClientSize.Width - 2 * m, y = m;
        recipesTitle.Location = new Point(m, y);
        y += recipesTitle.Height + gap;
        int listH = Math.Max(LogicalToDeviceUnits(120), (ClientSize.Height - LogicalToDeviceUnits(330)) / 2 + LogicalToDeviceUnits(40));
        recipes.Bounds = new Rectangle(m, y, w, listH);
        empty.Location = new Point(m + gap, y + LogicalToDeviceUnits(30));
        empty.BringToFront();
        y += listH + gap;
        int x = m;
        foreach (var b in new[] { run, timer, folder, rename, delete })
        {
            b.AutoSize = true;
            b.Height = bh;
            b.Location = new Point(x, y);
            x += b.Width + gap;
        }
        y += bh + 2 * gap;
        scheduleTitle.Location = new Point(m, y);
        y += scheduleTitle.Height + gap;
        int schH = Math.Max(LogicalToDeviceUnits(90), ClientSize.Height - y - bh * 3 - gap * 5 - sentenceHint.Height - m);
        schedule.Bounds = new Rectangle(m, y, w, schH);
        y += schH + gap;
        x = m;
        foreach (var b in new[] { newReminder, removeItem, pauseItem })
        {
            b.AutoSize = true;
            b.Height = bh;
            b.Location = new Point(x, y);
            x += b.Width + gap;
        }
        y += bh + 2 * gap;
        sentenceHint.Location = new Point(m, y);
        y += sentenceHint.Height + gap / 2;
        parse.AutoSize = true;
        parse.Height = bh;
        parse.Location = new Point(m + w - parse.Width, y);
        sentence.Bounds = new Rectangle(m, y + (bh - sentence.Height) / 2, w - parse.Width - gap, sentence.Height);
    }
}

/// 定时 / 新提醒：每天、每周几、每月几号（31 = 月底）、只一次，几点
internal static class ScheduleDialog
{
    public static ScheduleItem? Ask(IWin32Window owner, string? recipe, ScheduleItem? start)
    {
        using var f = new Form
        {
            Text = recipe != null ? L.F("定时跑「{0}」", recipe) : L.T("新提醒"), FormBorderStyle = FormBorderStyle.FixedDialog, MaximizeBox = false,
            MinimizeBox = false, StartPosition = FormStartPosition.CenterParent, AutoScaleMode = AutoScaleMode.Dpi, Font = new Font(L.T("Microsoft YaHei UI"), 10f),
            ClientSize = new Size(420, recipe != null ? 210 : 250), ShowInTaskbar = false,
        };
        int y = 16;
        TextBox? title = null;
        if (recipe == null)
        {
            f.Controls.Add(new Label { Text = L.T("提醒什么："), AutoSize = true, Location = new Point(16, y + 4) });
            title = new TextBox { Location = new Point(110, y), Width = 290, Text = start?.Title ?? "" };
            f.Controls.Add(title);
            y += 40;
        }
        f.Controls.Add(new Label { Text = L.T("多久一次："), AutoSize = true, Location = new Point(16, y + 4) });
        var repeat = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList, Location = new Point(110, y), Width = 120 };
        repeat.Items.AddRange(new object[] { L.T("每月"), L.T("每周"), L.T("每天"), L.T("只一次") });
        repeat.SelectedIndex = 0;
        f.Controls.Add(repeat);
        var day = new NumericUpDown { Minimum = 1, Maximum = 31, Value = 1, Location = new Point(240, y), Width = 60 };
        var dayLabel = new Label { Text = L.T("号（31 = 月底）"), AutoSize = true, Location = new Point(305, y + 4) };
        var weekday = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList, Location = new Point(240, y), Width = 90 };
        weekday.Items.AddRange("一二三四五六日".Select(c => (object)L.F("周{0}", c)).ToArray());
        weekday.SelectedIndex = 0;
        var date = new DateTimePicker { Format = DateTimePickerFormat.Short, Location = new Point(240, y), Width = 140, MinDate = DateTime.Today };
        f.Controls.AddRange(new Control[] { day, dayLabel, weekday, date });
        y += 40;
        f.Controls.Add(new Label { Text = L.T("几点："), AutoSize = true, Location = new Point(16, y + 4) });
        var time = new DateTimePicker { Format = DateTimePickerFormat.Custom, CustomFormat = "HH:mm", ShowUpDown = true, Location = new Point(110, y), Width = 90,
                                        Value = DateTime.Today.AddHours(9) };
        f.Controls.Add(time);
        y += 52;
        var ok = new Button { Text = L.T("好"), DialogResult = DialogResult.OK, Location = new Point(220, y), AutoSize = true };
        var cancel = new Button { Text = L.T("取消"), DialogResult = DialogResult.Cancel, Location = new Point(310, y), AutoSize = true };
        f.Controls.AddRange(new Control[] { ok, cancel });
        f.AcceptButton = ok;
        f.CancelButton = cancel;
        void Sync()
        {
            day.Visible = dayLabel.Visible = repeat.SelectedIndex == 0;
            weekday.Visible = repeat.SelectedIndex == 1;
            date.Visible = repeat.SelectedIndex == 3;
        }
        repeat.SelectedIndexChanged += (_, _) => Sync();
        Sync();
        while (true)
        {
            if (f.ShowDialog(owner) != DialogResult.OK) return null;
            if (title != null && title.Text.Trim().Length == 0) { MessageBox.Show(f, L.T("写一下提醒什么。"), f.Text); continue; }
            var x = new ScheduleItem
            {
                Title = title?.Text.Trim() ?? "", Recipe = recipe ?? "",
                Repeat = repeat.SelectedIndex switch { 0 => "monthly", 1 => "weekly", 2 => "daily", _ => "once" },
                Day = (int)day.Value, Weekday = weekday.SelectedIndex + 1, Time = time.Value.ToString("HH:mm"),
            };
            if (x.Repeat == "once")
            {
                x.Next = date.Value.Date + time.Value.TimeOfDay;
                if (x.Next <= DateTime.Now) { MessageBox.Show(f, L.T("这个时间已经过了。"), f.Text); continue; }
            }
            else x.Next = Schedule.NextAfter(x, DateTime.Now);
            return x;
        }
    }
}

/// 一个问一句话的小框
internal static class TextPrompt
{
    public static string? Ask(IWin32Window owner, string caption, string label, string text)
    {
        using var f = new Form
        {
            Text = caption, FormBorderStyle = FormBorderStyle.FixedDialog, MaximizeBox = false, MinimizeBox = false, StartPosition = FormStartPosition.CenterParent,
            AutoScaleMode = AutoScaleMode.Dpi, Font = new Font(L.T("Microsoft YaHei UI"), 10f), ClientSize = new Size(380, 120), ShowInTaskbar = false,
        };
        var box = new TextBox { Text = text, Location = new Point(16, 40), Width = 348 };
        var ok = new Button { Text = L.T("好"), DialogResult = DialogResult.OK, Location = new Point(190, 76), AutoSize = true };
        var cancel = new Button { Text = L.T("取消"), DialogResult = DialogResult.Cancel, Location = new Point(280, 76), AutoSize = true };
        f.Controls.AddRange(new Control[] { new Label { Text = label, AutoSize = true, Location = new Point(16, 12) }, box, ok, cancel });
        f.AcceptButton = ok;
        f.CancelButton = cancel;
        return f.ShowDialog(owner) == DialogResult.OK && box.Text.Trim().Length > 0 ? box.Text.Trim() : null;
    }
}
