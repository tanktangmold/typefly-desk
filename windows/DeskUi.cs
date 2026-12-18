using System.Drawing.Drawing2D;
using System.Drawing.Text;
using System.Runtime.InteropServices;

namespace TypeflyGuide;

// 设置窗口用的几样控件：照输入法设置面板（helper/AppleUI.cs）的样子抄过来，加上深色。
// 浅灰底、白色圆角分组、细分隔线、开关、点开的菜单；左边一栏分类。向导是单独的 exe，不引用 helper，代码抄一份

/// 颜色跟着 Windows 的浅色 / 深色走（测试时可以换）
internal static class DeskUi
{
    public static bool Dark = GuideTheme.Dark;

    public static Color Page => Dark ? Color.FromArgb(30, 30, 32) : Color.FromArgb(242, 242, 247);
    public static Color Side => Dark ? Color.FromArgb(38, 38, 41) : Color.FromArgb(232, 232, 237);
    public static Color Card => Dark ? Color.FromArgb(44, 44, 47) : Color.White;
    public static Color Hover => Dark ? Color.FromArgb(54, 54, 58) : Color.FromArgb(246, 246, 248);
    public static Color Text => Dark ? Color.FromArgb(242, 242, 245) : Color.FromArgb(28, 28, 30);
    public static Color Secondary => Dark ? Color.FromArgb(152, 152, 159) : Color.FromArgb(128, 128, 134);
    public static Color Separator => Dark ? Color.FromArgb(62, 62, 66) : Color.FromArgb(226, 226, 230);
    public static Color Accent => Dark ? Color.FromArgb(10, 132, 255) : Color.FromArgb(0, 122, 255);
    public static Color AccentSoft => Dark ? Color.FromArgb(24, 52, 84) : Color.FromArgb(222, 236, 255);
    public static Color Green => Dark ? Color.FromArgb(48, 209, 88) : Color.FromArgb(52, 199, 89);
    public static Color Red => Dark ? Color.FromArgb(255, 105, 97) : Color.FromArgb(215, 44, 36);
    public static Color ToggleOff => Dark ? Color.FromArgb(72, 72, 76) : Color.FromArgb(226, 226, 232);
    public static Color Button => Dark ? Color.FromArgb(68, 68, 72) : Color.FromArgb(232, 232, 237);
    public static Color NavHover => Dark ? Color.FromArgb(52, 52, 56) : Color.FromArgb(222, 222, 228);

    public static string FontName => L.FontName;
    public static Font Body(float scale = 1f) => new(FontName, 9.75f * scale);
    public static Font Small() => new(FontName, 8.5f);
    public static Font Bold(float size) => new(FontName, size, FontStyle.Bold);
    public static Font Mono() => new("Consolas", 8.5f);
    /// Windows 自带的图标字体（Win11 是 Segoe Fluent Icons，Win10 是 Segoe MDL2 Assets，码位一样）
    public static Font Icons(float size)
    {
        using var test = new Font("Segoe Fluent Icons", size);
        return test.Name == "Segoe Fluent Icons" ? new Font("Segoe Fluent Icons", size) : new Font("Segoe MDL2 Assets", size);
    }

    public static GraphicsPath Round(RectangleF r, float radius) => GuideTheme.Round(r, radius);

    public static void Smooth(Graphics g)
    {
        g.SmoothingMode = SmoothingMode.AntiAlias;
        g.TextRenderingHint = TextRenderingHint.ClearTypeGridFit;
        g.PixelOffsetMode = PixelOffsetMode.HighQuality;
    }

    /// 96 dpi 下的长度换成这个控件现在的像素
    public static int Px(this Control c, float v) => (int)Math.Round(v * c.DeviceDpi / 96f);

    [DllImport("user32.dll")] private static extern IntPtr SendMessage(IntPtr h, int msg, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] private static extern bool RedrawWindow(IntPtr h, IntPtr rect, IntPtr rgn, uint flags);

    /// 一大块内容重排时先不画，排好后一次画出来（不一行一行闪）——和输入法设置面板的 Ui.Freeze 一样
    public static IDisposable Freeze(Control c)
    {
        if (!c.IsHandleCreated || frozen.Contains(c)) return new Done(null);
        frozen.Add(c);
        SendMessage(c.Handle, 0x000B, IntPtr.Zero, IntPtr.Zero);   // WM_SETREDRAW 关
        return new Done(() =>
        {
            frozen.Remove(c);
            if (!c.IsHandleCreated || c.IsDisposed) return;
            SendMessage(c.Handle, 0x000B, (IntPtr)1, IntPtr.Zero);
            RedrawWindow(c.Handle, IntPtr.Zero, IntPtr.Zero, 0x0001 | 0x0004 | 0x0080 | 0x0100);   // INVALIDATE | ERASE | ALLCHILDREN | UPDATENOW
        });
    }
    private static readonly HashSet<Control> frozen = new();

    public sealed class Done : IDisposable
    {
        private Action? a;
        public Done(Action? a) => this.a = a;
        public void Dispose() { a?.Invoke(); a = null; }
    }

    /// 点开的菜单（点一行，在它下面弹出可选项）
    public static ContextMenuStrip Menu()
    {
        var m = new ContextMenuStrip { ShowImageMargin = false, ShowCheckMargin = true, Font = Body(), RenderMode = ToolStripRenderMode.Professional };
        m.Renderer = new MenuRenderer();
        m.BackColor = Card;
        m.ForeColor = Text;
        return m;
    }

    private sealed class MenuRenderer : ToolStripProfessionalRenderer
    {
        public MenuRenderer() : base(new MenuColors()) { RoundedEdges = true; }
        protected override void OnRenderItemText(ToolStripItemTextRenderEventArgs e) { e.TextColor = Text; base.OnRenderItemText(e); }
        protected override void OnRenderItemCheck(ToolStripItemImageRenderEventArgs e)
        {
            var r = e.ImageRectangle;
            using var pen = new Pen(Accent, Math.Max(1.6f, r.Height / 9f)) { StartCap = LineCap.Round, EndCap = LineCap.Round };
            e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
            e.Graphics.DrawLines(pen, new[] { new PointF(r.X + r.Width * 0.2f, r.Y + r.Height * 0.52f), new PointF(r.X + r.Width * 0.42f, r.Y + r.Height * 0.74f), new PointF(r.X + r.Width * 0.8f, r.Y + r.Height * 0.28f) });
        }
    }

    private sealed class MenuColors : ProfessionalColorTable
    {
        public override Color MenuItemSelected => AccentSoft;
        public override Color MenuItemBorder => AccentSoft;
        public override Color MenuBorder => Separator;
        public override Color ToolStripDropDownBackground => Card;
        public override Color ImageMarginGradientBegin => Card;
        public override Color ImageMarginGradientMiddle => Card;
        public override Color ImageMarginGradientEnd => Card;
        public override Color CheckBackground => Card;
        public override Color CheckSelectedBackground => AccentSoft;
        public override Color CheckPressedBackground => AccentSoft;
        public override Color SeparatorDark => Separator;
        public override Color SeparatorLight => Separator;
    }

    /// 圆角按钮（RoundButton）的样子：主按钮蓝底白字，其他灰底
    public static RoundButton MakeButton(string text, bool main, Action onClick)
    {
        var b = new RoundButton { Text = text, Font = Body(), TabStop = true, Radius = 6 };
        b.BackColor = main ? Accent : Button;
        b.ForeColor = main ? Color.White : Text;
        b.Click += (_, _) => onClick();
        return b;
    }

    public static void FitButton(RoundButton b)
    {
        var s = TextRenderer.MeasureText(b.Text, b.Font, Size.Empty, TextFormatFlags.NoPrefix | TextFormatFlags.SingleLine);
        b.Size = new Size(s.Width + b.Px(26), b.Px(28));
    }
}

/// 宽度跟着组变的东西（里面的字要按宽度换行）
internal interface IDeskFit
{
    void FitWidth(int width);
}

/// 白色圆角的一组：里面一行一行往下排，行之间画细线（左边留空，和 iOS 一样）
internal sealed class DeskCard : Control, IDeskFit
{
    private readonly List<Control> rows = new();
    private int batch;
    private bool laying;

    public DeskCard()
    {
        SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.UserPaint | ControlStyles.ResizeRedraw, true);
        BackColor = DeskUi.Page;
    }

    public IReadOnlyList<Control> Rows => rows;

    public T Add<T>(T row) where T : Control
    {
        rows.Add(row);
        row.BackColor = DeskUi.Card;
        Controls.Add(row);
        row.VisibleChanged += (_, _) => Relayout();
        row.SizeChanged += (_, _) => { if (!laying) Relayout(); };
        Relayout();
        return row;
    }

    /// 一次加很多行时先别排，最后排一遍
    public IDisposable Batch()
    {
        batch++;
        SuspendLayout();
        return new DeskUi.Done(() => { batch--; ResumeLayout(false); if (batch == 0) Relayout(); });
    }

    private int Inset => this.Px(4);

    public void FitWidth(int width) { if (Width != width) Width = width; else Relayout(); }

    public void Relayout()
    {
        if (laying || batch > 0) return;
        laying = true;
        int oldHeight = Height;
        int y = Inset, w = Width - Inset * 2;
        bool first = true;
        foreach (var r in rows)
        {
            if (!r.Visible) continue;
            if (r is DeskRow row) row.TopLine = !first;
            first = false;
            r.SetBounds(Inset, y, w, r.Height);
            if (r is IDeskFit f) f.FitWidth(w);
            r.Top = y;
            y += r.Height;
        }
        Height = y + Inset;
        laying = false;
        Invalidate();
        if (Height != oldHeight) Parent?.PerformLayout();
    }

    protected override void OnSizeChanged(EventArgs e)
    {
        base.OnSizeChanged(e);
        if (!laying) Relayout();
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        var g = e.Graphics;
        DeskUi.Smooth(g);
        g.Clear(DeskUi.Page);
        using var path = DeskUi.Round(new RectangleF(0, 0, Width - 1, Height - 1), this.Px(10));
        using var b = new SolidBrush(DeskUi.Card);
        g.FillPath(b, path);
    }
}

/// 一行：左边标题（可带灰色小字），右边放一个控件或一段灰字
internal class DeskRow : Control, IDeskFit
{
    public string Title = "";
    public string? Detail;
    public string? Value;               // 右边的灰字
    public Color? TitleColor;
    public bool Chevron;                // 右边画「›」
    public Control? Accessory;          // 右边的控件（开关、按钮、输入框）
    /// 右边的控件占掉标题右边所有的宽度（输入框）
    public bool StretchAccessory;
    public bool TopLine;
    public bool Clickable;
    private readonly Font body = DeskUi.Body(), small = DeskUi.Small();

    public DeskRow(string title)
    {
        SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.UserPaint | ControlStyles.ResizeRedraw, true);
        Title = title;
        Height = this.Px(42);
        AccessibleName = title;
    }

    public DeskRow With(Control accessory, bool stretch = false)
    {
        Accessory = accessory;
        StretchAccessory = stretch;
        accessory.BackColor = accessory is RoundButton ? accessory.BackColor : DeskUi.Card;
        Controls.Add(accessory);
        return this;
    }

    protected int Pad => this.Px(12);

    private int TitleWidth()
    {
        using var g = CreateGraphics();
        return TextRenderer.MeasureText(g, Title, body, Size.Empty, TextFormatFlags.NoPrefix | TextFormatFlags.SingleLine).Width;
    }

    public virtual void FitWidth(int width)
    {
        if (Accessory != null && StretchAccessory)
            Accessory.Width = Math.Max(this.Px(80), width - Pad * 2 - TitleWidth() - this.Px(16));
        int h = this.Px(42);
        if (Detail != null)
        {
            using var g = CreateGraphics();
            int textW = width - Pad * 2 - (Accessory?.Width + this.Px(10) ?? 0) - (Value != null ? this.Px(110) : 0);
            var sz = TextRenderer.MeasureText(g, Detail, small, new Size(Math.Max(40, textW), 0), TextFormatFlags.WordBreak | TextFormatFlags.NoPrefix);
            h = Math.Max(h, this.Px(34) + sz.Height);
        }
        if (Height != h) Height = h;
        if (Accessory != null)
            Accessory.Location = new Point(width - Pad - Accessory.Width, Detail == null ? (Height - Accessory.Height) / 2 : this.Px(8));
        Invalidate();
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        var g = e.Graphics;
        DeskUi.Smooth(g);
        g.Clear(BackColor);
        if (TopLine)
        {
            using var pen = new Pen(DeskUi.Separator);
            g.DrawLine(pen, Pad, 0, Width, 0);
        }
        int right = Width - Pad - (Accessory is { Visible: true } ? Accessory.Width + this.Px(10) : 0);
        int top = Detail == null ? Height : this.Px(36);
        if (Chevron)
        {
            using var f = DeskUi.Bold(12f);
            TextRenderer.DrawText(g, "›", f, new Rectangle(Width - Pad - this.Px(10), 0, this.Px(12), top), DeskUi.Secondary,
                                  TextFormatFlags.VerticalCenter | TextFormatFlags.HorizontalCenter);
            right -= this.Px(16);
        }
        int titleW = Math.Min(TextRenderer.MeasureText(g, Title, body, Size.Empty, TextFormatFlags.NoPrefix | TextFormatFlags.SingleLine).Width, Math.Max(this.Px(60), (right - Pad) * 3 / 5));
        if (Value != null)
        {
            int vw = Math.Max(this.Px(40), right - Pad - titleW - this.Px(16));
            TextRenderer.DrawText(g, Value, body, new Rectangle(right - vw, 0, vw, top), DeskUi.Secondary,
                                  TextFormatFlags.VerticalCenter | TextFormatFlags.Right | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix | TextFormatFlags.SingleLine);
        }
        TextRenderer.DrawText(g, Title, body, new Rectangle(Pad, 0, Value != null ? titleW + 2 : right - Pad, top), TitleColor ?? DeskUi.Text,
                              TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix | TextFormatFlags.SingleLine);
        if (Detail != null)
        {
            int dw = Width - Pad * 2 - (Accessory is { Visible: true } ? Accessory.Width + this.Px(10) : 0) - (Value != null ? this.Px(110) : 0);
            TextRenderer.DrawText(g, Detail, small, new Rectangle(Pad, this.Px(30), Math.Max(40, dw), Height - this.Px(32)),
                                  DeskUi.Secondary, TextFormatFlags.WordBreak | TextFormatFlags.NoPrefix);
        }
    }

    protected override void OnMouseEnter(EventArgs e) { base.OnMouseEnter(e); if (Clickable) { BackColor = DeskUi.Hover; Invalidate(); } }
    protected override void OnMouseLeave(EventArgs e) { base.OnMouseLeave(e); if (Clickable) { BackColor = DeskUi.Card; Invalidate(); } }

    protected override void Dispose(bool disposing)
    {
        if (disposing) { body.Dispose(); small.Dispose(); }
        base.Dispose(disposing);
    }
}

/// 能点的一行（蓝字）
internal sealed class DeskActionRow : DeskRow
{
    public DeskActionRow(string title, Action onClick, Color? color = null) : base(title)
    {
        TitleColor = color ?? DeskUi.Accent;
        Clickable = true;
        Cursor = Cursors.Hand;
        Click += (_, _) => onClick();
    }
}

/// 点开一个菜单选值：「界面语言   English ›」
internal sealed class DeskPickRow : DeskRow
{
    private readonly ContextMenuStrip menu = DeskUi.Menu();
    public IReadOnlyList<string> Items { get; private set; } = Array.Empty<string>();
    private Action<int> onPick = _ => { };

    public DeskPickRow(string title, IList<string> items, int selected, Action<int> onPick) : base(title)
    {
        Clickable = true;
        Chevron = true;
        Cursor = Cursors.Hand;
        SetItems(items, selected, onPick);
        Click += (_, _) => menu.Show(this, new Point(Math.Max(0, Width - menu.PreferredSize.Width - Pad), Height));
    }

    public void SetItems(IList<string> items, int selected, Action<int> pick)
    {
        onPick = pick;
        Items = items.ToList();
        menu.Items.Clear();
        for (int i = 0; i < items.Count; i++)
        {
            int index = i;
            var item = new ToolStripMenuItem(items[i]) { Checked = i == selected };
            item.Click += (_, _) => Pick(index);
            menu.Items.Add(item);
        }
        Value = selected >= 0 && selected < items.Count ? items[selected] : null;
        Invalidate();
    }

    /// 选一项（菜单里点、测试里直接选）
    public void Pick(int index)
    {
        if (index < 0 || index >= Items.Count) return;
        for (int i = 0; i < menu.Items.Count; i++) ((ToolStripMenuItem)menu.Items[i]).Checked = i == index;
        Value = Items[index];
        Invalidate();
        onPick(index);
    }

    protected override void Dispose(bool disposing) { if (disposing) menu.Dispose(); base.Dispose(disposing); }
}

/// iOS 样的开关
internal sealed class DeskToggle : Control
{
    private bool on;
    private float knob;
    private readonly System.Windows.Forms.Timer anim = new() { Interval = 15 };
    public event Action<bool>? Changed;

    public DeskToggle(bool value)
    {
        SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.UserPaint, true);
        on = value;
        knob = value ? 1 : 0;
        Size = new Size(this.Px(42), this.Px(25));
        Cursor = Cursors.Hand;
        AccessibleRole = AccessibleRole.CheckButton;
        anim.Tick += (_, _) =>
        {
            float target = on ? 1 : 0;
            knob += (target - knob) * 0.35f;
            if (Math.Abs(target - knob) < 0.02f) { knob = target; anim.Stop(); }
            Invalidate();
        };
    }

    [System.ComponentModel.DesignerSerializationVisibility(System.ComponentModel.DesignerSerializationVisibility.Hidden)]
    public bool Value
    {
        get => on;
        set { if (on == value) return; on = value; if (IsHandleCreated) anim.Start(); else knob = on ? 1 : 0; }
    }

    /// 拨一下（点、测试）
    public void Flip()
    {
        Value = !on;
        Changed?.Invoke(on);
    }

    protected override void OnClick(EventArgs e) { base.OnClick(e); Flip(); }

    protected override void OnPaint(PaintEventArgs e)
    {
        var g = e.Graphics;
        DeskUi.Smooth(g);
        g.Clear(Parent?.BackColor ?? DeskUi.Card);
        var r = new RectangleF(0.5f, 0.5f, Width - 1.5f, Height - 1.5f);
        Color off = DeskUi.ToggleOff, green = DeskUi.Green;
        Color c = Color.FromArgb((int)(off.R + (green.R - off.R) * knob), (int)(off.G + (green.G - off.G) * knob), (int)(off.B + (green.B - off.B) * knob));
        using (var path = DeskUi.Round(r, r.Height / 2))
        using (var b = new SolidBrush(c))
            g.FillPath(b, path);
        float d = r.Height - this.Px(4);
        float x = r.X + this.Px(2) + (r.Width - d - this.Px(4)) * knob;
        using (var shadow = new SolidBrush(Color.FromArgb(40, 0, 0, 0)))
            g.FillEllipse(shadow, x, r.Y + this.Px(2) + 1, d, d);
        g.FillEllipse(Brushes.White, x, r.Y + this.Px(2), d, d);
    }

    protected override void Dispose(bool disposing) { if (disposing) anim.Dispose(); base.Dispose(disposing); }
}

/// 没有边框的输入框（放在行的右边）
internal sealed class DeskField : TextBox
{
    public DeskField(string placeholder, bool secret)
    {
        BorderStyle = BorderStyle.None;
        Font = DeskUi.Body();
        PlaceholderText = placeholder;
        UseSystemPasswordChar = secret;
        TextAlign = HorizontalAlignment.Right;
        BackColor = DeskUi.Card;
        ForeColor = DeskUi.Text;
    }
}

/// 一段灰字（分组上面的标题、下面的说明），宽度跟着页面
internal sealed class DeskCaption : Label, IDeskFit
{
    public readonly bool Header;

    public DeskCaption(string text, bool header)
    {
        Header = header;
        Text = text;
        AutoSize = false;
        UseMnemonic = false;
        ForeColor = header ? DeskUi.Text : DeskUi.Secondary;
        Font = header ? DeskUi.Bold(9f) : DeskUi.Small();
        BackColor = DeskUi.Page;
        Padding = new Padding(this.Px(12), header ? this.Px(16) : this.Px(6), this.Px(12), header ? this.Px(6) : this.Px(2));
    }

    public void FitWidth(int width)
    {
        Width = width;
        var sz = TextRenderer.MeasureText(Text, Font, new Size(width - Padding.Horizontal, 0), TextFormatFlags.WordBreak | TextFormatFlags.NoPrefix);
        Height = Text.Length == 0 ? 0 : sz.Height + Padding.Vertical;
    }

    protected override void OnTextChanged(EventArgs e)
    {
        base.OnTextChanged(e);
        if (Width > 0) { FitWidth(Width); Parent?.PerformLayout(); }
    }
}

/// 开始使用的一步：左边圆圈（数字或绿勾），标题、灰字说明，右边按钮或「好了」
internal sealed class DeskStepRow : DeskRow
{
    public readonly int Number;
    public readonly bool Done;
    private readonly Font bold = DeskUi.Bold(9.75f), small = DeskUi.Small(), num = DeskUi.Bold(9.5f);

    public DeskStepRow(int number, bool done, string title, string detail, RoundButton? button) : base(title)
    {
        Number = number;
        Done = done;
        Detail = detail;
        if (done) Value = L.T("好了");
        else if (button != null) With(button);
    }

    private int TextLeft => Pad + this.Px(38);

    public override void FitWidth(int width)
    {
        using var g = CreateGraphics();
        int right = Accessory != null ? Accessory.Width + this.Px(14) : this.Px(70);
        var sz = TextRenderer.MeasureText(g, Detail, small, new Size(Math.Max(40, width - TextLeft - Pad - right), 0), TextFormatFlags.WordBreak | TextFormatFlags.NoPrefix);
        int h = this.Px(40) + sz.Height;
        if (Height != h) Height = h;
        if (Accessory != null) Accessory.Location = new Point(width - Pad - Accessory.Width, this.Px(12));
        Invalidate();
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        var g = e.Graphics;
        DeskUi.Smooth(g);
        g.Clear(BackColor);
        if (TopLine)
        {
            using var pen = new Pen(DeskUi.Separator);
            g.DrawLine(pen, TextLeft, 0, Width, 0);
        }
        int d = this.Px(26);
        var circle = new Rectangle(Pad, this.Px(12), d, d);
        using (var b = new SolidBrush(Done ? DeskUi.Green : DeskUi.AccentSoft)) g.FillEllipse(b, circle);
        if (Done)
        {
            using var white = new Pen(Color.White, this.Px(2.2f)) { StartCap = LineCap.Round, EndCap = LineCap.Round };
            g.DrawLines(white, new[] { new PointF(circle.X + d * 0.28f, circle.Y + d * 0.52f), new PointF(circle.X + d * 0.44f, circle.Y + d * 0.68f), new PointF(circle.X + d * 0.73f, circle.Y + d * 0.35f) });
        }
        else TextRenderer.DrawText(g, Number.ToString(), num, circle, DeskUi.Accent, TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter);
        int right = Accessory != null ? Accessory.Width + this.Px(14) : this.Px(70);
        TextRenderer.DrawText(g, Title, bold, new Rectangle(TextLeft, this.Px(12), Width - TextLeft - Pad - right, this.Px(22)), DeskUi.Text,
                              TextFormatFlags.NoPrefix | TextFormatFlags.EndEllipsis | TextFormatFlags.SingleLine);
        TextRenderer.DrawText(g, Detail, small, new Rectangle(TextLeft, this.Px(35), Width - TextLeft - Pad - right, Height - this.Px(37)), DeskUi.Secondary,
                              TextFormatFlags.WordBreak | TextFormatFlags.NoPrefix);
        if (Done && Value != null)
            TextRenderer.DrawText(g, Value, small, new Rectangle(Width - Pad - this.Px(70), this.Px(12), this.Px(70), this.Px(22)), DeskUi.Secondary,
                                  TextFormatFlags.Right | TextFormatFlags.NoPrefix | TextFormatFlags.SingleLine);
    }

    protected override void Dispose(bool disposing) { if (disposing) { bold.Dispose(); num.Dispose(); small.Dispose(); } base.Dispose(disposing); }
}

/// 一种 AI 一行：名字、右边能拷贝的那段（等宽字，最多三行）和「拷贝」，下面一行灰字说在哪贴
internal sealed class DeskCopyRow : DeskRow
{
    public readonly string Copy;
    public readonly bool Secret;
    private readonly RoundButton button;
    private readonly Font mono = DeskUi.Mono(), small = DeskUi.Small(), body = DeskUi.Body();
    private const TextFormatFlags Wrap = TextFormatFlags.WordBreak | TextFormatFlags.TextBoxControl | TextFormatFlags.NoPrefix | TextFormatFlags.Right | TextFormatFlags.EndEllipsis;

    public DeskCopyRow(string title, string copy, string? note, bool secret = false) : base(title)
    {
        Copy = copy;
        Secret = secret;
        Detail = note;
        button = DeskUi.MakeButton(L.T("拷贝"), false, DoCopy);
        DeskUi.FitButton(button);
        With(button);
    }

    private string Shown => Secret ? (Copy.Length > 6 ? Copy[..6] : Copy) + "••••" : Copy;

    private void DoCopy()
    {
        try { Clipboard.SetText(Copy); } catch (Exception e) { Log.Write($"拷贝失败：{e.GetType().Name}"); return; }
        var was = button.Text;
        button.Text = L.T("已拷贝");
        var t = new System.Windows.Forms.Timer { Interval = 1500 };
        t.Tick += (_, _) => { t.Dispose(); if (!button.IsDisposed) button.Text = was; };
        t.Start();
    }

    private int TitleW
    {
        get
        {
            using var g = CreateGraphics();
            return Math.Min(TextRenderer.MeasureText(g, Title, body, Size.Empty, TextFormatFlags.NoPrefix | TextFormatFlags.SingleLine).Width, Width * 2 / 5);
        }
    }

    private Rectangle CopyRect(int width, int height)
    {
        int left = Pad + TitleW + this.Px(16), right = width - Pad - button.Width - this.Px(10);
        return new Rectangle(left, this.Px(10), Math.Max(40, right - left), height);
    }

    public override void FitWidth(int width)
    {
        using var g = CreateGraphics();
        var cr = CopyRect(width, 0);
        int lineH = TextRenderer.MeasureText(g, "Ag", mono).Height;
        int copyH = Math.Min(lineH * 3, TextRenderer.MeasureText(g, Shown, mono, new Size(cr.Width, 0), Wrap).Height);
        int top = Math.Max(this.Px(32), copyH + this.Px(16));
        int noteH = Detail == null ? 0 : TextRenderer.MeasureText(g, Detail, small, new Size(width - Pad * 2, 0), TextFormatFlags.WordBreak | TextFormatFlags.NoPrefix).Height + this.Px(8);
        int h = Math.Max(this.Px(42), top + noteH + this.Px(4));
        if (Height != h) Height = h;
        button.Location = new Point(width - Pad - button.Width, Math.Max(this.Px(7), (top - button.Height) / 2 + this.Px(2)));
        Invalidate();
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        var g = e.Graphics;
        DeskUi.Smooth(g);
        g.Clear(BackColor);
        if (TopLine)
        {
            using var pen = new Pen(DeskUi.Separator);
            g.DrawLine(pen, Pad, 0, Width, 0);
        }
        int lineH = TextRenderer.MeasureText(g, "Ag", mono).Height;
        var cr = CopyRect(Width, 0);
        int copyH = Math.Min(lineH * 3, TextRenderer.MeasureText(g, Shown, mono, new Size(cr.Width, 0), Wrap).Height);
        int top = Math.Max(this.Px(32), copyH + this.Px(16));
        TextRenderer.DrawText(g, Title, body, new Rectangle(Pad, 0, TitleW + 2, Math.Min(top, this.Px(40))), DeskUi.Text,
                              TextFormatFlags.VerticalCenter | TextFormatFlags.NoPrefix | TextFormatFlags.EndEllipsis | TextFormatFlags.SingleLine);
        cr.Height = copyH;
        cr.Y = (top - copyH) / 2 + this.Px(2);
        TextRenderer.DrawText(g, Shown, mono, cr, DeskUi.Secondary, Wrap);
        if (Detail != null)
            TextRenderer.DrawText(g, Detail, small, new Rectangle(Pad, top + this.Px(2), Width - Pad * 2, Height - top), DeskUi.Secondary,
                                  TextFormatFlags.WordBreak | TextFormatFlags.NoPrefix);
    }

    protected override void Dispose(bool disposing) { if (disposing) { mono.Dispose(); small.Dispose(); body.Dispose(); } base.Dispose(disposing); }
}

/// 一行里放几个按钮：左边一个蓝字链接（可以没有），右边从右往左排按钮
internal sealed class DeskButtonsRow : DeskRow
{
    private readonly RoundButton[] buttons;
    private readonly LinkLabel? link;

    public DeskButtonsRow(string? linkText, Action? onLink, params RoundButton[] buttons) : base("")
    {
        this.buttons = buttons;
        foreach (var b in buttons) { DeskUi.FitButton(b); Controls.Add(b); }
        if (linkText != null)
        {
            link = new LinkLabel
            {
                Text = linkText, AutoSize = true, Font = DeskUi.Body(), LinkColor = DeskUi.Accent, ActiveLinkColor = DeskUi.Accent,
                LinkBehavior = LinkBehavior.HoverUnderline, BackColor = DeskUi.Card, UseMnemonic = false,
            };
            link.LinkClicked += (_, _) => onLink?.Invoke();
            Controls.Add(link);
        }
    }

    public override void FitWidth(int width)
    {
        int h = this.Px(44);
        if (Height != h) Height = h;
        int x = width - Pad;
        foreach (var b in buttons)
        {
            x -= b.Width;
            b.Location = new Point(x, (h - b.Height) / 2);
            x -= this.Px(8);
        }
        if (link != null) link.Location = new Point(Pad - this.Px(2), (h - link.PreferredHeight) / 2);
        Invalidate();
    }
}

/// 一块白底里放别人排好的东西（声音页里的语音模型那一块）：高度跟着里面的东西变，字按宽度换行，颜色跟着浅色 / 深色
internal sealed class DeskHostRow : DeskRow
{
    private Control? content;

    public DeskHostRow() : base("") { ForeColor = DeskUi.Text; }

    public void SetContent(Control c)
    {
        content = c;
        if (c.Parent != this) Controls.Add(c);
        Style(c);
        c.SizeChanged += (_, _) => FitWidth(Width);
        FitWidth(Width);
    }

    private void Style(Control c)
    {
        foreach (Control x in c.Controls)
        {
            x.Font = DeskUi.Body();
            if (x is Button b)
            {
                b.FlatStyle = FlatStyle.Flat;
                b.FlatAppearance.BorderSize = 0;
                b.BackColor = DeskUi.Button;
                b.ForeColor = DeskUi.Text;
                b.Padding = new Padding(this.Px(6), this.Px(2), this.Px(6), this.Px(2));
            }
            else if (x is Label l && l.ForeColor == SystemColors.GrayText) { l.ForeColor = DeskUi.Secondary; l.Font = DeskUi.Small(); }
            else x.ForeColor = DeskUi.Text;
            Style(x);
        }
    }

    public override void FitWidth(int width)
    {
        if (content == null) return;
        int inner = Math.Max(this.Px(120), width - Pad * 2);
        foreach (Control x in content.Controls) if (x is Label l) l.MaximumSize = new Size(inner, 0);
        content.Location = new Point(Pad, this.Px(12));
        int h = content.PreferredSize.Height + this.Px(20);
        if (Height != h) Height = h;
    }

    protected override void OnPaint(PaintEventArgs e) => e.Graphics.Clear(BackColor);
}

/// 手机上也能用：二维码 + 名字 + 一句话 + 「在 App Store 打开」
internal sealed class DeskPhoneRow : DeskRow
{
    private readonly PictureBox qr = new() { SizeMode = PictureBoxSizeMode.Zoom };
    private readonly RoundButton store;
    private readonly Font bold = DeskUi.Bold(10.5f), small = DeskUi.Body();

    public DeskPhoneRow() : base(L.T("Typefly AI 输入法"))
    {
        qr.Image = QrCode.Encode(PhoneApp.Url).ToBitmap(6);
        qr.AccessibleName = L.T("App Store 二维码");
        qr.BackColor = Color.White;
        Detail = L.T("在 iPhone 上用母语打字，发出去就是对方的语言。用 iPhone 相机扫一下。");
        store = DeskUi.MakeButton(L.T("在 App Store 打开"), false, PhoneApp.Open);
        DeskUi.FitButton(store);
        Controls.Add(qr);
        Controls.Add(store);
    }

    private int Side => this.Px(96);
    private int TextLeft => Pad + Side + this.Px(16);

    public override void FitWidth(int width)
    {
        using var g = CreateGraphics();
        int tw = width - TextLeft - Pad;
        int dh = TextRenderer.MeasureText(g, Detail, small, new Size(tw, 0), TextFormatFlags.WordBreak | TextFormatFlags.NoPrefix).Height;
        int textBottom = this.Px(16) + this.Px(26) + dh + this.Px(10);
        store.Location = new Point(TextLeft, textBottom);
        int h = Math.Max(Side + this.Px(28), store.Bottom + this.Px(14));
        if (Height != h) Height = h;
        qr.Bounds = new Rectangle(Pad, (h - Side) / 2, Side, Side);
        Invalidate();
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        var g = e.Graphics;
        g.Clear(BackColor);
        int tw = Width - TextLeft - Pad;
        TextRenderer.DrawText(g, Title, bold, new Rectangle(TextLeft, this.Px(14), tw, this.Px(26)), DeskUi.Text, TextFormatFlags.NoPrefix | TextFormatFlags.SingleLine);
        TextRenderer.DrawText(g, Detail, small, new Rectangle(TextLeft, this.Px(42), tw, Height), DeskUi.Secondary, TextFormatFlags.WordBreak | TextFormatFlags.NoPrefix);
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing) { qr.Image?.Dispose(); bold.Dispose(); small.Dispose(); }
        base.Dispose(disposing);
    }
}

/// 竖着排的一列（会滚动）：每样东西占满宽度，左右留边
internal sealed class DeskStack : Panel
{
    private readonly List<Control> items = new();
    private readonly HashSet<Control> hooked = new();
    private bool laying;

    public DeskStack()
    {
        AutoScroll = true;
        BackColor = DeskUi.Page;
        SetStyle(ControlStyles.OptimizedDoubleBuffer | ControlStyles.AllPaintingInWmPaint, true);
    }

    public IReadOnlyList<Control> Items => items;

    public T Add<T>(T c) where T : Control
    {
        items.Add(c);
        Controls.Add(c);
        if (hooked.Add(c))   // 反复用的那几块（说明文字）只挂一次
        {
            c.SizeChanged += (_, _) => { if (!laying) PerformLayout(); };
            c.Disposed += (_, _) => hooked.Remove(c);
        }
        return c;
    }

    public void Clear(ICollection<Control>? keep = null)
    {
        foreach (var c in items)
        {
            Controls.Remove(c);
            if (keep == null || !keep.Contains(c)) c.Dispose();
        }
        items.Clear();
        AutoScrollPosition = Point.Empty;
    }

    public int ContentHeight { get; private set; }

    /// 内容要多高（不管现在窗口多宽：按 width 排一遍量出来）
    public int Measure(int width)
    {
        int margin = this.Px(22), w = width - margin * 2, y = this.Px(10);
        foreach (var c in items)
        {
            if (!c.Visible) continue;
            if (c is IDeskFit f) f.FitWidth(w);
            y += c.Height;
        }
        return y + this.Px(20);
    }

    protected override void OnLayout(LayoutEventArgs e)
    {
        if (laying) return;
        laying = true;
        int margin = this.Px(22);
        int w = ClientSize.Width - margin * 2;
        int y = AutoScrollPosition.Y + this.Px(10);
        foreach (var c in items)
        {
            if (!c.Visible) continue;
            c.Width = w;
            if (c is IDeskFit f) f.FitWidth(w);
            c.Location = new Point(margin, y);
            y += c.Height;
        }
        ContentHeight = y - AutoScrollPosition.Y + this.Px(20);
        AutoScrollMinSize = new Size(0, ContentHeight);
        laying = false;
        base.OnLayout(e);
    }
}

/// 左边一栏：图标 + 名字，选中的一行蓝底白字；「开始使用」后面可以带一个数字（还剩几步）
internal sealed class DeskNav : Control
{
    private readonly List<(string Id, string Icon, string Text)> items = new();
    private Font font = DeskUi.Body(), icons = DeskUi.Icons(11f), badgeFont = DeskUi.Small();
    private int hover = -1;
    public string Selected { get; private set; } = "";
    public string? BadgeId;
    public int Badge;
    public event Action<string>? Picked;

    public DeskNav()
    {
        SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.UserPaint | ControlStyles.ResizeRedraw | ControlStyles.Selectable, true);
        BackColor = DeskUi.Side;
        Cursor = Cursors.Hand;
        TabStop = true;
        AccessibleRole = AccessibleRole.PageTabList;
    }

    public void SetItems(IEnumerable<(string Id, string Icon, string Text)> list)
    {
        items.Clear();
        items.AddRange(list);
        font.Dispose();
        font = DeskUi.Body();
        Invalidate();
    }

    public IReadOnlyList<(string Id, string Icon, string Text)> Items => items;
    public void Select(string id) { if (Selected == id) return; Selected = id; Invalidate(); }
    private int ItemHeight => this.Px(36);
    private Rectangle ItemRect(int i) => new(this.Px(10), this.Px(10) + i * ItemHeight, Width - this.Px(20), ItemHeight - this.Px(4));
    private int At(Point p) { for (int i = 0; i < items.Count; i++) if (ItemRect(i).Contains(p)) return i; return -1; }

    protected override void OnMouseMove(MouseEventArgs e) { base.OnMouseMove(e); int h = At(e.Location); if (h != hover) { hover = h; Invalidate(); } }
    protected override void OnMouseLeave(EventArgs e) { base.OnMouseLeave(e); hover = -1; Invalidate(); }
    protected override void OnMouseClick(MouseEventArgs e)
    {
        base.OnMouseClick(e);
        int i = At(e.Location);
        if (i >= 0) Go(i);
    }

    private void Go(int i)
    {
        Select(items[i].Id);
        Picked?.Invoke(items[i].Id);
    }

    protected override bool IsInputKey(Keys keyData) => keyData is Keys.Up or Keys.Down || base.IsInputKey(keyData);
    protected override void OnKeyDown(KeyEventArgs e)
    {
        base.OnKeyDown(e);
        int i = items.FindIndex(x => x.Id == Selected);
        if (e.KeyCode == Keys.Down && i < items.Count - 1) Go(i + 1);
        if (e.KeyCode == Keys.Up && i > 0) Go(i - 1);
    }
    protected override void OnGotFocus(EventArgs e) { base.OnGotFocus(e); Invalidate(); }
    protected override void OnLostFocus(EventArgs e) { base.OnLostFocus(e); Invalidate(); }

    protected override void OnPaint(PaintEventArgs e)
    {
        var g = e.Graphics;
        g.Clear(BackColor);
        DeskUi.Smooth(g);
        for (int i = 0; i < items.Count; i++)
        {
            var r = ItemRect(i);
            bool sel = items[i].Id == Selected;
            if (sel || i == hover)
            {
                using var path = DeskUi.Round(r, this.Px(7));
                using var b = new SolidBrush(sel ? DeskUi.Accent : DeskUi.NavHover);
                g.FillPath(b, path);
            }
            var ink = sel ? Color.White : DeskUi.Text;
            TextRenderer.DrawText(g, items[i].Icon, icons, new Rectangle(r.X + this.Px(8), r.Y, this.Px(22), r.Height), sel ? Color.White : DeskUi.Accent,
                                  TextFormatFlags.VerticalCenter | TextFormatFlags.HorizontalCenter | TextFormatFlags.NoPrefix);
            int badgeW = 0;
            if (BadgeId == items[i].Id && Badge > 0)
            {
                var bs = TextRenderer.MeasureText(g, Badge.ToString(), badgeFont);
                badgeW = bs.Width + this.Px(8);
                TextRenderer.DrawText(g, Badge.ToString(), badgeFont, new Rectangle(r.Right - badgeW - this.Px(4), r.Y, badgeW, r.Height), sel ? Color.White : DeskUi.Secondary,
                                      TextFormatFlags.VerticalCenter | TextFormatFlags.HorizontalCenter);
            }
            var tr = new Rectangle(r.X + this.Px(36), r.Y, r.Width - this.Px(42) - badgeW, r.Height);
            TextRenderer.DrawText(g, items[i].Text, font, tr, ink, TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix | TextFormatFlags.SingleLine);
            if (sel && Focused)
            {
                using var pen = new Pen(Color.FromArgb(160, 255, 255, 255)) { DashStyle = DashStyle.Dot };
                g.DrawRectangle(pen, r.X + 2, r.Y + 2, r.Width - 5, r.Height - 5);
            }
        }
    }

    /// 最长的名字要多宽（左栏跟着它变宽）
    public int WantWidth()
    {
        using var g = CreateGraphics();
        int w = 0;
        foreach (var it in items) w = Math.Max(w, TextRenderer.MeasureText(g, it.Text, font, Size.Empty, TextFormatFlags.NoPrefix | TextFormatFlags.SingleLine).Width);
        return w + this.Px(36 + 6 + 20 + 24);
    }

    protected override void Dispose(bool disposing) { if (disposing) { font.Dispose(); icons.Dispose(); badgeFont.Dispose(); } base.Dispose(disposing); }
}
