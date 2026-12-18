using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.WindowsRuntime;
using System.Text;
using Windows.Graphics.Imaging;
using Windows.Media.Ocr;

namespace TypeflyGuide;

internal enum GuideError { Capture, NoHost, HostTooOld, NoAI, Failed }

internal sealed class GuideException(GuideError kind, string message) : Exception(message)
{
    public GuideError Kind { get; } = kind;
}

/// 一张截图：Area 是截下的那块（屏幕像素，左上角原点），Jpeg 是发给 AI 的（最长边 1600）
internal sealed class Shot : IDisposable
{
    public Bitmap Image { get; }
    public Rectangle Area { get; }
    public float Scale { get; }
    public byte[] Jpeg { get; private set; }
    public Size AiSize { get; private set; }

    private readonly bool owns;

    public Shot(Bitmap image, Rectangle area, float scale, bool jpeg = true)
    {
        Image = image;
        Area = area;
        Scale = scale;
        owns = jpeg;
        if (jpeg) (Jpeg, AiSize) = ScreenShot.JpegForAI(image, 1600);
        else (Jpeg, AiSize) = (Array.Empty<byte>(), image.Size);
    }

    /// 省 token：控件列表已经够用时，发给 AI 的图缩小（最长边 maxSide）；坐标照样按 AiSize 换算
    public void Shrink(int maxSide)
    {
        if (!owns || Math.Max(AiSize.Width, AiSize.Height) <= maxSide) return;
        (Jpeg, AiSize) = ScreenShot.JpegForAI(Image, maxSide);
    }

    /// 换回大一点的图（精简着问没问出来，补发完整的再问一次）
    public void Grow(int maxSide)
    {
        if (!owns || Math.Max(AiSize.Width, AiSize.Height) >= maxSide) return;
        (Jpeg, AiSize) = ScreenShot.JpegForAI(Image, maxSide);
    }

    /// 屏幕上的一块 → 发给 AI 的图上的像素
    public Rectangle ToAi(Rectangle r)
    {
        double kx = AiSize.Width / (double)Area.Width, ky = AiSize.Height / (double)Area.Height;
        return new Rectangle((int)Math.Round((r.X - Area.X) * kx), (int)Math.Round((r.Y - Area.Y) * ky),
                             (int)Math.Round(r.Width * kx), (int)Math.Round(r.Height * ky));
    }

    /// AI 图上的像素 → 屏幕上的点
    public Point FromAi(double x, double y) =>
        new(Area.X + (int)Math.Round(x / AiSize.Width * Area.Width), Area.Y + (int)Math.Round(y / AiSize.Height * Area.Height));

    /// 缩成 64×36 的灰度小图：滑动以后看屏幕变没变
    public byte[] Thumbnail()
    {
        const int w = 128, h = 72;
        using var small = new Bitmap(w, h, PixelFormat.Format24bppRgb);
        using (var g = Graphics.FromImage(small))
        {
            g.InterpolationMode = InterpolationMode.HighQualityBilinear;
            g.DrawImage(Image, new Rectangle(0, 0, w, h));
        }
        var bytes = new byte[w * h];
        for (int y = 0; y < h; y++)
            for (int x = 0; x < w; x++)
            {
                var c = small.GetPixel(x, y);
                bytes[y * w + x] = (byte)((c.R * 3 + c.G * 6 + c.B) / 10);
            }
        return bytes;
    }

    public static bool Same(byte[]? a, byte[]? b)
    {
        if (a == null || b == null || a.Length != b.Length) return false;
        long diff = 0;
        int changed = 0;
        for (int i = 0; i < a.Length; i++)
        {
            int d = Math.Abs(a[i] - b[i]);
            diff += d;
            if (d > 12) changed++;
        }
        // 平均每格差不到 2 级灰度，明显变了的格子也不到 1%，才算没动：
        // 光标闪、按钮变色、冒出一条滚动条都不到 1%；字很少的页面滚了，平均差得不多，但字挪了位置的格子有 2% 以上
        return diff < a.Length * 2 && changed < a.Length / 100;
    }

    public void Dispose()
    {
        if (owns) Image.Dispose();
    }
}

internal static class ScreenShot
{
    /// 截屏幕上的一块。向导自己的窗口（提问框、圈、小圆点）都设了「不进截图」，不会被截进去。
    /// only 不是 0 时（测试）只截那一个窗口自己画的内容，挡在它前面的别的窗口不会进来
    /// keep 不是 0 时（截整块屏幕）：只留 keep 那个程序的窗口（含它的菜单、对话框）和任务栏，别的窗口都涂黑——你的别的窗口不发给 AI
    /// 测试用（--long-test）：不真的截屏，给一张假的
    public static Func<Rectangle, float, Shot>? FakeForTest;

    public static Shot Capture(Rectangle area, float scale, IntPtr only = default, IntPtr keep = default)
    {
        if (FakeForTest is { } fake) return fake(area, scale);
        Bitmap bmp;
        if (area.Width < 1 || area.Height < 1)
        {
            Log.Write($"截图区域是空的：{area}");
            throw new GuideException(GuideError.Failed, L.T("找不到要帮你做的那个窗口了：点一下它，再点「下一步」。"));
        }
        try
        {
            bmp = Grab(area, only);
            if (only == IntPtr.Zero && keep != IntPtr.Zero) MaskOthers(bmp, area, keep);
        }
        catch (Exception e)
        {
            Log.Write($"截图失败：{e.Message}（{area}，只截一个窗口 {only != IntPtr.Zero}）");
            throw new GuideException(GuideError.Capture, L.T("这一下没截到屏幕：屏幕锁着、或者正弹着「用户账户控制」确认框时截不了。解锁或关掉那个框，再点「下一步」。"));
        }
        return new Shot(bmp, area, scale);
    }

    /// 从上到下的窗口里，keep 的部分减去盖在它上面的别的窗口 = 留下来的地方
    public static Region KeptRegion(IEnumerable<(Rectangle Bounds, bool Keep)> topToBottom)
    {
        var kept = new Region(Rectangle.Empty);
        using var covered = new Region(Rectangle.Empty);
        foreach (var (r, keepIt) in topToBottom)
        {
            if (r.Width <= 0 || r.Height <= 0) continue;
            if (keepIt)
            {
                using var part = new Region(r);
                part.Exclude(covered);
                kept.Union(part);
            }
            covered.Union(r);
        }
        return kept;
    }

    /// 开始菜单、搜索、快速设置、通知中心：和任务栏一样是系统的，留着（向导可能要指那里）
    private static bool SystemUi(uint pid)
    {
        try
        {
            using var proc = System.Diagnostics.Process.GetProcessById((int)pid);
            return proc.ProcessName is "StartMenuExperienceHost" or "SearchHost" or "SearchApp" or "ShellExperienceHost" or "ShellHost";
        }
        catch { return false; }
    }

    private static void MaskOthers(Bitmap bmp, Rectangle area, IntPtr keep)
    {
        uint app = Native.ProcessOf(Native.GetAncestor(keep, Native.GA_ROOT) is var root && root != IntPtr.Zero ? root : keep);
        uint me = (uint)Environment.ProcessId;
        var list = new List<(Rectangle, bool)>();
        Native.EnumWindows((h, _) =>
        {
            if (!Native.IsWindowVisible(h) || Native.IsIconic(h) || Native.IsCloaked(h)) return true;
            uint p = Native.ProcessOf(h);
            if (p == me) return true;   // 向导自己的窗口本来就不进截图：当作透明
            var cls = Native.ClassName(h);
            bool keepIt = p == app || cls is "Shell_TrayWnd" or "Shell_SecondaryTrayWnd" || (cls == "Windows.UI.Core.CoreWindow" && SystemUi(p));
            Rectangle r;
            if (Native.DwmGetWindowAttribute(h, 9, out Native.RECT fr, System.Runtime.InteropServices.Marshal.SizeOf<Native.RECT>()) == 0)
                r = Rectangle.FromLTRB(fr.Left, fr.Top, fr.Right, fr.Bottom);
            else { Native.GetWindowRect(h, out var wr); r = Rectangle.FromLTRB(wr.Left, wr.Top, wr.Right, wr.Bottom); }
            list.Add((r, keepIt));
            return true;
        }, IntPtr.Zero);
        using var kept = KeptRegion(list);
        kept.Translate(-area.X, -area.Y);
        using var g = Graphics.FromImage(bmp);
        using var rest = new Region(new Rectangle(0, 0, bmp.Width, bmp.Height));
        rest.Exclude(kept);
        g.FillRegion(Brushes.Black, rest);
    }

    public static Bitmap Grab(Rectangle area, IntPtr only = default)
    {
        var bmp = new Bitmap(area.Width, area.Height, PixelFormat.Format32bppRgb);
        try
        {
            using var g = Graphics.FromImage(bmp);
            if (only == IntPtr.Zero)
            {
                g.CopyFromScreen(area.Location, Point.Empty, area.Size, CopyPixelOperation.SourceCopy);
                return bmp;
            }
            // PrintWindow 画的是整个窗口（含四周看不见的边）：画到一张大图上再裁出 area
            Native.GetWindowRect(only, out var wr);
            var whole = Rectangle.FromLTRB(wr.Left, wr.Top, wr.Right, wr.Bottom);
            using var full = new Bitmap(Math.Max(1, whole.Width), Math.Max(1, whole.Height), PixelFormat.Format32bppRgb);
            using (var fg = Graphics.FromImage(full))
            {
                var hdc = fg.GetHdc();
                try { if (!Native.PrintWindow(only, hdc, 2)) throw new InvalidOperationException("PrintWindow failed"); }
                finally { fg.ReleaseHdc(hdc); }
            }
            g.DrawImage(full, new Rectangle(0, 0, area.Width, area.Height),
                        new Rectangle(area.X - whole.X, area.Y - whole.Y, area.Width, area.Height), GraphicsUnit.Pixel);
            return bmp;
        }
        catch
        {
            bmp.Dispose();
            throw;
        }
    }

    /// 屏幕上一块缩成 64×36 的灰度小图：滚动以后看那块动了没有
    public static byte[]? Thumb(Rectangle area, IntPtr only = default)
    {
        if (area.Width < 8 || area.Height < 8) return null;
        try
        {
            using var bmp = Grab(area, only);
            using var shot = new Shot(bmp, area, 1, jpeg: false);
            return shot.Thumbnail();
        }
        catch (Exception e)
        {
            Log.Write($"截小图失败：{e.Message}");
            return null;
        }
    }

    /// 发给 AI 的图：最长边不超过 maxSide，JPEG
    public static (byte[], Size) JpegForAI(Bitmap image, int maxSide)
    {
        double s = Math.Min(1, maxSide / (double)Math.Max(image.Width, image.Height));
        var size = new Size(Math.Max(1, (int)Math.Round(image.Width * s)), Math.Max(1, (int)Math.Round(image.Height * s)));
        using var small = new Bitmap(size.Width, size.Height, PixelFormat.Format24bppRgb);
        using (var g = Graphics.FromImage(small))
        {
            g.InterpolationMode = InterpolationMode.HighQualityBicubic;
            g.PixelOffsetMode = PixelOffsetMode.HighQuality;
            g.DrawImage(image, new Rectangle(Point.Empty, size));
        }
        var codec = ImageCodecInfo.GetImageEncoders().First(c => c.FormatID == ImageFormat.Jpeg.Guid);
        using var p = new EncoderParameters(1);
        p.Param[0] = new EncoderParameter(System.Drawing.Imaging.Encoder.Quality, 80L);
        using var ms = new MemoryStream();
        small.Save(ms, codec, p);
        return (ms.ToArray(), size);
    }
}

// MARK: - 认字（Windows 自带的文字识别，在这台电脑上完成，不联网）：读不出控件的程序才用

internal static class TextFinder
{
    private static OcrEngine? engine;
    private static bool tried;

    public static OcrEngine? Engine
    {
        get
        {
            if (!tried)
            {
                tried = true;
                try
                {
                    engine = OcrEngine.TryCreateFromUserProfileLanguages()
                             ?? OcrEngine.TryCreateFromLanguage(new Windows.Globalization.Language("en-US"));
                }
                catch (Exception e) { Log.Write($"文字识别不可用：{e.Message}"); }
            }
            return engine;
        }
    }

    /// 认出 area（屏幕像素）里的字，一行一条，位置是屏幕像素。100% 缩放的小字放大两倍再认
    public static async Task<List<(string Text, Rectangle Box)>> FindAsync(Shot shot, Rectangle area)
    {
        var found = new List<(string, Rectangle)>();
        var e = Engine;
        var crop = Rectangle.Intersect(area, shot.Area);
        if (e == null || crop.Width < 16 || crop.Height < 16) return found;
        int k = shot.Scale < 1.5f ? 2 : 1;
        while (k > 1 && Math.Max(crop.Width, crop.Height) * k > OcrEngine.MaxImageDimension) k--;
        if (Math.Max(crop.Width, crop.Height) > OcrEngine.MaxImageDimension) return found;
        var (bytes, w, h) = await Task.Run(() =>
        {
            var local = new Rectangle(crop.X - shot.Area.X, crop.Y - shot.Area.Y, crop.Width, crop.Height);
            using var bmp = new Bitmap(crop.Width * k, crop.Height * k, PixelFormat.Format32bppArgb);
            using (var g = Graphics.FromImage(bmp))
            {
                g.InterpolationMode = k > 1 ? InterpolationMode.HighQualityBicubic : InterpolationMode.NearestNeighbor;
                g.PixelOffsetMode = PixelOffsetMode.HighQuality;
                g.DrawImage(shot.Image, new Rectangle(0, 0, bmp.Width, bmp.Height), local, GraphicsUnit.Pixel);
            }
            var data = bmp.LockBits(new Rectangle(0, 0, bmp.Width, bmp.Height), ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
            try
            {
                var b = new byte[data.Stride * bmp.Height];
                Marshal.Copy(data.Scan0, b, 0, b.Length);
                return (b, bmp.Width, bmp.Height);
            }
            finally { bmp.UnlockBits(data); }
        });
        using var sb = SoftwareBitmap.CreateCopyFromBuffer(bytes.AsBuffer(), BitmapPixelFormat.Bgra8, w, h, BitmapAlphaMode.Premultiplied);
        var result = await e.RecognizeAsync(sb);
        foreach (var line in result.Lines)
        {
            if (line.Words.Count == 0) continue;
            double l = double.MaxValue, t = double.MaxValue, r = double.MinValue, b = double.MinValue;
            var text = new StringBuilder();
            foreach (var word in line.Words)
            {
                var br = word.BoundingRect;
                l = Math.Min(l, br.X); t = Math.Min(t, br.Y); r = Math.Max(r, br.X + br.Width); b = Math.Max(b, br.Y + br.Height);
                // 中文、日文：Windows 认出来字和字之间带空格，去掉
                if (text.Length > 0 && word.Text.Length > 0 && !IsCjk(text[^1]) && !IsCjk(word.Text[0])) text.Append(' ');
                text.Append(word.Text);
            }
            var s = text.ToString().Trim();
            if (s.Length == 0 || !s.Any(char.IsLetterOrDigit)) continue;
            found.Add((s, new Rectangle(crop.X + (int)(l / k), crop.Y + (int)(t / k),
                                        Math.Max(1, (int)Math.Ceiling((r - l) / k)), Math.Max(1, (int)Math.Ceiling((b - t) / k)))));
        }
        return found;
    }

    public static bool IsCjk(char c) =>
        c is >= '぀' and <= 'ヿ' or >= '㐀' and <= '鿿' or >= '豈' and <= '﫿'
            or >= '＀' and <= '￯' or >= '가' and <= '힯';
}
