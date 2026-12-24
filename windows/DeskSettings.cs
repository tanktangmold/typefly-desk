using System.Diagnostics;
using System.Text.Json;
using Microsoft.Win32;

namespace TypeflyGuide;

// 设置窗口（左栏分类：开始使用、AI 服务、快捷键、声音、接入其他 AI、通用、手机版）和右下角的图标：Typefly Desk 自己的，不靠输入法

/// Typefly AI 键盘（iPhone）：只是入口，不弹窗、不提醒，你自己点才打开
internal static class PhoneApp
{
    /// ct=desk-win：App Store Connect 里能看到有多少人是从这里过去的
    public const string Url = "https://apps.apple.com/app/apple-store/id6838579900?pt=129798777&ct=desk-win&mt=8";
    public static void Open() => Links.Open(Url);
}

internal static class Links
{
    public static void Open(string url)
    {
        try { Process.Start(new ProcessStartInfo(url) { UseShellExecute = true }); }
        catch (Exception e) { Log.Write($"打不开浏览器：{e.GetType().Name}"); }
    }
}

/// 登录 Windows 时在后台打开（等双击 Ctrl）。安装时默认打开；关掉以后装新版也不会再打开（安装程序看 Autostart）
internal static class Autostart
{
    private const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run", Name = "TypeflyGuide";
    private static bool testValue;   // 测试用的那一份不碰你的设置

    public static bool On
    {
        get
        {
            if (Log.IsTestCopy) return testValue;
            using var k = Registry.CurrentUser.OpenSubKey(RunKey);
            return k?.GetValue(Name) is string;
        }
        set
        {
            if (Log.IsTestCopy) { testValue = value; return; }
            try
            {
                using var run = Registry.CurrentUser.CreateSubKey(RunKey);
                if (value) run.SetValue(Name, $"\"{Application.ExecutablePath}\" --background"); else run.DeleteValue(Name, false);
                using var own = Registry.CurrentUser.CreateSubKey(@"Software\Typefly\Guide");
                own.SetValue("Autostart", value ? 1 : 0, RegistryValueKind.DWord);
            }
            catch (Exception e) { Log.Write($"改开机打开失败：{e.GetType().Name}"); }
        }
    }
}

/// 右下角的小飞：和 Mac 菜单栏的菜单一样（Windows 有的那几样）：叫它、做过的事、开始使用（还有没做的步骤时）、设置、手机版、退出
internal sealed class DeskTray : IDisposable
{
    private readonly NotifyIcon icon = new();
    private ContextMenuStrip menu;
    private readonly Action quit;

    public DeskTray(Action quit)
    {
        this.quit = quit;
        menu = BuildMenu(quit);
        using (var s = typeof(DeskTray).Assembly.GetManifestResourceStream("Typefly.ico"))
            if (s != null) icon.Icon = new Icon(s, SystemInformation.SmallIconSize);
        icon.Text = "Typefly Desk " + Program.Version;
        icon.ContextMenuStrip = menu;
        // 每次点开前按现在的界面语言、还剩几步重新排
        icon.MouseUp += (_, e) => { if (e.Button == MouseButtons.Right) Refresh(); };
        icon.MouseClick += (_, e) => { if (e.Button == MouseButtons.Left) Guide.Shared.Open(); };
        icon.Visible = true;
    }

    private void Refresh()
    {
        var old = menu;
        menu = BuildMenu(quit);
        icon.ContextMenuStrip = menu;
        old.Dispose();
    }

    internal static ContextMenuStrip BuildMenu(Action quit)
    {
        var m = new ContextMenuStrip { ShowImageMargin = false };
        void Add(string text, Action run) => m.Items.Add(new ToolStripMenuItem(text, null, (_, _) => run()));
        Add(L.T("叫小飞来（双击 Ctrl）"), () => Guide.Shared.Open());
        m.Items.Add(new ToolStripSeparator());
        Add(MovieControl.Label, MovieControl.Toggle);
        Add(DeskText.T("本机实时读屏…","Local window text…"),LiveReader.Begin);
        Add(DeskText.T("独立浏览窗口…","Independent browser window…"), DeskWindow.Browser);
        Add(L.T("做过的事…"), TaskHistoryForm.ShowNow);
        if (DeskSettings.StepsLeft() > 0) Add(L.T("开始使用…"), () => DeskSettings.ShowNow("start"));
        Add(L.T("设置…"), () => DeskSettings.ShowNow());
        m.Items.Add(new ToolStripSeparator());
        Add(L.T("iPhone 上的 Typefly AI 输入法…"), PhoneApp.Open);
        m.Items.Add(new ToolStripSeparator());
        Add(L.T("退出 Typefly Desk"), quit);
        return m;
    }

    public void Dispose()
    {
        icon.Visible = false;   // 不然图标会留在那里，等鼠标划过才消失
        icon.Dispose();
        menu.Dispose();
    }
}

/// 设置窗口：和 Mac 版一样左边一栏分类、右边一页。只排现在这一页（打开快），
/// 改了东西只重排这一页，重排时先不画、排好一次画出来（不闪）。换界面语言马上整个重排
internal sealed class DeskSettings : Form
{
    private static DeskSettings? current;

    /// 左栏的分类（和 Mac 一样的顺序和叫法；Windows 没有「权限」这一页：不用开录屏、辅助功能）
    public static readonly string[] PageIds = { "start", "ai", "keys", "voice", "agents", "general", "phone" };

    private static string PageTitle(string id) => id switch
    {
        "start" => L.T("开始使用"),
        "ai" => L.T("AI 服务"),
        "keys" => L.T("快捷键"),
        "voice" => L.T("声音"),
        "agents" => L.T("接入其他 AI"),
        "general" => L.T("通用"),
        _ => L.T("推荐用 Typefly AI 输入法"),
    };

    /// Segoe Fluent Icons / MDL2 的图标
    private static string PageIcon(string id) => id switch
    {
        "start" => "",    // Flag
        "ai" => "",       // LightningBolt
        "keys" => "",     // Keyboard
        "voice" => "",    // Volume
        "agents" => "",   // Link
        "general" => "",  // Settings
        _ => "",          // CellPhone
    };

    private readonly Panel side = new(), body = new(), titleBar = new();
    private readonly DeskNav nav = new();
    private readonly Label pageTitle = new();
    private readonly DeskStack stack = new();
    private string page;
    private bool loading;   // 正在把存下的值填进界面：不当成你改的
    private CancellationTokenSource? signingIn;

    // AI 服务这一页反复用的几样（换页、重排时不丢你正在打的字）
    private readonly DeskField url = new("https://…", false), key = new("", true), modelBox = new("", false);
    private readonly DeskCaption note = new("", false), privacy = new("", false);
    private DeskPickRow? servicePick, providerPick, modelPick;
    private List<string> models = new();

    /// 打开设置（已经开着就拿到前面）。page：直接去哪一页；不给：没接 AI 时去「AI 服务」，不然停在上次那一页
    public static void ShowNow() => ShowNow(null);

    public static void ShowNow(string? page)
    {
        page ??= !DeskAI.Ready ? "ai" : null;
        if (current is not { IsDisposed: false }) current = new DeskSettings(page);
        else if (page != null) current.ShowPage(page);
        else current.RefreshPage();
        if (current.WindowState == FormWindowState.Minimized) current.WindowState = FormWindowState.Normal;
        current.Show();
        Native.SetForegroundWindow(current.Handle);
        current.Activate();
    }

    /// 开始使用里还有几步没做（左栏和右下角菜单上显示）
    public static int StepsLeft() => (DeskAI.Ready ? 0 : 1) + (MicOK ? 0 : 1) + (DeskPrefs.Flag("TriedIt") ? 0 : 1);
    private static bool MicOK => Voice.MicrophoneAllowed() != false;

    internal DeskSettings(string? startPage = null)
    {
        page = startPage ?? DeskPrefs.Str("SettingsPage", "start");
        if (Array.IndexOf(PageIds, page) < 0) page = "start";
        AutoScaleMode = AutoScaleMode.None;
        FormBorderStyle = FormBorderStyle.Sizable;
        MaximizeBox = false;
        StartPosition = FormStartPosition.CenterScreen;
        KeyPreview = true;
        try { Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath); } catch { }

        side.Dock = DockStyle.Left;
        nav.Dock = DockStyle.Fill;
        nav.Picked += ShowPage;
        var line = new Panel { Dock = DockStyle.Right, Width = 1 };
        side.Controls.Add(nav);
        side.Controls.Add(line);
        titleBar.Dock = DockStyle.Top;
        pageTitle.AutoSize = false;
        pageTitle.Dock = DockStyle.Fill;
        pageTitle.TextAlign = ContentAlignment.MiddleLeft;
        pageTitle.UseMnemonic = false;
        titleBar.Controls.Add(pageTitle);
        stack.Dock = DockStyle.Fill;
        body.Dock = DockStyle.Fill;
        body.Controls.Add(stack);
        body.Controls.Add(titleBar);
        Controls.Add(body);
        Controls.Add(side);

        key.KeyDown += async (_, e) => { if (e.KeyCode == Keys.Enter) { e.SuppressKeyPress = true; await SaveKeyAsync(); } };
        url.TextChanged += (_, _) => { if (!loading) SyncProvider(); };
        modelBox.Validated += (_, _) => PickModel(modelBox.Text.Trim());
        modelBox.KeyDown += (_, e) => { if (e.KeyCode == Keys.Enter) { e.SuppressKeyPress = true; PickModel(modelBox.Text.Trim()); } };
        KeyDown += (_, e) => { if (e.KeyCode == Keys.Escape) Close(); };
        // 从 Windows 设置、提问框回来：开始使用这一页的 ✓ 跟着变
        Activated += (_, _) => { if (page == "start" && stack.Items.Count > 0) RefreshPage(); };
        FormClosing += (_, _) => { if (modelPick == null && modelBox.Text.Trim().Length > 0) PickModel(modelBox.Text.Trim()); signingIn?.Cancel(); };
        FormClosed += (_, _) => { if (current == this) current = null; L.Changed -= OnLanguage; };
        DpiChanged += (_, _) => BeginInvoke(Rebuild);
        L.Changed += OnLanguage;
        Rebuild();
        if (Service == AIService.ChatGPT ? ChatGPTAuth.IsConnected : DeskAI.Own && DeskAI.Ready) _ = LoadModelsAsync();
    }

    private void OnLanguage()
    {
        if (IsDisposed) return;
        if (InvokeRequired) { BeginInvoke(OnLanguage); return; }
        Rebuild();
    }

    protected override void OnHandleCreated(EventArgs e)
    {
        base.OnHandleCreated(e);
        int dark = DeskUi.Dark ? 1 : 0;
        try { Native.DwmSetWindowAttribute(Handle, 20, ref dark, sizeof(int)); } catch { }   // 标题栏也跟着深色
    }

    /// 整个窗口按现在的语言、颜色重排（第一次打开、换了界面语言）
    private void Rebuild()
    {
        using var freeze = DeskUi.Freeze(this);
        SuspendLayout();
        Text = L.T("Typefly Desk 设置");
        Font = DeskUi.Body();
        BackColor = DeskUi.Page;
        ForeColor = DeskUi.Text;
        side.BackColor = nav.BackColor = DeskUi.Side;
        side.Controls[1].BackColor = DeskUi.Separator;
        titleBar.BackColor = pageTitle.BackColor = stack.BackColor = body.BackColor = DeskUi.Page;
        pageTitle.ForeColor = DeskUi.Text;
        pageTitle.Font = DeskUi.Bold(12f);
        pageTitle.Padding = new Padding(this.Px(22), this.Px(6), 0, 0);
        titleBar.Height = this.Px(50);
        foreach (var c in new Control[] { url, key, modelBox }) { c.Font = DeskUi.Body(); c.BackColor = DeskUi.Card; c.ForeColor = DeskUi.Text; }
        key.PlaceholderText = L.T("粘贴到这里");
        modelBox.PlaceholderText = L.T("要能看图的模型");
        foreach (var c in new[] { note, privacy }) { c.Font = DeskUi.Small(); c.BackColor = DeskUi.Page; }
        privacy.ForeColor = DeskUi.Secondary;
        privacy.Text = L.T("小飞做事时，会把任务窗口的截图和你打的字、说的话发给你选的 AI 服务，直接从这台电脑发出，不经过我们。");
        nav.SetItems(PageIds.Select(id => (id, PageIcon(id), PageTitle(id))));
        side.Width = Math.Max(this.Px(200), Math.Min(this.Px(280), nav.WantWidth()));
        BuildPage();
        ResumeLayout(true);
        FitWindow();
    }

    /// 窗口大小：宽度固定，高度够放下这一页（最多屏幕的 85%，再多就在右边滚）；开着时只长不缩，换页不跳
    private void FitWindow()
    {
        var wa = (IsHandleCreated ? Screen.FromControl(this) : Screen.PrimaryScreen!).WorkingArea;
        int w = side.Width + this.Px(600);
        int content = titleBar.Height + stack.Measure(w - side.Width - SystemInformation.VerticalScrollBarWidth);
        int h = Math.Clamp(content, this.Px(540), wa.Height * 85 / 100 - this.Px(40));
        if (Visible) h = Math.Max(h, ClientSize.Height);
        var size = new Size(w, h);
        if (ClientSize != size) ClientSize = size;
        MinimumSize = new Size(Width, Math.Min(Height, this.Px(400)));
        MaximumSize = new Size(Width, wa.Height);
    }

    /// 换到左栏的某一页：右边只排这一页，记住停在哪一页
    public void ShowPage(string id)
    {
        if (Array.IndexOf(PageIds, id) < 0) id = "start";
        nav.Select(id);
        if (id == page && stack.Items.Count > 0) { RefreshPage(); return; }
        page = id;
        DeskPrefs.Set("SettingsPage", id);
        RefreshPage();
        FitWindow();
    }

    /// 只重排右边这一页（改了设置、连接好了…）：排好一次画出来
    public void RefreshPage()
    {
        if (IsDisposed) return;
        using var freeze = DeskUi.Freeze(this);
        BuildPage();
    }

    private void BuildPage()
    {
        loading = true;
        stack.SuspendLayout();
        foreach (var c in new Control[] { url, key, modelBox }) c.Parent?.Controls.Remove(c);   // 先拿下来，旧的行销毁时不带走它们
        stack.Clear(new HashSet<Control> { note, privacy });
        servicePick = providerPick = modelPick = null;
        nav.Select(page);
        nav.BadgeId = "start";
        nav.Badge = StepsLeft();
        nav.Invalidate();
        pageTitle.Text = page == "start" ? L.T("Typefly Desk 设置") : PageTitle(page);
        switch (page)
        {
            case "ai": PageAI(); break;
            case "keys": PageKeys(); break;
            case "voice": PageVoice(); break;
            case "agents": PageAgents(); break;
            case "general": PageGeneral(); break;
            case "phone": PagePhone(); break;
            default: PageStart(); break;
        }
        stack.ResumeLayout(false);
        stack.AutoScrollPosition = Point.Empty;
        stack.PerformLayout();
        loading = false;
    }

    private DeskCard Card() => stack.Add(new DeskCard());
    private DeskCaption Header(string text) => stack.Add(new DeskCaption(text, true));
    private DeskCaption Footer(string text) => stack.Add(new DeskCaption(text, false));
    private static void Open(string target)
    {
        try { Process.Start(new ProcessStartInfo(target) { UseShellExecute = true }); }
        catch (Exception e) { Log.Write($"打不开 {target}：{e.GetType().Name}"); }
    }

    // MARK: 开始使用：一步一步

    private void PageStart()
    {
        var intro = Card();
        intro.Add(new DeskRow(L.T("跟着下面几步走一遍，大约 2 分钟。做好的会打上 ✓。")) { Height = this.Px(40) });
        stack.Add(new Panel { Height = this.Px(10), BackColor = DeskUi.Page });
        var c = Card();
        using (c.Batch())
        {
            bool ai = DeskAI.Ready;
            c.Add(new DeskStepRow(1, ai, L.T("接上 AI"), L.T("小飞要靠 AI 看懂屏幕、想下一步。可以用你的 ChatGPT 订阅，或者 Claude 等服务的 API Key。"),
                                  Btn(ai ? L.T("换一个") : L.T("去接上"), () => ShowPage("ai"))));
            c.Add(new DeskStepRow(2, MicOK, L.T("允许听你说话（可以不开）"),
                                  L.T("想直接说话问小飞，就要麦克风：在 Windows 设置 › 隐私和安全性 › 麦克风 里，打开「麦克风访问权限」和「让桌面应用访问你的麦克风」。说的话只用来认字。"),
                                  Btn(L.T("打开 Windows 设置"), () => Open("ms-settings:privacy-microphone"))));
            c.Add(new DeskStepRow(3, DeskPrefs.Flag("TriedIt"), L.T("记住怎么叫它"),
                                  L.T("在任何程序里双击 Ctrl，小飞就出来（也可以按 Ctrl+Alt+G，或者点右下角的 Typefly Desk 图标）；说一句或打一句要做的事。做的时候按 Esc 马上停。"),
                                  Btn(L.T("现在试一下"), TryIt)));
        }
        Footer(L.T("以后在屏幕右下角的 Typefly Desk 图标 › 设置… 里随时回到这里。"));
    }

    private RoundButton Btn(string text, Action run, bool main = false)
    {
        var b = DeskUi.MakeButton(text, main, run);
        DeskUi.FitButton(b);
        return b;
    }

    private void TryIt()
    {
        DeskPrefs.Set("TriedIt", 1);
        Log.Write("开始使用：现在试一下");
        RefreshPage();
        Guide.Shared.Open();
    }

    // MARK: 快捷键

    private void PageKeys()
    {
        Header(L.T("键盘"));
        var c = Card();
        c.Add(new DeskRow(L.T("叫小飞出来")) { Value = L.T("双击 Ctrl") });
        c.Add(new DeskRow(L.T("叫小飞出来（备用）")) { Value = "Ctrl+Alt+G" });
        c.Add(new DeskRow(L.T("按住说话")) { Value = L.T("按住 Ctrl+Alt+G") });
        c.Add(new DeskRow(L.T("马上停下")) { Value = "Esc" });
        Header(L.T("不用按键"));
        var m = Card();
        m.Add(new DeskRow(L.T("点右下角的 Typefly Desk 图标")) { Value = L.T("打开提问框") });
        m.Add(new DeskRow(L.T("右键点这个图标")) { Value = L.T("设置、做过的事、退出") });
        Footer(L.T("Ctrl+Alt+G 被别的程序占用时，用双击 Ctrl 或者点图标。"));
    }

    // MARK: 声音

    private void PageVoice()
    {
        Header(L.T("说话和听"));
        var c = Card();
        var id = ReplyStyles.Current;
        var pick = c.Add(new DeskPickRow(L.T("回答的语气"), ReplyStyles.Ids.Select(ReplyStyles.Name).ToList(), Array.IndexOf(ReplyStyles.Ids, id), i =>
        {
            ReplyStyles.Current = ReplyStyles.Ids[i];
            RefreshPage();
        }));
        pick.Detail = "「" + ReplyStyles.Example(id) + "」";
        var report = new DeskToggle(LocalReportSpeech.Enabled);
        report.Changed += value => LocalReportSpeech.Enabled = value;
        c.Add(new DeskRow(L.T("朗读语音任务的结果"))
        {
            Detail = L.T("只在任务结束后朗读一次结果状态。使用已安装的 Windows 声音，不朗读任务详情。"),
        }.With(report));
        Footer(L.T("只改小飞说话的口气，不改内容：做了什么、改成多少，照实说。"));
        stack.Add(new Panel { Height = this.Px(14), BackColor = DeskUi.Page });
        // 说话提问（语音模型）：DeskVoice 自己排里面的状态、按钮、说明，这里给它一块白底
        var voice = Card();
        var host = voice.Add(new DeskHostRow());
        host.Width = stack.ClientSize.Width - this.Px(44) - this.Px(8);
        host.SetContent(DeskVoice.BuildSettings(host));
    }

    // MARK: 接入其他 AI（MCP）

    private static string Exe => Application.ExecutablePath;
    private static string McpJson => JsonSerializer.Serialize(new { mcpServers = new Dictionary<string, object> { ["typefly-desk"] = new { command = Exe, args = new[] { "--mcp" } } } },
                                                              new JsonSerializerOptions { Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping });

    private void PageAgents()
    {
        var c = Card();
        var on = new DeskToggle(Mcp.On);
        on.Changed += v => { Mcp.On = v; Log.Write($"接入其他 AI：{(v ? "开" : "关")}"); RefreshPage(); };
        c.Add(new DeskRow(L.T("让其他 AI 用小飞操作这台电脑"))
        {
            Detail = L.T("Claude、ChatGPT、Gemini 这类桌面 AI 接上以后，用小飞读按钮、点按、填字，不用一张张截图，快很多。只在这台电脑上开放，要带令牌。"),
        }.With(on));
        Footer(L.T("付款、删除、发送这类按钮和密码框，小飞照样不替它们按、不填。"));
        if (!Mcp.On) return;

        string cmd = "\"" + Exe + "\"";
        string term = L.T("在终端里运行这一行。");
        Header(L.T("怎么接"));
        var how = Card();
        using (how.Batch())
        {
            how.Add(new DeskCopyRow("Claude Code", $"claude mcp add typefly-desk -- {cmd} --mcp", term));
            how.Add(new DeskCopyRow("Claude Desktop", McpJson, L.T("贴进 Claude 的「设置 › 开发者 › 编辑配置」那个文件里。")));
            how.Add(new DeskCopyRow(L.T("ChatGPT 桌面版、Codex"), $"codex mcp add typefly-desk -- {cmd} --mcp",
                                    L.T("在终端里运行这一行，或者在 ChatGPT 桌面版的「设置 › MCP 服务器 › 添加」里选 STDIO，命令填上面引号里的路径，参数填 --mcp。网页版 ChatGPT 连不到这台电脑。")));
            how.Add(new DeskCopyRow("Gemini CLI", $"gemini mcp add -s user typefly-desk {cmd} --mcp", term));
            how.Add(new DeskCopyRow(L.T("千问（Qwen Code）"), $"qwen mcp add typefly-desk {cmd} --mcp", term));
            how.Add(new DeskCopyRow(L.T("DeepSeek（在 Cherry Studio、ChatWise 里用）"), McpJson,
                                    L.T("DeepSeek 官方没有能接 MCP 的桌面程序：在 Cherry Studio「设置 › MCP › 添加 › 从 JSON 导入」或 ChatWise「设置 › Tools › 从剪贴板导入 JSON」贴进去，再选 DeepSeek 模型。")));
        }
        Header(L.T("其他 AI（通用）"));
        var any = Card();
        using (any.Batch())
        {
            any.Add(new DeskCopyRow(L.T("命令"), cmd + " --mcp", null));
            any.Add(new DeskCopyRow(L.T("接口地址（HTTP）"), Mcp.Port == 0 ? "" : Mcp.Url, null));
            any.Add(new DeskCopyRow(L.T("令牌"), Mcp.Token, null, secret: true));
            any.Add(new DeskActionRow(L.T("换一个令牌"), () => { Mcp.ResetToken(); Log.Write("接入其他 AI：换了令牌"); RefreshPage(); }));
        }
        Footer(L.T("能填命令的：命令填上面这行（带 --mcp），不用令牌。只能填网址的：填接口地址，再加一个请求头 Authorization: Bearer 令牌。只在这台电脑上能连。"));
        if (Mcp.LastUse is { } last)
        {
            stack.Add(new Panel { Height = this.Px(14), BackColor = DeskUi.Page });
            Card().Add(new DeskRow(L.T("最近一次")) { Value = last.ToString("g", Culture) + " · " + L.F("共 {0} 次", Mcp.Calls) });
        }
    }

    private static System.Globalization.CultureInfo Culture
    {
        get { try { return System.Globalization.CultureInfo.GetCultureInfo(L.Language); } catch { return System.Globalization.CultureInfo.CurrentCulture; } }
    }

    // MARK: 通用

    private void PageGeneral()
    {
        var c = Card();
        var login = new DeskToggle(Autostart.On);
        login.Changed += v => { if (!loading) Autostart.On = v; };
        c.Add(new DeskRow(L.T("登录 Windows 时打开")) { Detail = L.T("在后台等着，双击 Ctrl 就出来。") }.With(login));
        var names = new List<string> { L.T("跟随系统") };
        names.AddRange(L.Languages.Select(l => l.Name));
        int sel = L.Chosen == "auto" ? 0 : Array.FindIndex(L.Languages, l => l.Code == L.Chosen) + 1;
        c.Add(new DeskPickRow(L.T("界面语言"), names, sel, i => BeginInvoke(() => L.Chosen = i == 0 ? "auto" : L.Languages[i - 1].Code)));
        c.Add(new DeskRow(L.T("版本")) { Value = Program.Version });
        Footer(L.T("换了界面语言，设置窗口马上换；提问框等其他窗口下次打开时换。"));
        Card().Add(new DeskPickRow(L.T("Typefly 指针动画速度"), new[] { L.T("慢速"), L.T("标准"), L.T("快速") },
            CursorBuddy.SelectedPace, i => { if (!loading) CursorBuddy.ChoosePace(i); }));
        Footer(L.T("只调整小飞指针飞向目标的动画，不改变系统鼠标速度或安全确认。"));
    }

    // MARK: 手机

    private void PagePhone()
    {
        Card().Add(new DeskPhoneRow());
        Footer(L.T("只是推荐，不弹窗、不提醒。"));
    }

    // MARK: AI 服务

    private AIService Service => DeskAI.Service;
    private string KeyName => Service == AIService.Claude ? "claude.key" : "other.key";
    private string SavedKey => Service == AIService.Claude ? DeskAI.ClaudeKey : DeskAI.OtherKey;
    private string? KeyPage() => Service == AIService.Claude ? DeskAI.ClaudeKeyPage
        : DeskAI.Presets.FirstOrDefault(p => p.Url == DeskAI.BaseUrl(url.Text)).Keys;
    private bool KeyboardShown => Service == AIService.Keyboard || HostAI.HostExe() != null;   // 没装输入法就不列它
    private AIService[] Services => Enum.GetValues<AIService>().Where(s => s != AIService.Keyboard || KeyboardShown).ToArray();

    private void PageAI()
    {
        Header(L.T("AI 服务"));
        var c = Card();
        var s = Service;
        var list = Services;
        servicePick = c.Add(new DeskPickRow(L.T("用哪个"), list.Select(DeskAI.Title).ToList(), Array.IndexOf(list, s), i => { if (!loading) Pick(list[i]); }));
        bool connected = ChatGPTAuth.IsConnected, working = signingIn != null, keyed = s is AIService.Claude or AIService.Other;
        switch (s)
        {
            case AIService.Keyboard:
                c.Add(new DeskRow(L.T("Typefly AI 输入法")) { Detail = L.T("不用再登录一次。要换 AI 服务，在 Typefly AI 输入法的设置里换。") }
                      .With(Btn(L.T("打开键盘的设置"), async () =>
                      {
                          try { await HostAI.SendAsync("settings", TimeSpan.FromSeconds(10), CancellationToken.None); }
                          catch (Exception e) { Log.Write($"打开键盘的设置失败：{e.Message}"); Say(e.Message, true); }
                      })));
                break;
            case AIService.ChatGPT:
                var account = new DeskRow(L.T("ChatGPT 账号"))
                {
                    Value = working ? L.T("正在连接…") : connected ? L.T("已连接") + (ChatGPTAuth.Email.Length > 0 ? "  " + ChatGPTAuth.Email : "") : L.T("还没连接"),
                };
                account.With(working ? Btn(L.T("取消"), () => signingIn?.Cancel())
                             : connected ? Btn(L.T("断开"), async () => { models.Clear(); var t = ChatGPTAuth.DisconnectAsync(); RefreshPage(); await t; RefreshPage(); })
                             : Btn(L.T("同意并连接…"), async () => await ConnectAsync(), true));
                c.Add(account);
                if (connected) ModelRow(c);
                break;
            default:
                if (s == AIService.Other)
                {
                    int pi = Array.FindIndex(DeskAI.Presets, p => p.Url == DeskAI.BaseUrl(url.Text));
                    var names = DeskAI.Presets.Select(p => p.Name).Append(L.T("自己填")).ToList();
                    providerPick = c.Add(new DeskPickRow(L.T("服务商"), names, pi < 0 ? names.Count - 1 : pi, i =>
                    {
                        if (loading) return;
                        if (i < DeskAI.Presets.Length) url.Text = DeskAI.Presets[i].Url;
                        else { url.Text = ""; url.Focus(); }
                        RefreshPage();
                    }));
                    c.Add(new DeskRow(L.T("接口地址")).With(url, true));
                }
                key.PlaceholderText = SavedKey.Length > 0 ? L.T("已存好（加密在这台电脑上）") : L.T("粘贴到这里");
                c.Add(new DeskRow("API Key").With(key, true));
                var buttons = new List<RoundButton> { Btn(L.T("同意并保存"), async () => await SaveKeyAsync(), true) };
                if (SavedKey.Length > 0) buttons.Add(Btn(L.T("删掉 Key"), () => { DeskStore.SetSecret(KeyName, ""); models.Clear(); Say(""); RefreshPage(); }));
                var page = KeyPage();
                c.Add(new DeskButtonsRow(page != null ? L.T("去拿 Key") : null, () => { if (KeyPage() is { } p) Links.Open(p); }, buttons.ToArray()));
                bool hasModel = keyed && (SavedKey.Length > 0 || s == AIService.Other && DeskAI.IsLocal(DeskAI.OtherUrl)) || models.Count > 0;
                if (hasModel) ModelRow(c);
                break;
        }
        note.ForeColor = noteBad ? DeskUi.Red : DeskUi.Secondary;
        stack.Add(note);
        stack.Add(privacy);
    }

    private void ModelRow(DeskCard c)
    {
        var m = DeskAI.Model(Service);
        if (models.Count > 0)
        {
            modelPick = c.Add(new DeskPickRow(L.T("模型"), models, models.IndexOf(m), i => PickModel(models[i])));
            if (models.IndexOf(m) < 0) modelPick.Value = m;
        }
        else
        {
            if (!modelBox.Focused) modelBox.Text = m;
            c.Add(new DeskRow(L.T("模型")).With(modelBox, true));
        }
    }

    private bool noteBad;
    private void Say(string text, bool bad = false)
    {
        noteBad = bad;
        note.ForeColor = bad ? DeskUi.Red : DeskUi.Secondary;
        note.Text = text;
        stack.PerformLayout();
    }

    private void SyncProvider()
    {
        if (providerPick == null) return;
        int i = Array.FindIndex(DeskAI.Presets, p => p.Url == DeskAI.BaseUrl(url.Text));
        bool was = loading;
        loading = true;
        providerPick.Value = providerPick.Items[i < 0 ? providerPick.Items.Count - 1 : i];
        providerPick.Invalidate();
        loading = was;
    }

    private void Pick(AIService s)
    {
        signingIn?.Cancel();
        DeskAI.Service = s;
        Log.Write($"AI 服务换成 {s}");
        models.Clear();
        url.Text = DeskAI.OtherUrl;
        key.Text = "";
        Say("");
        RefreshPage();
        if (s == AIService.ChatGPT ? ChatGPTAuth.IsConnected : DeskAI.Own && DeskAI.Ready) _ = LoadModelsAsync();
    }

    private void PickModel(string m)
    {
        if (!loading && m.Length > 0 && Service != AIService.Keyboard) DeskAI.SetModel(Service, m);
    }

    private async Task LoadModelsAsync()
    {
        var s = Service;
        try
        {
            var list = await DeskAI.ModelsAsync(s, CancellationToken.None);
            if (IsDisposed || s != Service) return;
            models = list.ToList();
            var m = DeskAI.Model(s);
            if (list.Count > 0 && !list.Contains(m)) DeskAI.SetModel(s, list[0]);
            Say(DeskAI.Ready ? L.T("接好了 ✓ 可以用了。") : "");
            if (page == "ai") RefreshPage();
        }
        catch (GuideException e) { if (!IsDisposed && s == Service) Say(e.Message, true); }
        catch (Exception e)
        {
            Log.Write($"拿模型列表出错：{e.GetType().Name}");
            if (!IsDisposed && s == Service) Say(L.T("拿不到模型列表，可以在「模型」里自己打名字。"), true);
        }
    }

    /// 「同意并保存」：Key 加密存在这台电脑上
    private async Task SaveKeyAsync()
    {
        var k = key.Text.Trim();
        if (Service == AIService.Other)
        {
            if (DeskAI.BaseUrl(url.Text) is not { } b) { Say(L.T("接口地址不对：要以 https:// 开头。"), true); return; }
            if (b != DeskAI.BaseUrl(DeskAI.OtherUrl))
            {
                // 换了一家：上一家的 Key 不能发给它
                DeskStore.SetSecret("other.key", "");
                DeskAI.OtherModel = "";
                models.Clear();
                modelBox.Text = "";
            }
            DeskAI.OtherUrl = b;
        }
        if (k.Length == 0 && SavedKey.Length == 0 && !(Service == AIService.Other && DeskAI.IsLocal(DeskAI.OtherUrl)))
        {
            Say(L.T("先把 API Key 粘贴进来。"), true);
            RefreshPage();
            key.Focus();
            return;
        }
        bool kept = k.Length == 0 || DeskStore.SetSecret(KeyName, k);
        key.Text = "";
        Say(L.T("正在连接…"));
        RefreshPage();
        await LoadModelsAsync();
        if (!kept && !IsDisposed) Say(L.T("能用，但 Key 没能存到这台电脑上：关掉 Typefly Desk 以后要再填一次。"), true);
    }

    private async Task ConnectAsync()
    {
        if (signingIn != null) return;
        using var cts = signingIn = new CancellationTokenSource(TimeSpan.FromMinutes(10));
        try
        {
            var connecting = ChatGPTAuth.ConnectAsync(s => { if (!IsDisposed) Say(s); }, cts.Token);
            RefreshPage();
            await connecting;
            signingIn = null;
            if (IsDisposed) return;
            Say("");
            ShowNow("ai");
            _ = LoadModelsAsync();
        }
        catch (OperationCanceledException) { signingIn = null; if (!IsDisposed) { Say(""); RefreshPage(); } }
        catch (Exception e)
        {
            signingIn = null;
            if (e is not GuideException) Log.Write($"连接 ChatGPT 出错：{e.GetType().Name}");
            if (!IsDisposed) { Say(e is GuideException ? e.Message : L.T("没连上，请再试一次。"), true); RefreshPage(); }
        }
    }

    // MARK: 测试用

    internal string PageForTest => page;
    internal IReadOnlyList<(string Id, string Icon, string Text)> NavForTest => nav.Items;
    internal string NoteForTest => note.Text;
    internal string PrivacyForTest => privacy.Text;
    internal Task SaveForTest(string address, string k) { loading = true; url.Text = address; key.Text = k; loading = false; return SaveKeyAsync(); }
    internal void PickForTest(AIService s)
    {
        if (page != "ai") ShowPage("ai");
        servicePick?.Pick(Array.IndexOf(Services, s));
    }
    internal IReadOnlyList<string> ModelsForTest => models;
    internal string ProviderForTest => providerPick?.Value ?? "";
    internal string ModelForTest => DeskAI.Model(Service);
    internal void TypeModelForTest(string m) { modelBox.Text = m; PickModel(m); }
    internal bool KeyBoxEmptyForTest => key.Text.Length == 0;
    internal IEnumerable<Control> ContentForTest => stack.Items;
    internal DeskStack StackForTest => stack;
    internal void RebuildForTest() => Rebuild();
}
