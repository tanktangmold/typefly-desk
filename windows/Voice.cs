using System.Text;
using Microsoft.Win32;
using Windows.Globalization;
using Windows.Media.SpeechRecognition;

namespace TypeflyGuide;

/// 语音提问：按住 Ctrl+Alt+G 说、松开就问，或者点提问框里的麦克风。
/// 用 Windows 自带的语音识别（和 Win+H 一样是联机识别：说的话交给微软的语音服务转成文字）。
/// 只在你按着键、或者点了麦克风以后才开麦克风；不录音、不保存，日志里只记字数
internal sealed class Voice
{
    private SpeechRecognizer? rec;
    private readonly StringBuilder heard = new();
    private string partial = "";
    private TaskCompletionSource? completed;

    /// 说到现在听到的字（边说边变；在别的线程上调用）
    public event Action<string>? TextChanged;
    /// 识别自己停了、重新开也开不起来（在别的线程上调用）：界面别再显示「在听」
    public event Action? Stopped;
    private int restarts;
    /// 这一次听到的（给日志用：只记次数，不记字）
    public int Hypotheses { get; private set; }
    public int Restarts => restarts;
    public bool Listening { get; private set; }

    public string Heard
    {
        get { lock (heard) return (heard + partial).Trim(); }
    }

    /// 这台电脑上向导自己的语音识别用不了（联机语音识别没开等）：这次运行里直接用 Windows 语音输入（Win+H），不再试
    public static bool UseVoiceTyping { get; private set; } = Prefs.VoiceTyping;

    /// 有声音、识别却一个字都出不来（你那台笔记本上就是这样，Win+H 却能用）：改用 Windows 语音输入，并且记住
    public static void PreferVoiceTyping()
    {
        UseVoiceTyping = true;
        Prefs.VoiceTyping = true;
    }

    /// 你在设置里打开了联机语音识别：再试一次向导自己的语音识别
    public static void RetryOwnRecognizer()
    {
        if (OnlineSpeechOn() == true) UseVoiceTyping = false;
    }

    /// 开始听。开始不了时返回原因（给你看的话）和能打开的设置页；返回以后 UseVoiceTyping 说明要不要改用 Win+H
    public async Task<(string Text, string? Url)?> StartAsync()
    {
        await CancelAsync();
        lock (heard) { heard.Clear(); partial = ""; }
        Hypotheses = 0;
        restarts = 0;
        if (UseVoiceTyping) return (L.T("用 Windows 语音输入"), null);
        if (OnlineSpeechOn() == false)
        {
            UseVoiceTyping = true;
            Log.Write("语音：联机语音识别没开，改用 Windows 语音输入");
            return (L.T("要先打开 Windows 的「联机语音识别」：设置 › 隐私和安全性 › 语音。"), "ms-settings:privacy-speech");
        }
        if (MicrophoneAllowed() == false)
            return (L.T("Windows 不让桌面程序用麦克风：设置 › 隐私和安全性 › 麦克风，打开「麦克风访问」和「让桌面应用访问你的麦克风」。"), "ms-settings:privacy-microphone");
        try
        {
            var lang = PickLanguage();
            rec = lang != null ? new SpeechRecognizer(lang) : new SpeechRecognizer();
            rec.Constraints.Add(new SpeechRecognitionTopicConstraint(SpeechRecognitionScenario.Dictation, "question"));
            // 默认 5 秒内没听到说话就自己停（TimeoutExceeded），可人常常想一想才开口：等久一点；说着说着停一下也不停
            try
            {
                rec.Timeouts.InitialSilenceTimeout = TimeSpan.FromSeconds(60);
                rec.Timeouts.BabbleTimeout = TimeSpan.Zero;
                rec.Timeouts.EndSilenceTimeout = TimeSpan.FromSeconds(1.2);
            }
            catch (Exception e) { Log.Write($"语音：设不了等待时间 0x{e.HResult:X8}"); }
            var compiled = await rec.CompileConstraintsAsync();
            if (compiled.Status != SpeechRecognitionResultStatus.Success)
            {
                Log.Write($"语音：准备不了（{compiled.Status}），改用 Windows 语音输入");
                Close();
                UseVoiceTyping = true;
                return compiled.Status == SpeechRecognitionResultStatus.TopicLanguageNotSupported
                    ? (L.T("这台电脑的语音识别还不支持这种语言：设置 › 时间和语言 › 语音，装上语音包。"), "ms-settings:speech")
                    : (L.T("语音识别准备不了，先打字问吧。"), null);
            }
            var r = rec;
            r.HypothesisGenerated += (_, e) =>
            {
                lock (heard) partial = e.Hypothesis.Text;
                Hypotheses++;
                TextChanged?.Invoke(Heard);
            };
            r.ContinuousRecognitionSession.ResultGenerated += (_, e) =>
            {
                lock (heard)
                {
                    if (e.Result.Status == SpeechRecognitionResultStatus.Success && e.Result.Confidence != SpeechRecognitionConfidence.Rejected)
                        heard.Append(e.Result.Text);
                    partial = "";
                }
                TextChanged?.Invoke(Heard);
            };
            var done = completed = new TaskCompletionSource();
            r.ContinuousRecognitionSession.Completed += async (_, e) =>
            {
                if (e.Status is not (SpeechRecognitionResultStatus.Success or SpeechRecognitionResultStatus.UserCanceled))
                    Log.Write($"语音：停了（{e.Status}）");
                // 你还没说完（还没松开、还没按回车）它就自己停了（没听到说话、静了一会儿）：接着听，不让界面上的「在听」变成空话
                if (Listening && rec == r && e.Status != SpeechRecognitionResultStatus.UserCanceled && restarts < 30)
                {
                    restarts++;
                    try
                    {
                        lock (heard) { if (partial.Length > 0) { heard.Append(partial); partial = ""; } }
                        await r.ContinuousRecognitionSession.StartAsync(SpeechContinuousRecognitionMode.Default);
                        Log.Write($"语音：自己停了，接着听（第 {restarts} 次）");
                        return;
                    }
                    catch (Exception x) { Log.Write($"语音：接着听开不起来 0x{x.HResult:X8}"); }
                }
                bool was = Listening && rec == r;
                done.TrySetResult();
                if (was) { Listening = false; Stopped?.Invoke(); }
            };
            r.ContinuousRecognitionSession.AutoStopSilenceTimeout = TimeSpan.FromSeconds(30);
            await r.ContinuousRecognitionSession.StartAsync(SpeechContinuousRecognitionMode.Default);
            Listening = true;
            Log.Write($"语音：开始听（{r.CurrentLanguage.LanguageTag}）");
            return null;
        }
        catch (Exception e)
        {
            Log.Write($"语音：开始不了 0x{e.HResult:X8}，改用 Windows 语音输入");
            Close();
            UseVoiceTyping = true;
            return Explain(e);
        }
    }

    /// 说完了：停下来，等最后一段话转成字，返回听到的全部
    public async Task<string> StopAsync()
    {
        if (rec == null || !Listening) return Heard;
        Listening = false;
        try
        {
            await rec.ContinuousRecognitionSession.StopAsync();
            if (completed != null) await Task.WhenAny(completed.Task, Task.Delay(2500));
        }
        catch (InvalidOperationException) { }   // 已经自己停了：听到的照样拿
        catch (Exception e) { Log.Write($"语音：停下时出错 0x{e.HResult:X8}"); }
        var text = Heard;
        Close();
        return text;
    }

    /// 不问了（Esc、关掉向导）：听到的不要了
    public async Task CancelAsync()
    {
        if (rec == null) return;
        bool was = Listening;
        Listening = false;
        if (was)
        {
            try { await rec.ContinuousRecognitionSession.CancelAsync(); }
            catch (InvalidOperationException) { }   // 0x80131509：它已经自己停了，不用再取消
            catch (Exception e) { Log.Write($"语音：取消时出错 0x{e.HResult:X8}"); }
        }
        Close();
    }

    private void Close()
    {
        try { rec?.Dispose(); } catch { }
        rec = null;
        completed = null;
    }

    /// 你在 Windows 设置里选的语音语言；它不能听写时用中文
    private static Language? PickLanguage()
    {
        var supported = SpeechRecognizer.SupportedTopicLanguages.ToList();
        var sys = SpeechRecognizer.SystemSpeechLanguage;
        if (sys != null && supported.Any(l => l.LanguageTag == sys.LanguageTag)) return sys;
        return supported.FirstOrDefault(l => l.LanguageTag.StartsWith("zh", StringComparison.OrdinalIgnoreCase)) ?? sys;
    }

    private static (string, string?) Explain(Exception e) => (uint)e.HResult switch
    {
        0x80045509 => (L.T("要先打开 Windows 的「联机语音识别」（Win+H 语音输入也要它）：设置 › 隐私和安全性 › 语音。"), "ms-settings:privacy-speech"),
        0x80070005 => (L.T("Windows 不让桌面程序用麦克风：设置 › 隐私和安全性 › 麦克风，打开「麦克风访问」和「让桌面应用访问你的麦克风」。"), "ms-settings:privacy-microphone"),
        _ => (L.F("语音识别用不了（错误 0x{0:X8}）：看看麦克风插好了没有，或者先打字问。", e.HResult), "ms-settings:sound"),
    };

    // MARK: 退路：Windows 语音输入（Win+H）

    /// 向导自己的语音识别用不了时：在提问框里替你按 Win+H，用 Windows 自带的语音输入往框里打字（和你自己按 Win+H 一样）。
    /// 问出去、关掉向导前，它的小窗还开着就再按一次 Win+H 关掉，免得它接着往别的程序里打字
    internal static class Typing
    {
        private static HashSet<IntPtr> before = new();
        public static bool Opened { get; private set; }

        public static void Open()
        {
            before = HostWindows();
            AutoClick.PressWinH();
            Opened = true;
            Log.Write("语音：在提问框里打开 Windows 语音输入（Win+H）");
        }

        public static void Close()
        {
            if (!Opened) return;
            Opened = false;
            var now = HostWindows();
            now.ExceptWith(before);
            if (now.Count == 0) return;   // 它已经自己收起来了
            AutoClick.PressWinH();
            Log.Write("语音：关掉 Windows 语音输入");
        }

        /// Windows 语音输入的小窗属于 TextInputHost（Windows 输入体验）
        private static HashSet<IntPtr> HostWindows()
        {
            var set = new HashSet<IntPtr>();
            uint host = 0;
            try { host = (uint)(System.Diagnostics.Process.GetProcessesByName("TextInputHost").FirstOrDefault()?.Id ?? 0); } catch { }
            if (host == 0) return set;
            Native.EnumWindows((h, _) =>
            {
                if (Native.IsWindowVisible(h) && !Native.IsCloaked(h) && Native.ProcessOf(h) == host &&
                    Native.VisibleBounds(h) is { Width: > 0, Height: > 0 }) set.Add(h);
                return true;
            }, IntPtr.Zero);
            return set;
        }
    }

    // MARK: Windows 设置里的开关（只读）

    /// 「联机语音识别」开了没有（不知道时 null）
    public static bool? OnlineSpeechOn()
    {
        try
        {
            using var k = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Speech_OneCore\Settings\OnlineSpeechPrivacy");
            return k?.GetValue("HasAccepted") is int v ? v == 1 : null;
        }
        catch { return null; }
    }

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

    /// 自测用：语音识别能不能用（不开麦克风）
    public static async Task<string> ProbeAsync()
    {
        var parts = new List<string>();
        try
        {
            parts.Add("系统语音语言 " + (SpeechRecognizer.SystemSpeechLanguage?.LanguageTag ?? "无"));
            parts.Add("能听写 " + string.Join(", ", SpeechRecognizer.SupportedTopicLanguages.Select(l => l.LanguageTag)));
            var lang = PickLanguage();
            using var r = lang != null ? new SpeechRecognizer(lang) : new SpeechRecognizer();
            r.Constraints.Add(new SpeechRecognitionTopicConstraint(SpeechRecognitionScenario.Dictation, "question"));
            var compiled = await r.CompileConstraintsAsync();
            parts.Add($"用 {r.CurrentLanguage.LanguageTag} 准备听写：{compiled.Status}");
        }
        catch (Exception e) { parts.Add($"出错 0x{e.HResult:X8}"); }
        parts.Add("联机语音识别 " + (OnlineSpeechOn() switch { true => "开", false => "关", null => "看不出" }));
        parts.Add("桌面程序用麦克风 " + (MicrophoneAllowed() switch { true => "可以", false => "不行", null => "看不出" }));
        return string.Join("；", parts);
    }
}
