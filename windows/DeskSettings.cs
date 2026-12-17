using System.Diagnostics;
using Microsoft.Win32;

namespace TypeflyGuide;

// 设置窗口（选 AI、开机打开、手机版）和右下角的图标：Typefly Desk 自己的，不靠输入法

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

/// 右下角的小飞：叫它、做过的事、设置、手机版、退出
internal sealed class DeskTray : IDisposable
{
    private readonly NotifyIcon icon = new();
    private readonly ContextMenuStrip menu;

    public DeskTray(Action quit)
    {
        menu = BuildMenu(quit);
        using (var s = typeof(DeskTray).Assembly.GetManifestResourceStream("Typefly.ico"))
            if (s != null) icon.Icon = new Icon(s, SystemInformation.SmallIconSize);
        icon.Text = "Typefly Desk " + Program.Version;
        icon.ContextMenuStrip = menu;
        icon.MouseClick += (_, e) => { if (e.Button == MouseButtons.Left) Guide.Shared.Open(); };
        icon.Visible = true;
    }

    internal static ContextMenuStrip BuildMenu(Action quit)
    {
        var m = new ContextMenuStrip { ShowImageMargin = false };
        void Add(string text, Action run) => m.Items.Add(new ToolStripMenuItem(text, null, (_, _) => run()));
        Add(L.T("打开提问框（双击 Ctrl）"), () => Guide.Shared.Open());
        Add(L.T("做过的事…"), TaskHistoryForm.ShowNow);
        Add(L.T("设置…"), DeskSettings.ShowNow);
        m.Items.Add(new ToolStripSeparator());
        Add(L.T("iPhone 上的 Typefly AI 键盘…"), PhoneApp.Open);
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

/// 一块圆角的底，里面放一组设置
internal sealed class SettingsCard : Panel
{
    public SettingsCard()
    {
        BackColor = GuideTheme.Field;
        SetStyle(ControlStyles.ResizeRedraw | ControlStyles.OptimizedDoubleBuffer | ControlStyles.AllPaintingInWmPaint, true);
    }
    protected override void OnPaintBackground(PaintEventArgs e)
    {
        e.Graphics.Clear(Parent?.BackColor ?? GuideTheme.Back);
        GuideTheme.FillRound(e.Graphics, ClientRectangle, LogicalToDeviceUnits(12), BackColor);
    }
}

internal sealed class DeskSettings : Form
{
    private static DeskSettings? current;

    private readonly Label aiTitle = new(), deskTitle = new(), phoneTitle = new(), version = new();
    private readonly SettingsCard ai = new(), desk = new(), phone = new();
    private readonly Dictionary<AIService, RadioButton> radios = new();
    private readonly Label about = new(), account = new(), urlLabel = new(), keyLabel = new(), modelLabel = new(), providerLabel = new(), note = new(), privacy = new();
    private readonly RoundButton connect = new(), disconnect = new(), cancel = new(), keyboardSettings = new(), save = new(), forgetKey = new(), getKey = new(), store = new();
    private readonly ComboBox provider = new() { DropDownStyle = ComboBoxStyle.DropDownList }, model = new();
    private readonly TextBox url = new(), key = new() { UseSystemPasswordChar = true };
    private readonly CheckBox atLogin = new();
    private readonly Label atLoginHint = new(), phoneName = new(), phoneText = new();
    private readonly PictureBox qr = new() { SizeMode = PictureBoxSizeMode.Zoom };
    private CancellationTokenSource? signingIn;
    private bool loading;   // 正在把存下的值填进界面：不当成你改的

    public static void ShowNow()
    {
        if (current is not { IsDisposed: false }) current = new DeskSettings();
        current.Reload();
        if (current.WindowState == FormWindowState.Minimized) current.WindowState = FormWindowState.Normal;
        current.Show();
        Native.SetForegroundWindow(current.Handle);
        current.Activate();
    }

    internal DeskSettings()
    {
        Text = L.T("Typefly Desk 设置");
        AutoScaleMode = AutoScaleMode.Dpi;
        Font = new Font(L.T("Microsoft YaHei UI"), 10f);
        BackColor = GuideTheme.Back;
        ForeColor = GuideTheme.Fore;
        FormBorderStyle = FormBorderStyle.FixedSingle;
        MaximizeBox = false;
        StartPosition = FormStartPosition.CenterScreen;
        AutoScroll = true;
        try { Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath); } catch { }

        foreach (var (l, t) in new[] { (aiTitle, L.T("AI 服务")), (deskTitle, "Typefly Desk"), (phoneTitle, L.T("手机上也能用")) })
        {
            l.Text = t;
            l.AutoSize = true;
            l.Font = new Font(Font, FontStyle.Bold);
        }
        foreach (var s in Enum.GetValues<AIService>())
        {
            var r = new RadioButton { Text = DeskAI.Title(s), AutoSize = true };
            r.CheckedChanged += (_, _) => { if (r.Checked && !loading) Pick(s); };
            radios[s] = r;
            ai.Controls.Add(r);
        }
        foreach (var l in new[] { about, account, note, privacy, atLoginHint, phoneText, urlLabel, keyLabel, modelLabel, providerLabel, version }) { l.AutoSize = true; l.UseMnemonic = false; }
        foreach (var l in new[] { about, privacy, atLoginHint, phoneText, version }) l.ForeColor = GuideTheme.Dim;
        about.Text = L.T("不用再登录一次。要换 AI 服务，在 Typefly AI 键盘的设置里换。");
        providerLabel.Text = L.T("服务商");
        urlLabel.Text = L.T("接口地址");
        keyLabel.Text = "API Key";
        modelLabel.Text = L.T("模型（要能看图的）");
        privacy.Text = L.T("帮你做事时，任务窗口的截图和你打的字、说的话，直接从这台电脑发给你选的 AI 服务，不经过我们。");
        Style(connect, L.T("同意并连接…"), true);
        Style(cancel, L.T("取消"), false);
        Style(disconnect, L.T("断开"), false);
        Style(keyboardSettings, L.T("打开键盘的设置"), false);
        Style(save, L.T("同意并保存"), true);
        Style(forgetKey, L.T("删掉 Key"), false);
        Style(getKey, L.T("去拿 Key"), false);
        Style(store, L.T("在 App Store 打开"), false);
        foreach (var p in DeskAI.Presets) provider.Items.Add(p.Name);
        provider.Items.Add(L.T("自己填"));
        foreach (var c in new Control[] { provider, model, url, key }) { c.BackColor = GuideTheme.Back; c.ForeColor = GuideTheme.Fore; }
        provider.FlatStyle = model.FlatStyle = GuideTheme.Dark ? FlatStyle.Flat : FlatStyle.Standard;
        url.BorderStyle = key.BorderStyle = BorderStyle.FixedSingle;
        ai.Controls.AddRange(new Control[] { about, keyboardSettings, account, connect, cancel, disconnect, providerLabel, provider, urlLabel, url, keyLabel, key, getKey, forgetKey, save, modelLabel, model, note, privacy });

        atLogin.Text = L.T("登录 Windows 时打开");
        atLogin.AutoSize = true;
        atLoginHint.Text = L.T("在后台等着，双击 Ctrl 就出来。");
        desk.Controls.AddRange(new Control[] { atLogin, atLoginHint });

        qr.Image = QrCode.Encode(PhoneApp.Url).ToBitmap(6);
        qr.AccessibleName = L.T("App Store 二维码");
        phoneName.Text = L.T("Typefly AI 键盘");
        phoneName.AutoSize = true;
        phoneName.Font = new Font(Font.FontFamily, 12f, FontStyle.Bold);
        phoneText.Text = L.T("在 iPhone 上用母语打字，发出去就是对方的语言。用 iPhone 相机扫一下。");
        phone.Controls.AddRange(new Control[] { qr, phoneName, phoneText, store });
        version.Text = "Typefly Desk " + Program.Version;
        Controls.AddRange(new Control[] { aiTitle, ai, deskTitle, desk, phoneTitle, phone, version });

        connect.Click += async (_, _) => await ConnectAsync();
        cancel.Click += (_, _) => signingIn?.Cancel();
        disconnect.Click += async (_, _) =>
        {
            model.Items.Clear();
            var t = ChatGPTAuth.DisconnectAsync();
            Reload();
            await t;
        };
        keyboardSettings.Click += async (_, _) =>
        {
            try { await HostAI.SendAsync("settings", TimeSpan.FromSeconds(10), CancellationToken.None); }
            catch (Exception e) { Log.Write($"打开键盘的设置失败：{e.Message}"); Say(e.Message, true); }
        };
        save.Click += async (_, _) => await SaveKeyAsync();
        key.KeyDown += async (_, e) => { if (e.KeyCode == Keys.Enter) { e.SuppressKeyPress = true; await SaveKeyAsync(); } };
        forgetKey.Click += (_, _) => { DeskStore.SetSecret(KeyName, ""); model.Items.Clear(); Reload(); };
        getKey.Click += (_, _) => { if (KeyPage() is { } page) Links.Open(page); };
        store.Click += (_, _) => PhoneApp.Open();
        provider.SelectedIndexChanged += (_, _) =>
        {
            if (loading) return;
            if (provider.SelectedIndex < DeskAI.Presets.Length) url.Text = DeskAI.Presets[provider.SelectedIndex].Url;
            else { url.Text = ""; url.Focus(); }
        };
        url.TextChanged += (_, _) => { if (!loading) { SyncProvider(); LayOut(); } };
        model.SelectionChangeCommitted += (_, _) => PickModel(model.SelectedItem as string ?? "");
        model.Validated += (_, _) => PickModel(model.Text.Trim());
        atLogin.CheckedChanged += (_, _) => { if (!loading) Autostart.On = atLogin.Checked; };
        FormClosing += (_, _) => { PickModel(model.Text.Trim()); signingIn?.Cancel(); };
        FormClosed += (_, _) => { if (current == this) current = null; };
        DpiChanged += (_, _) => BeginInvoke(LayOut);
        Reload();
    }

    protected override void OnHandleCreated(EventArgs e)
    {
        base.OnHandleCreated(e);
        int dark = GuideTheme.Dark ? 1 : 0;
        try { Native.DwmSetWindowAttribute(Handle, 20, ref dark, sizeof(int)); } catch { }   // 标题栏也跟着深色
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing) qr.Image?.Dispose();
        base.Dispose(disposing);
    }

    private static void Style(RoundButton b, string text, bool main)
    {
        b.Text = text;
        b.TabStop = true;
        b.BackColor = main ? GuideTheme.Accent : GuideTheme.Raised;
        b.ForeColor = main ? Color.White : GuideTheme.Fore;
        if (!main) b.Edge = GuideTheme.Border;
    }

    private AIService Service => DeskAI.Service;
    private string KeyName => Service == AIService.Claude ? "claude.key" : "other.key";
    private string SavedKey => Service == AIService.Claude ? DeskAI.ClaudeKey : DeskAI.OtherKey;
    private string? KeyPage() => Service == AIService.Claude ? DeskAI.ClaudeKeyPage
        : DeskAI.Presets.FirstOrDefault(p => p.Url == DeskAI.BaseUrl(url.Text)).Keys;

    private void Say(string text, bool bad = false)
    {
        note.Text = text;
        note.ForeColor = bad ? GuideTheme.Danger : GuideTheme.Dim;
        LayOut();
    }

    /// 把存下的值填进界面，再去拿模型列表
    internal void Reload()
    {
        loading = true;
        radios[Service].Checked = true;
        url.Text = DeskAI.OtherUrl;
        SyncProvider();
        key.Text = "";
        model.Text = DeskAI.Model(Service);
        atLogin.Checked = Autostart.On;
        loading = false;
        Say("");
        if (Service == AIService.ChatGPT ? ChatGPTAuth.IsConnected : DeskAI.Own && DeskAI.Ready) _ = LoadModelsAsync();
    }

    private void SyncProvider()
    {
        bool was = loading;
        loading = true;
        int i = Array.FindIndex(DeskAI.Presets, p => p.Url == DeskAI.BaseUrl(url.Text));
        provider.SelectedIndex = i < 0 ? DeskAI.Presets.Length : i;
        loading = was;
    }

    private void Pick(AIService s)
    {
        signingIn?.Cancel();
        DeskAI.Service = s;
        Log.Write($"AI 服务换成 {s}");
        model.Items.Clear();
        Reload();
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
            loading = true;
            model.Items.Clear();
            model.Items.AddRange(list.ToArray<object>());
            var m = DeskAI.Model(s);
            if (list.Count > 0 && !list.Contains(m)) DeskAI.SetModel(s, m = list[0]);
            model.Text = m;
            loading = false;
            Say(DeskAI.Ready ? L.T("接好了 ✓ 可以用了。") : "");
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
                model.Items.Clear();
                model.Text = "";
            }
            DeskAI.OtherUrl = b;
        }
        if (k.Length == 0 && SavedKey.Length == 0 && !(Service == AIService.Other && DeskAI.IsLocal(DeskAI.OtherUrl)))
        {
            Say(L.T("先把 API Key 粘贴进来。"), true);
            key.Focus();
            return;
        }
        bool kept = k.Length == 0 || DeskStore.SetSecret(KeyName, k);
        key.Text = "";
        Say(L.T("正在连接…"));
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
            LayOut();
            await connecting;
            signingIn = null;
            if (IsDisposed) return;
            ShowNow();
        }
        catch (OperationCanceledException) { signingIn = null; if (!IsDisposed) Say(""); }
        catch (Exception e)
        {
            signingIn = null;
            if (e is not GuideException) Log.Write($"连接 ChatGPT 出错：{e.GetType().Name}");
            if (!IsDisposed) Say(e is GuideException ? e.Message : L.T("没连上，请再试一次。"), true);
        }
    }

    // MARK: 排版：只摆现在用得上的几样，窗口跟着长短变

    private int U(int px) => LogicalToDeviceUnits(px);

    private void LayOut()
    {
        if (IsDisposed) return;
        SuspendLayout();
        AutoScrollPosition = Point.Empty;
        int m = U(20), pad = U(16), gap = U(8), w = U(480), inner = w - 2 * pad, bh = U(32), labelW = U(96), fieldX = pad + labelW, fieldW = inner - labelW;
        int y;

        void Row(Control c, int x, int width, int height) => c.Bounds = new Rectangle(x, y + (height - c.Height) / 2, width, c.Height);
        void Field(Label l, Control c, int width)
        {
            l.Location = new Point(pad, y + (bh - l.PreferredHeight) / 2);
            Row(c, fieldX, width, bh);
            y += bh + gap;
        }
        void Text(Label l, int x, int width)
        {
            l.MaximumSize = new Size(width, 0);
            l.Location = new Point(x, y);
            y += l.GetPreferredSize(new Size(width, 0)).Height + gap;
        }
        // 一排按钮，从 right 往左排
        void Buttons(int right, params RoundButton[] list)
        {
            foreach (var b in list)
            {
                int bw = TextRenderer.MeasureText(b.Text, b.Font).Width + U(28);
                right -= bw;
                b.Bounds = new Rectangle(right, y, bw, bh);
                right -= gap;
            }
        }

        var s = Service;
        bool connected = ChatGPTAuth.IsConnected, working = signingIn != null, keyed = s is AIService.Claude or AIService.Other;
        bool hasModel = s == AIService.ChatGPT ? connected : keyed && (SavedKey.Length > 0 || s == AIService.Other && DeskAI.IsLocal(DeskAI.OtherUrl));
        bool keyboard = s == AIService.Keyboard || HostAI.HostExe() != null;   // 没装输入法就不列它
        radios[AIService.Keyboard].Visible = keyboard;
        about.Visible = keyboardSettings.Visible = s == AIService.Keyboard;
        account.Visible = s == AIService.ChatGPT;
        connect.Visible = s == AIService.ChatGPT && !connected && !working;
        cancel.Visible = s == AIService.ChatGPT && working;
        disconnect.Visible = s == AIService.ChatGPT && connected && !working;
        provider.Visible = providerLabel.Visible = url.Visible = urlLabel.Visible = s == AIService.Other;
        key.Visible = keyLabel.Visible = save.Visible = keyed;
        forgetKey.Visible = keyed && SavedKey.Length > 0;
        getKey.Visible = keyed && KeyPage() != null;
        model.Visible = modelLabel.Visible = hasModel;
        note.Visible = note.Text.Length > 0;
        account.Text = connected ? L.T("已连接") + (ChatGPTAuth.Email.Length > 0 ? "  " + ChatGPTAuth.Email : "") : L.T("还没连接");
        key.PlaceholderText = keyed && SavedKey.Length > 0 ? L.T("已存好（加密在这台电脑上）") : L.T("粘贴到这里");

        // AI 服务
        y = pad;
        foreach (var (kind, r) in radios)
        {
            if (kind == AIService.Keyboard && !keyboard) continue;
            r.Location = new Point(pad, y);
            y += U(30);
        }
        y += gap;
        switch (s)
        {
            case AIService.Keyboard:
                Text(about, pad, inner);
                Buttons(pad + inner, keyboardSettings);
                y += bh + gap;
                break;
            case AIService.ChatGPT:
                account.Location = new Point(pad, y + (bh - account.PreferredHeight) / 2);
                Buttons(pad + inner, working ? cancel : connected ? disconnect : connect);
                y += bh + gap;
                break;
            default:
                if (s == AIService.Other) { Field(providerLabel, provider, fieldW); Field(urlLabel, url, fieldW); }
                Field(keyLabel, key, fieldW);
                Buttons(pad + inner, new[] { save, forgetKey, getKey }.Where(b => b == save || (b == forgetKey ? SavedKey.Length > 0 : KeyPage() != null)).ToArray());
                y += bh + gap;
                break;
        }
        if (hasModel)
        {
            modelLabel.Location = new Point(pad, y + (bh - modelLabel.PreferredHeight) / 2);
            int x = pad + modelLabel.PreferredWidth + gap;
            Row(model, x, pad + inner - x, bh);
            y += bh + gap;
        }
        if (note.Text.Length > 0) Text(note, pad, inner);
        Text(privacy, pad, inner);
        ai.Size = new Size(w, y - gap + pad);

        // Typefly Desk
        y = pad - U(2);
        atLogin.Location = new Point(pad, y);
        y += U(30);
        Text(atLoginHint, pad, inner);
        desk.Size = new Size(w, y - gap + pad);

        // 手机上也能用
        int side = U(112), tx = pad + side + pad, tw = inner - side - pad;
        qr.Bounds = new Rectangle(pad, pad, side, side);
        y = pad;
        Text(phoneName, tx, tw);
        Text(phoneText, tx, tw);
        int sw = TextRenderer.MeasureText(store.Text, store.Font).Width + U(28);
        store.Bounds = new Rectangle(tx, y, sw, bh);
        phone.Size = new Size(w, Math.Max(y + bh, pad + side) + pad);

        y = m;
        foreach (var (title, card) in new[] { (aiTitle, ai), (deskTitle, desk), (phoneTitle, phone) })
        {
            title.Location = new Point(m + U(4), y);
            y += title.PreferredHeight + gap;
            card.Location = new Point(m, y);
            y += card.Height + U(18);
        }
        version.Location = new Point(m + U(4), y - U(8));
        y = version.Top + version.PreferredHeight + U(12);

        // 比屏幕高就在窗口里滚
        int max = (IsHandleCreated ? Screen.FromControl(this) : Screen.PrimaryScreen!).WorkingArea.Height - U(60);
        AutoScrollMinSize = new Size(0, y);
        ClientSize = new Size(w + 2 * m + (y > max ? SystemInformation.VerticalScrollBarWidth : 0), Math.Min(y, max));
        ResumeLayout();
        Invalidate(true);
    }

    // MARK: 测试用

    internal string NoteForTest => note.Text;
    internal string PrivacyForTest => privacy.Text;
    internal Task SaveForTest(string address, string k) { loading = true; url.Text = address; key.Text = k; loading = false; return SaveKeyAsync(); }
    internal void PickForTest(AIService s) => radios[s].Checked = true;
    internal IReadOnlyList<string> ModelsForTest => model.Items.Cast<string>().ToList();
    internal string ProviderForTest => provider.Text;
    internal string ModelForTest => model.Text;
    internal void TypeModelForTest(string m) { model.Text = m; PickModel(m); }
    internal bool KeyBoxEmptyForTest => key.Text.Length == 0;
}
