using Windows.Media.Core;
using Windows.Media.Playback;
using Windows.Media.SpeechSynthesis;

namespace TypeflyGuide;

/// Only a built-in, locally installed, Microsoft-signed voice. No speech file, SSML,
/// network service, microphone, replay queue, task details, or downloaded voices.
internal static class LocalReportSpeech
{
    private static CancellationTokenSource? current;
    public static bool Enabled
    {
        get => DeskPrefs.Flag("ReadTaskReport");
        set { DeskPrefs.Set("ReadTaskReport", value ? 1 : 0); if (!value) Cancel(); }
    }

    public static void Cancel()
    {
        var item = current;
        current = null;
        item?.Cancel();
    }

    public static void Read(string localizedStatus, string uiLanguage, Func<bool> stillVisible)
    {
        if (!Allowed() || !stillVisible()) return;
        Cancel();
        var request = new CancellationTokenSource(TimeSpan.FromSeconds(15));
        current = request;
        _ = Play(localizedStatus, uiLanguage, stillVisible, request);
    }

    private static bool Allowed() => Enabled && !Log.IsTestCopy && !Program.FixtureMode && Environment.UserInteractive
        && Native.OnInputDesktop(requireDefault: true);

    private static async Task Play(string localizedStatus, string uiLanguage, Func<bool> stillVisible, CancellationTokenSource request)
    {
        try
        {
            using var synth = new SpeechSynthesizer();
            // Match the visible string's language, or politely stay silent if no local voice is installed.
            string? wanted = uiLanguage switch { "zh-Hans" => "zh-CN", "zh-Hant" => "zh-TW", _ => null };
            string language = uiLanguage.Split('-')[0];
            var preferred = SpeechSynthesizer.AllVoices
                .Where(v => wanted is null
                    ? v.Language.Equals(uiLanguage, StringComparison.OrdinalIgnoreCase) || v.Language.StartsWith(language + "-", StringComparison.OrdinalIgnoreCase)
                    : v.Language.Equals(wanted, StringComparison.OrdinalIgnoreCase) ||
                      (uiLanguage == "zh-Hant" && v.Language.StartsWith("zh-Hant", StringComparison.OrdinalIgnoreCase)) ||
                      (uiLanguage == "zh-Hans" && v.Language.StartsWith("zh-Hans", StringComparison.OrdinalIgnoreCase)))
                .OrderByDescending(v => v.Language.Equals(wanted ?? uiLanguage, StringComparison.OrdinalIgnoreCase))
                .FirstOrDefault();
            if (preferred is null) return;
            synth.Voice = preferred;
            using var wav = await synth.SynthesizeTextToStreamAsync(localizedStatus);
            if (request.IsCancellationRequested || !Allowed() || !stillVisible()) return;
            using var source = MediaSource.CreateFromStream(wav, wav.ContentType);
            using var audio = new MediaPlayer { Source = source };
            var finished = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            audio.MediaEnded += (_, _) => finished.TrySetResult();
            audio.MediaFailed += (_, _) => finished.TrySetResult();
            audio.Play();
            while (!finished.Task.IsCompleted && !request.IsCancellationRequested && Allowed() && stillVisible())
                await Task.WhenAny(finished.Task, Task.Delay(100, request.Token));
            audio.Pause();
        }
        catch (Exception e) when (e is not OutOfMemoryException)
        {
            // Status and report contents are not logged. An unavailable audio device is not a task failure.
            if (!request.IsCancellationRequested) Log.Write($"本机结果朗读不可用（{e.GetType().Name}）");
        }
        finally
        {
            if (ReferenceEquals(current, request)) current = null;
            request.Dispose();
        }
    }
}
