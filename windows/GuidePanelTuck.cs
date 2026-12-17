namespace TypeflyGuide;

/// 面板让开你：拖到哪都行（每块屏幕记住位置）；「—」收成小条；右键「隐藏」，Ctrl+Alt+G 叫回来；
/// 拖到屏幕上边、下边就收成那条边上的小条（小条也能拖）。
/// 你收起来、藏起来以后，向导接着在后台做；要你看的时候小条变黄、一闪一闪（藏起来时右下角出一张小卡片），不把面板盖到你正在用的窗口上
internal sealed partial class GuidePanel
{
    private readonly RoundButton tuck = new();
    private readonly ContextMenuStrip lookMenu = new();
    private readonly NoteToast toast = new();
    private Point? freePos;          // 你拖到的位置（null：贴着屏幕顶 / 底的正中间）
    private bool moving;             // 正在拖
    private bool tucked;             // 你收起来 / 藏起来了：要你看时不把面板放下来，只让小条变黄或者出小卡片
    private bool hiddenAll;          // 连小条都不要
    private bool userExpanded;       // 这个任务里你自己点开过：以后照常放下来
    /// 在做一件事（问过问题、还没结束）：小条上一直有「结束」
    public bool InTask;
    public event Action? NeedsYouShown;

    private bool Floating => atBottom || freePos != null;

    private void SetupTuck()
    {
        tuck.Text = "—";
        tuck.BackColor = BackColor;   // 平时只是一个灰色的「—」，鼠标移上去才有圆底
        tuck.ForeColor = dim;
        tuck.Click += (_, _) => TuckByUser(false);
        tuck.MouseUp += (_, e) => { if (e.Button == MouseButtons.Right) ShowLookMenu(Cursor.Position); };
        tips.SetToolTip(tuck, L.T("收成小条（向导接着做，点小条再打开）。右键：隐藏、默认怎么放"));
        Controls.Add(tuck);
        // 按住面板的空白处、标题、说明的字都能拖（面板自己挪，不用系统的拖窗口：那样会卡住消息、也可能抢焦点）
        foreach (var c in new Control[] { this, title, hint, footnote, modeHint, messageHost, message })
        {
            c.MouseDown += (_, e) => { if (e.Button == MouseButtons.Left) DragDown(); };
            c.MouseMove += (_, _) => DragMove();
            c.MouseUp += (_, _) => DragUp();
            c.MouseCaptureChanged += (_, _) => DragUp();
        }
        notch.Moved += () =>
        {
            var dev = (screenRef ?? Screen.PrimaryScreen!).DeviceName;
            Prefs.SetPillPos(dev, new Point(notch.X ?? -1, notch.Bottom ? 1 : 0));
            if (freePos == null) atBottom = notch.Bottom;
        };
        notch.MenuWanted += ShowLookMenu;
        toast.OpenPressed += () => Expand(true);
        toast.EndPressed += () => EndPressed?.Invoke();
        lookMenu.Opening += (_, _) => BuildLookMenu();
    }

    private void BuildLookMenu()
    {
        lookMenu.Items.Clear();
        if (Collapsed || !Visible) lookMenu.Items.Add(L.T("展开"), null, (_, _) => Expand(true));
        else lookMenu.Items.Add(L.T("收成小条"), null, (_, _) => TuckByUser(false));
        lookMenu.Items.Add(L.T("隐藏（双击 Ctrl 叫回来）"), null, (_, _) => TuckByUser(true));
        if (freePos != null || atBottom) lookMenu.Items.Add(L.T("放回屏幕顶上"), null, (_, _) => ResetPlace());
        lookMenu.Items.Add(new ToolStripSeparator());
        var head = new ToolStripMenuItem(L.T("做事的时候面板默认：")) { Enabled = false };
        lookMenu.Items.Add(head);
        for (int i = 0; i < Prefs.PanelLookNames.Length; i++)
        {
            int look = i;
            lookMenu.Items.Add(new ToolStripMenuItem("    " + L.T(Prefs.PanelLookNames[i]), null, (_, _) => Prefs.PanelLook = look) { Checked = Prefs.PanelLook == i });
        }
    }

    private void ShowLookMenu(Point at) => lookMenu.Show(at);

    /// 你点了「—」或者选了「隐藏」：记住（下次做事时也这样）；向导接着做
    public void TuckByUser(bool hide)
    {
        tucked = true;
        hiddenAll = hide;
        userExpanded = false;
        Prefs.PanelLook = hide ? 2 : 1;
        toast.Hide();
        notch.Alert = false;
        Log.Write(hide ? "面板：你藏起来了" : "面板：你收成小条了");
        if (hide)
        {
            collapseTimer.Stop();
            anim.Stop();
            collapsing = false;
            Collapsed = true;
            notch.Hide();
            Hide();
            return;
        }
        Collapse();
    }

    /// 你在任务窗口里自己点了：面板先收起来，不挡你；有要你看的再放下来（不记成你的设置）
    public void StepAside()
    {
        if (!Visible || Collapsed || answering || field.Focused || Native.GetForegroundWindow() == Handle) return;
        Log.Write("面板：你在自己操作，先收起来");
        Collapse();
    }

    /// 要你看一眼，但你把面板收起来、藏起来了：小条变黄一闪一闪；藏起来时右下角一张小卡片。点它才放下来
    private void NeedsYou()
    {
        collapseTimer.Stop();
        Collapsed = true;
        if (Visible && !anim.Enabled) Hide();
        var label = pill.Length > 0 ? pill : L.T("要你看一下");
        if (hiddenAll)
        {
            var first = fullMessage.Split('\n').FirstOrDefault(l => l.Trim().Length > 0) ?? "";
            toast.ShowNote(screenRef ?? Screen.PrimaryScreen!, L.F("向导：{0}", label), first.Length > 80 ? first[..80] + "…" : first, InTask);
        }
        else
        {
            notch.Alert = true;
            ShowNotch();
        }
        NeedsYouShown?.Invoke();
    }

    /// 做事的时候按你的设置收起来、藏起来
    private bool ApplyLook()
    {
        if (!tucked && !userExpanded && InTask && Prefs.PanelLook != 0)
        {
            tucked = true;
            hiddenAll = Prefs.PanelLook == 2;
        }
        if (!tucked) return false;
        notch.Alert = false;
        toast.Hide();
        if (hiddenAll)
        {
            collapseTimer.Stop();
            Collapsed = true;
            if (Visible && !anim.Enabled) Hide();
            notch.Hide();
        }
        else if (!Collapsed) Collapse();
        else ShowNotch();
        return true;
    }

    /// 新的问题：照常放下来；面板放回你上次拖到的地方
    private void ResetTuck(Screen screen)
    {
        tucked = hiddenAll = userExpanded = false;
        notch.Alert = false;
        toast.Hide();
        var dev = screen.DeviceName;
        freePos = Prefs.PanelPos(dev);
        if (Prefs.PillPos(dev) is { } pp) { notch.Bottom = pp.Y == 1; notch.X = pp.X >= 0 ? pp.X : null; }
        else { notch.Bottom = true; notch.X = null; }   // 默认放在屏幕下边：不挡浏览器的标签栏、窗口的标题栏
    }

    private void ResetPlace()
    {
        var dev = (screenRef ?? Screen.PrimaryScreen!).DeviceName;
        freePos = null;
        atBottom = false;
        notch.Bottom = false;
        notch.X = null;
        Prefs.SetPanelPos(dev, null);
        Prefs.SetPillPos(dev, null);
        Relayout();
        if (Collapsed && notch.Visible) ShowNotch();
    }

    private Point? dragStart;
    private Point dragOrigin;

    private void DragDown()
    {
        if (anim.Enabled) return;
        dragStart = Cursor.Position;
        dragOrigin = Location;
        moving = false;
    }

    private void DragMove()
    {
        if (dragStart is not { } st) return;
        var c = Cursor.Position;
        if (!moving)
        {
            int slop = (int)Math.Round(6 * (fontScale > 0 ? fontScale : 1));
            if (Math.Abs(c.X - st.X) + Math.Abs(c.Y - st.Y) < slop) return;
            moving = true;
            collapseTimer.Stop();
            if (freePos == null) { freePos = Location; atBottom = false; Relayout(); }   // 从屏幕边上拖下来：四个角都变圆
        }
        Location = new Point(dragOrigin.X + c.X - st.X, dragOrigin.Y + c.Y - st.Y);
    }

    private void DragUp()
    {
        if (dragStart == null) return;
        dragStart = null;
        if (!moving) return;
        moving = false;
        DragEnded();
    }

    /// 拖完了：拖到屏幕最上面 / 最下面就收成那条边上的小条；别的地方就停在那里（记住）
    private void DragEnded()
    {
        var c = Cursor.Position;
        var scr = Screen.FromPoint(c);
        var wa = scr.WorkingArea;
        screenRef = scr;
        var dev = scr.DeviceName;
        if (c.Y <= wa.Top + 4 || Top < wa.Top - 4 || c.Y >= wa.Bottom - 4)
        {
            bool bottom = c.Y >= wa.Bottom - 4;
            freePos = null;
            atBottom = bottom;
            notch.Bottom = bottom;
            notch.X = Math.Clamp(c.X - wa.X - 120, 0, Math.Max(0, wa.Width - 240));
            Prefs.SetPanelPos(dev, null);
            Prefs.SetPillPos(dev, new Point(notch.X ?? -1, bottom ? 1 : 0));
            Log.Write(bottom ? "面板：拖到下边，收成小条" : "面板：拖到上边，收成小条");
            Relayout();
            TuckByUser(false);
            return;
        }
        freePos = new Point(Math.Clamp(Left, wa.Left, Math.Max(wa.Left, wa.Right - Width)), Math.Clamp(Top, wa.Top, Math.Max(wa.Top, wa.Bottom - Math.Min(Height, wa.Height))));
        Prefs.SetPanelPos(dev, freePos);
        Relayout();
    }

    /// 拖的时候：空白处、标题那一行都能按住拖
    private bool TuckWndProc(ref Message m) => false;

    protected override void OnLocationChanged(EventArgs e)
    {
        base.OnLocationChanged(e);
        if (moving) freePos = Location;
    }

    // 测试用
    public Rectangle? FootnoteOnScreen => Visible ? RectangleToScreen(footnote.Bounds) : null;
    public Rectangle? TuckOnScreen => Visible && !Collapsed && tuck.Visible ? RectangleToScreen(tuck.Bounds) : null;
    public Rectangle? TitleOnScreen => Visible && !Collapsed ? RectangleToScreen(title.Bounds) : null;
    public Rectangle? NotchOnScreen => notch.OnScreen;
    public bool NotchBottomForTest => notch.Bottom;
    public bool NotchAlertForTest => notch.Alert && notch.Visible;
    public bool TuckedForTest => tucked;
    public bool HiddenForTest => hiddenAll && !Visible && !notch.Visible;
    public bool ToastShownForTest => toast.Visible;
    public string ToastTextForTest => toast.TextForTest;
    public Rectangle? ToastOpenOnScreen => toast.OpenOnScreen;
    public Point? FreePosForTest => freePos;
    public void ResetPlaceForTest() => ResetPlace();
}

/// 面板藏起来时、要你看一眼：右下角一张小卡片（不抢焦点，不进截图）。点「看看」放下面板
internal sealed class NoteToast : Form
{
    private readonly Label head = new(), body = new();
    private readonly RoundButton open = new(), end = new();
    public event Action? OpenPressed, EndPressed;

    public NoteToast()
    {
        FormBorderStyle = FormBorderStyle.None;
        ShowInTaskbar = false;
        TopMost = true;
        StartPosition = FormStartPosition.Manual;
        AutoScaleMode = AutoScaleMode.Dpi;
        Font = new Font(L.T("Microsoft YaHei UI"), 10f);
        BackColor = GuideTheme.Back;
        ForeColor = GuideTheme.Fore;
        ClientSize = new Size(340, 108);
        head.SetBounds(16, 12, 308, 22);
        head.ForeColor = GuideTheme.Fore;
        head.Font = new Font(Font, FontStyle.Bold);
        head.AutoEllipsis = true;
        body.SetBounds(16, 36, 308, 34);
        body.ForeColor = GuideTheme.Dim;
        body.Font = new Font(Font.FontFamily, 9f);
        body.AutoEllipsis = true;
        foreach (var (b, text, x) in new[] { (open, L.T("看看"), 166), (end, L.T("结束"), 254) })
        {
            b.Text = text;
            b.BackColor = b == open ? GuideTheme.Accent : GuideTheme.DangerTint;
            b.ForeColor = b == open ? Color.White : GuideTheme.Danger;
            b.SetBounds(x, 72, 80, 28);
        }
        open.Click += (_, _) => { Log.Write("小卡片：点了「看看」"); Hide(); OpenPressed?.Invoke(); };
        open.MouseDown += (_, _) => Log.Write("小卡片：按下「看看」");
        end.Click += (_, _) => { Hide(); EndPressed?.Invoke(); };
        head.Click += (_, _) => { Hide(); OpenPressed?.Invoke(); };
        body.Click += (_, _) => { Hide(); OpenPressed?.Invoke(); };
        Controls.AddRange(new Control[] { head, body, open, end });
    }

    protected override bool ShowWithoutActivation => true;

    protected override CreateParams CreateParams
    {
        get
        {
            var cp = base.CreateParams;
            cp.ExStyle |= 0x08000000 | 0x00000008 | 0x00000080;   // 不抢焦点、总在最上面、不在 Alt+Tab 里
            cp.ClassStyle |= 0x00020000;   // 淡淡的阴影
            return cp;
        }
    }

    protected override void OnHandleCreated(EventArgs e)
    {
        base.OnHandleCreated(e);
        Native.RoundCorners(Handle);
        Native.SetWindowDisplayAffinity(Handle, Native.WDA_EXCLUDEFROMCAPTURE);
    }

    protected override void WndProc(ref Message m)
    {
        if (m.Msg == Native.WM_MOUSEACTIVATE) { m.Result = (IntPtr)Native.MA_NOACTIVATE; return; }
        base.WndProc(ref m);
    }

    public void ShowNote(Screen screen, string title, string text, bool canEnd)
    {
        head.Text = title;
        body.Text = text;
        end.Visible = canEnd;
        var wa = screen.WorkingArea;
        Location = new Point(wa.Right - Width - 16, wa.Bottom - Height - 16);
        if (!Visible) Show();
        Native.SetWindowPos(Handle, Native.HWND_TOPMOST, 0, 0, 0, 0, Native.SWP_NOMOVE | Native.SWP_NOSIZE | Native.SWP_NOACTIVATE);
        // 右下角常有别的程序的小窗（输入法的状态条之类）总在最上面：盖住了按钮就往上挪，挪到按钮露出来
        int step = DeviceDpi * 40 / 96;
        for (int i = 0; i < 8 && Covered(); i++)
        {
            if (Top - step < wa.Top) break;
            Top -= step;
            Native.SetWindowPos(Handle, Native.HWND_TOPMOST, 0, 0, 0, 0, Native.SWP_NOMOVE | Native.SWP_NOSIZE | Native.SWP_NOACTIVATE);
        }
    }

    /// 按钮（看看、结束）或卡片的四个角上面是别的程序的窗口
    private bool Covered()
    {
        var spots = new List<Point>();
        foreach (var b in new Control[] { open, end })
            if (b.Visible) { var r = RectangleToScreen(b.Bounds); spots.Add(new Point(r.X + r.Width / 2, r.Y + r.Height / 2)); spots.Add(new Point(r.X + 3, r.Y + 3)); spots.Add(new Point(r.Right - 3, r.Bottom - 3)); }
        var me = (uint)Environment.ProcessId;
        return spots.Any(pt => Native.RootAt(pt) is var h && h != IntPtr.Zero && Native.ProcessOf(h) != me);
    }

    public string TextForTest => Visible ? head.Text + " | " + body.Text : "";
    public Rectangle? OpenOnScreen => Visible ? RectangleToScreen(open.Bounds) : null;
}
