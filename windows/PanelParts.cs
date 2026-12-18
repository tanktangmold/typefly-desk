using System.Drawing.Drawing2D;

namespace TypeflyGuide;

/// 语音图标（和 Mac 版 VoiceOrb.swift 一样）：一眼看出「在听」「听到你了」「在认字」。
/// 没在听：输入框里一个灰色的小话筒；在听：紫到蓝的小胶囊，里面五根白竖条——你没说话时轻轻起伏，说话时跟着声音高低跳、外面一圈光；
/// 在认字：一道亮光从左往右走。46×30（按屏幕缩放）
internal sealed class VoiceOrb : Control
{
    public enum Look { Off, Waiting, Hearing, Thinking }

    public static readonly Size BaseSize = new(46, 30);
    private readonly System.Windows.Forms.Timer timer = new() { Interval = 33 };
    private Look look = Look.Off;
    private float level, smooth, glow;
    private long loudAt;
    private readonly long began = Environment.TickCount64;
    private long last = Environment.TickCount64;
    private readonly float[] bars = new float[5], alphas = { 1, 1, 1, 1, 1 };
    private bool hover, pressed;
    /// 放在输入框里：四个角外面是这个颜色
    public Color Under = GuideTheme.Field;
    public string IconFamily = "Segoe MDL2 Assets";

    public VoiceOrb()
    {
        SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw |
                 ControlStyles.SupportsTransparentBackColor, true);
        SetStyle(ControlStyles.Selectable, false);
        Cursor = Cursors.Hand;
        TabStop = false;
        timer.Tick += (_, _) => { Step(); Invalidate(); };
    }

    public Look Shown => look;

    public void SetLook(Look l)
    {
        if (look == l) return;
        look = l;
        if (l == Look.Off) { smooth = glow = 0; Array.Clear(bars); }
        timer.Enabled = l != Look.Off && Visible;
        AccessibleName = l switch
        {
            Look.Waiting => L.T("在听"),
            Look.Hearing => L.T("听到你说话"),
            Look.Thinking => L.T("在认字"),
            _ => L.T("语音提问"),
        };
        Invalidate();
    }

    /// 麦克风的音量（0～1）
    public void SetLevel(float v)
    {
        level = Math.Clamp(v, 0, 1);
        if (level > 0.35f) loudAt = Environment.TickCount64;
        if (look is Look.Waiting or Look.Hearing)
            SetLook(Environment.TickCount64 - loudAt < 450 ? Look.Hearing : Look.Waiting);
    }

    protected override void OnVisibleChanged(EventArgs e)
    {
        base.OnVisibleChanged(e);
        timer.Enabled = look != Look.Off && Visible;
    }

    /// 上去快、下来慢；和 Mac 的 VoiceWave.step 一样
    private void Step()
    {
        long now = Environment.TickCount64;
        float dt = Math.Min(0.1f, (now - last) / 1000f);
        last = now;
        float t = (now - began) / 1000f;
        float target = look == Look.Hearing ? Math.Max(0.25f, level) : 0;
        smooth += (target - smooth) * Math.Min(1, dt * (target > smooth ? 26 : 9));
        glow = look == Look.Hearing ? smooth : 0;
        float[] shape = { 0.5f, 0.82f, 1, 0.82f, 0.5f }, speed = { 7.1f, 9.3f, 8.2f, 10.4f, 6.6f };
        for (int i = 0; i < 5; i++)
        {
            switch (look)
            {
                case Look.Hearing:
                    float wave = 0.62f + 0.38f * MathF.Sin(t * speed[i] + i * 1.7f);
                    bars[i] = 0.1f + 0.9f * smooth * shape[i] * wave;
                    alphas[i] = 1;
                    break;
                case Look.Thinking:
                    float p = (t * 1.1f) % 1 * 7 - 1;
                    float near = Math.Max(0, 1 - Math.Abs(p - i) / 1.6f);
                    bars[i] = 0.12f + 0.3f * near;
                    alphas[i] = 0.5f + 0.5f * near;
                    break;
                case Look.Waiting:
                    bars[i] = 0.12f + 0.1f * (0.5f + 0.5f * MathF.Sin(t * 2.4f - i * 0.8f));
                    alphas[i] = 0.95f;
                    break;
                default:
                    bars[i] = 0;
                    break;
            }
        }
    }

    protected override void OnMouseEnter(EventArgs e) { hover = true; Invalidate(); base.OnMouseEnter(e); }
    protected override void OnMouseLeave(EventArgs e) { hover = pressed = false; Invalidate(); base.OnMouseLeave(e); }
    protected override void OnMouseDown(MouseEventArgs e) { if (e.Button == MouseButtons.Left) { pressed = true; Invalidate(); } base.OnMouseDown(e); }
    protected override void OnMouseUp(MouseEventArgs e) { pressed = false; Invalidate(); base.OnMouseUp(e); }

    protected override void OnPaint(PaintEventArgs e)
    {
        var g = e.Graphics;
        g.Clear(Under);
        g.SmoothingMode = SmoothingMode.AntiAlias;
        float s = Height / (float)BaseSize.Height;
        float w = BaseSize.Width * s - 2 * s, h = BaseSize.Height * s - 2 * s;
        var r = new RectangleF((Width - w) / 2f, (Height - h) / 2f, w, h);
        if (look == Look.Off)
        {
            if (hover || pressed)
            {
                using var hp = GuideTheme.Round(r, h / 2);
                using var hb = new SolidBrush(GuideTheme.Dark ? Color.FromArgb(pressed ? 40 : 24, 255, 255, 255) : Color.FromArgb(pressed ? 34 : 18, 0, 0, 0));
                g.FillPath(hb, hp);
            }
            using var f = new Font(IconFamily, 15 * s, FontStyle.Regular, GraphicsUnit.Pixel);
            TextRenderer.DrawText(g, "", f, Rectangle.Round(r), GuideTheme.Dim, Under,
                                  TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPadding | TextFormatFlags.SingleLine);
            return;
        }
        // 外面那圈光：跟着声音变亮、变大
        if (glow > 0.02f)
        {
            for (int k = 3; k >= 1; k--)
            {
                var gr = RectangleF.Inflate(r, k * 1.4f * s * (0.5f + glow), k * 1.4f * s * (0.5f + glow));
                using var gp = GuideTheme.Round(gr, gr.Height / 2);
                using var gb = new SolidBrush(Color.FromArgb((int)(40 * glow), 0x7A, 0x5A, 0xF8));
                g.FillPath(gb, gp);
            }
        }
        using (var path = GuideTheme.Round(r, h / 2))
        using (var brush = new LinearGradientBrush(r, Color.FromArgb(0x7A, 0x5A, 0xF8), Color.FromArgb(0x2F, 0x80, 0xF6), -35f))
        {
            g.FillPath(brush, path);
            if (pressed) { using var pb = new SolidBrush(Color.FromArgb(36, 0, 0, 0)); g.FillPath(pb, path); }
        }
        float bw = MathF.Round(h / 10 * 2) / 2, gap = bw * 0.95f, total = 5 * bw + 4 * gap, top = h * 0.62f;
        float x = r.X + r.Width / 2 - total / 2, cy = r.Y + r.Height / 2;
        for (int i = 0; i < 5; i++)
        {
            float bh = Math.Max(bw, top * bars[i]);
            using var bb = new SolidBrush(Color.FromArgb((int)(255 * alphas[i]), 255, 255, 255));
            using var bp = GuideTheme.Round(new RectangleF(x, cy - bh / 2, bw, bh), bw / 2);
            g.FillPath(bb, bp);
            x += bw + gap;
        }
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing) timer.Dispose();
        base.Dispose(disposing);
    }
}

/// 正在做的那个窗口的小图（和 Mac 版 WindowPeek 一样，用户 12-18）：小飞在一个不在最前面的窗口里做事时（比如后台查机票），
/// 摆在消息那一行的最右边，每秒换一张（PrintWindow，不碰前台）；点一下把那个窗口拿到最前面。132×98：上面的图 80 高，下面一行小字
internal sealed class WindowPeek : Control
{
    public static readonly Size BaseSize = new(132, 98);
    private Bitmap? image;
    private string caption = "";
    private bool hover;

    public WindowPeek()
    {
        SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
        SetStyle(ControlStyles.Selectable, false);
        Cursor = Cursors.Hand;
        TabStop = false;
        AccessibleRole = AccessibleRole.PushButton;
    }

    public string Caption => caption;
    public bool HasImage => image != null;

    /// 换一张图（旧的那张放掉）
    public void Set(Bitmap img, string app)
    {
        var old = image;
        image = img;
        old?.Dispose();
        caption = L.F("在做：{0} · 点开", app);
        AccessibleName = caption;
        Invalidate();
    }

    public void Clear()
    {
        var old = image;
        image = null;
        old?.Dispose();
    }

    protected override void OnMouseEnter(EventArgs e) { hover = true; Invalidate(); base.OnMouseEnter(e); }
    protected override void OnMouseLeave(EventArgs e) { hover = false; Invalidate(); base.OnMouseLeave(e); }

    protected override void OnPaint(PaintEventArgs e)
    {
        var g = e.Graphics;
        g.Clear(Parent?.BackColor ?? GuideTheme.Back);
        g.SmoothingMode = SmoothingMode.AntiAlias;
        g.InterpolationMode = InterpolationMode.HighQualityBicubic;
        float s = Width / (float)BaseSize.Width;
        var box = new RectangleF(0.5f, 0.5f, Width - 1.5f, 80 * s);
        using (var path = GuideTheme.Round(box, 6 * s))
        {
            using (var bg = new SolidBrush(GuideTheme.Field)) g.FillPath(bg, path);
            if (image is { } img)
            {
                // 按比例放进去，居中
                float k = Math.Min(box.Width / img.Width, box.Height / img.Height);
                var dst = new RectangleF(box.X + (box.Width - img.Width * k) / 2, box.Y + (box.Height - img.Height * k) / 2, img.Width * k, img.Height * k);
                var clip = g.Clip;
                g.SetClip(path);
                g.DrawImage(img, dst);
                g.Clip = clip;
            }
            using var pen = new Pen(hover ? GuideTheme.Accent : GuideTheme.Border, 1f);
            g.DrawPath(pen, path);
        }
        using var f = new Font(GuidePanel.UiFamily(), 11 * s, FontStyle.Regular, GraphicsUnit.Pixel);
        TextRenderer.DrawText(g, caption, f, new Rectangle(0, (int)(83 * s), Width, Height - (int)(83 * s)), GuideTheme.Dim,
                              TextFormatFlags.HorizontalCenter | TextFormatFlags.Top | TextFormatFlags.PathEllipsis | TextFormatFlags.SingleLine | TextFormatFlags.NoPrefix);
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing) Clear();
        base.Dispose(disposing);
    }
}
