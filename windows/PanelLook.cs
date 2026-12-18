using System.Diagnostics;
using System.Drawing.Imaging;
using System.Text;

namespace TypeflyGuide;

/// 测试用：新样子的提问框（--self-test <目录> --panel-only）：每种样子存一张图（和 Mac 的放在一起比），
/// 再看小图（正在做的窗口）什么时候摆、点了拿到前面，回答语气。不开麦克风、不问 AI
internal static class PanelLook
{
    public static async Task<int> RunAsync(string dir)
    {
        var lines = new List<string>();
        int fails = 0;
        void Check(string what, bool ok, string detail = "")
        {
            if (!ok) fails++;
            lines.Add($"{(ok ? "✓" : "✗")} {what}{(detail.Length > 0 ? "  [" + detail + "]" : "")}");
            File.WriteAllLines(Path.Combine(dir, "panel-look.txt"), lines, Encoding.UTF8);
        }
        var g = Guide.Shared;
        g.AutoVoice = false;
        var panel = g.PanelForTest;
        g.Start(true);
        await Settle(panel);
        Save(panel, dir, "look-1-asking.png");
        Check("还没提问：做法那一排右边有「看我做」「我的做法」「做过的事」", panel.LinkTextsForTest.SequenceEqual(new[] { L.T("看我做"), L.T("我的做法"), L.T("做过的事") }),
              panel.LinkBoundsForTest);
        Check("没在听：语音图标是灰色话筒", panel.OrbLookForTest == VoiceOrb.Look.Off);
        Check("「我的做法」点得到", panel.ButtonOnScreen(L.T("我的做法")) != null);

        panel.ShowListening(false, "麦克风 (Realtek(R) Audio)");
        await Settle(panel);
        Save(panel, dir, "look-2-waiting.png");
        Check("在听、没声音：声波在轻轻起伏", panel.OrbLookForTest == VoiceOrb.Look.Waiting, panel.CurrentMessage.Split('\n')[0]);
        for (int i = 0; i < 12; i++) { panel.SetLevel(0.55f + 0.4f * (i % 3) / 2f); await Task.Delay(30); Application.DoEvents(); }
        Save(panel, dir, "look-3-hearing.png");
        Check("在听、有声音：声波跟着跳", panel.OrbLookForTest == VoiceOrb.Look.Hearing);
        panel.StopListening(transcribing: true);
        panel.ShowBusy(L.T("听好了，转成文字…"));
        await Settle(panel);
        Save(panel, dir, "look-4-transcribing.png");
        Check("说完了在认字：亮光在走", panel.OrbLookForTest == VoiceOrb.Look.Thinking && panel.TranscribingForTest);
        panel.Transcribed();
        Check("认完：回到灰色话筒", panel.OrbLookForTest == VoiceOrb.Look.Off);

        // 小图：正在做的窗口不在最前面
        var fakeWin = (IntPtr)0x1234;
        IntPtr raised = IntPtr.Zero, front = IntPtr.Zero;
        Guide.PeekCaptureForTest = _ => FakePage();
        Guide.PeekFrontForTest = () => front;
        Guide.PeekRaisedForTest = w => raised = w;
        panel.ShowBusy(ReplyTone.YesFor("帮我在后台查一下东京的机票") + L.T("正在看屏幕，想想怎么做…"));
        g.PeekStateForTest(fakeWin, "帮我在后台查一下东京的机票");
        await Settle(panel);
        Save(panel, dir, "look-5-peek.png");
        var pr = panel.PeekOnScreen;
        Check("正在做的窗口不在最前面：消息那一行右边摆着它的小图（132×98）", panel.PeekShownForTest && pr is { } r0 &&
              Math.Abs(r0.Width / (double)r0.Height - 132.0 / 98) < 0.05, $"{pr} {panel.PeekCaptionForTest}");
        Check("小图下面写「在做：… · 点开」", panel.PeekCaptionForTest.Contains("·"), panel.PeekCaptionForTest);
        Check("说的话先回一句「好的。」（默认语气）", panel.CurrentMessage.StartsWith("好的。"), panel.CurrentMessage.Split('\n')[0]);
        panel.ClickPeekForTest();
        Check("点小图：把那个窗口拿到最前面", raised == fakeWin);
        front = fakeWin;
        g.PeekStateForTest(fakeWin, "帮我在后台查一下东京的机票");
        await Settle(panel);
        Check("那个窗口到了最前面：小图拿掉", !panel.PeekShownForTest);
        front = IntPtr.Zero;
        g.PeekStateForTest(fakeWin, "");
        Check("没有任务：不摆小图", !panel.PeekShownForTest);
        Guide.PeekCaptureForTest = null; Guide.PeekFrontForTest = null; Guide.PeekRaisedForTest = null;

        // 语音模型还没下
        Voice.ReadyForTest = false;
        panel.ShowVoiceDownload(L.T("说话提问要先下载语音模型（和 Typefly 输入法用的是同一个，下好一次两边都能用）。只在这台电脑上转文字，不上传。"));
        await Settle(panel);
        Save(panel, dir, "look-6-download.png");
        Check("没有语音模型：给「下载语音模型」", panel.ButtonTextsForTest.Any(t => t.StartsWith(L.T("下载语音模型").Split('（')[0])), string.Join(" | ", panel.ButtonTextsForTest));
        Voice.ReadyForTest = null;

        // 回答语气（和 Mac 一样）
        Check("语气：默认「通顺」，规则后面什么都不加", ReplyTone.Rule("smooth") == "" && ReplyTone.Yes("smooth", "zh") == "好的。" && ReplyTone.Yes("smooth", "en") == "OK.");
        Check("语气：幽默加一段要求、「收到！」；简洁「好。」；正式日语「かしこまりました。」",
              ReplyTone.Rule("playful").Contains("playful") && ReplyTone.Yes("playful", "zh") == "收到！" && ReplyTone.Yes("concise", "zh") == "好。" &&
              ReplyTone.Yes("formal", "ja") == "かしこまりました。");
        ReplyTone.OverrideForTest = "warm";
        Check("语气：选了亲切，给 AI 的规则后面带上", GuideBrain.SystemFor(GuideMode.Together, "Chrome", "关掉 ChatGPT", Array.Empty<Item>()).Contains("warm and friendly"));
        ReplyTone.OverrideForTest = null;

        g.End();
        await Task.Delay(300);
        g.Close();
        lines.Add(fails == 0 ? "PANEL LOOK PASS" : $"PANEL LOOK FAIL ({fails})");
        File.WriteAllLines(Path.Combine(dir, "panel-look.txt"), lines, Encoding.UTF8);
        return fails == 0 ? 0 : 1;
    }

    private static async Task Settle(GuidePanel p)
    {
        for (int i = 0; i < 25; i++) { Application.DoEvents(); await Task.Delay(20); }
    }

    private static void Save(GuidePanel panel, string dir, string name)
    {
        using var bmp = new Bitmap(panel.Width, panel.Height, PixelFormat.Format32bppArgb);
        panel.DrawToBitmap(bmp, new Rectangle(0, 0, panel.Width, panel.Height));
        if (panel.Region is { } rg)
            for (int y = 0; y < bmp.Height; y++)
                for (int x = 0; x < bmp.Width; x++)
                    if (!rg.IsVisible(x, y)) bmp.SetPixel(x, y, Color.Transparent);
        bmp.Save(Path.Combine(dir, name), ImageFormat.Png);
    }

    /// 假的「机票网站」小图
    private static Bitmap FakePage()
    {
        var b = new Bitmap(264, 180);
        using var g = Graphics.FromImage(b);
        g.Clear(Color.White);
        using (var top = new SolidBrush(Color.FromArgb(0x1A, 0x73, 0xE8))) g.FillRectangle(top, 0, 0, 264, 28);
        using var f = new Font("Segoe UI", 9f);
        g.DrawString("Flights  Tokyo (HND)", f, Brushes.White, 8, 6);
        for (int i = 0; i < 4; i++)
        {
            g.FillRectangle(Brushes.WhiteSmoke, 10, 40 + i * 34, 244, 28);
            g.DrawString($"NH {800 + i * 7}   09:{10 + i * 5}  →  13:{20 + i * 4}   ¥{38200 + i * 1900:N0}", f, Brushes.DimGray, 14, 46 + i * 34);
        }
        return b;
    }
}
