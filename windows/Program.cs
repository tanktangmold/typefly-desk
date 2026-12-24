namespace TypeflyGuide;

internal static class Program
{
    public const string Version = "0.11.0";
    internal static bool FixtureMode { get; private set; }
    internal static string? FixtureDataPath { get; private set; }

    /// 界面线程：别的线程要动窗口时用 Ui.BeginInvoke
    public static Control Ui { get; private set; } = null!;

    private const string AskEvent = @"Local\Typefly.Guide.Ask";
    private const string CloseEvent = @"Local\Typefly.Guide.Close";
    private const string QuitEvent = @"Local\Typefly.Guide.Quit";
    private const string WelcomeEvent = @"Local\Typefly.Guide.Welcome";

    /// TypeflyGuide.exe [--ask | --background | --welcome | --close | --quit]
    ///   --ask（默认）：打开提问框；--background：开机时在后台等双击 Ctrl；--close：关掉提问框；--quit：退出
    ///   --welcome：装好后安装程序用：在后台等着（和 --background 一样），再把设置窗口开在「开始使用」那一页
    /// 测试：--self-test <目录>；--desk-test <目录>（只测自己接的 AI 和设置窗口）；--long-test <目录>（长任务：模拟的页面 + 假的 AI）；--e2e <目录> --goal "…" --window "窗口标题" [--click] [--answer yes|no] [--fill yes|no] [--run yes|no] [--timeout 秒]
    [STAThread]
    private static int Main(string[] args)
    {
        var cmd = args.Length > 0 ? args[0] : "--ask";
        FixtureMode = cmd is not ("--ask" or "--background" or "--welcome" or "--close" or "--quit");
        if (cmd is "--task-report-test" or "--task-pause-test")
            FixtureDataPath = Path.Combine(Path.GetTempPath(), "typefly-report-fixture-" + Guid.NewGuid().ToString("N"));
        Application.SetUnhandledExceptionMode(UnhandledExceptionMode.CatchException);
        if (cmd == "--idle" && args.Length > 1)
        {
            // 测试用：你多久没碰键盘鼠标了（秒），写到文件里
            File.WriteAllText(args[1], ((int)Native.IdleTime().TotalSeconds).ToString());
            return 0;
        }
        if (cmd == "--windows" && args.Length > 1)
        {
            // 测试用：现在有哪些顶层窗口（标题、类名、看得见吗、被系统藏起来了吗、最小化了吗、进程）
            var lines = new List<string>();
            Native.EnumWindows((h, _) =>
            {
                var title = Native.WindowText(h);
                if (title.Length > 0)
                    lines.Add($"{Native.ClassName(h)} | {title} | visible={Native.IsWindowVisible(h)} cloaked={Native.IsCloaked(h)} " +
                              $"iconic={Native.IsIconic(h)} pid={Native.ProcessOf(h)} {Native.VisibleBounds(h)}");
                return true;
            }, IntPtr.Zero);
            File.WriteAllLines(args[1], lines);
            return 0;
        }
        if (cmd == "--mcp") return McpRelay.Run();
        if (cmd == "--mcp-selftest") return McpSelfTest.Run(args);
        if (cmd == "--serve") return SelfTest.Serve(args);
        if (cmd == "--history-test")
        {
            // 测试用：「做过的事」走一遍（临时文件夹，不碰你自己的记录），结果写到文件
            ApplicationConfiguration.Initialize();
            return TaskHistoryForm.RunTest(args.Length > 1 ? args[1] : null);
        }
        if (cmd is "--self-test" or "--e2e" or "--find-switch" or "--voice-test" or "--click-block" or "--ext-check" or "--desk-test" or "--long-test" or "--task-report-test" or "--task-pause-test")
        {
            ApplicationConfiguration.Initialize();
            Ui = new HostWindow(false);
            int code = 1;
            if (cmd is "--self-test" or "--e2e" && args.Length > 1) { Directory.CreateDirectory(args[1]); TestGuard.Install(args[1]); }
            Ui.BeginInvoke(async () =>
            {
                try
                {
                    code = cmd switch
                    {
                        "--self-test" => await SelfTest.RunAsync(args),
                        "--desk-test" => await SelfTestDesk.RunAloneAsync(args),
                        "--long-test" => await LongTaskTest.RunAsync(args),
                        "--task-report-test" => Guide.TaskReportUiTest(args),
                        "--task-pause-test" => await Guide.TaskPauseUiTest(args),
                        "--find-switch" => await SelfTest.FindSwitchAsync(args),
                        "--voice-test" => await SelfTest.VoiceTestAsync(args),
                        "--click-block" => await SelfTest.ClickBlockAsync(args),
                        "--ext-check" => await SelfTest.ExtCheckAsync(args),
                        _ => await EndToEnd.RunAsync(args),
                    };
                }
                catch (Exception e) { Log.Write($"测试出错：{e}"); }
                Application.ExitThread();
            });
            Application.Run();
            return code;
        }

        using var mutex = new Mutex(true, @"Local\Typefly.Guide", out bool first);
        if (!first)
        {
            Signal(cmd);
            return 0;
        }
        if (cmd is "--quit" or "--close") return 0;
        ApplicationConfiguration.Initialize();
        Application.ThreadException += (_, e) => Log.Write($"界面出错：{e.Exception}");
        AppDomain.CurrentDomain.UnhandledException += (_, e) => Log.Write($"出错：{e.ExceptionObject}");
        Ui = new HostWindow(true);
        DeskTray? tray = null;
        void Quit() => MovieControl.Exit(Shutdown);
        void Shutdown()
        {
            Guide.Shared.Close();
            Mcp.Stop();
            tray?.Dispose();
            Application.ExitThread();
        }
        tray = new DeskTray(Quit);
        ListenForSignals(Quit);
        Log.Write($"Typefly Desk {Version} 启动");
        // 浏览器扩展：装了向导就在本机等它连进来（你在自己的 Edge/Chrome 里加载扩展后，网页里的事都交给它做）
        Web.Trial = true;
        WebBridge.Start();
        Mcp.StartIfOn();
        if (cmd == "--welcome") Ui.BeginInvoke(() => DeskSettings.ShowNow("start"));
        else if (cmd != "--background") Ui.BeginInvoke(() => Guide.Shared.Start());
        if (cmd is "--background" or "--welcome") Ui.BeginInvoke(() => Guide.Shared.Prewarm());
        Application.Run();
        return 0;
    }

    /// 已经在跑：叫它打开提问框（或者关掉、退出）
    private static void Signal(string cmd)
    {
        var name = cmd switch { "--close" => CloseEvent, "--quit" => QuitEvent, "--welcome" => WelcomeEvent, "--background" => null, _ => AskEvent };
        if (name == null) return;
        Native.AllowSetForegroundWindow(-1);   // 让它能把提问框放到最前面
        try
        {
            using var ev = EventWaitHandle.OpenExisting(name);
            ev.Set();
        }
        catch (Exception e) { Log.Write($"叫不到已经在跑的向导：{e.Message}"); }
    }

    private static void ListenForSignals(Action quitNow)
    {
        var ask = new EventWaitHandle(false, EventResetMode.AutoReset, AskEvent);
        var close = new EventWaitHandle(false, EventResetMode.AutoReset, CloseEvent);
        var quit = new EventWaitHandle(false, EventResetMode.AutoReset, QuitEvent);
        var welcome = new EventWaitHandle(false, EventResetMode.AutoReset, WelcomeEvent);
        var t = new Thread(() =>
        {
            var all = new WaitHandle[] { ask, close, quit, welcome };
            while (true)
            {
                int i = WaitHandle.WaitAny(all);
                if (i == 0) Ui.BeginInvoke(() => Guide.Shared.Start());
                else if (i == 1) Ui.BeginInvoke(() => Guide.Shared.Close());
                else if (i == 3) Ui.BeginInvoke(() => DeskSettings.ShowNow("start"));
                else
                {
                    Ui.BeginInvoke(quitNow);
                    return;
                }
            }
        }) { IsBackground = true, Name = "signals" };
        t.Start();
    }
}

/// 不显示的窗口：收双击 Ctrl 和 Ctrl+Alt+G（打开向导；开着时把提问框叫回来），给别的线程切回界面线程
internal sealed class HostWindow : Control
{
    public HostWindow(bool hotkey)
    {
        CreateHandle();
        if (!hotkey) return;
        // 双击 Ctrl 叫向导；Ctrl+Alt+G 也还能用（备用）
        DoubleCtrl.Pressed = () => Guide.Shared.HotkeyPressed(0x11);
        DoubleCtrl.Install();
        if (!Native.RegisterHotKey(Handle, 1, Native.MOD_CONTROL | Native.MOD_ALT | Native.MOD_NOREPEAT, 'G'))
            Log.Write("Ctrl+Alt+G 被别的程序占用了：用双击 Ctrl，或者点右下角的 Typefly Desk 图标");
    }

    protected override void WndProc(ref Message m)
    {
        if (m.Msg == Native.WM_HOTKEY)
        {
            Guide.Shared.HotkeyPressed();   // 短按：开、关、收起放下；按住：说话
            return;
        }
        base.WndProc(ref m);
    }
}
