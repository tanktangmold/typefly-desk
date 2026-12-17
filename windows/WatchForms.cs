namespace TypeflyGuide;

/// 看我做：屏幕最上面一条小横条「● 正在记：第 n 步  停止  取消」。不抢你的键盘焦点
internal sealed class WatchBar : Form
{
    private readonly Label status = new(), last = new();
    private readonly Button stop = new(), cancel = new();
    public event Action? StopPressed, CancelPressed;

    public WatchBar()
    {
        FormBorderStyle = FormBorderStyle.None;
        ShowInTaskbar = false;
        TopMost = true;
        StartPosition = FormStartPosition.Manual;
        AutoScaleMode = AutoScaleMode.Dpi;
        Font = new Font(L.T("Microsoft YaHei UI"), 10f);
        BackColor = Color.FromArgb(32, 32, 36);
        ForeColor = Color.White;
        ClientSize = new Size(520, 46);
        status.Text = L.F("● 正在记：第 {0} 步", 0);
        status.ForeColor = Color.FromArgb(255, 95, 95);
        status.AutoSize = true;
        status.Location = new Point(12, 4);
        last.Text = L.T("你自己做一遍；做完点「停止」。密码、验证码不会记下来。");
        last.ForeColor = Color.FromArgb(200, 200, 205);
        last.Font = new Font(Font.FontFamily, 8.5f);
        last.AutoSize = false;
        last.AutoEllipsis = true;
        last.SetBounds(12, 25, 330, 18);
        foreach (var (b, text, x) in new[] { (stop, L.T("■ 停止"), 352), (cancel, L.T("取消"), 440) })
        {
            b.Text = text;
            b.FlatStyle = FlatStyle.Flat;
            b.FlatAppearance.BorderColor = Color.FromArgb(90, 90, 96);
            b.BackColor = b == stop ? Color.FromArgb(200, 55, 55) : Color.FromArgb(56, 56, 62);
            b.ForeColor = Color.White;
            b.SetBounds(x, 7, b == stop ? 80 : 68, 32);
            b.Cursor = Cursors.Hand;
        }
        stop.Click += (_, _) => StopPressed?.Invoke();
        cancel.Click += (_, _) => CancelPressed?.Invoke();
        Controls.AddRange(new Control[] { status, last, stop, cancel });
        var wa = Screen.PrimaryScreen?.WorkingArea ?? new Rectangle(0, 0, 1280, 800);
        Location = new Point(wa.Left + (wa.Width - Width) / 2, wa.Top + 6);
    }

    protected override bool ShowWithoutActivation => true;

    protected override CreateParams CreateParams
    {
        get
        {
            var cp = base.CreateParams;
            cp.ExStyle |= 0x08000000 | 0x00000008 | 0x00000080;   // 不抢焦点、总在最上面、不在 Alt+Tab 里
            return cp;
        }
    }

    protected override void OnHandleCreated(EventArgs e)
    {
        base.OnHandleCreated(e);
        Native.RoundCorners(Handle);
    }

    public void Show(int steps, string say)
    {
        status.Text = L.F("● 正在记：第 {0} 步", steps);
        if (say.Length > 0) last.Text = L.F("刚记下：{0}", say);
    }

    public string StatusForTest => status.Text;
}

/// 看我做停下以后：看一眼记下的步骤（可以删、改说法），哪些值下次会变，起个名字存成做法
internal sealed class WatchReview : Form
{
    private readonly List<WatchAction> actions;
    private readonly ListView list = new();
    private readonly TextBox name = new();
    private readonly Button delete = new(), rename = new(), save = new(), discard = new();
    private readonly TableLayoutPanel values = new();
    private readonly Dictionary<string, ComboBox> rulePickers = new();
    private readonly DateTime now;
    public Recipe? Saved { get; private set; }
    private readonly string app, window, startUrl;

    public WatchReview(List<WatchAction> actions, DateTime now, string suggestedName, string app = "", string window = "", string startUrl = "")
    {
        this.actions = actions;
        this.now = now;
        this.app = app;
        this.window = window;
        this.startUrl = startUrl;
        Text = L.T("看我做 · 存成做法");
        AutoScaleMode = AutoScaleMode.Dpi;
        Font = new Font(L.T("Microsoft YaHei UI"), 10f);
        StartPosition = FormStartPosition.CenterScreen;
        ClientSize = new Size(660, 600);
        MinimumSize = new Size(560, 520);
        TopMost = true;
        try { Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath); } catch { }

        var title = new Label { AutoSize = true, Location = new Point(14, 12), Font = new Font(Font.FontFamily, 11f, FontStyle.Bold) };
        title.Text = L.F("记下了 {0} 步。看一眼，不对的删掉；灰色的那几步每次轮到你自己做。", actions.Count);
        list.View = View.Details;
        list.FullRowSelect = true;
        list.HideSelection = false;
        list.HeaderStyle = ColumnHeaderStyle.Nonclickable;
        list.Columns.Add("#", 40);
        list.Columns.Add(L.T("做什么"), 560);
        list.SetBounds(14, 42, 632, 240);
        list.Anchor = AnchorStyles.Top | AnchorStyles.Left | AnchorStyles.Right;
        delete.Text = L.T("删掉这步");
        rename.Text = L.T("改说法…");
        delete.AutoSize = rename.AutoSize = true;
        delete.Location = new Point(14, 290);
        rename.Location = new Point(110, 290);
        delete.Click += (_, _) => DeleteSelected();
        rename.Click += (_, _) => RenameSelected();
        list.DoubleClick += (_, _) => RenameSelected();

        var valuesTitle = new Label { AutoSize = true, Location = new Point(14, 332), Text = L.T("下次再做时，这些值变不变？（比如上个月的账单：选「上个月」，12 月跑就是 11 月）") };
        values.SetBounds(14, 356, 632, 150);
        values.Anchor = AnchorStyles.Top | AnchorStyles.Left | AnchorStyles.Right | AnchorStyles.Bottom;
        values.AutoScroll = true;
        values.ColumnCount = 2;
        values.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 62));
        values.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 38));

        var nameLabel = new Label { Text = L.T("名字："), AutoSize = true, Anchor = AnchorStyles.Bottom | AnchorStyles.Left, Location = new Point(14, 524) };
        name.Text = suggestedName;
        name.SetBounds(70, 520, 300, 28);
        name.Anchor = AnchorStyles.Bottom | AnchorStyles.Left;
        save.Text = L.T("存成做法");
        discard.Text = L.T("不存");
        save.AutoSize = discard.AutoSize = true;
        save.Location = new Point(440, 556);
        discard.Location = new Point(560, 556);
        save.Anchor = discard.Anchor = AnchorStyles.Bottom | AnchorStyles.Right;
        save.BackColor = Color.FromArgb(124, 77, 255);
        save.ForeColor = Color.White;
        save.FlatStyle = FlatStyle.Flat;
        save.Click += (_, _) => Save();
        discard.Click += (_, _) => { if (MessageBox.Show(this, L.T("不存这些步骤？"), Text, MessageBoxButtons.YesNo) == DialogResult.Yes) Close(); };
        AcceptButton = save;
        Controls.AddRange(new Control[] { title, list, delete, rename, valuesTitle, values, nameLabel, name, save, discard });
        Fill();
    }

    private void Fill()
    {
        list.BeginUpdate();
        list.Items.Clear();
        for (int i = 0; i < actions.Count; i++)
        {
            var it = new ListViewItem(new[] { (i + 1).ToString(), actions[i].Say });
            if (actions[i].Manual) it.ForeColor = Color.Gray;
            list.Items.Add(it);
        }
        list.EndUpdate();
        // 会变的值：保留已经选好的
        var chosen = rulePickers.ToDictionary(p => p.Key, p => RuleOf(p.Value));
        values.SuspendLayout();
        values.Controls.Clear();
        values.RowStyles.Clear();
        rulePickers.Clear();
        var cands = WatchRecipe.Candidates(actions, now);
        values.RowCount = Math.Max(1, cands.Count);
        if (cands.Count == 0)
            values.Controls.Add(new Label { Text = L.T("（没有日期、月份这类会变的值；填的字都按这次的来。）"), AutoSize = true, ForeColor = Color.Gray }, 0, 0);
        int row = 0;
        foreach (var c in cands)
        {
            var where = c.Where.Length > 0 ? L.F("（在「{0}」）", c.Where.Length > 16 ? c.Where[..16] + "…" : c.Where) : "";
            values.Controls.Add(new Label { Text = L.F("「{0}」{1}", c.Value.Length > 24 ? c.Value[..24] + "…" : c.Value, where), AutoSize = true, Margin = new Padding(3, 8, 3, 3) }, 0, row);
            var pick = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList, Width = 200 };
            var rules = WatchRecipe.RulesFor(c.Kind);
            pick.Tag = rules;
            foreach (var r in rules) pick.Items.Add(ParamRules.Label(r) + (r == c.Rule && r != "fixed" ? L.T("（猜的）") : ""));
            var want = chosen.TryGetValue(c.Value, out var w) ? w : c.Rule;
            pick.SelectedIndex = Math.Max(0, Array.IndexOf(rules, want));
            values.Controls.Add(pick, 1, row);
            rulePickers[c.Value] = pick;
            row++;
        }
        values.ResumeLayout();
    }

    private static string RuleOf(ComboBox pick) => pick.Tag is string[] rules && pick.SelectedIndex >= 0 && pick.SelectedIndex < rules.Length ? rules[pick.SelectedIndex] : "fixed";

    private void DeleteSelected()
    {
        if (list.SelectedIndices.Count == 0) return;
        int i = list.SelectedIndices[0];
        actions.RemoveAt(i);
        Fill();
        if (list.Items.Count > 0) list.Items[Math.Min(i, list.Items.Count - 1)].Selected = true;
    }

    private void RenameSelected()
    {
        if (list.SelectedIndices.Count == 0) return;
        int i = list.SelectedIndices[0];
        if (TextPrompt.Ask(this, Text, L.T("这一步怎么说："), actions[i].Say) is { Length: > 0 } say) { actions[i].Say = say; Fill(); }
    }

    public Dictionary<string, string> Rules() => rulePickers.ToDictionary(p => p.Key, p => RuleOf(p.Value));

    public Recipe Build(string recipeName) => WatchRecipe.Build(recipeName, actions, Rules(), now, app, window, startUrl);

    private void Save()
    {
        var n = name.Text.Trim();
        if (n.Length == 0) { MessageBox.Show(this, L.T("起个名字吧，比如「下载上个月的账单」。"), Text); return; }
        if (actions.Count == 0) { MessageBox.Show(this, L.T("没有步骤了。"), Text); return; }
        var r = Build(Recipes.UniqueName(n));
        r.Save();
        Saved = r;
        Log.Write($"看我做：存成做法（{r.Steps.Count} 步，你自己做的 {r.Steps.Count(s => s.Manual)} 步，参数 {r.Params.Count} 个）");
        Close();
    }

    // 测试用
    public string[] StepsForTest => actions.Select(a => a.Say).ToArray();
    public void SetRuleForTest(string value, string rule)
    {
        if (rulePickers.TryGetValue(value, out var p) && p.Tag is string[] rules) p.SelectedIndex = Math.Max(0, Array.IndexOf(rules, rule));
    }
    public string RuleForTest(string value) => rulePickers.TryGetValue(value, out var p) ? RuleOf(p) : "";
    public void SaveForTest(string recipeName) { name.Text = recipeName; Save(); }
}
