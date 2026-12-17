using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Drawing.Text;

namespace TypeflyGuide;

/// 小条上的按钮：向导在操作时「暂停」「结束」，暂停了「继续」「结束」
internal enum BarControls { None, Pause, Resume, EndOnly }

/// 收起来的向导：屏幕顶上正中间一个小「刘海」，写着向导在做什么。
/// 点一下（或者按 Ctrl+Alt+G）展开；向导要你看、要你点的时候它自己展开。不进截图、点它不抢焦点。
/// 向导在自己操作（一起做、帮我做）时，它变成一条控制条：「向导正在操作：第 3/25 步…」+「暂停」「结束」+「随时按 Esc 结束」
internal sealed class Notch
{
    private LayeredWindow? win;
    private readonly System.Windows.Forms.Timer timer = new() { Interval = 50 };
    private readonly DateTime born = DateTime.UtcNow;
    private string text = "";
    private bool busy;
    private BarControls controls;
    private Rectangle area;   // 那块屏幕的工作区
    private Point at;         // 小条左上角（屏幕像素）
    private Rectangle toggleHit, endHit;   // 按钮在小条上的位置（小条自己的像素）

    public event Action? Clicked, TogglePressed, EndPressed, Moved;
    public event Action<Point>? MenuWanted;
    public bool Visible => win?.Visible == true;
    /// 贴在屏幕下边（拖到下半屏放开）；X：离工作区左边多远（null：正中间）
    public bool Bottom;
    public int? X;
    /// 要你看一眼：小点变成黄色、一闪一闪
    public bool Alert;
    private Point dragFrom, movedTo;
    private Size lastSize;

    public Notch() => timer.Tick += (_, _) => Draw();

    public void Show(Screen screen, string label, bool working, BarControls buttons = BarControls.None)
    {
        area = screen.WorkingArea;
        text = label;
        busy = working;
        controls = buttons;
        if (win == null)
        {
            win = new LayeredWindow(clickable: true);
            win.ClickedAt += Hit;
            win.Dragging += (from, now) =>
            {
                if (dragFrom == Point.Empty) dragFrom = at;
                movedTo = new Point(dragFrom.X + now.X - from.X, dragFrom.Y + now.Y - from.Y);
                win.Move(movedTo);
            };
            win.Dropped += c =>
            {
                dragFrom = Point.Empty;
                var scr = Screen.FromPoint(c);
                area = scr.WorkingArea;
                Bottom = c.Y > area.Y + area.Height / 2;
                X = Math.Clamp(movedTo.X, area.X, Math.Max(area.X, area.Right - lastSize.Width)) - area.X;
                Draw();
                Moved?.Invoke();
            };
            win.RightClicked += p => MenuWanted?.Invoke(p);
        }
        Draw();
        timer.Enabled = busy || Alert;
    }

    public void Hide()
    {
        timer.Stop();
        win?.Hide();
    }

    /// 按钮在屏幕上的位置（没有按钮、没显示时是 null）：测试用它真的去点
    public Rectangle? ToggleOnScreen => Visible && controls != BarControls.None && !toggleHit.IsEmpty ? Offset(toggleHit) : null;
    public Rectangle? OnScreen => Visible ? new Rectangle(at, lastSize) : null;
    public Rectangle? EndOnScreen => Visible && controls != BarControls.None ? Offset(endHit) : null;
    public BarControls Controls => controls;
    public string Text => text;

    private Rectangle Offset(Rectangle r) => new(at.X + r.X, at.Y + r.Y, r.Width, r.Height);

    private void Hit(Point p)
    {
        Log.Write($"小条：点了 {p.X},{p.Y}（{lastSize.Width}×{lastSize.Height}）");
        if (controls != BarControls.None && toggleHit.Contains(p)) TogglePressed?.Invoke();
        else if (controls != BarControls.None && endHit.Contains(p)) EndPressed?.Invoke();
        else Clicked?.Invoke();
    }

    private void Draw()
    {
        if (win == null) return;
        float s = Native.ScaleAt(new Point(area.X + area.Width / 2, area.Y + 1));
        float spin = (float)((DateTime.UtcNow - born).TotalSeconds / 0.8 * 360 % 360);
        bool blinkOff = Alert && !busy && (DateTime.UtcNow - born).TotalMilliseconds % 1000 < 350;
        using var bmp = Render(text, busy, s, spin, controls, out toggleHit, out endHit, Bottom, Alert && !blinkOff);
        lastSize = bmp.Size;
        int x = X is int ox ? Math.Clamp(area.X + ox, area.X, Math.Max(area.X, area.Right - bmp.Width)) : area.X + (area.Width - bmp.Width) / 2;
        at = new Point(x, Bottom ? area.Bottom - bmp.Height : area.Y);
        win.Show(bmp, at);
    }

    public static Bitmap Render(string text, bool busy, float s, float spin = 0) => Render(text, busy, s, spin, BarControls.None, out _, out _);

    /// 画出来的样子（自测也用）：上边贴着屏幕顶、下面两个角是圆的深色小条；
    /// 左边紫色小点（向导在做的时候转圈），右边一行字；有按钮时再加「暂停 / 继续」「结束」和一句「随时按 Esc 结束」
    public static Bitmap Render(string text, bool busy, float s, float spin, BarControls buttons, out Rectangle toggle, out Rectangle end,
        bool bottom = false, bool alert = false)
    {
        bool endOnly = buttons == BarControls.EndOnly;
        toggle = end = Rectangle.Empty;
        bool bar = buttons != BarControls.None;
        var family = GuidePanel.UiFamily();
        using var font = new Font(family, (bar ? 13.5f : 12.5f) * s, FontStyle.Regular, GraphicsUnit.Pixel);
        using var buttonFont = new Font(family, 13.5f * s, FontStyle.Bold, GraphicsUnit.Pixel);
        using var hintFont = new Font(family, 11.5f * s, FontStyle.Regular, GraphicsUnit.Pixel);
        string toggleText = buttons == BarControls.Resume ? L.T("继续") : L.T("暂停"), endText = L.T("结束"), hint = L.T("随时按 Esc 结束");
        SizeF Measure(string t, Font f)
        {
            using var mb = new Bitmap(1, 1);
            using var mg = Graphics.FromImage(mb);
            return mg.MeasureString(t, f, PointF.Empty, StringFormat.GenericTypographic);
        }
        var ts = Measure(text, font);
        int h = (int)Math.Round((bar ? 44 : 30) * s), icon = (int)Math.Round(14 * s);
        int padL = (int)Math.Round((bar ? 16 : 14) * s), gap = (int)Math.Round(8 * s), padR = (int)Math.Round(18 * s);
        int w = padL + icon + gap + (int)Math.Ceiling(ts.Width) + padR;
        int bh = (int)Math.Round(30 * s), glyph = (int)Math.Round(12 * s), bpad = (int)Math.Round(12 * s);
        int tw = 0, ew = 0, hw = 0;
        if (bar)
        {
            tw = endOnly ? 0 : bpad + glyph + (int)Math.Round(6 * s) + (int)Math.Ceiling(Measure(toggleText, buttonFont).Width) + bpad;
            ew = bpad + glyph + (int)Math.Round(6 * s) + (int)Math.Ceiling(Measure(endText, buttonFont).Width) + bpad;
            hw = (int)Math.Ceiling(Measure(hint, hintFont).Width);
            w += (int)Math.Round(6 * s) + tw + (endOnly ? 0 : (int)Math.Round(8 * s)) + ew + (int)Math.Round(12 * s) + hw;
        }
        var bmp = new Bitmap(w, h, PixelFormat.Format32bppArgb);
        using var g = Graphics.FromImage(bmp);
        g.SmoothingMode = SmoothingMode.AntiAlias;
        g.TextRenderingHint = TextRenderingHint.AntiAliasGridFit;
        float r = Math.Min(h / 2f, 22 * s);
        using (var path = new GraphicsPath())
        {
            if (bottom)
            {
                // 贴在屏幕下边：下边是直的，上面两个角圆
                path.AddArc(0, 0, 2 * r, 2 * r, 180, 90);
                path.AddArc(w - 2 * r, 0, 2 * r, 2 * r, 270, 90);
                path.AddLine(w, h, 0, h);
            }
            else
            {
                path.AddLine(0, 0, w, 0);
                path.AddArc(w - 2 * r, h - 2 * r, 2 * r, 2 * r, 0, 90);
                path.AddArc(0, h - 2 * r, 2 * r, 2 * r, 90, 90);
            }
            path.CloseFigure();
            using var fill = new SolidBrush(Color.FromArgb(250, GuideTheme.Back));
            g.FillPath(fill, path);
            using var edge = new Pen(Color.FromArgb(GuideTheme.Dark ? 255 : 200, GuideTheme.Border), Math.Max(1f, s));
            g.DrawPath(edge, path);
        }
        var c = new PointF(padL + icon / 2f, h / 2f);
        if (busy)
        {
            float rr = icon / 2f - 1.2f * s, pw = Math.Max(1.6f, 2.2f * s);
            using var pen = new Pen(GuideTheme.Accent, pw) { StartCap = LineCap.Round, EndCap = LineCap.Round };
            g.DrawArc(pen, c.X - rr, c.Y - rr, 2 * rr, 2 * rr, spin, 270);
        }
        else
        {
            float rr = icon * 0.32f;
            var dotColor = buttons == BarControls.Resume || alert ? GuideTheme.Warn : GuideTheme.Accent;   // 暂停、要你看时是黄点
            using var glow = new SolidBrush(Color.FromArgb(70, dotColor));
            g.FillEllipse(glow, c.X - rr * 1.6f, c.Y - rr * 1.6f, rr * 3.2f, rr * 3.2f);
            using var dot = new SolidBrush(dotColor);
            g.FillEllipse(dot, c.X - rr, c.Y - rr, 2 * rr, 2 * rr);
        }
        using var ink = new SolidBrush(GuideTheme.Fore);
        float x = padL + icon + gap;
        g.DrawString(text, font, ink, new PointF(x, (h - ts.Height) / 2f), StringFormat.GenericTypographic);
        if (!bar) return bmp;
        x += (int)Math.Ceiling(ts.Width) + (int)Math.Round(6 * s) + gap;
        int by = (h - bh) / 2;
        toggle = endOnly ? Rectangle.Empty : new Rectangle((int)x, by, tw, bh);
        end = new Rectangle(endOnly ? (int)x : toggle.Right + (int)Math.Round(8 * s), by, ew, bh);
        if (endOnly) { }
        else if (buttons == BarControls.Resume)
            DrawButton(g, toggle, toggleText, buttonFont, GuideTheme.Accent, GuideTheme.Accent, Color.White, Glyphs.Play, glyph, bpad, s);
        else
            DrawButton(g, toggle, toggleText, buttonFont, GuideTheme.Secondary, GuideTheme.Secondary, GuideTheme.Fore, Glyphs.Pause, glyph, bpad, s);
        DrawButton(g, end, endText, buttonFont, GuideTheme.DangerTint, GuideTheme.DangerTint, GuideTheme.Danger, Glyphs.Stop, glyph, bpad, s);
        using var dim = new SolidBrush(GuideTheme.Dim);
        var hs = Measure(hint, hintFont);
        g.DrawString(hint, hintFont, dim, new PointF(end.Right + (int)Math.Round(12 * s), (h - hs.Height) / 2f), StringFormat.GenericTypographic);
        return bmp;
    }

    private static void DrawButton(Graphics g, Rectangle box, string label, Font font, Color fill, Color edge, Color ink, Glyphs glyph, int size, int pad, float s)
    {
        float rad = 8 * s;
        using (var path = Art.RoundRect(box, rad))
        {
            using var b = new SolidBrush(fill);
            g.FillPath(b, path);
            using var p = new Pen(edge, Math.Max(1f, s));
            g.DrawPath(p, path);
        }
        var gr = new RectangleF(box.X + pad, box.Y + (box.Height - size) / 2f, size, size);
        GlyphArt.Draw(g, glyph, gr, ink);
        using var brush = new SolidBrush(ink);
        using var mb = new Bitmap(1, 1);
        using var mg = Graphics.FromImage(mb);
        var ls = mg.MeasureString(label, font, PointF.Empty, StringFormat.GenericTypographic);
        g.DrawString(label, font, brush, new PointF(gr.Right + 6 * s, box.Y + (box.Height - ls.Height) / 2f), StringFormat.GenericTypographic);
    }
}

internal enum Glyphs { Pause, Play, Stop }

/// 暂停、继续、结束的小图标：自己画（字体里不一定有 ⏸ ▶ ■，画出来哪台电脑都一样）
internal static class GlyphArt
{
    public static void Draw(Graphics g, Glyphs kind, RectangleF r, Color color)
    {
        var old = g.SmoothingMode;
        g.SmoothingMode = SmoothingMode.AntiAlias;
        using var b = new SolidBrush(color);
        switch (kind)
        {
            case Glyphs.Pause:
                float bw = r.Width * 0.3f;
                g.FillRectangle(b, r.X + r.Width * 0.12f, r.Y + r.Height * 0.08f, bw, r.Height * 0.84f);
                g.FillRectangle(b, r.Right - r.Width * 0.12f - bw, r.Y + r.Height * 0.08f, bw, r.Height * 0.84f);
                break;
            case Glyphs.Play:
                g.FillPolygon(b, new[] { new PointF(r.X + r.Width * 0.15f, r.Y + r.Height * 0.05f), new PointF(r.Right - r.Width * 0.05f, r.Y + r.Height / 2f),
                                         new PointF(r.X + r.Width * 0.15f, r.Bottom - r.Height * 0.05f) });
                break;
            case Glyphs.Stop:
                float m = r.Width * 0.1f;
                using (var path = Art.RoundRect(new RectangleF(r.X + m, r.Y + m, r.Width - 2 * m, r.Height - 2 * m), r.Width * 0.15f))
                    g.FillPath(b, path);
                break;
        }
        g.SmoothingMode = old;
    }

    /// 按钮上用的小图（WinForms 按钮：图在字前面）
    public static Bitmap Image(Glyphs kind, int size, Color color)
    {
        var bmp = new Bitmap(size, size, PixelFormat.Format32bppArgb);
        using var g = Graphics.FromImage(bmp);
        Draw(g, kind, new RectangleF(0, 0, size, size), color);
        return bmp;
    }
}
