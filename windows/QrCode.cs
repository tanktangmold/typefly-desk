using System.Text;

namespace TypeflyGuide;

/// 自己生成二维码（不加第三方库）：字节模式、纠错等级 M、自动选版本（1～40）、按标准罚分挑掩码。
/// 算法照 ISO/IEC 18004（写法参照 Nayuki 的公开实现）
internal sealed class QrCode
{
    public readonly int Version, Size, Mask;
    private readonly bool[,] modules;    // [y, x] true = 黑
    private readonly bool[,] isFunction;

    public bool this[int x, int y] => x >= 0 && y >= 0 && x < Size && y < Size && modules[y, x];

    // 纠错等级 M：每块纠错码字数、块数（下标 = 版本）
    private static readonly int[] EccPerBlockM = { -1, 10, 16, 26, 18, 24, 16, 18, 22, 22, 26, 30, 22, 22, 24, 24, 28, 28, 26, 26, 26, 26, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28 };
    private static readonly int[] BlocksM = { -1, 1, 1, 1, 2, 2, 4, 4, 4, 5, 5, 5, 8, 9, 9, 10, 10, 11, 13, 14, 16, 17, 17, 18, 20, 21, 23, 25, 26, 28, 29, 31, 33, 35, 37, 38, 40, 43, 45, 47, 49 };

    public static QrCode Encode(string text, int forceMask = -1)
    {
        var data = Encoding.UTF8.GetBytes(text);
        for (int ver = 1; ver <= 40; ver++)
        {
            int capBits = DataCodewords(ver) * 8;
            int countBits = ver <= 9 ? 8 : 16;
            int used = 4 + countBits + data.Length * 8;
            if (used > capBits) continue;
            var bits = new List<bool>();
            void Append(int v, int n) { for (int i = n - 1; i >= 0; i--) bits.Add(((v >> i) & 1) != 0); }
            Append(0b0100, 4);
            Append(data.Length, countBits);
            foreach (var b in data) Append(b, 8);
            Append(0, Math.Min(4, capBits - bits.Count));
            Append(0, (8 - bits.Count % 8) % 8);
            for (int pad = 0xEC; bits.Count < capBits; pad ^= 0xEC ^ 0x11) Append(pad, 8);
            var codewords = new byte[bits.Count / 8];
            for (int i = 0; i < bits.Count; i++) if (bits[i]) codewords[i >> 3] |= (byte)(1 << (7 - (i & 7)));
            return new QrCode(ver, codewords, forceMask);
        }
        throw new ArgumentException("text too long for a QR code");
    }

    private QrCode(int ver, byte[] dataCodewords, int forceMask)
    {
        Version = ver;
        Size = ver * 4 + 17;
        modules = new bool[Size, Size];
        isFunction = new bool[Size, Size];
        DrawFunctionPatterns();
        DrawCodewords(AddEccAndInterleave(dataCodewords));
        int best = forceMask;
        if (best < 0)
        {
            long min = long.MaxValue;
            for (int m = 0; m < 8; m++)
            {
                ApplyMask(m);
                DrawFormatBits(m);
                long p = Penalty();
                if (p < min) { min = p; best = m; }
                ApplyMask(m);   // 再做一次 = 还原
            }
        }
        Mask = best;
        ApplyMask(best);
        DrawFormatBits(best);
    }

    private static int RawDataModules(int ver)
    {
        int r = (16 * ver + 128) * ver + 64;
        if (ver >= 2)
        {
            int n = ver / 7 + 2;
            r -= (25 * n - 10) * n - 55;
            if (ver >= 7) r -= 36;
        }
        return r;
    }

    private static int DataCodewords(int ver) => RawDataModules(ver) / 8 - EccPerBlockM[ver] * BlocksM[ver];

    private void Set(int x, int y, bool dark) { modules[y, x] = dark; isFunction[y, x] = true; }

    private void DrawFunctionPatterns()
    {
        for (int i = 0; i < Size; i++) { Set(6, i, i % 2 == 0); Set(i, 6, i % 2 == 0); }
        DrawFinder(3, 3); DrawFinder(Size - 4, 3); DrawFinder(3, Size - 4);
        var pos = AlignmentPositions();
        int n = pos.Length;
        for (int i = 0; i < n; i++)
            for (int j = 0; j < n; j++)
                if (!(i == 0 && j == 0 || i == 0 && j == n - 1 || i == n - 1 && j == 0))
                    for (int dy = -2; dy <= 2; dy++)
                        for (int dx = -2; dx <= 2; dx++)
                            Set(pos[i] + dx, pos[j] + dy, Math.Max(Math.Abs(dx), Math.Abs(dy)) != 1);
        DrawFormatBits(0);
        if (Version >= 7)
        {
            int rem = Version;
            for (int i = 0; i < 12; i++) rem = (rem << 1) ^ ((rem >> 11) * 0x1F25);
            int bits = Version << 12 | rem;
            for (int i = 0; i < 18; i++)
            {
                bool bit = ((bits >> i) & 1) != 0;
                int a = Size - 11 + i % 3, b = i / 3;
                Set(a, b, bit); Set(b, a, bit);
            }
        }
    }

    private void DrawFinder(int x, int y)
    {
        for (int dy = -4; dy <= 4; dy++)
            for (int dx = -4; dx <= 4; dx++)
            {
                int d = Math.Max(Math.Abs(dx), Math.Abs(dy)), xx = x + dx, yy = y + dy;
                if (xx >= 0 && xx < Size && yy >= 0 && yy < Size) Set(xx, yy, d != 2 && d != 4);
            }
    }

    private int[] AlignmentPositions()
    {
        if (Version == 1) return Array.Empty<int>();
        int n = Version / 7 + 2;
        int step = (Version * 8 + n * 3 + 5) / (n * 4 - 4) * 2;
        var r = new int[n];
        r[0] = 6;
        for (int i = n - 1, p = Size - 7; i >= 1; i--, p -= step) r[i] = p;
        return r;
    }

    private void DrawFormatBits(int mask)
    {
        int data = 0 << 3 | mask;   // M 的格式位 = 00
        int rem = data;
        for (int i = 0; i < 10; i++) rem = (rem << 1) ^ ((rem >> 9) * 0x537);
        int bits = (data << 10 | rem) ^ 0x5412;
        bool B(int i) => ((bits >> i) & 1) != 0;
        for (int i = 0; i <= 5; i++) Set(8, i, B(i));
        Set(8, 7, B(6)); Set(8, 8, B(7)); Set(7, 8, B(8));
        for (int i = 9; i < 15; i++) Set(14 - i, 8, B(i));
        for (int i = 0; i < 8; i++) Set(Size - 1 - i, 8, B(i));
        for (int i = 8; i < 15; i++) Set(8, Size - 15 + i, B(i));
        Set(8, Size - 8, true);
    }

    private byte[] AddEccAndInterleave(byte[] data)
    {
        int blocks = BlocksM[Version], eccLen = EccPerBlockM[Version];
        int raw = RawDataModules(Version) / 8;
        int shortBlocks = blocks - raw % blocks, shortLen = raw / blocks;
        var div = RsDivisor(eccLen);
        var list = new List<byte[]>();
        for (int i = 0, k = 0; i < blocks; i++)
        {
            int len = shortLen - eccLen + (i < shortBlocks ? 0 : 1);
            var dat = data.Skip(k).Take(len).ToArray();
            k += len;
            var ecc = RsRemainder(dat, div);
            var block = new byte[shortLen + 1];
            Array.Copy(dat, block, dat.Length);
            Array.Copy(ecc, 0, block, block.Length - eccLen, eccLen);
            list.Add(block);
        }
        var result = new List<byte>();
        for (int i = 0; i < list[0].Length; i++)
            for (int j = 0; j < list.Count; j++)
                if (i != shortLen - eccLen || j >= shortBlocks) result.Add(list[j][i]);
        return result.ToArray();
    }

    private static byte[] RsDivisor(int degree)
    {
        var r = new byte[degree];
        r[degree - 1] = 1;
        int root = 1;
        for (int i = 0; i < degree; i++)
        {
            for (int j = 0; j < degree; j++)
            {
                r[j] = (byte)GfMul(r[j], root);
                if (j + 1 < degree) r[j] ^= r[j + 1];
            }
            root = GfMul(root, 0x02);
        }
        return r;
    }

    private static byte[] RsRemainder(byte[] data, byte[] div)
    {
        var r = new byte[div.Length];
        foreach (var b in data)
        {
            int factor = b ^ r[0];
            Array.Copy(r, 1, r, 0, r.Length - 1);
            r[^1] = 0;
            for (int i = 0; i < r.Length; i++) r[i] ^= (byte)GfMul(div[i], factor);
        }
        return r;
    }

    private static int GfMul(int x, int y)
    {
        int z = 0;
        for (int i = 7; i >= 0; i--)
        {
            z = (z << 1) ^ ((z >> 7) * 0x11D);
            z ^= ((y >> i) & 1) * x;
        }
        return z;
    }

    private void DrawCodewords(byte[] data)
    {
        int i = 0;
        for (int right = Size - 1; right >= 1; right -= 2)
        {
            if (right == 6) right = 5;
            for (int vert = 0; vert < Size; vert++)
                for (int j = 0; j < 2; j++)
                {
                    int x = right - j;
                    bool upward = ((right + 1) & 2) == 0;
                    int y = upward ? Size - 1 - vert : vert;
                    if (!isFunction[y, x] && i < data.Length * 8)
                    {
                        modules[y, x] = ((data[i >> 3] >> (7 - (i & 7))) & 1) != 0;
                        i++;
                    }
                }
        }
    }

    private void ApplyMask(int m)
    {
        for (int y = 0; y < Size; y++)
            for (int x = 0; x < Size; x++)
            {
                bool invert = m switch
                {
                    0 => (x + y) % 2 == 0,
                    1 => y % 2 == 0,
                    2 => x % 3 == 0,
                    3 => (x + y) % 3 == 0,
                    4 => (x / 3 + y / 2) % 2 == 0,
                    5 => x * y % 2 + x * y % 3 == 0,
                    6 => (x * y % 2 + x * y % 3) % 2 == 0,
                    _ => ((x + y) % 2 + x * y % 3) % 2 == 0,
                };
                if (invert && !isFunction[y, x]) modules[y, x] = !modules[y, x];
            }
    }

    /// 标准罚分：连成一串、2×2 方块、像定位块的图样、黑白比例
    private long Penalty()
    {
        long p = 0;
        for (int pass = 0; pass < 2; pass++)
            for (int a = 0; a < Size; a++)
            {
                int run = 1;
                for (int b = 1; b <= Size; b++)
                {
                    bool same = b < Size && Get(pass, a, b) == Get(pass, a, b - 1);
                    if (same) { run++; continue; }
                    if (run >= 5) p += 3 + run - 5;
                    run = 1;
                }
                for (int b = 0; b + 11 <= Size + 4; b++)
                {
                    // 1:1:3:1:1 图样，任一边有 4 格白
                    bool Dark(int k) => k >= 0 && k < Size && Get(pass, a, k);
                    bool core = Dark(b + 4) && !Dark(b + 5) && Dark(b + 6) && Dark(b + 7) && Dark(b + 8) && !Dark(b + 9) && Dark(b + 10);
                    if (!core) continue;
                    bool before = !Dark(b) && !Dark(b + 1) && !Dark(b + 2) && !Dark(b + 3);
                    bool after = !Dark(b + 11) && !Dark(b + 12) && !Dark(b + 13) && !Dark(b + 14);
                    if (before || after) p += 40;
                }
            }
        for (int y = 0; y < Size - 1; y++)
            for (int x = 0; x < Size - 1; x++)
            {
                bool c = modules[y, x];
                if (c == modules[y, x + 1] && c == modules[y + 1, x] && c == modules[y + 1, x + 1]) p += 3;
            }
        int dark = 0;
        foreach (var m in modules) if (m) dark++;
        int total = Size * Size;
        int k2 = (Math.Abs(dark * 20 - total * 10) + total - 1) / total - 1;
        p += Math.Max(0, k2) * 10;
        return p;
    }

    private bool Get(int pass, int a, int b) => pass == 0 ? modules[a, b] : modules[b, a];

    /// 画成图：每格 module 像素、四周 quiet 格白边；白底黑码（深色界面里也扫得出）
    public Bitmap ToBitmap(int module, int quiet = 4)
    {
        int n = (Size + quiet * 2) * module;
        var bmp = new Bitmap(n, n);
        using var g = Graphics.FromImage(bmp);
        g.Clear(Color.White);
        for (int y = 0; y < Size; y++)
            for (int x = 0; x < Size; x++)
                if (modules[y, x]) g.FillRectangle(Brushes.Black, (x + quiet) * module, (y + quiet) * module, module, module);
        return bmp;
    }
}
