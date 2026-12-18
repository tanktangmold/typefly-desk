using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;

namespace TypeflyGuide;

/// 小飞听你说话：和 Typefly 输入法的「按住说话」用同一个本机识别（whisper.cpp small，MIT）。
/// 代码抄自 WindowsIME/helper/Asr.cs（向导是单独的 exe）；模型文件和输入法共用同一个（%LOCALAPPDATA%\Typefly\models\ggml-small.bin），不下两次。
/// 识别库 typefly_asr.dll（AVX2）/ typefly_asr_sse.dll（老 CPU）：先找向导自己旁边的，没有就用输入法装好的那一份。
/// 不定语言：whisper 自己听出是中文、日文、英文、韩文……；界面是简体中文时，听出的中文换成简体。
/// 录音只在内存里，不存文件、不上传；识别出的字不写日志
internal static class Asr
{
    internal sealed record Model(string File, string[] Urls, long Bytes, string Sha256, string Name);

    /// 和输入法一样的模型、一样的三个下载地址（中国大陆常连不上 huggingface.co），都核对同一个 sha256
    public static readonly Model Current = new(
        "ggml-small.bin",
        new[]
        {
            "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small.bin",
            "https://hf-mirror.com/ggerganov/whisper.cpp/resolve/main/ggml-small.bin",
            "https://modelscope.cn/api/v1/models/cjc1887415157/whisper.cpp/repo?Revision=master&FilePath=ggml-small.bin",
        },
        487_601_967,
        "1be3a9b2063867b937e64e2ec7483364a79917e157fa98c5d94b5c1fffea987b",
        "Whisper small");

    public static string Host(string url) => new Uri(url).Host;

    /// 和输入法同一个文件夹（不看向导测试用的那一份 appdata：模型只读，测试也用你已经下好的）
    public static string Folder => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Typefly", "models");
    public static string ModelPath => Path.Combine(Folder, Current.File);
    public static bool Downloaded => File.Exists(ModelPath);
    public static int SizeMB => (int)(Current.Bytes / 1_000_000);

    // MARK: 下载（提问框里、设置里的「下载语音模型」）

    private static CancellationTokenSource? downloading;
    public static bool Downloading => downloading != null;
    /// 0～1；没在下载时 -1
    public static double Progress { get; private set; } = -1;
    /// 下载开始、进度、下完、删掉（在别的线程上调用）
    public static event Action? Changed;
    public static string? LastError { get; private set; }

    public static async Task DownloadAsync()
    {
        if (downloading != null || Downloaded) return;
        var cts = downloading = new CancellationTokenSource();
        Progress = 0;
        LastError = null;
        Changed?.Invoke();
        var part = ModelPath + ".desk.part";   // 输入法同时在下时不打架（它用 .part）
        var sw = System.Diagnostics.Stopwatch.StartNew();
        var tried = new List<string>();
        try
        {
            Directory.CreateDirectory(Folder);
            using var http = new HttpClient { Timeout = Timeout.InfiniteTimeSpan };
            http.DefaultRequestHeaders.UserAgent.ParseAdd("TypeflyDesk/" + Program.Version);
            using var sha = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
            var done = new long[1];
            File.Delete(part);
            foreach (var url in Current.Urls)
            {
                tried.Add(Host(url));
                try
                {
                    await FetchFrom(http, url, part, sha, done, cts.Token);
                    if (done[0] >= Current.Bytes) break;
                }
                catch (Exception e) when (e is not OperationCanceledException || !cts.IsCancellationRequested)
                {
                    Log.Write($"语音模型：{Host(url)} 没下成（{e.GetType().Name}，已下 {done[0] / 1_000_000} MB），换下一个地址");
                }
                if (Downloaded) break;   // 输入法那边先下好了
            }
            if (!Downloaded)
            {
                if (done[0] < Current.Bytes) throw new HttpRequestException("all sources failed");
                var hash = Convert.ToHexString(sha.GetHashAndReset()).ToLowerInvariant();
                if (hash != Current.Sha256)
                {
                    TryDelete(part);
                    Log.Write("语音模型：下载完校验不对，删掉了");
                    throw new InvalidDataException(L.T("下载的文件不完整，请再下一次"));
                }
                File.Move(part, ModelPath, true);
                Log.Write($"语音模型：下载好了（{done[0] / 1_000_000} MB，{sw.Elapsed.TotalSeconds:0} 秒，sha256 对）");
            }
            TryDelete(part);
        }
        catch (OperationCanceledException)
        {
            TryDelete(part);
            Log.Write("语音模型：取消下载");
        }
        catch (Exception e)
        {
            TryDelete(part);
            Log.Write($"语音模型：下载没成（{e.GetType().Name}，试过 {string.Join("、", tried)}）");
            LastError = e is InvalidDataException ? e.Message
                : L.F("{0} 都连不上：检查网络（或代理）后再试", string.Join("、", Current.Urls.Select(Host)));
        }
        finally
        {
            downloading = null;
            Progress = -1;
            Changed?.Invoke();
        }
    }

    /// 从一个地址下（已经下了一部分就要后面的）。20 秒连不上、或 30 秒一点没收到就算这个地址不行
    private static async Task FetchFrom(HttpClient http, string url, string part, IncrementalHash sha, long[] done, CancellationToken cancel)
    {
        long from = done[0];
        using var connect = CancellationTokenSource.CreateLinkedTokenSource(cancel);
        connect.CancelAfter(20000);
        using var req = new HttpRequestMessage(HttpMethod.Get, url);
        if (from > 0) req.Headers.Range = new System.Net.Http.Headers.RangeHeaderValue(from, null);
        using var resp = await http.SendAsync(req, HttpCompletionOption.ResponseHeadersRead, connect.Token);
        resp.EnsureSuccessStatusCode();
        if (from > 0 && resp.StatusCode != System.Net.HttpStatusCode.PartialContent) throw new HttpRequestException("no range");
        long total = Current.Bytes;
        await using var src = await resp.Content.ReadAsStreamAsync(cancel);
        await using var dst = new FileStream(part, FileMode.Append, FileAccess.Write, FileShare.None, 1 << 20, true);
        var buf = new byte[1 << 20];
        long shown = from;
        while (true)
        {
            using var stall = CancellationTokenSource.CreateLinkedTokenSource(cancel);
            stall.CancelAfter(30000);
            int n = await src.ReadAsync(buf, stall.Token);
            if (n <= 0) break;
            await dst.WriteAsync(buf.AsMemory(0, n), cancel);
            sha.AppendData(buf, 0, n);
            done[0] += n;
            if (done[0] - shown > total / 200) { shown = done[0]; Progress = Math.Min(0.999, (double)done[0] / total); Changed?.Invoke(); }
        }
    }

    public static void CancelDownload() => downloading?.Cancel();

    private static void TryDelete(string path) { try { if (File.Exists(path)) File.Delete(path); } catch { } }

    // MARK: 识别库

    private static readonly object Gate = new();
    private static IntPtr ctx;
    private static System.Threading.Timer? idle;
    private static bool resolverSet;

    /// 识别库在哪（找不到是 null）：向导自己旁边 → 装好的 Typefly 输入法旁边
    public static string? LibraryFolder()
    {
        var file = LibraryFile;
        foreach (var dir in new[] { AppContext.BaseDirectory, ImeFolder() })
            if (dir != null && File.Exists(Path.Combine(dir, file))) return dir;
        return null;
    }

    private static string LibraryFile => System.Runtime.Intrinsics.X86.Avx2.IsSupported && System.Runtime.Intrinsics.X86.Fma.IsSupported ? "typefly_asr.dll" : "typefly_asr_sse.dll";

    private static string? ImeFolder()
    {
        try { return HostAI.HostExe() is { } exe ? Path.GetDirectoryName(exe) : null; } catch { return null; }
    }

    public static bool LibraryReady => LibraryFolder() != null;

    private static void UseRightDll()
    {
        if (resolverSet) return;
        resolverSet = true;
        try
        {
            NativeLibrary.SetDllImportResolver(typeof(Asr).Assembly, (name, asm, path) =>
            {
                if (name != "typefly_asr.dll") return IntPtr.Zero;
                var dir = LibraryFolder();
                return dir != null && NativeLibrary.TryLoad(Path.Combine(dir, LibraryFile), out var h) ? h : IntPtr.Zero;
            });
        }
        catch { }
    }

    /// 开始听的时候就在后台载入（说话的工夫载好）；10 分钟没用放掉内存
    public static void Preload()
    {
        if (ctx != IntPtr.Zero || !Downloaded || !LibraryReady) return;
        ThreadPool.QueueUserWorkItem(_ => { try { lock (Gate) Load(ModelPath); } catch (Exception e) { Log.Write($"语音模型：载入出错 {e.GetType().Name}"); } });
    }

    public static bool Loaded => ctx != IntPtr.Zero;

    private static void Load(string model)
    {
        UseRightDll();
        if (ctx != IntPtr.Zero || !File.Exists(model)) return;
        var sw = System.Diagnostics.Stopwatch.StartNew();
        ctx = tfasr_load(model, Threads, 0);
        Log.Write(ctx == IntPtr.Zero ? "语音模型：载入失败" : $"语音模型：载入 {sw.ElapsedMilliseconds} ms（{Threads} 线程）");
    }

    /// 实测 6 比 8 快（多了会用上慢的能效核）
    public static int Threads => Math.Clamp(Environment.ProcessorCount / 2, 2, 6);

    /// pcm：16 kHz 单声道，-1～1。不定语言（whisper 自己听），回识别出的字；没听到回空
    public static string Transcribe(float[] pcm)
    {
        lock (Gate)
        {
            Load(ModelPath);
            if (ctx == IntPtr.Zero) throw new InvalidOperationException(L.T("语音模型载入不了，请在设置里删掉再重新下载"));
            pcm = Trim(pcm);
            var buf = new byte[16 * 1024];
            int n = tfasr_run(ctx, pcm, pcm.Length, "auto", "", AudioCtx(pcm.Length), buf, buf.Length);
            idle ??= new System.Threading.Timer(_ => Unload(), null, Timeout.Infinite, Timeout.Infinite);
            idle.Change(600_000, Timeout.Infinite);
            if (n < 0) throw new InvalidOperationException(L.T("识别出错了"));
            return Clean(Encoding.UTF8.GetString(buf, 0, n).Trim());
        }
    }

    /// 编码器只看说话那么长（加一点余量），短句快很多；30 秒以上照整段
    public static int AudioCtx(int samples) => Math.Min(1500, (int)Math.Ceiling(samples / 16000.0 * 50) + 128);

    /// 去掉开头、结尾的静音（留 0.2 秒）：少算一截，也少出「谢谢观看」这种凭空的字
    public static float[] Trim(float[] pcm)
    {
        const int frame = 320;   // 20 毫秒
        int frames = pcm.Length / frame;
        if (frames < 10) return pcm;
        var rms = new double[frames];
        double peak = 0;
        for (int f = 0; f < frames; f++)
        {
            double sum = 0;
            for (int i = f * frame; i < (f + 1) * frame; i++) sum += pcm[i] * pcm[i];
            rms[f] = Math.Sqrt(sum / frame);
            peak = Math.Max(peak, rms[f]);
        }
        double gate = Math.Max(0.005, peak * 0.08);
        int first = Array.FindIndex(rms, x => x > gate), last = Array.FindLastIndex(rms, x => x > gate);
        if (first < 0) return pcm;
        int a = Math.Max(0, (first - 10) * frame), b = Math.Min(pcm.Length, (last + 11) * frame);
        return b - a >= pcm.Length - frame ? pcm : pcm[a..b];
    }

    /// whisper 在没有话的地方偶尔凭空写的几句（字幕组的落款这类）：整句是这种就当没听到
    private static readonly string[] Phantoms =
    {
        "谢谢观看", "謝謝觀看", "感谢观看", "請不吝點贊", "请不吝点赞", "字幕由", "字幕志愿者", "ご視聴ありがとうございました", "Thanks for watching", "Thank you for watching",
    };

    /// 听出来的中文：界面是简体（或者跟系统、系统是简体）时换成简体；日文、韩文不动
    public static string Clean(string text)
    {
        var t = text.Trim();
        if (t.Length == 0) return "";
        if (Phantoms.Any(p => t.Replace(" ", "").Trim('。', '.', '！', '!').Equals(p, StringComparison.OrdinalIgnoreCase))) return "";
        bool han = t.Any(c => c is >= '一' and <= '鿿');
        bool kana = t.Any(c => c is >= '぀' and <= 'ヿ');
        bool hangul = t.Any(c => c is >= '가' and <= '힯');
        if (han && !kana && !hangul && L.Language != "zh-Hant") t = ToSimplified(t);
        return t;
    }

    /// 繁体 → 简体（Windows 自带的 LCMapStringEx）
    public static string ToSimplified(string s)
    {
        const uint LCMAP_SIMPLIFIED_CHINESE = 0x02000000;
        try
        {
            int n = LCMapStringEx("zh-CN", LCMAP_SIMPLIFIED_CHINESE, s, s.Length, null, 0, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero);
            if (n <= 0) return s;
            var buf = new char[n];
            n = LCMapStringEx("zh-CN", LCMAP_SIMPLIFIED_CHINESE, s, s.Length, buf, n, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero);
            return n > 0 ? new string(buf, 0, n) : s;
        }
        catch { return s; }
    }

    public static void Unload()
    {
        lock (Gate)
        {
            if (ctx == IntPtr.Zero) return;
            tfasr_free(ctx);
            ctx = IntPtr.Zero;
            Log.Write("语音模型：10 分钟没用，放掉内存");
        }
    }

    /// 测试用：读 16 kHz 单声道 16 位 wav
    public static float[] ReadWav(string path)
    {
        var b = File.ReadAllBytes(path);
        int pos = 12;
        while (pos + 8 <= b.Length)
        {
            var id = Encoding.ASCII.GetString(b, pos, 4);
            int size = BitConverter.ToInt32(b, pos + 4);
            if (id == "data")
            {
                size = Math.Min(size, b.Length - pos - 8);
                var pcm = new float[size / 2];
                for (int i = 0; i < pcm.Length; i++) pcm[i] = BitConverter.ToInt16(b, pos + 8 + i * 2) / 32768f;
                return pcm;
            }
            pos += 8 + size + (size & 1);
        }
        return Array.Empty<float>();
    }

    [DllImport("typefly_asr.dll", CharSet = CharSet.Unicode)]
    private static extern IntPtr tfasr_load(string modelPath, int threads, int flags);

    [DllImport("typefly_asr.dll", CharSet = CharSet.Ansi)]
    private static extern int tfasr_run(IntPtr ctx, float[] pcm, int samples, string lang, [MarshalAs(UnmanagedType.LPUTF8Str)] string prompt, int audioCtx, byte[] output, int capacity);

    [DllImport("typefly_asr.dll")]
    private static extern void tfasr_free(IntPtr ctx);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
    private static extern int LCMapStringEx(string locale, uint flags, string src, int srcLen, [Out] char[]? dest, int destLen, IntPtr version, IntPtr reserved, IntPtr param);
}
