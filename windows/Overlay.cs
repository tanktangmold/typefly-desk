using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Drawing.Text;
using System.Globalization;

namespace TypeflyGuide;

internal static class GuideColors
{
    public static readonly Color Purple = Color.FromArgb(107, 79, 242);
    public static readonly Color Green = Color.FromArgb(52, 199, 89);
}

/// 透明、点不穿、总在最前、不抢焦点、不进截图的窗口：画好的图用 UpdateLayeredWindow 贴上去（每个像素有自己的透明度）
internal sealed class LayeredWindow : NativeWindow, IDisposable
{
    public bool Visible { get; private set; }
    private int frames;
    private readonly bool clickable;

    /// clickable：能点（小刘海）；不能点的（圈、小圆点）鼠标直接穿过去
    public event Action? Clicked;
    /// 点在哪里（这个窗口自己的像素）：小条上有按钮时用
    public event Action<Point>? ClickedAt;
    /// 按住拖：从哪里（屏幕）拖到哪里；放开；右键（屏幕上的位置）
    public event Action<Point, Point>? Dragging;
    public event Action<Point>? Dropped, RightClicked;
    private bool down, dragging;
    private Point downAt;

    public LayeredWindow(bool clickable = false)
    {
        this.clickable = clickable;
        CreateHandle(new CreateParams
        {
            Caption = "Typefly Guide",
            Style = Native.WS_POPUP,
            ExStyle = Native.WS_EX_LAYERED | (clickable ? 0 : Native.WS_EX_TRANSPARENT) | Native.WS_EX_TOPMOST | Native.WS_EX_TOOLWINDOW |
                      Native.WS_EX_NOACTIVATE,
            Width = 1,
            Height = 1,
        });
        // 向导自己画的东西不进截图：AI 看到的是屏幕本来的样子
        if (!Native.SetWindowDisplayAffinity(Handle, Native.WDA_EXCLUDEFROMCAPTURE)) Log.Write("设置不进截图失败（Windows 10 2004 以前的版本不支持）");
    }

    public void Show(Bitmap bmp, Point location, byte alpha = 255)
    {
        var screenDc = Native.GetDC(IntPtr.Zero);
        var memDc = Native.CreateCompatibleDC(screenDc);
        var hbmp = bmp.GetHbitmap(Color.FromArgb(0));
        var old = Native.SelectObject(memDc, hbmp);
        try
        {
            var size = new Native.SIZE { cx = bmp.Width, cy = bmp.Height };
            var src = new Native.POINT();
            var dst = new Native.POINT { X = location.X, Y = location.Y };
            var blend = new Native.BLENDFUNCTION { BlendOp = 0, BlendFlags = 0, SourceConstantAlpha = alpha, AlphaFormat = 1 };
            Native.UpdateLayeredWindow(Handle, screenDc, ref dst, ref size, memDc, ref src, 0, ref blend, 2);
        }
        finally
        {
            Native.SelectObject(memDc, old);
            Native.DeleteObject(hbmp);
            Native.DeleteDC(memDc);
            Native.ReleaseDC(IntPtr.Zero, screenDc);
        }
        if (!Visible)
        {
            Native.ShowWindow(Handle, Native.SW_SHOWNOACTIVATE);
            Visible = true;
        }
        KeepOnTop();
    }

    public void Move(Point location)
    {
        Native.SetWindowPos(Handle, Native.HWND_TOPMOST, location.X, location.Y, 0, 0, Native.SWP_NOSIZE | Native.SWP_NOACTIVATE);
    }

    /// 别的「总在最前」的窗口出来以后会盖住我们：隔一会儿再往最前放一次
    private void KeepOnTop()
    {
        if (frames++ % 15 == 0)
            Native.SetWindowPos(Handle, Native.HWND_TOPMOST, 0, 0, 0, 0, Native.SWP_NOMOVE | Native.SWP_NOSIZE | Native.SWP_NOACTIVATE);
    }

    public void Hide()
    {
        if (!Visible) return;
        Native.ShowWindow(Handle, Native.SW_HIDE);
        Visible = false;
    }

    protected override void WndProc(ref Message m)
    {
        if (clickable)
        {
            switch (m.Msg)
            {
                case Native.WM_MOUSEACTIVATE:      // 点它不抢焦点
                    m.Result = (IntPtr)Native.MA_NOACTIVATE;
                    return;
                case 0x0020:                       // WM_SETCURSOR：小手
                    Cursor.Current = Cursors.Hand;
                    m.Result = (IntPtr)1;
                    return;
                case Native.WM_LBUTTONDOWN:
                    if (Log.IsTestCopy) Log.Write("小条：按下");
                    down = true;
                    dragging = false;
                    downAt = Cursor.Position;
                    Native.SetCapture(Handle);
                    return;
                case Native.WM_MOUSEMOVE:
                    if (!down) break;
                    var now = Cursor.Position;
                    if (!dragging && Math.Abs(now.X - downAt.X) + Math.Abs(now.Y - downAt.Y) > 6) dragging = true;
                    if (dragging) Dragging?.Invoke(downAt, now);
                    return;
                case Native.WM_CAPTURECHANGED:
                    if (down && dragging) { down = dragging = false; Dropped?.Invoke(Cursor.Position); }
                    down = false;
                    break;
                case Native.WM_LBUTTONUP:
                    bool wasDrag = dragging;
                    down = dragging = false;
                    Native.ReleaseCapture();
                    if (wasDrag) { Dropped?.Invoke(Cursor.Position); return; }
                    long lp = m.LParam.ToInt64();
                    Clicked?.Invoke();
                    ClickedAt?.Invoke(new Point((short)(lp & 0xFFFF), (short)((lp >> 16) & 0xFFFF)));
                    return;
                case Native.WM_RBUTTONUP:
                    RightClicked?.Invoke(Cursor.Position);
                    return;
            }
        }
        base.WndProc(ref m);
    }

    public void Dispose() => DestroyHandle();
}

/// 圈、箭头、说明框、跟着鼠标的小圆点怎么画（和 Mac 版 GuideArt 一样的样子；坐标是屏幕像素，左上角原点）
internal sealed class ArtLayout
{
    public RectangleF Ring;
    public float Radius;
    public RectangleF Callout;
    public PointF ArrowFrom, ArrowTo;
    public string Text = "";
    public Font Font = null!;
    public float S = 1;
    public string Scroll = "";
}

internal static class Art
{
    /// 说明框的字体：按内容挑（中文、日文、韩文），粗体
    public static Font FontFor(string text, float px)
    {
        string family = "Segoe UI Semibold";
        var ui = CultureInfo.CurrentUICulture.Name;
        if (text.Any(c => c is >= '぀' and <= 'ヿ')) family = "Yu Gothic UI Semibold";
        else if (text.Any(c => c is >= '가' and <= '힯')) family = "Malgun Gothic";
        else if (text.Any(TextFinder.IsCjk))
            family = ui.StartsWith("zh-TW") || ui.StartsWith("zh-HK") || ui.StartsWith("zh-MO") || ui.Contains("Hant") ? "Microsoft JhengHei UI"
                   : ui.StartsWith("ja") ? "Yu Gothic UI Semibold" : "Microsoft YaHei UI";
        var style = family.EndsWith("Semibold") ? FontStyle.Regular : FontStyle.Bold;
        try { return new Font(family, px, style, GraphicsUnit.Pixel); }
        catch { return new Font(FontFamily.GenericSansSerif, px, FontStyle.Bold, GraphicsUnit.Pixel); }
    }

    private static readonly StringFormat Format = new(StringFormat.GenericDefault) { Trimming = StringTrimming.Word };

    public static SizeF CalloutSize(string text, Font font, float s)
    {
        using var bmp = new Bitmap(1, 1);
        using var g = Graphics.FromImage(bmp);
        g.TextRenderingHint = TextRenderingHint.AntiAliasGridFit;
        var size = g.MeasureString(text, font, (int)(300 * s), Format);
        return new SizeF((float)Math.Ceiling(size.Width) + 2 + 24 * s, (float)Math.Ceiling(size.Height) + 16 * s);
    }

    private enum Side { Right, Left, Below, Above }

    public static ArtLayout Layout(Rectangle target, string label, int number, Rectangle bounds, float s, string scroll = "")
    {
        var l = new ArtLayout { S = s, Scroll = scroll };
        if (scroll.Length > 0)
        {
            // 滚动：在要滚的地方画一个圆圈，里面一个大箭头指着方向
            float cx = target.X + target.Width / 2f, cy = target.Y + target.Height / 2f, r = 38 * s;
            l.Ring = new RectangleF(cx - r, cy - r, 2 * r, 2 * r);
            l.Radius = r;
        }
        else
        {
            l.Ring = RectangleF.Inflate(target, 10 * s, 7 * s);
            l.Radius = 10 * s;
        }
        l.Text = $"{number}. {label}";
        l.Font = FontFor(l.Text, 15 * s);
        var size = CalloutSize(l.Text, l.Font, s);
        var b = RectangleF.Inflate(bounds, -12 * s, -12 * s);
        float gap = 64 * s, vgap = 40 * s;
        var ring = l.Ring;
        Side side;
        PointF o;
        if (ring.Right + gap + size.Width < b.Right) { side = Side.Right; o = new PointF(ring.Right + gap, ring.Y + ring.Height / 2 - size.Height / 2); }
        else if (ring.Bottom + vgap + size.Height < b.Bottom) { side = Side.Below; o = new PointF(ring.X + ring.Width / 2 - size.Width / 2, ring.Bottom + vgap); }
        else if (ring.Top - vgap - size.Height > b.Top) { side = Side.Above; o = new PointF(ring.X + ring.Width / 2 - size.Width / 2, ring.Top - vgap - size.Height); }
        else { side = Side.Left; o = new PointF(ring.Left - gap - size.Width, ring.Y + ring.Height / 2 - size.Height / 2); }
        o.X = Math.Min(Math.Max(o.X, b.Left), b.Right - size.Width);
        o.Y = Math.Min(Math.Max(o.Y, b.Top), b.Bottom - size.Height);
        var box = new RectangleF(o, size);
        l.Callout = box;
        float midX = ring.X + ring.Width / 2, midY = ring.Y + ring.Height / 2;
        static float Clamp(float v, float lo, float hi) => Math.Min(Math.Max(v, lo), Math.Max(lo, hi));
        switch (side)
        {
            case Side.Right:
                l.ArrowFrom = new PointF(box.Left, Clamp(midY, box.Top + 8 * s, box.Bottom - 8 * s)); l.ArrowTo = new PointF(ring.Right + 4 * s, midY); break;
            case Side.Left:
                l.ArrowFrom = new PointF(box.Right, Clamp(midY, box.Top + 8 * s, box.Bottom - 8 * s)); l.ArrowTo = new PointF(ring.Left - 4 * s, midY); break;
            case Side.Below:
                l.ArrowFrom = new PointF(Clamp(midX, box.Left + 12 * s, box.Right - 12 * s), box.Top); l.ArrowTo = new PointF(midX, ring.Bottom + 4 * s); break;
            default:
                l.ArrowFrom = new PointF(Clamp(midX, box.Left + 12 * s, box.Right - 12 * s), box.Bottom); l.ArrowTo = new PointF(midX, ring.Top - 4 * s); break;
        }
        return l;
    }

    /// 要画的地方一共多大（加上光晕、阴影）
    public static Rectangle Bounds(ArtLayout l)
    {
        float s = l.S;
        var r = RectangleF.Union(RectangleF.Inflate(l.Ring, 16 * s, 16 * s), RectangleF.Inflate(l.Callout, 10 * s, 10 * s));
        var a = RectangleF.FromLTRB(Math.Min(l.ArrowFrom.X, l.ArrowTo.X), Math.Min(l.ArrowFrom.Y, l.ArrowTo.Y),
                                    Math.Max(l.ArrowFrom.X, l.ArrowTo.X), Math.Max(l.ArrowFrom.Y, l.ArrowTo.Y));
        r = RectangleF.Union(r, RectangleF.Inflate(a, 16 * s, 16 * s));
        return Rectangle.FromLTRB((int)Math.Floor(r.Left), (int)Math.Floor(r.Top), (int)Math.Ceiling(r.Right), (int)Math.Ceiling(r.Bottom));
    }

    /// 一圈一圈往外扩、慢慢变淡的那个圈的范围
    public static Rectangle PulseBounds(ArtLayout l)
    {
        var r = RectangleF.Inflate(l.Ring, l.Ring.Width * 0.225f + 4 * l.S, l.Ring.Height * 0.225f + 4 * l.S);
        return Rectangle.FromLTRB((int)Math.Floor(r.Left), (int)Math.Floor(r.Top), (int)Math.Ceiling(r.Right), (int)Math.Ceiling(r.Bottom));
    }

    public static GraphicsPath RoundRect(RectangleF r, float radius)
    {
        var p = new GraphicsPath();
        float d = Math.Min(2 * radius, Math.Min(r.Width, r.Height));
        if (d <= 1) { p.AddRectangle(r); return p; }
        p.AddArc(r.X, r.Y, d, d, 180, 90);
        p.AddArc(r.Right - d, r.Y, d, d, 270, 90);
        p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
        p.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
        p.CloseFigure();
        return p;
    }

    public static void Draw(Graphics g, ArtLayout l, Color color)
    {
        float s = l.S;
        g.SmoothingMode = SmoothingMode.AntiAlias;
        g.PixelOffsetMode = PixelOffsetMode.HighQuality;
        using (var ring = RoundRect(l.Ring, l.Radius))
        {
            // 光晕：几层越来越宽、越来越淡的描边
            for (int k = 3; k >= 1; k--)
            {
                using var glow = new Pen(Color.FromArgb(26, color), 4 * s + 5 * s * k) { LineJoin = LineJoin.Round };
                g.DrawPath(glow, ring);
            }
            using (var fill = new SolidBrush(Color.FromArgb(31, color))) g.FillPath(fill, ring);
            using var pen = new Pen(color, 4 * s) { LineJoin = LineJoin.Round };
            g.DrawPath(pen, ring);
        }
        if (l.Scroll.Length > 0) DrawScrollArrow(g, l, color);
        // 说明框指向圈的箭头
        var a = l.ArrowFrom;
        var b = l.ArrowTo;
        double angle = Math.Atan2(b.Y - a.Y, b.X - a.X);
        float head = 12 * s;
        var p1 = new PointF(b.X - head * (float)Math.Cos(angle - Math.PI / 7), b.Y - head * (float)Math.Sin(angle - Math.PI / 7));
        var p2 = new PointF(b.X - head * (float)Math.Cos(angle + Math.PI / 7), b.Y - head * (float)Math.Sin(angle + Math.PI / 7));
        using (var shadow = new Pen(Color.FromArgb(50, 0, 0, 0), 3.5f * s + 2 * s) { StartCap = LineCap.Round, EndCap = LineCap.Round, LineJoin = LineJoin.Round })
        {
            g.TranslateTransform(0, 1 * s);
            g.DrawLine(shadow, a, b);
            g.DrawLines(shadow, new[] { p1, b, p2 });
            g.TranslateTransform(0, -1 * s);
        }
        using (var pen = new Pen(color, 3.5f * s) { StartCap = LineCap.Round, EndCap = LineCap.Round, LineJoin = LineJoin.Round })
        {
            g.DrawLine(pen, a, b);
            g.DrawLines(pen, new[] { p1, b, p2 });
        }
        DrawCallout(g, l.Text, l.Font, l.Callout, color, s);
    }

    /// 滚动的方向：圆圈里一个粗箭头
    private static void DrawScrollArrow(Graphics g, ArtLayout l, Color color)
    {
        float s = l.S;
        var (dx, dy) = Direction(l.Scroll);
        float cx = l.Ring.X + l.Ring.Width / 2, cy = l.Ring.Y + l.Ring.Height / 2, len = 15 * s;
        var from = new PointF(cx - dx * len, cy - dy * len);
        var tip = new PointF(cx + dx * len, cy + dy * len);
        double angle = Math.Atan2(dy, dx);
        float head = 12 * s;
        var p1 = new PointF(tip.X - head * (float)Math.Cos(angle - Math.PI / 4), tip.Y - head * (float)Math.Sin(angle - Math.PI / 4));
        var p2 = new PointF(tip.X - head * (float)Math.Cos(angle + Math.PI / 4), tip.Y - head * (float)Math.Sin(angle + Math.PI / 4));
        using var pen = new Pen(color, 6 * s) { StartCap = LineCap.Round, EndCap = LineCap.Round, LineJoin = LineJoin.Round };
        g.DrawLine(pen, from, tip);
        g.DrawLines(pen, new[] { p1, tip, p2 });
    }

    public static (float, float) Direction(string scroll) => scroll switch
    {
        "up" => (0, -1),
        "left" => (-1, 0),
        "right" => (1, 0),
        _ => (0, 1),
    };

    public static void DrawCallout(Graphics g, string text, Font font, RectangleF box, Color color, float s)
    {
        g.SmoothingMode = SmoothingMode.AntiAlias;
        for (int k = 3; k >= 1; k--)
        {
            using var shadow = RoundRect(RectangleF.Inflate(new RectangleF(box.X, box.Y + 2 * s, box.Width, box.Height), k * 1.6f * s, k * 1.6f * s), 10 * s + k * 1.6f * s);
            using var sb = new SolidBrush(Color.FromArgb(16, 0, 0, 0));
            g.FillPath(sb, shadow);
        }
        using (var path = RoundRect(box, 10 * s))
        using (var fill = new SolidBrush(color))
            g.FillPath(fill, path);
        g.TextRenderingHint = TextRenderingHint.AntiAliasGridFit;
        var inner = new RectangleF(box.X + 12 * s, box.Y + 8 * s, box.Width - 24 * s + 2, box.Height - 16 * s + 2);
        g.DrawString(text, font, Brushes.White, inner, Format);
    }

    /// 往外扩的圈（t：0…1）；滚动时是圆圈
    public static void DrawPulse(Graphics g, ArtLayout l, Color color, float t)
    {
        float k = 1 + 0.45f * t;
        var r = l.Ring;
        var grown = RectangleF.Inflate(r, r.Width * (k - 1) / 2, r.Height * (k - 1) / 2);
        g.SmoothingMode = SmoothingMode.AntiAlias;
        using var path = RoundRect(grown, l.Radius * k);
        using var pen = new Pen(Color.FromArgb((int)(255 * 0.9 * (1 - t)), color), 3 * l.S);
        g.DrawPath(pen, path);
    }

    /// 跟着鼠标的小圆点：紫色圆，白边；有目标时里面一个箭头指着它，没有时是一颗小星；在想的时候转圈
    public static void DrawBuddy(Graphics g, PointF c, float s, double? angle, bool thinking, float spin)
    {
        g.SmoothingMode = SmoothingMode.AntiAlias;
        float r = 11 * s;
        using (var shadow = new SolidBrush(Color.FromArgb(70, 0, 0, 0)))
            g.FillEllipse(shadow, c.X - r - 0.5f * s, c.Y - r + 1 * s, 2 * r + 1 * s, 2 * r + 1 * s);
        using (var fill = new SolidBrush(GuideColors.Purple))
            g.FillEllipse(fill, c.X - r, c.Y - r, 2 * r, 2 * r);
        using (var border = new Pen(Color.White, 1.5f * s))
            g.DrawEllipse(border, c.X - r + 0.75f * s, c.Y - r + 0.75f * s, 2 * r - 1.5f * s, 2 * r - 1.5f * s);
        if (thinking)
        {
            float rr = 5.5f * s;
            using var pen = new Pen(Color.White, 2 * s) { StartCap = LineCap.Round, EndCap = LineCap.Round };
            g.DrawArc(pen, c.X - rr, c.Y - rr, 2 * rr, 2 * rr, spin, 252);
            return;
        }
        using var path = new GraphicsPath();
        if (angle is { } a)
        {
            PointF P(float x, float y) => new(c.X + s * (x * (float)Math.Cos(a) - y * (float)Math.Sin(a)),
                                              c.Y + s * (x * (float)Math.Sin(a) + y * (float)Math.Cos(a)));
            path.AddPolygon(new[] { P(6.5f, 0), P(-3.5f, 6), P(-1, 0), P(-3.5f, -6) });
        }
        else
        {
            var pts = new PointF[8];
            for (int i = 0; i < 8; i++)
            {
                double t = i * Math.PI / 4 - Math.PI / 2;
                float rad = (i % 2 == 0 ? 6.5f : 2.2f) * s;
                pts[i] = new PointF(c.X + rad * (float)Math.Cos(t), c.Y + rad * (float)Math.Sin(t));
            }
            path.AddPolygon(pts);
        }
        g.FillPath(Brushes.White, path);
    }

    /// 自测图里画一个鼠标箭头
    public static void DrawPointer(Graphics g, PointF tip, float s)
    {
        var shape = new (float, float)[] { (0, 0), (0, 17), (4, 13), (7, 20), (9.5f, 19), (6.5f, 12.5f), (12, 12.5f) };
        var pts = shape.Select(p => new PointF(tip.X + p.Item1 * s, tip.Y + p.Item2 * s)).ToArray();
        g.SmoothingMode = SmoothingMode.AntiAlias;
        g.FillPolygon(Brushes.Black, pts);
        using var pen = new Pen(Color.White, 1.2f * s) { LineJoin = LineJoin.Round };
        g.DrawPolygon(pen, pts);
    }
}

/// 圈住要点的地方：静的部分（圈、箭头、说明框）画一次，往外扩的圈每秒画 30 次
internal sealed class GuideOverlay
{
    private LayeredWindow? art, pulse;
    private Bitmap? artBmp;
    private ArtLayout? layout;
    private Rectangle artBounds, pulseBounds;
    private Color color;
    private readonly System.Windows.Forms.Timer timer = new() { Interval = 33 };
    private DateTime started;

    public GuideOverlay() => timer.Tick += (_, _) => Tick();

    public bool Visible => layout != null;

    public void Point(Rectangle target, string label, int number, bool done, Rectangle screen, string scroll)
    {
        Hide();
        float s = Native.ScaleAt(new Point(target.X + target.Width / 2, target.Y + target.Height / 2));
        color = done ? GuideColors.Green : GuideColors.Purple;
        var l = Art.Layout(target, label, number, screen, s, scroll);
        artBounds = Rectangle.Intersect(Art.Bounds(l), screen);
        pulseBounds = Rectangle.Intersect(Art.PulseBounds(l), screen);
        if (artBounds.Width < 2 || artBounds.Height < 2) return;
        artBmp = new Bitmap(artBounds.Width, artBounds.Height, PixelFormat.Format32bppArgb);
        using (var g = Graphics.FromImage(artBmp))
        {
            g.TranslateTransform(-artBounds.X, -artBounds.Y);
            Art.Draw(g, l, color);
        }
        layout = l;
        art ??= new LayeredWindow();
        pulse ??= new LayeredWindow();
        started = DateTime.UtcNow;
        Tick();
        timer.Start();
    }

    private void Tick()
    {
        if (layout == null || artBmp == null || art == null || pulse == null) return;
        double elapsed = (DateTime.UtcNow - started).TotalSeconds;
        // 0.18 秒淡入
        if (elapsed < 0.25 || !art.Visible) art.Show(artBmp, artBounds.Location, (byte)(255 * Math.Min(1, elapsed / 0.18)));
        if (pulseBounds.Width < 2 || pulseBounds.Height < 2) return;
        float t = (float)(elapsed % 1.2 / 1.2);
        using var bmp = new Bitmap(pulseBounds.Width, pulseBounds.Height, PixelFormat.Format32bppArgb);
        using (var g = Graphics.FromImage(bmp))
        {
            g.TranslateTransform(-pulseBounds.X, -pulseBounds.Y);
            Art.DrawPulse(g, layout, color, t);
        }
        pulse.Show(bmp, pulseBounds.Location, (byte)(255 * Math.Min(1, elapsed / 0.18)));
    }

    public void Hide()
    {
        timer.Stop();
        art?.Hide();
        pulse?.Hide();
        artBmp?.Dispose();
        artBmp = null;
        layout?.Font.Dispose();
        layout = null;
    }
}

/// 跟着鼠标的小圆点（光标右下方）：向导在看屏幕时转圈，找到了就指着要点的地方；
/// 向导自动做一步时，它飞过去「点」一下再飞回来（鼠标不动，你看得到向导点了哪里）
internal sealed class CursorBuddy
{
    public enum Mood { Idle, Thinking }

    private LayeredWindow? win;
    private readonly System.Windows.Forms.Timer timer = new() { Interval = 15 };
    private Mood state = Mood.Idle;
    private Point? target;
    private bool dirty = true;
    private float lastScale;
    private double? lastAngle;
    private readonly DateTime born = DateTime.UtcNow;
    private Point? fly;          // 正飞去的地方（屏幕像素）
    private long flyStart;

    public CursorBuddy() => timer.Tick += (_, _) => Follow();

    public Mood State { get => state; set { state = value; dirty = true; } }
    public Point? Target { get => target; set { target = value; dirty = true; } }

    /// 你在用别的窗口（向导在后台做）：不跟着你的鼠标
    public bool Hidden
    {
        get => hidden;
        set
        {
            if (hidden == value) return;
            hidden = value;
            dirty = true;
            if (hidden) win?.Hide();
        }
    }
    private bool hidden;

    public void Start()
    {
        win ??= new LayeredWindow();
        dirty = true;
        Follow();
        timer.Start();
    }

    public void Stop()
    {
        timer.Stop();
        fly = null;
        win?.Hide();
    }

    // Only the visible Typefly indicator's outbound flight changes. Do not set
    // the OS pointer speed, the user's mouse position or any safety/verification timer.
    private const double StandardFlight = 0.30, Stay = 0.35, Back = 0.30;
    private const string PaceSetting = "CursorAnimationPace";
    private double flightDuration = StandardFlight;
    internal static int PaceIndex(string? saved) => saved switch { "slow" => 0, "fast" => 2, _ => 1 };
    internal static int SelectedPace => PaceIndex(DeskPrefs.Str(PaceSetting, "standard"));
    internal static double SecondsForPace(int index) => index switch { 0 => 0.65, 2 => 0.15, _ => StandardFlight };
    internal static void ChoosePace(int index)
    {
        if (index is >= 0 and <= 2)
            DeskPrefs.Set(PaceSetting, index switch { 0 => "slow", 2 => "fast", _ => "standard" });
    }

    /// 按所选速度飞到 to：等它到了再做那一步；它停一下自己飞回来
    public async Task FlyToAsync(Point to, CancellationToken ct)
    {
        if (win == null || !timer.Enabled) return;
        ct.ThrowIfCancellationRequested();
        // Snapshot once per flight, never read the registry during animation.
        // Preserve the existing wait when running with a hidden indicator.
        var duration = hidden ? StandardFlight : SecondsForPace(SelectedPace);
        flightDuration = duration;
        fly = to;
        flyStart = Environment.TickCount64;
        dirty = true;
        await Task.Delay(TimeSpan.FromSeconds(duration + 0.05), ct);
    }

    private static Point Lerp(Point a, Point b, double t)
    {
        double e = t < 0.5 ? 2 * t * t : 1 - Math.Pow(-2 * t + 2, 2) / 2;
        return new Point((int)Math.Round(a.X + (b.X - a.X) * e), (int)Math.Round(a.Y + (b.Y - a.Y) * e));
    }

    private void Follow()
    {
        if (win == null || hidden) return;
        Native.GetCursorPos(out var m);
        var p = new Point(m.X, m.Y);
        float s = Native.ScaleAt(p);
        int size = (int)Math.Round(26 * s);
        var home = new Point(p.X + (int)Math.Round(12 * s), p.Y + (int)Math.Round(12 * s));
        var loc = home;
        Point? aim = target;
        if (fly is { } f)
        {
            double t = (Environment.TickCount64 - flyStart) / 1000.0;
            var dest = new Point(f.X - size / 2, f.Y - size / 2);
            if (t < flightDuration) loc = Lerp(home, dest, t / flightDuration);
            else if (t < flightDuration + Stay) loc = dest;
            else if (t < flightDuration + Stay + Back) loc = Lerp(dest, home, (t - flightDuration - Stay) / Back);
            else fly = null;
            aim = t < flightDuration ? f : null;
            dirty = true;
        }
        double cx = loc.X + size / 2.0, cy = loc.Y + size / 2.0;
        double? angle = aim is { } a0 ? Math.Atan2(a0.Y - cy, a0.X - cx) : null;
        bool turned = angle.HasValue != lastAngle.HasValue || (angle is { } a && lastAngle is { } b && Math.Abs(a - b) > 0.03);
        if (dirty || turned || state == Mood.Thinking || Math.Abs(s - lastScale) > 0.01 || !win.Visible)
        {
            dirty = false;
            lastScale = s;
            lastAngle = angle;
            using var bmp = new Bitmap(size, size, PixelFormat.Format32bppArgb);
            using (var g = Graphics.FromImage(bmp))
            {
                float spin = (float)((DateTime.UtcNow - born).TotalSeconds / 0.8 * 360 % 360);
                Art.DrawBuddy(g, new PointF(size / 2f, size / 2f), s, angle, state == Mood.Thinking, spin);
            }
            win.Show(bmp, loc);
        }
        else
        {
            win.Move(loc);
        }
    }
}
