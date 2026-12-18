using System.Diagnostics;
using System.Text;

namespace TypeflyGuide;

/// 测试用：提问框从「叫它」到「画出来」要多久（--self-test <目录> --open-time）。不开麦克风、不问 AI
internal static class OpenTime
{
    public static async Task<int> RunAsync(string dir)
    {
        var lines = new StringBuilder();
        var pw = Stopwatch.StartNew();
        var g = Guide.Shared;
        g.AutoVoice = false;
        // 和装好后一样：开机在后台时先建好提问框（Program.cs 里那一行）
        lines.AppendLine($"Guide.Shared created {pw.Elapsed.TotalMilliseconds:0.0} ms");
        if (Environment.GetCommandLineArgs().Contains("--prewarm"))
        {
            g.Prewarm();
            lines.AppendLine($"prewarm (at startup, before any open) total {pw.Elapsed.TotalMilliseconds:0.0} ms");
            await Task.Delay(4000);   // 开机后在后台等着：后台编译跑完
            lines.AppendLine("  " + Guide.PrewarmTimes);
        }
        var times = new List<double>();
        for (int i = 0; i < 8; i++)
        {
            var sw = Stopwatch.StartNew();
            g.Start(true);
            double sync = sw.Elapsed.TotalMilliseconds;
            g.PanelForTest.Update();   // 画出来（等待画的部分马上画完）
            double painted = sw.Elapsed.TotalMilliseconds;
            // 动画结束（展开到整块）
            while (g.PanelForTest.Height < 100 && sw.ElapsedMilliseconds < 2000) { Application.DoEvents(); await Task.Delay(1); }
            double full = sw.Elapsed.TotalMilliseconds;
            lines.AppendLine($"open {i + 1}: start() {sync:0.0} ms, painted {painted:0.0} ms, full height {full:0.0} ms  ({Guide.StartTimesForTest})");
            if (i > 0) times.Add(painted);
            await Task.Delay(300);
            g.Close();
            await Task.Delay(300);
        }
        lines.AppendLine($"warm median painted {times.OrderBy(x => x).ElementAt(times.Count / 2):0.0} ms");
        File.WriteAllText(Path.Combine(dir, "open-time.txt"), lines.ToString());
        return 0;
    }
}
