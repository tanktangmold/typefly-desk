using System.Diagnostics;
using System.Runtime.InteropServices;
using Microsoft.Win32;

namespace TypeflyGuide;

/// 小飞听你说话（12-18 起）：和 Typefly 输入法的「按住说话」同一个本机识别（Asr.cs，whisper small），
/// 不再用 Windows 自己的语音识别、也不再按 Win+H（用户：Windows 的听写小窗老弹出来、和输入法的语音打架，又慢又卡）。
/// 双击 Ctrl 的第二下一按下就开麦克风录进内存（不丢开头的两三个字），按住不放 = 说话，松开就认字、就问；
/// 点麦克风、提问框一打开就在听：说完停一下（约 1.3 秒没声音）就认字、就问；按回车、再点一下麦克风也是说完了。
/// 不定语言：中文、日文、英文、韩文……whisper 自己听出来。录音只在内存里，不存文件、不上传；日志只记秒数、字数、耗时
internal sealed class Voice
{
    /// 开始不了：给你看的话、能打开的设置页、要不要给「下载语音模型」
    public sealed record Problem(string Text, string? Url, bool OfferDownload);

    private Mic? mic;
    private bool hold;
    private System.Threading.Timer? watch;
    private long startedAt, lastLoudAt, spokeMs;
    private int stoppedFired;

    /// 说完了、停了一会儿（不是按住说的那种），或者很久没人说话：在别的线程上调用；true = 说过话（该认字、该问）
    public event Action<bool>? Stopped;

    public bool Listening { get; private set; }
    /// 最近 50 毫秒的音量（0～1）
    public float Level => mic?.Level ?? 0;
    /// 这一次说话的秒数（有声音的部分）
    public double SpokeSeconds => spokeMs / 1000.0;
    /// 上一次：按下到开始录音的毫秒数（一按下就开的麦克风是负的或很小）、录了几秒、认字花了多少毫秒
    public long OpenMs { get; private set; } = -1;
    public double AudioSeconds { get; private set; }
    public long AsrMs { get; private set; }

    // MARK: 一按下就开始录（和输入法 0.9.10 一样）：双击 Ctrl 的第二下一按下就在后台开麦克风；短按以后提问框一打开就在听，也接着用它

    private static readonly object earlyGate = new();
    private static Mic? earlyMic;
    private static long earlyAt;
    private static int earlyGen;
    private static ManualResetEventSlim? earlyReady;
    private static System.Threading.Timer? earlyDrop;

    /// 按下快捷键的那一刻：开麦克风、载入模型（都在后台）。3 秒内没人用就关掉
    public static void Prime()
    {
        if (!Ready) return;
        Asr.Preload();
        ManualResetEventSlim ready;
        int g;
        lock (earlyGate)
        {
            if (earlyMic != null || earlyReady is { IsSet: false }) return;   // 已经开着、正在开
            g = ++earlyGen;
            earlyReady = ready = new ManualResetEventSlim();
            earlyAt = Environment.TickCount64;
        }
        ThreadPool.QueueUserWorkItem(_ =>
        {
            Mic? m = null;
            try { m = Mic.Open(); } catch { }
            lock (earlyGate)
            {
                if (g == earlyGen) { earlyMic = m; m = null; }
            }
            m?.Dispose();
            ready.Set();
        });
        earlyDrop ??= new System.Threading.Timer(_ => { if (Environment.TickCount64 - earlyAt > 2900) DropEarly(); }, null, Timeout.Infinite, Timeout.Infinite);
        earlyDrop.Change(3000, Timeout.Infinite);
    }

    /// 不用了（短按关掉了向导）：一按下就开的麦克风关掉，录的丢掉
    public static void DropEarly()
    {
        Mic? m;
        lock (earlyGate) { earlyGen++; m = earlyMic; earlyMic = null; earlyReady = null; }
        if (m != null) ThreadPool.QueueUserWorkItem(_ => m.Dispose());
    }

    /// 开始听时取走一按下就开的麦克风（还在开就等一会儿）
    private static (Mic? Mic, long OpenedMs) TakeEarly()
    {
        ManualResetEventSlim? r;
        lock (earlyGate) r = earlyReady;
        r?.Wait(1500);
        lock (earlyGate)
        {
            var m = earlyMic;
            long ms = m != null ? m.OpenedAt - earlyAt : -1;
            earlyMic = null; earlyReady = null; earlyGen++;
            return (m, ms);
        }
    }

    // MARK: 听

    /// 模型下好了、识别库找得到
    public static bool Ready => ReadyForTest ?? (Asr.Downloaded && Asr.LibraryReady);
    /// 测试用：假装模型没下
    public static bool? ReadyForTest;

    /// 开始听（hold：按住说的，松开才算说完）。开始不了时返回原因
    public async Task<Problem?> StartAsync(bool hold)
    {
        await CancelAsync();
        if (!Asr.LibraryReady)
        {
            DropEarly();
            return new Problem(L.T("找不到语音识别的文件（typefly_asr.dll）：重新安装 Typefly Desk，或者装上 Typefly AI 键盘。先打字问吧。"), null, false);
        }
        if (!Asr.Downloaded)
        {
            DropEarly();
            return Asr.Downloading
                ? new Problem(L.F("语音模型正在下载（{0}%），下好就能说话提问。先打字问吧。", (int)(Math.Max(0, Asr.Progress) * 100)), null, false)
                : new Problem(L.F("说话提问要先下载语音模型（约 {0} MB，只下一次，和 Typefly 输入法共用）。认字在这台电脑上做，不上传。", Asr.SizeMB), null, true);
        }
        if (MicrophoneAllowed() == false)
        {
            DropEarly();
            return new Problem(L.T("Windows 不让桌面程序用麦克风：设置 › 隐私和安全性 › 麦克风，打开「麦克风访问」和「让桌面应用访问你的麦克风」。"), "ms-settings:privacy-microphone", false);
        }
        Asr.Preload();
        this.hold = hold;
        var (m, openedMs) = TakeEarly();
        if (m == null)
        {
            var t0 = Environment.TickCount64;
            try { m = await Task.Run(Mic.Open); }
            catch (Exception e)
            {
                Log.Write($"语音：麦克风开不起来（{e.Message}）");
                return new Problem(L.T("麦克风开不起来：看看是不是没插麦克风、被别的程序占着，或者在 设置 › 隐私和安全性 › 麦克风 里关了。"), "ms-settings:privacy-microphone", false);
            }
            openedMs = m.OpenedAt - t0;
        }
        mic = m;
        OpenMs = openedMs;
        startedAt = Environment.TickCount64;
        lastLoudAt = 0;
        spokeMs = 0;
        stoppedFired = 0;
        Listening = true;
        watch = new System.Threading.Timer(_ => Watch(), null, 50, 50);
        Log.Write($"语音：开始听（{(hold ? "按住说" : "说完停一下")}，开麦克风 {openedMs} ms）");
        return null;
    }

    /// 按住说的时候松开了：从按住改成「说完停一下」（语音还没开好你就松开了）
    public void ReleaseHold() => hold = false;
    public bool Holding => hold;

    /// 每 50 毫秒看一眼音量：说过话、又静了 1.3 秒就算说完（按住说的不算，松开才算）；60 秒没人说话就不听了
    private void Watch()
    {
        var m = mic;
        if (m == null || !Listening) return;
        long now = Environment.TickCount64;
        float lv = m.Level;
        if (lv > 0.045f)
        {
            if (lastLoudAt > 0 && now - lastLoudAt < 200) spokeMs += now - lastLoudAt;
            lastLoudAt = now;
        }
        bool spoke = spokeMs >= 250;
        if (!hold && spoke && now - lastLoudAt > 1300) Fire(true);
        else if (!hold && !spoke && now - startedAt > 60_000) Fire(false);
        else if (now - startedAt > 115_000) Fire(spoke);   // 最长两分钟
    }

    private void Fire(bool spoke)
    {
        if (Interlocked.Exchange(ref stoppedFired, 1) != 0) return;
        Stopped?.Invoke(spoke);
    }

    /// 说完了：停下来，在后台认字，返回认出的字（没听到说话是空的）
    public async Task<string> StopAsync()
    {
        var m = mic;
        if (m == null || !Listening) return "";
        Listening = false;
        StopWatch();
        mic = null;
        var sw = Stopwatch.StartNew();
        var text = await Task.Run(() =>
        {
            var pcm = m.Stop();
            AudioSeconds = pcm.Length / 16000.0;
            double peak = 0;
            foreach (var x in pcm) peak = Math.Max(peak, Math.Abs(x));
            if (AudioSeconds < 0.3 || peak < 0.02) return "";
            try { return Asr.Transcribe(pcm); }
            catch (Exception e) { Log.Write($"语音：识别出错（{e.GetType().Name}）"); return ""; }
            finally { Array.Clear(pcm); }
        });
        AsrMs = sw.ElapsedMilliseconds;
        Log.Write($"语音：{AudioSeconds:0.0} 秒，有声音 {SpokeSeconds:0.0} 秒，认字 {AsrMs} ms，{text.Length} 个字");
        return text;
    }

    /// 不问了（Esc、关掉向导、你开始打字）：录的丢掉
    public Task CancelAsync()
    {
        StopWatch();
        var m = mic;
        mic = null;
        Listening = false;
        if (m != null) ThreadPool.QueueUserWorkItem(_ => m.Dispose());
        return Task.CompletedTask;
    }

    private void StopWatch()
    {
        watch?.Dispose();
        watch = null;
    }

    // MARK: Windows 设置（只读）

    /// 桌面程序能不能用麦克风（不知道时 null）
    public static bool? MicrophoneAllowed()
    {
        const string store = @"Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\microphone";
        try
        {
            foreach (var (root, path) in new[] { (Registry.LocalMachine, store), (Registry.CurrentUser, store), (Registry.CurrentUser, store + @"\NonPackaged") })
            {
                using var k = root.OpenSubKey(path);
                if (k?.GetValue("Value") is string v && v.Equals("Deny", StringComparison.OrdinalIgnoreCase)) return false;
            }
            return true;
        }
        catch { return null; }
    }

    /// 以前的「以后都用 Win+H」（HKCU\Software\Typefly\Guide VoiceTyping）：12-18 起没有这条路了，开机时删掉
    public static void CleanUpOldSettings()
    {
        if (Log.IsTestCopy) return;
        try
        {
            using var k = Registry.CurrentUser.OpenSubKey(@"Software\Typefly\Guide", true);
            if (k?.GetValue("VoiceTyping") != null)
            {
                k.DeleteValue("VoiceTyping", false);
                Log.Write("语音：删掉了旧设置「以后都用 Windows 语音输入（Win+H）」");
            }
        }
        catch { }
    }
}

/// 麦克风：16 kHz 单声道 16 位（winmm waveIn，Windows 自带）。和输入法 helper/Voice.cs 里的一样。录到的声音只在内存里
internal sealed class Mic : IDisposable
{
    private const int Rate = 16000, BufferMs = 50, Buffers = 8, MaxSeconds = 120;
    private const uint WAVE_MAPPER = 0xFFFFFFFF, WHDR_DONE = 1;
    private IntPtr handle;
    private readonly IntPtr[] headers = new IntPtr[Buffers];
    private readonly List<short> samples = new(Rate * 10);
    private readonly Thread pump;
    private volatile bool running = true;
    private readonly object gate = new();
    private static readonly int HdrSize = Marshal.SizeOf<WAVEHDR>();

    /// 最近 50 毫秒的音量（0～1）
    public float Level { get; private set; }
    /// 开始录音的时间（TickCount64）
    public long OpenedAt { get; private set; }

    [StructLayout(LayoutKind.Sequential)]
    private struct WAVEFORMATEX { public ushort wFormatTag, nChannels; public uint nSamplesPerSec, nAvgBytesPerSec; public ushort nBlockAlign, wBitsPerSample, cbSize; }

    [StructLayout(LayoutKind.Sequential)]
    private struct WAVEHDR { public IntPtr lpData; public uint dwBufferLength, dwBytesRecorded; public IntPtr dwUser; public uint dwFlags, dwLoops; public IntPtr lpNext, reserved; }

    public static Mic Open() => new();

    private Mic()
    {
        var fmt = new WAVEFORMATEX { wFormatTag = 1, nChannels = 1, nSamplesPerSec = Rate, nAvgBytesPerSec = Rate * 2, nBlockAlign = 2, wBitsPerSample = 16 };
        int r = waveInOpen(out handle, WAVE_MAPPER, ref fmt, IntPtr.Zero, IntPtr.Zero, 0);
        if (r != 0) throw new InvalidOperationException($"waveInOpen {r}");
        int bytes = Rate * 2 * BufferMs / 1000;
        for (int i = 0; i < Buffers; i++)
        {
            var hdr = new WAVEHDR { lpData = Marshal.AllocHGlobal(bytes), dwBufferLength = (uint)bytes };
            headers[i] = Marshal.AllocHGlobal(HdrSize);
            Marshal.StructureToPtr(hdr, headers[i], false);
            waveInPrepareHeader(handle, headers[i], HdrSize);
            waveInAddBuffer(handle, headers[i], HdrSize);
        }
        r = waveInStart(handle);
        if (r != 0) { Close(); throw new InvalidOperationException($"waveInStart {r}"); }
        OpenedAt = Environment.TickCount64;
        pump = new Thread(Pump) { IsBackground = true, Name = "desk-mic" };
        pump.Start();
    }

    private void Pump()
    {
        while (running)
        {
            Collect(true);
            Thread.Sleep(15);
        }
    }

    private void Collect(bool requeue)
    {
        lock (gate)
        {
            if (handle == IntPtr.Zero) return;
            foreach (var h in headers)
            {
                var hdr = Marshal.PtrToStructure<WAVEHDR>(h);
                if ((hdr.dwFlags & WHDR_DONE) == 0) continue;
                int n = (int)hdr.dwBytesRecorded / 2;
                double sum = 0;
                for (int i = 0; i < n; i++)
                {
                    short s = Marshal.ReadInt16(hdr.lpData, i * 2);
                    if (samples.Count < Rate * MaxSeconds) samples.Add(s);
                    sum += (double)s * s;
                }
                if (n > 0) Level = (float)Math.Min(1, Math.Sqrt(sum / n) / 6000);
                if (!requeue) continue;
                hdr.dwFlags &= ~WHDR_DONE;
                hdr.dwBytesRecorded = 0;
                Marshal.StructureToPtr(hdr, h, false);
                waveInAddBuffer(handle, h, HdrSize);
            }
        }
    }

    /// 停下，回录到的声音（-1～1）
    public float[] Stop()
    {
        running = false;
        lock (gate)
        {
            if (handle != IntPtr.Zero) waveInReset(handle);
        }
        Collect(false);
        Close();
        float[] pcm;
        lock (gate)
        {
            pcm = new float[samples.Count];
            for (int i = 0; i < pcm.Length; i++) pcm[i] = samples[i] / 32768f;
            samples.Clear();
        }
        return pcm;
    }

    private void Close()
    {
        lock (gate)
        {
            if (handle == IntPtr.Zero) return;
            waveInReset(handle);
            foreach (var h in headers)
            {
                if (h == IntPtr.Zero) continue;
                waveInUnprepareHeader(handle, h, HdrSize);
                var hdr = Marshal.PtrToStructure<WAVEHDR>(h);
                Marshal.FreeHGlobal(hdr.lpData);
                Marshal.FreeHGlobal(h);
            }
            Array.Clear(headers);
            waveInClose(handle);
            handle = IntPtr.Zero;
        }
    }

    public void Dispose()
    {
        running = false;
        Close();
        lock (gate) samples.Clear();
    }

    [DllImport("winmm.dll")] private static extern int waveInOpen(out IntPtr h, uint device, ref WAVEFORMATEX fmt, IntPtr callback, IntPtr instance, uint flags);
    [DllImport("winmm.dll")] private static extern int waveInPrepareHeader(IntPtr h, IntPtr hdr, int size);
    [DllImport("winmm.dll")] private static extern int waveInUnprepareHeader(IntPtr h, IntPtr hdr, int size);
    [DllImport("winmm.dll")] private static extern int waveInAddBuffer(IntPtr h, IntPtr hdr, int size);
    [DllImport("winmm.dll")] private static extern int waveInStart(IntPtr h);
    [DllImport("winmm.dll")] private static extern int waveInReset(IntPtr h);
    [DllImport("winmm.dll")] private static extern int waveInClose(IntPtr h);
}
