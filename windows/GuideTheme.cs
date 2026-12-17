using System.Drawing.Drawing2D;
using Microsoft.Win32;

namespace TypeflyGuide;

/// 面板、小条、小卡片的颜色：跟着 Windows 的浅色 / 深色走（「设置 › 个性化 › 颜色 › 应用模式」）。
/// 简单的样子：白（或深灰）底、一种强调色（系统蓝），按钮是圆角的，没有紫色、没有大红块
internal static class GuideTheme
{
    public static readonly bool Dark = ReadDark();

    public static readonly Color Back = Dark ? Color.FromArgb(38, 38, 41) : Color.FromArgb(251, 251, 253);
    public static readonly Color Fore = Dark ? Color.FromArgb(245, 245, 247) : Color.FromArgb(29, 29, 31);
    public static readonly Color Dim = Dark ? Color.FromArgb(152, 152, 159) : Color.FromArgb(110, 110, 117);
    /// 输入框、分段按钮的底
    public static readonly Color Field = Dark ? Color.FromArgb(56, 56, 60) : Color.FromArgb(238, 238, 242);
    /// 次要按钮（「改一下」「暂停」）
    public static readonly Color Secondary = Dark ? Color.FromArgb(62, 62, 66) : Color.FromArgb(232, 232, 237);
    /// 分段按钮里选中的那一块
    public static readonly Color Raised = Dark ? Color.FromArgb(96, 96, 102) : Color.White;
    public static readonly Color Border = Dark ? Color.FromArgb(74, 74, 80) : Color.FromArgb(214, 214, 220);
    public static readonly Color Accent = Dark ? Color.FromArgb(10, 132, 255) : Color.FromArgb(0, 113, 227);
    public static readonly Color AccentTint = Dark ? Color.FromArgb(24, 52, 84) : Color.FromArgb(228, 239, 253);
    public static readonly Color Danger = Dark ? Color.FromArgb(255, 105, 97) : Color.FromArgb(215, 44, 36);
    public static readonly Color DangerTint = Dark ? Color.FromArgb(78, 40, 40) : Color.FromArgb(253, 233, 232);
    public static readonly Color Warn = Color.FromArgb(255, 176, 32);

    private static bool ReadDark()
    {
        try
        {
            using var k = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize");
            return k?.GetValue("AppsUseLightTheme") is int v && v == 0;
        }
        catch { return false; }
    }

    public static GraphicsPath Round(RectangleF r, float rad)
    {
        var p = new GraphicsPath();
        float d = Math.Max(0.5f, Math.Min(2 * rad, Math.Min(r.Width, r.Height)));
        p.AddArc(r.X, r.Y, d, d, 180, 90);
        p.AddArc(r.Right - d, r.Y, d, d, 270, 90);
        p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
        p.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
        p.CloseFigure();
        return p;
    }

    /// 在 g 上画一块圆角底（输入框、分段按钮的槽）
    public static void FillRound(Graphics g, Rectangle r, float rad, Color fill, Color? edge = null)
    {
        if (r.Width <= 0 || r.Height <= 0) return;
        var old = g.SmoothingMode;
        g.SmoothingMode = SmoothingMode.AntiAlias;
        using var path = Round(new RectangleF(r.X, r.Y, r.Width - 1, r.Height - 1), rad);
        using var b = new SolidBrush(fill);
        g.FillPath(b, path);
        if (edge is { } e)
        {
            using var pen = new Pen(e, 1f);
            g.DrawPath(pen, path);
        }
        g.SmoothingMode = old;
    }
}

/// 圆角按钮：自己画（WinForms 的扁平按钮是方的）。
/// BackColor 和底色一样时不画底（只有字，像链接）；鼠标移上去、按下去时底色深一点
internal class RoundButton : Button
{
    private bool hover, pressed;
    /// 圆角半径（像素）；-1：按高度自动
    public float Radius = -1;
    /// 细边（分段按钮里选中的那块）；Empty：没有
    public Color Edge = Color.Empty;
    /// 按钮放在别的底上（输入框里的麦克风、分段按钮的槽里）：四个角外面用这个颜色，不露出白边
    public Color? Under;

    public RoundButton()
    {
        SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
        FlatStyle = FlatStyle.Flat;
        FlatAppearance.BorderSize = 0;
        UseVisualStyleBackColor = false;
        Cursor = Cursors.Hand;
        TabStop = false;
    }

    protected override void OnMouseEnter(EventArgs e) { hover = true; Invalidate(); base.OnMouseEnter(e); }
    protected override void OnMouseLeave(EventArgs e) { hover = pressed = false; Invalidate(); base.OnMouseLeave(e); }
    protected override void OnMouseDown(MouseEventArgs e) { if (e.Button == MouseButtons.Left) { pressed = true; Invalidate(); } base.OnMouseDown(e); }
    protected override void OnMouseUp(MouseEventArgs e) { pressed = false; Invalidate(); base.OnMouseUp(e); }

    protected override void OnPaint(PaintEventArgs e)
    {
        var g = e.Graphics;
        var under = Under ?? Parent?.BackColor ?? GuideTheme.Back;
        g.Clear(under);
        g.SmoothingMode = SmoothingMode.AntiAlias;
        var fill = BackColor;
        bool plain = fill.ToArgb() == under.ToArgb();
        if (hover || pressed)
        {
            int a = pressed ? 34 : 18;
            var over = GuideTheme.Dark || fill.GetBrightness() < 0.45f ? Color.FromArgb(a + 6, 255, 255, 255) : Color.FromArgb(a, 0, 0, 0);
            fill = Blend(fill, over);
            plain = false;
        }
        float rad = Radius >= 0 ? Radius : Math.Min(Height / 2f, Height * 0.3f);
        var r = new RectangleF(0.5f, 0.5f, Width - 1.5f, Height - 1.5f);
        if (!plain)
        {
            using var path = GuideTheme.Round(r, rad);
            using var b = new SolidBrush(fill);
            g.FillPath(b, path);
            if (!Edge.IsEmpty)
            {
                using var pen = new Pen(Edge, 1f);
                g.DrawPath(pen, path);
            }
        }
        var ink = Enabled ? ForeColor : Color.FromArgb(120, ForeColor);
        var flags = TextFormatFlags.NoPrefix | TextFormatFlags.SingleLine | TextFormatFlags.VerticalCenter | (AutoEllipsis ? TextFormatFlags.EndEllipsis : 0);
        // 量字宽时不带省略号（带了会量成被截短的宽度）
        var ts = TextRenderer.MeasureText(g, Text, Font, Size.Empty, TextFormatFlags.NoPrefix | TextFormatFlags.SingleLine);
        int gap = Image != null && Text.Length > 0 ? (int)Math.Round(Font.Size * 0.4f) : 0;
        int iw = Image?.Width ?? 0;
        int total = Math.Min(Width - 4, iw + gap + ts.Width);
        bool left = TextAlign is ContentAlignment.MiddleLeft or ContentAlignment.TopLeft or ContentAlignment.BottomLeft;
        int x = left ? Padding.Left + 2 : (Width - total) / 2;
        if (Image is { } img)
        {
            g.DrawImage(img, x, (Height - img.Height) / 2, img.Width, img.Height);
            x += iw + gap;
        }
        TextRenderer.DrawText(g, Text, Font, new Rectangle(x, 0, Math.Max(1, Width - x - (left ? 2 : 0)), Height), ink, flags | TextFormatFlags.Left);
    }

    private static Color Blend(Color a, Color over)
    {
        float t = over.A / 255f;
        return Color.FromArgb(a.A, (int)(a.R + (over.R - a.R) * t), (int)(a.G + (over.G - a.G) * t), (int)(a.B + (over.B - a.B) * t));
    }
}
