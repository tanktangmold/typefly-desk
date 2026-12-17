using System.Drawing.Drawing2D;
using Microsoft.Win32;

namespace TypeflyGuide;

/// 提问框就是展开的「刘海」：深色、上边贴着屏幕顶、下面两个角是圆的，从屏幕顶上正中间往下展开（挡住要点的地方时挪到下方）。
/// 向导自己在做的时候，过一会儿收回成小刘海（Notch），不挡你的界面；要你看、要你点的时候自己放下来；
/// 双击 Ctrl（或 Ctrl+Alt+G）收起、放下。
/// 点按钮不会抢走前台程序的焦点（截图里它还是平时的样子，下拉框也不会被关掉）；只有点输入框、AI 写的字时才接键盘。
internal sealed partial class GuidePanel : Form
{
    public enum Kind { Info, Error, Done }

    public event Action<string>? Submitted;
    /// 点了一个答案（问你的时候给的选项）
    public event Action<string>? ChoicePicked;
    /// 右上角、小条上的「暂停」「继续」
    public event Action? PausePressed, ResumePressed;
    /// 「帮我做」：计划下面的「改一下」；暂停时的「这步教我」；等你做的那一步上的「剩下的你帮我做」
    public event Action? RevisePressed, TeachPressed, HandOverPressed;
    /// 做了很多步还没做完 / 好像卡住了：「继续做」「换个办法」
    public event Action? ContinuePressed, OtherWayPressed;
    public event Action? NextPressed, EndPressed, FillPressed, CopyPressed, RunPressed, MicPressed, TypedWhileListening, StartPressed,
        FixPressed, RecheckPressed, SkipPressed, SetupPressed, SettingsPressed;
    public event Action<string, bool>? OpenPressed;
    public event Action<bool>? Confirmed;
    public event Action<GuideMode>? ModeChanged;

    private readonly Label title = new(), hint = new(), message = new(), footnote = new(), modeHint = new();
    private readonly TextBox field = new();
    private readonly TextBox draft = new();   // 「打字」这一步 AI 写好的字
    private readonly Spinner spinner = new();
    private readonly RoundButton change = new(), keep = new(), fill = new(), run = new(), copy = new(), open = new(), next = new(), start = new(), end = new();
    // 设置检查：去打开那一页 / 再检查一次 / 先不管 / （出错时）检查设置 / 打开设置
    private readonly RoundButton fix = new(), recheck = new(), skip = new(), setup = new(), settings = new();
    // 右上角固定的两个：「结束」一直在（哪种样子都在同一个地方）；「暂停 / 继续」向导在操作、暂停了才有。「关闭」：结束以后那张小结
    private readonly RoundButton pause = new(), close = new();
    private readonly RoundButton revise = new(), teach = new(), handOver = new();
    private readonly RoundButton goOn = new(), otherWay = new();
    // 做法：做完的任务存成做法、打开成果文件夹、「我的做法」（再跑、定时、提醒）
    private readonly RoundButton saveRecipe = new(), openFolder = new(), myRecipes = new(), watchMe = new(), history = new(), lookTogether = new();
    public event Action? SaveRecipePressed, OpenFolderPressed, RecipesPressed, WatchPressed, HistoryPressed, LookTogetherPressed;
    private readonly RoundButton sound = new();   // 「声音设置」：换麦克风、看音量
    private readonly Panel messageHost = new();
    private readonly RoundButton expandAll = new();
    private string fullMessage = "", collapsedMessage = "";
    private bool showAll;
    // 「不回的时候：10 秒后自动 ▾」：做法按钮那一排的最右边
    private readonly RoundButton autoPick = new();
    public event Action<int>? AutoWaitChanged;
    // 倒计时：默认按钮上写「开始做（10 秒后自动）」，到 0 就替你点；你动一下鼠标、按一下键就停
    private readonly System.Windows.Forms.Timer countdown = new() { Interval = 250 };
    private Button? countdownButton;
    private string countdownText = "";
    private long countdownStart, countdownEnd;
    // 倒计时的按钮一直按最长的字（「开始做（10 秒后自动）」）占位：秒数变少、倒数停下时按钮不缩，旁边的「改一下」不会滑到你的鼠标底下
    private Button? wideButton;
    private string wideText = "";
    private string SizeText(Button b) => b == wideButton && shownButtons.Contains(b) ? wideText : b.Text;
    private long listenStartedAt;
    private string heardText = "";
    private float micLevel;
    private string micName = "";
    /// 等你做的那一步上给不给「剩下的你帮我做」（向导按做法设）
    public bool OfferHandOver;
    /// 收起来的控制条上的名字：「向导正在操作」/「帮我做」
    public string RunTitle = "";
    /// 「帮我做」在后台连续做：忙的时候不放下面板，只留最上面的进度条
    public bool Quiet;
    private bool canPause, paused;
    private int stepNow, stepMax;
    // 三种做法：指给我看 / 一起做 / 帮我做
    private readonly RoundButton[] modeButtons = { new(), new(), new() };
    private GuideMode mode = GuideMode.Together;
    private Font? choiceFont;
    private int fieldLines = 1;
    // 问你的时候给的几个答案：每个一个按钮，点一下就是回答
    private readonly List<Button> choiceButtons = new();
    private readonly List<string> choices = new();
    private const int FieldMaxLines = 6;
    private bool answering;   // 在等你回答（计划里的问题、做到一半问你的）：输入框用来回答
    private string? fieldPrompt;
    private readonly RoundButton mic = new();   // 麦克风：点一下说话，再点一下就问
    // 放入文件：输入框里麦克风左边的回形针（也可以把文件拖到面板上）；放进来的文件在输入框下面一排小块，点一下去掉
    private readonly RoundButton attach = new();
    private readonly List<RoundButton> fileChips = new();
    public event Action<string[]>? FilesAdded;
    public event Action<int>? FileRemoved;
    private readonly ToolTip tips = new();
    private Font? textDraftFont, codeFont;
    private bool draftIsCode, listening, voiceTyping;
    private readonly HashSet<Button> shownButtons = new();
    private string? openUrl;
    private bool openFollows, atBottom, busy, messageShown, buttonsShown, draftShown;
    private Screen? screenRef;
    private float fontScale;
    private readonly Notch notch = new();
    private readonly System.Windows.Forms.Timer collapseTimer = new() { Interval = 2500 };
    private string pill = "", pendingPill = "";
    private long userOpenedAt;   // 你按 Ctrl+Alt+G、点小刘海放下来的时候（Environment.TickCount64）

    /// 收成了小刘海（向导还开着）
    public bool Collapsed { get; private set; }
    // 和小刘海一个颜色（不跟着系统的浅色、深色走）：展开、收起看起来是同一个东西
    // 简单的样子：跟着 Windows 的浅色 / 深色，一种强调色（系统蓝），圆角按钮
    private readonly Color back = GuideTheme.Back, fore = GuideTheme.Fore, dim = GuideTheme.Dim,
        fieldBack = GuideTheme.Field, buttonBack = GuideTheme.Secondary, border = GuideTheme.Border,
        errorColor = GuideTheme.Danger, doneColor = GuideTheme.Dark ? Color.FromArgb(80, 210, 110) : Color.FromArgb(36, 138, 61);
    public static readonly Color TitlePurple = GuideTheme.Accent;

    // 展开、收起的动画：高度从刘海那么高变到整个提问框（或者反过来）
    private readonly System.Windows.Forms.Timer anim = new() { Interval = 15 };
    private int animFrom, animTo, animStep, fullHeight;
    private bool collapsing;
    private Rectangle placed;   // 排好版的位置（高度是完整的高度）
    private Rectangle fieldBox, draftBox, segBox;   // 输入框、AI 写的字、分段按钮的圆角底（OnPaint 画）
    private GraphicsPath? outline;                  // 面板的外形：画一圈细边
    private const int AnimSteps = 9;

    public GuidePanel()
    {
        FormBorderStyle = FormBorderStyle.None;
        ShowInTaskbar = false;
        TopMost = true;
        StartPosition = FormStartPosition.Manual;
        KeyPreview = true;
        AutoScaleMode = AutoScaleMode.None;
        Text = "Typefly Desk";
        BackColor = back;
        ForeColor = fore;

        title.Text = L.T("找不到在哪？问 Typefly Desk");
        title.ForeColor = fore;
        hint.Text = L.T("双击 Ctrl 收起 · 第二下按住不放说话 · Esc 结束");
        hint.ForeColor = dim;
        field.PlaceholderText = L.T("想找什么？比如：怎么关掉通知");
        field.BorderStyle = BorderStyle.None;   // 圆角的底自己画（OnPaint）
        field.BackColor = fieldBack;
        field.ForeColor = fore;
        // 长的问题、长的回答自动换行，框跟着长高（最多 FieldMaxLines 行，再多就在框里滚）；回车还是「问」
        field.Multiline = true;
        field.WordWrap = true;
        field.AcceptsReturn = false;
        field.ScrollBars = ScrollBars.None;
        field.TextChanged += (_, _) => { if (FieldLines() != fieldLines) Relayout(); };
        message.UseMnemonic = false;
        message.AutoSize = false;
        // 字太多时（几十步的清单）：在这一块里滚，面板不会比屏幕高；清单只显示最后 5 步，「展开全部」看全部
        messageHost.AutoScroll = true;
        messageHost.Controls.Add(message);
        expandAll.TextAlign = ContentAlignment.MiddleLeft;
        expandAll.Click += (_, _) =>
        {
            showAll = !showAll;
            message.Text = showAll ? fullMessage : collapsedMessage;
            Relayout();
        };
        draft.ReadOnly = true;
        draft.Multiline = true;
        draft.WordWrap = true;
        draft.ScrollBars = ScrollBars.Vertical;
        draft.BorderStyle = BorderStyle.None;
        draft.BackColor = fieldBack;
        draft.ForeColor = fore;
        draft.TabStop = false;
        // 底下只留一行小字；长的说明放在鼠标移上去的提示里
        footnote.Text = L.T("双击 Ctrl 开关 · 第二下按住说话 · Esc 结束 · 截图只发给你设好的 AI，不保存") + " · " + Program.Version;
        tips.SetToolTip(footnote, L.T("打开就在听：直接说，说完按回车就问；也可以打字（一打字就不听了）。说的话由 Windows 的语音识别转成文字，和 Win+H 一样。" +
                            "要看下一步时才截一次屏：截图和问题只发给你在「设置」里选的 AI 服务，不保存。") + "\nTypefly Desk " + Program.Version);
        footnote.ForeColor = dim;
        footnote.AutoSize = false;
        spinner.ForeColor = GuideTheme.Accent;
        spinner.BackColor = back;
        change.Text = L.T("改");
        keep.Text = L.T("不改");
        fill.Text = L.T("填进去");
        run.Text = L.T("运行");
        copy.Text = L.T("复制");
        open.Text = L.T("直接打开这一页");
        next.Text = L.T("下一步");
        start.Text = L.T("开始");
        fix.Text = L.T("去打开");
        recheck.Text = L.T("再检查一次");
        skip.Text = L.T("先不管，开始用");
        setup.Text = L.T("检查设置");
        settings.Text = L.T("打开设置");
        end.Text = L.T("结束");
        close.Text = L.T("关闭");
        pause.Text = L.T("暂停");
        revise.Text = L.T("改一下");
        teach.Text = L.T("这步教我");
        handOver.Text = L.T("剩下的你帮我做");
        sound.Text = L.T("声音设置");
        goOn.Text = L.T("继续做");
        otherWay.Text = L.T("换个办法");
        saveRecipe.Text = L.T("存成做法");
        openFolder.Text = L.T("打开文件夹");
        myRecipes.Text = L.T("我的做法");
        saveRecipe.Click += (_, _) => SaveRecipePressed?.Invoke();
        openFolder.Click += (_, _) => OpenFolderPressed?.Invoke();
        lookTogether.Text = L.T("一起看");
        lookTogether.Click += (_, _) => LookTogetherPressed?.Invoke();
        myRecipes.Click += (_, _) => RecipesPressed?.Invoke();
        watchMe.Text = L.T("看我做");
        watchMe.Click += (_, _) => WatchPressed?.Invoke();
        history.Text = L.T("做过的事");
        history.Click += (_, _) => HistoryPressed?.Invoke();
        tips.SetToolTip(history, L.T("向导帮你做成的事：让它做了什么、什么时候、做了哪几步；可以删"));
        tips.SetToolTip(watchMe, L.T("你自己做一遍，向导记下每一步，存成做法：下次它照着做，也能定时做。密码、验证码不记"));
        tips.SetToolTip(saveRecipe, L.T("把刚才这件事存下来、起个名字：下次向导照着做（大部分步骤不用再问 AI），还能定时做"));
        tips.SetToolTip(myRecipes, L.T("存好的做法：再跑一次、设定时；还有提醒"));
        goOn.Click += (_, _) => ContinuePressed?.Invoke();
        otherWay.Click += (_, _) => OtherWayPressed?.Invoke();
        StyleAutoPick();
        autoPick.Click += (_, _) =>
        {
            var menu = new ContextMenuStrip { ShowImageMargin = false, ShowCheckMargin = true };
            for (int i = 0; i < Prefs.AutoWaitNames.Length; i++)
            {
                int k = i;
                var item = new ToolStripMenuItem(L.T(Prefs.AutoWaitNames[i])) { Checked = Prefs.AutoWait == i };
                item.Click += (_, _) => { Prefs.AutoWait = k; StyleAutoPick(); Relayout(); AutoWaitChanged?.Invoke(k); };
                menu.Items.Add(item);
            }
            menu.Show(autoPick, new Point(0, autoPick.Height));
        };
        countdown.Tick += (_, _) => CountdownTick();
        foreach (var b in Buttons)
        {
            b.BackColor = buttonBack;
            b.ForeColor = fore;
        }
        mic.Text = "\uE720";   // Segoe 图标字体里的麦克风（放在输入框里面的右边）
        mic.Under = GuideTheme.Field;
        mic.TextAlign = ContentAlignment.MiddleCenter;
        StyleMic();
        tips.SetToolTip(mic, L.T("说出你的问题：点一下开始，说完再点一下（也可以双击 Ctrl、第二下按住不放说）"));
        attach.Text = "\uE723";   // 回形针
        attach.Under = GuideTheme.Field;
        attach.TextAlign = ContentAlignment.MiddleCenter;
        attach.BackColor = GuideTheme.Field;
        attach.ForeColor = dim;
        tips.SetToolTip(attach, L.T("放入文件：Excel、Word、PPT、PDF、照片（可以多选，也可以直接拖到这里）。向导在这台电脑上读出内容，按内容做任务"));
        // 主要的那一个：蓝底白字；别的是浅灰底
        foreach (var b in new[] { change, fill, run, start, fix, settings, handOver, goOn, saveRecipe, lookTogether })
        {
            b.BackColor = GuideTheme.Accent;
            b.ForeColor = Color.White;
        }
        // 「结束」：浅红底、红字、带一个小方块（不是一大块红）
        end.BackColor = GuideTheme.DangerTint;
        end.ForeColor = GuideTheme.Danger;
        foreach (var b in new[] { pause, end })
        {
            b.TextImageRelation = TextImageRelation.ImageBeforeText;
            b.ImageAlign = ContentAlignment.MiddleCenter;
            b.TextAlign = ContentAlignment.MiddleCenter;
        }
        StylePause();
        tips.SetToolTip(end, L.T("马上停下（也可以随时按 Esc）。改过的地方不会撤销。"));
        string[] modeNames = { L.T("指给我看"), L.T("一起做"), L.T("帮我做") };
        for (int i = 0; i < modeButtons.Length; i++)
        {
            var b = modeButtons[i];
            b.Text = modeNames[i];
            var m = (GuideMode)i;
            b.Under = GuideTheme.Field;
            tips.SetToolTip(b, ModeTip(m));
            b.Click += (_, _) =>
            {
                if (mode == m) return;
                SetMode(m);
                ModeChanged?.Invoke(m);
            };
        }
        modeHint.ForeColor = dim;
        modeHint.AutoSize = false;
        modeHint.UseMnemonic = false;
        StyleModes();

        change.Click += (_, _) => Confirmed?.Invoke(true);
        keep.Click += (_, _) => Confirmed?.Invoke(false);
        fill.Click += (_, _) => FillPressed?.Invoke();
        run.Click += (_, _) => RunPressed?.Invoke();
        mic.Click += (_, _) => MicPressed?.Invoke();
        attach.Click += (_, _) => PickFiles();
        AllowDrop = true;
        field.AllowDrop = true;
        foreach (var c in new Control[] { this, field })
        {
            c.DragEnter += (_, e) => { if (e.Data?.GetDataPresent(DataFormats.FileDrop) == true) e.Effect = DragDropEffects.Copy; };
            c.DragDrop += (_, e) => { if (e.Data?.GetData(DataFormats.FileDrop) is string[] files && files.Length > 0) FilesAdded?.Invoke(files); };
        }
        copy.Click += (_, _) => CopyPressed?.Invoke();
        open.Click += (_, _) => { if (openUrl != null) OpenPressed?.Invoke(openUrl, openFollows); };
        next.Click += (_, _) => NextPressed?.Invoke();
        start.Click += (_, _) => StartPressed?.Invoke();
        fix.Click += (_, _) => FixPressed?.Invoke();
        recheck.Click += (_, _) => RecheckPressed?.Invoke();
        skip.Click += (_, _) => SkipPressed?.Invoke();
        setup.Click += (_, _) => SetupPressed?.Invoke();
        settings.Click += (_, _) => SettingsPressed?.Invoke();
        end.Click += (_, _) => EndPressed?.Invoke();
        close.Click += (_, _) => EndPressed?.Invoke();
        revise.Click += (_, _) => RevisePressed?.Invoke();
        teach.Click += (_, _) => TeachPressed?.Invoke();
        handOver.Click += (_, _) => HandOverPressed?.Invoke();
        pause.Click += (_, _) => { if (paused) ResumePressed?.Invoke(); else PausePressed?.Invoke(); };
        notch.Clicked += () => Expand(true);
        notch.TogglePressed += () => { if (paused) ResumePressed?.Invoke(); else PausePressed?.Invoke(); };
        notch.EndPressed += () => EndPressed?.Invoke();
        collapseTimer.Tick += (_, _) => { collapseTimer.Stop(); AutoCollapse(); };
        SetupTuck();
        anim.Tick += (_, _) => AnimTick();
        field.KeyDown += (_, e) =>
        {
            if (e.KeyCode == Keys.A && e.Control) { e.SuppressKeyPress = true; field.SelectAll(); return; }
            if (e.KeyCode != Keys.Enter) return;
            e.SuppressKeyPress = true;
            if (listening) MicPressed?.Invoke();   // 在听的时候按回车：说完了，就问
            else Submitted?.Invoke(field.Text);
        };
        // 在听的时候你自己打字（或者删字）：不听了，留着框里的字让你接着改
        // 只认真的打字：刚开始听的一小会儿（松开 Ctrl+Alt+G、输入法自己的按键）、按着 Ctrl/Alt、控制字符都不算；字真的变了才算
        field.KeyPress += (_, e) =>
        {
            if (!listening || char.IsControl(e.KeyChar)) return;
            if (Environment.TickCount64 - listenStartedAt < 800) return;
            if ((ModifierKeys & (Keys.Control | Keys.Alt)) != 0) return;
            BeginInvoke(() => { if (listening && field.Text != heardText) TypedWhileListening?.Invoke(); });
        };
        mic.Paint += (_, e) =>
        {
            // 在听：按钮底下一条白线跟着音量长短（看得出麦克风有没有声音）
            if (!listening || micLevel <= 0) return;
            int h = Math.Max(2, mic.Height / 10), w = (int)(mic.Width * Math.Min(1f, micLevel));
            using var b = new SolidBrush(Color.FromArgb(235, 255, 255, 255));
            e.Graphics.FillRectangle(b, 0, mic.Height - h - 1, w, h);
        };
        sound.Click += (_, _) => OpenPressed?.Invoke("ms-settings:sound", false);
        Controls.AddRange(new Control[] { title, hint, field, mic, attach, spinner, messageHost, expandAll, draft, change, keep, fill, run, copy, open, next, start, fix, recheck, skip, setup, settings, close, end, pause, revise, teach, handOver, sound, autoPick, goOn, otherWay, saveRecipe, openFolder, myRecipes, watchMe, history, lookTogether, footnote, modeHint });
        Controls.AddRange(modeButtons);
    }

    // end 也在这里（一样的字体、边框），但不排在下面那一排里：它固定在右上角
    private Button[] Buttons => new[] { change, keep, fill, run, copy, open, next, start, fix, recheck, skip, setup, settings, close, end, revise, teach, handOver, sound, goOn, otherWay, saveRecipe, openFolder, myRecipes, watchMe, history, lookTogether };
    private static readonly Color StopRed = Color.FromArgb(206, 58, 52);

    /// 「暂停」灰色；暂停了变成紫色的「继续」
    private void StylePause()
    {
        pause.BackColor = paused ? GuideTheme.Accent : buttonBack;
        pause.ForeColor = paused ? Color.White : fore;
        pause.Text = paused ? L.T("继续") : L.T("暂停");
        int size = (int)Math.Round(11 * (fontScale > 0 ? fontScale : 1));
        var old = pause.Image;
        pause.Image = GlyphArt.Image(paused ? Glyphs.Play : Glyphs.Pause, size, pause.ForeColor);
        old?.Dispose();
    }

    /// 选中的做法是紫色的
    private void StyleModes()
    {
        for (int i = 0; i < modeButtons.Length; i++)
        {
            bool on = (int)mode == i;
            var b = modeButtons[i];
            // 分段按钮：选中的那块是白的（浮起来），别的和槽一个颜色
            b.BackColor = on ? GuideTheme.Raised : fieldBack;
            b.ForeColor = on ? fore : dim;
            b.Edge = on && !GuideTheme.Dark ? Color.FromArgb(222, 222, 228) : Color.Empty;
            b.Invalidate();
        }
        // 一行短的说明（长的在鼠标移上去的提示里）
        modeHint.Text = mode switch
        {
            GuideMode.Point => L.T("圈出来给你看，你自己点。"),
            GuideMode.Together => L.T("能做的向导直接做，你随时可以插手。"),
            _ => L.T("先一次问清楚，再一口气做完。"),
        } + L.T("发送、付款、删除留给你按。");
        tips.SetToolTip(modeHint, ModeTip(mode));
    }

    private static string ModeTip(GuideMode m) => m switch
    {
        GuideMode.Point => L.T("圈出来给你看，你自己点。"),
        GuideMode.Together => L.T("能做的向导直接做（点、滚、改设置、填字），不一步步问你；你随时可以自己插手。"),
        _ => L.T("说清楚要什么：向导先把要问的一次问完，然后一口气做完，最后告诉你结果。"),
    } + L.T("发送、付款、删除留给你自己按。");

    public void SetMode(GuideMode m)
    {
        mode = m;
        StyleModes();
        if (fontScale > 0) Relayout();
    }

    /// 输入框里的提示（null：平时的「想找什么？」）
    public void SetFieldPrompt(string? prompt)
    {
        fieldPrompt = prompt;
        field.PlaceholderText = prompt ?? L.T("想找什么？比如：怎么关掉通知");
    }

    private void StyleAutoPick()
    {
        autoPick.Text = L.F("不回的时候：{0} ▾", L.T(Prefs.AutoWaitNames[Prefs.AutoWait]));
        autoPick.BackColor = BackColor;
        autoPick.ForeColor = dim;
        tips.SetToolTip(autoPick, L.T("向导给了建议、你没回的时候怎么办（发送、付款、删除、安装、登录永远等你自己按）"));
    }

    /// 默认按钮倒计时：seconds 秒后替你点它；你动一下鼠标或按一下键就停下，等你自己选
    public void CountDown(string buttonText, int seconds)
    {
        StopCountdown();
        var b = shownButtons.FirstOrDefault(x => x.Text == buttonText);
        if (b == null) return;
        countdownButton = b;
        countdownText = buttonText;
        countdownStart = Environment.TickCount64;
        countdownEnd = countdownStart + seconds * 1000L;
        b.Text = L.F("{0}（{1} 秒后自动）", buttonText, seconds);
        wideButton = b;
        wideText = b.Text;
        Relayout();
        countdown.Start();
    }

    public void StopCountdown()
    {
        countdown.Stop();
        if (countdownButton is { } b)
        {
            b.Text = countdownText;
            countdownButton = null;
            if (Visible) Relayout();
        }
    }

    public bool CountingDown => countdownButton != null;

    /// 你在看这个面板：鼠标在面板上（周围留一点），或者键盘在向导这边
    private bool YouAreHere()
    {
        var r = Bounds; int pad = DeviceDpi * 24 / 96; r.Inflate(pad, pad);
        if (r.Contains(Cursor.Position)) return true;
        var fg = Native.GetForegroundWindow();
        return fg != IntPtr.Zero && Native.ProcessOf(fg) == (uint)Environment.ProcessId;
    }

    private void CountdownTick()
    {
        if (countdownButton is not { } b || !shownButtons.Contains(b)) { StopCountdown(); return; }
        long now = Environment.TickCount64;
        // 开始倒计时以后你在面板上动过鼠标、在面板里按过键：不替你点了（你在别的窗口里打字、干活不算：那正是「不回的时候」）
        if (Visible && !Collapsed && now - countdownStart > 400 && Native.IdleTime().TotalMilliseconds < now - countdownStart - 300 && YouAreHere()) { StopCountdown(); return; }
        if (now >= countdownEnd) { StopCountdown(); b.PerformClick(); return; }
        int left = (int)Math.Ceiling((countdownEnd - now) / 1000.0);
        var text = L.F("{0}（{1} 秒后自动）", countdownText, left);
        if (b.Text != text) { b.Text = text; Relayout(); }
    }

    private void StyleMic()
    {
        bool on = listening || voiceTyping;
        mic.BackColor = on ? GuideTheme.Danger : fieldBack;   // 平时：输入框里一个灰色的小麦克风；在听：红底
        mic.ForeColor = on ? Color.White : dim;
        mic.Invalidate();
    }

    protected override bool ShowWithoutActivation => true;

    protected override CreateParams CreateParams
    {
        get
        {
            var cp = base.CreateParams;
            cp.ExStyle |= Native.WS_EX_TOOLWINDOW | Native.WS_EX_TOPMOST;
            cp.ClassStyle |= 0x00020000;   // CS_DROPSHADOW：浅色的面板放在白网页上也看得出边
            return cp;
        }
    }

    protected override void OnHandleCreated(EventArgs e)
    {
        base.OnHandleCreated(e);
        Native.SetWindowDisplayAffinity(Handle, Native.WDA_EXCLUDEFROMCAPTURE);
        try
        {
            int on = GuideTheme.Dark ? 1 : 0;   // 深色时输入框的滚动条也是深色的
            Native.DwmSetWindowAttribute(Handle, 20, ref on, sizeof(int));
        }
        catch { }
    }

    protected override void WndProc(ref Message m)
    {
        if (TuckWndProc(ref m)) return;
        // 点按钮、勾选框时不抢焦点；只有点输入框（或者要选 AI 写的字）时才变成前台、接键盘
        if (m.Msg == Native.WM_MOUSEACTIVATE)
        {
            var p = PointToClient(Cursor.Position);
            bool typing = field.Bounds.Contains(p) || (draft.Visible && draft.Bounds.Contains(p));
            m.Result = (IntPtr)(typing ? Native.MA_ACTIVATE : Native.MA_NOACTIVATE);
            return;
        }
        base.WndProc(ref m);
    }

    protected override void OnDpiChanged(DpiChangedEventArgs e)
    {
        e.Cancel = true;   // 自己按这块屏幕的缩放排版
        Relayout();
    }

    protected override void OnKeyDown(KeyEventArgs e)
    {
        if (e.KeyCode == Keys.Escape)
        {
            e.Handled = true;
            EndPressed?.Invoke();
            return;
        }
        base.OnKeyDown(e);
    }

    // MARK: 几种样子

    public void ShowAsking(Screen screen, GuideMode m)
    {
        screenRef = screen;
        atBottom = false;
        InTask = false;
        ResetTuck(screen);
        collapseTimer.Stop();
        Collapsed = false;
        notch.Hide();
        field.Text = "";
        messageShown = false;
        shownButtons.Clear(); wideButton = null;
        openUrl = null;
        shownButtons.Add(myRecipes);
        shownButtons.Add(watchMe);
        shownButtons.Add(history);
        buttonsShown = true;
        answering = false;
        SetFieldPrompt(null);
        mode = m;
        StyleModes();
        Relayout();
        FocusField();
    }

    /// 点回形针：选文件（可以多选）
    private void PickFiles()
    {
        using var dlg = new OpenFileDialog { Multiselect = true, Filter = Attachments.DialogFilter, Title = L.T("放入文件"), RestoreDirectory = true };
        var top = TopMost;
        TopMost = false;
        try
        {
            if (dlg.ShowDialog(this) == DialogResult.OK && dlg.FileNames.Length > 0) FilesAdded?.Invoke(dlg.FileNames);
        }
        finally { TopMost = top; }
    }

    /// 输入框下面那一排：放进来的文件（名字 + 读到哪了），每块点一下就去掉
    public void SetFiles(IReadOnlyList<string> labels)
    {
        while (fileChips.Count > labels.Count)
        {
            var c = fileChips[^1];
            fileChips.RemoveAt(fileChips.Count - 1);
            Controls.Remove(c);
            c.Dispose();
        }
        while (fileChips.Count < labels.Count)
        {
            var c = new RoundButton { BackColor = GuideTheme.Field, ForeColor = fore, Font = new Font(UiFamily(), 12 * (fontScale > 0 ? fontScale : 1), FontStyle.Regular, GraphicsUnit.Pixel), TextAlign = ContentAlignment.MiddleCenter };
            int index = fileChips.Count;
            c.Click += (_, _) => FileRemoved?.Invoke(index);
            tips.SetToolTip(c, L.T("点一下去掉这个文件"));
            fileChips.Add(c);
            Controls.Add(c);
        }
        for (int i = 0; i < labels.Count; i++) fileChips[i].Text = "\U0001F4CE " + labels[i] + "  ✕";
        Relayout();
    }

    public IReadOnlyList<string> FileChipsForTest => fileChips.Select(c => c.Text).ToList();

    public void FocusField()
    {
        Reveal();
        Native.SetForegroundWindow(Handle);
        Activate();
        field.Focus();
    }

    /// Ctrl+Alt+G（向导开着时）：放下来的收成小刘海，收着的放下来
    public void ToggleNotch()
    {
        if (Collapsed || !Visible) Expand(true);
        else Collapse();
    }

    /// 收成屏幕顶上的小刘海：向导接着做，要你的时候再放下来
    public void Collapse()
    {
        collapseTimer.Stop();
        Collapsed = true;
        if (Visible && !Floating)
        {
            // 往上收回刘海里，收完换成小刘海
            collapsing = true;
            Animate(Height, NotchHeight);
            return;
        }
        if (Visible) Hide();
        ShowNotch();
    }

    /// 放下来（不抢焦点；你叫出来、还没问问题时把光标放进输入框）
    public void Expand(bool byUser)
    {
        // 你收起来、藏起来了：不把面板盖到你正在用的窗口上，只让小条变黄 / 出小卡片
        if (!byUser && tucked) { NeedsYou(); return; }
        if (byUser)
        {
            if (tucked) userExpanded = true;
            tucked = hiddenAll = false;
            toast.Hide();
            if (freePos == null) atBottom = notch.Bottom;
        }
        notch.Alert = false;
        collapseTimer.Stop();
        Collapsed = false;
        notch.Hide();
        if (byUser) userOpenedAt = Environment.TickCount64;
        Reveal();
        Native.SetWindowPos(Handle, Native.HWND_TOPMOST, 0, 0, 0, 0, Native.SWP_NOMOVE | Native.SWP_NOSIZE | Native.SWP_NOACTIVATE);
        if (byUser && !messageShown) FocusField();
        else if (byUser && busy) collapseTimer.Start();
    }

    /// 收着时的小条：向导在操作时是控制条（第几步、「暂停」「结束」），暂停了是「继续」「结束」，别的时候只有一行字
    private void ShowNotch()
    {
        if (hiddenAll) { notch.Hide(); return; }
        var bar = paused ? BarControls.Resume : busy && canPause ? BarControls.Pause : InTask ? BarControls.EndOnly : BarControls.None;
        // 「帮我做：第 12 步 · 已完成约 40%」：没有上限，只说做到第几步、大概做了多少
        var where = Percent >= 0 ? L.F("第 {0} 步 · 已完成约 {1}%", Math.Max(1, stepNow), Percent) : L.F("第 {0} 步", Math.Max(1, stepNow));
        var label = bar == BarControls.Pause && stepMax > 0
            ? (RunTitle.Length > 0 ? RunTitle + "：" + where : L.T("向导正在操作：") + where + "…")
            : pill;
        notch.Show(screenRef ?? Screen.PrimaryScreen!, label, busy, bar);
    }

    /// 向导在自己操作（「一起做」「帮我做」在做任务）：右上角多一个「暂停」，收起来的小条变成控制条；step/max：第几步、最多几步
    public void SetRun(bool canPause, int step, int max)
    {
        bool changed = this.canPause != canPause;
        this.canPause = canPause;
        stepNow = step;
        stepMax = max;
        if (changed && Visible) Relayout();
        if (Collapsed && notch.Visible) ShowNotch();
    }

    /// 暂停了：「已暂停」+「继续」「结束」。expand：放下提问框（你按的暂停）；false：收着就只在小条上说（你在操作，不挡你）
    public void ShowPaused(string text, string pillText, bool expand, bool canTeach = false)
    {
        paused = true;
        StylePause();
        SetMessage(text, Kind.Info, false, pillText);
        shownButtons.Clear(); wideButton = null;
        openUrl = null;
        if (canTeach) shownButtons.Add(teach);
        buttonsShown = canTeach;
        Relayout();
        pill = pendingPill;
        if (Collapsed && !expand) { ShowNotch(); return; }
        Expand(false);
    }

    /// 接着做了（或者结束了）：「继续」变回「暂停」
    public void ClearPaused()
    {
        if (!paused) return;
        paused = false;
        StylePause();
        if (Visible) Relayout();
        if (Collapsed && notch.Visible) ShowNotch();
    }

    public bool Paused => paused;

    /// 结束了：一张小结（做了什么、还没做什么），留着等你看完点「关闭」
    public void ShowEnded(string text, IReadOnlyList<string>? why = null)
    {
        paused = false;
        canPause = false;
        StylePause();
        SetMessage(text, Kind.Info, false, L.T("已结束"));
        // 开发模式：「为什么停？」点一个（点了就是回答，不是新的问题）
        if (why != null) { choices.AddRange(why); EnsureChoiceButtons(); }
        shownButtons.Clear(); wideButton = null;
        openUrl = null;
        shownButtons.Add(close);
        buttonsShown = true;
        Relayout();
        pill = pendingPill;
        Expand(false);
    }

    /// 结束的小结上接一句（「改进建议已记下」）
    public void AppendEnded(string line)
    {
        SetMessage(fullMessage + "\n\n" + line, Kind.Info, false, L.T("已结束"));
        shownButtons.Clear(); wideButton = null;
        shownButtons.Add(close);
        buttonsShown = true;
        Relayout();
    }

    /// 「暂停 / 继续」「结束」现在在屏幕上的哪里（收着时是小条上的，放下来时是右上角的）：测试用它真的去点
    public Rectangle? ToggleOnScreen => Collapsed ? notch.ToggleOnScreen : Visible && pause.Visible ? RectangleToScreen(pause.Bounds) : null;
    /// 测试用：下面那一排里写着 text 的按钮在屏幕上的位置（没显示就是 null）
    public Rectangle? ButtonOnScreen(string text) =>
        Visible && !Collapsed && shownButtons.FirstOrDefault(b => BaseText(b) == text && b.Visible) is { } b ? RectangleToScreen(b.Bounds) : null;
    public string ShownMessageForTest => message.Text;
    /// 已完成约百分之几（-1：还不知道）
    public int Percent = -1;
    public bool MessageRedForTest => message.ForeColor == errorColor;
    public void ExpandAllForTest() => expandAll.PerformClick();
    public bool ExpandAllShownForTest => expandAll.Visible;
    public Rectangle? EndOnScreen => Collapsed ? notch.EndOnScreen : Visible ? RectangleToScreen(end.Bounds) : null;
    public string NotchText => notch.Visible ? notch.Text : "";
    public BarControls NotchControls => notch.Visible ? notch.Controls : BarControls.None;

    /// 向导关掉：提问框、小刘海都收走
    public void HideAll()
    {
        collapseTimer.Stop();
        anim.Stop();
        collapsing = false;
        Collapsed = false;
        notch.Hide();
        toast.Hide();
        InTask = false;
        Hide();
    }

    /// 向导还在自己做、你没在看提问框（鼠标不在上面、没在里面打字、不是刚叫出来的）：收成小刘海。force：测试用
    public void AutoCollapse(bool force = false)
    {
        if (!busy || Collapsed || !Visible) return;
        bool watching = Bounds.Contains(Cursor.Position) || Native.GetForegroundWindow() == Handle ||
                        Environment.TickCount64 - userOpenedAt < 8000;
        if (watching && !force)
        {
            collapseTimer.Start();
            return;
        }
        Collapse();
    }

    /// 换了一个样子以后：要你看、要你点的放下来；向导自己在做的，放着的过一会儿收起来，收着的只换刘海上的字
    private void Present()
    {
        pill = pendingPill;
        if (busy)
        {
            if (ApplyLook()) return;
            if (Collapsed) ShowNotch();
            else if (Quiet) Collapse();   // 「帮我做」在后台做：不讲解，马上收起来
            else
            {
                Reveal();
                collapseTimer.Stop();
                collapseTimer.Start();
            }
        }
        else Expand(false);
    }

    /// 设置检查的单子：fixName 不是 null 时有「去打开（…）」；还有「再检查一次」「先不管，开始用」
    public void ShowSetup(string text, string? fixName, bool allOk)
    {
        SetMessage(text, allOk ? Kind.Done : Kind.Info, false, allOk ? L.T("都准备好了 ✓") : L.T("先设置一下"));
        fix.Text = fixName != null ? L.F("去打开（{0}）", fixName) : L.T("去打开");
        skip.Text = L.T("先不管，开始用");
        shownButtons.Clear(); wideButton = null;
        openUrl = null;
        if (fixName != null) shownButtons.Add(fix);
        if (!allOk) shownButtons.Add(recheck);
        shownButtons.Add(skip);
        buttonsShown = true;
        Relayout();
        Present();
    }

    /// 一步一步带你设置：一次只说一样（i/n），一句为什么、一句点哪里。好了向导自己会看到、自动进下一步。
    /// pointing：设置页已经打开、要拨的开关圈出来了（就不再给「打开设置」）
    public void ShowSetupStep(int index, int total, string name, string text, bool canOpen, bool pointing, bool optional)
    {
        var dots = total > 1 ? "  " + new string('●', index) + new string('○', total - index) : "";
        SetMessage(text, Kind.Info, false, L.F("{0}/{1} · {2}", index, total, name) + dots);
        fix.Text = pointing ? L.T("再打开一次设置") : L.T("打开设置");
        skip.Text = optional ? L.T("跳过，开始用") : L.T("先不管，开始用");
        shownButtons.Clear(); wideButton = null;
        openUrl = null;
        if (canOpen) shownButtons.Add(fix);
        shownButtons.Add(recheck);
        shownButtons.Add(skip);
        buttonsShown = true;
        Relayout();
        Present();
    }

    /// 设置好了的那一下：绿色、没有按钮（向导过一会儿自己往下走）
    public void ShowSetupDone(string text)
    {
        SetMessage(text, Kind.Done, false, L.T("好了 ✓"));
        shownButtons.Clear(); wideButton = null;
        openUrl = null;
        buttonsShown = true;
        Relayout();
        Present();
    }

    /// 出错了：可能是设置的问题时给「检查设置」，AI 服务没设好时给「打开设置」
    public void ShowFailure(string text, bool canCheck, bool canOpenSettings, bool canRetry = true)
    {
        SetMessage(text, Kind.Error, false, L.T("出了点问题"));
        shownButtons.Clear(); wideButton = null;
        openUrl = null;
        if (canOpenSettings) shownButtons.Add(settings);
        if (canCheck) shownButtons.Add(setup);
        if (canRetry) shownButtons.Add(next);
        buttonsShown = true;
        Relayout();
        Present();
    }

    /// 「帮我做」：计划和要问你的问题，等你一次回答完（输入框用来回答，「开始」就一口气做）
    /// 计划和开始前要问你的一个问题（有几个就一个一个问）：点一个答案，或者在上面的框里打字、直接说
    public void ShowPlan(string plan, int index, int total, string question, IReadOnlyList<string> options)
    {
        var head = total > 1 ? L.F("需要你回答（{0}/{1}）：{2}", index, total, question) : L.F("需要你回答：{0}", question);
        SetMessage(plan + "\n\n" + head + "\n" + AnswerHint(options.Count > 0, index < total ? L.T("下一个问题") : L.T("开始做")),
                   Kind.Info, false, L.T("等你回答"));
        AskInField(options, index < total ? L.T("在这里回答（可以直接说），按回车") : L.T("在这里回答（可以直接说），按回车就开始"));
        start.Text = L.T("不回答，直接开始");
        SetButtons(null, false, false, false, canStart: true);
    }

    /// 「帮我做」：计划列好了，等你点「开始做」（或者「改一下」重新说）
    public void ShowPlanConfirm(string plan)
    {
        SetMessage(plan + "\n\n" + L.T("点「开始做」，面板会收起来，只在屏幕最上面显示进度；随时可以暂停或结束。"),
                   Kind.Info, false, L.T("等你确认"));
        start.Text = L.T("开始做");
        shownButtons.Clear(); wideButton = null;
        openUrl = null;
        shownButtons.Add(start);
        shownButtons.Add(revise);
        buttonsShown = true;
        Relayout();
        Present();
    }

    /// 「改一下」：原来那句话放回输入框（全选），改完按回车重新做计划
    public void EditRequest(string text)
    {
        SetMessage(L.T("改一下要做的事，按回车重新列计划。"), Kind.Info, false, L.T("等你改"));
        SetButtons(null, false, false, false);
        field.Text = text;
        FocusField();
        field.SelectAll();
    }

    /// 「帮我做」开始做了：马上收起来，只留最上面的进度条
    public void RunQuietly(string text)
    {
        SetMessage(text, Kind.Info, true, L.T("帮我做"));
        shownButtons.Clear(); wideButton = null;
        openUrl = null;
        buttonsShown = false;
        Relayout();
        pill = pendingPill;
        Collapse();
    }

    /// 测试用：现在显示的按钮上的字
    public IReadOnlyList<string> ButtonTextsForTest => shownButtons.Select(BaseText).ToList();
    public void ClickButtonForTest(string text) { foreach (var b in shownButtons.ToList()) if (BaseText(b) == text) { b.PerformClick(); return; } }
    /// 测试用：正在倒计时的按钮上写的字（没在倒计时是空的）
    public string CountdownForTest => countdownButton?.Text ?? "";
    private string BaseText(Button b) => b == countdownButton ? countdownText : b.Text;

    /// 做到一半要你决定的事
    public void ShowQuestion(int number, string question, IReadOnlyList<string> options)
    {
        SetMessage(L.F("需要你回答：{0}", question) + "\n" + AnswerHint(options.Count > 0, L.T("接着做")),
                   Kind.Info, false, L.F("第 {0} 步 · 等你回答", number));
        AskInField(options, L.T("在这里回答（可以直接说），按回车接着做"));
        SetButtons(null, false, false, false);
    }

    private static string AnswerHint(bool hasOptions, string then) => hasOptions
        ? L.F("点下面的一个答案就{0}；别的答案在上面的框里打字或者直接说，按回车。", then)
        : L.F("在上面的框里打字或者直接说，按回车就{0}。", then);

    private void AskInField(IReadOnlyList<string> options, string prompt)
    {
        answering = true;
        field.Text = "";
        SetFieldPrompt(prompt);
        choices.Clear();
        choices.AddRange(options);
        EnsureChoiceButtons();
    }

    private void EnsureChoiceButtons()
    {
        while (choiceButtons.Count < choices.Count)
        {
            // 答案：浅蓝底、蓝字的圆角按钮
            var b = new RoundButton { BackColor = GuideTheme.AccentTint, ForeColor = GuideTheme.Accent, AutoEllipsis = true, Font = choiceFont ?? Font };
            b.Click += (o, _) => { if (o is Button me && me.Tag is string answer) ChoicePicked?.Invoke(answer); };
            choiceButtons.Add(b);
            Controls.Add(b);
        }
    }

    /// 测试用：现在给你点的答案
    public IReadOnlyList<string> Choices => choices;

    /// 测试用：点第 i 个答案（从 0 数）
    public Rectangle? ChoiceOnScreen(int i) => Visible && i < choices.Count && choiceButtons[i].Visible ? RectangleToScreen(choiceButtons[i].Bounds) : null;
    public void ClickChoiceForTest(int i) { if (i < choices.Count) choiceButtons[i].PerformClick(); }
    public int FieldHeightForTest => this.field.Height;
    public int FieldLineHeightForTest => LineHeight();

    /// 结果下面加上「存成做法」「打开文件夹」（原来的按钮留着）
    public void ResultExtras(bool canSave, bool canOpenFolder, bool canLook = false)
    {
        if (!canSave && !canOpenFolder && !canLook) return;
        if (canLook) shownButtons.Add(lookTogether);
        if (canSave) shownButtons.Add(saveRecipe);
        if (canOpenFolder) shownButtons.Add(openFolder);
        buttonsShown = true;
        Relayout();
    }

    /// 「帮我做」做完了：结果和做了哪些事，留着等你看完
    public void ShowResult(string text)
    {
        SetMessage(text, Kind.Done, false, L.T("做完了 ✓"));
        SetButtons(null, false, false, false);
    }

    public void ShowBusy(string text)
    {
        SetMessage(text, Kind.Info, true, L.T("向导在看…"));
        SetButtons(null, false, false, false);
    }

    public void ShowAuto(int number, string text)
    {
        stepNow = number;
        SetMessage(L.F("第 {0} 步（自动）：{1}", number, text), Kind.Info, true, L.F("第 {0} 步 · 自动在做", number));
        SetButtons(null, false, false, false);
    }

    public void ShowConfirm(int number, string question)
    {
        SetMessage(L.F("第 {0} 步：{1}", number, question), Kind.Info, false, L.F("第 {0} 步 · 等你决定", number));
        SetButtons(null, false, false, true);
    }

    /// 「打字」这一步：AI 写好的字放在框里给你看；「填进去」替你填（不按发送），「复制」你自己粘贴
    public void ShowType(int number, string say, string text, bool canFill, string? note = null)
    {
        var msg = L.F("第 {0} 步：{1}", number, say);
        msg += "\n" + (note ?? (canFill ? L.T("（点「填进去」，向导替你填好，发送你自己按）") : L.T("（点「复制」，再到那个框里按 Ctrl+V 粘贴）")));
        SetMessage(msg, Kind.Info, false, L.F("第 {0} 步 · 字写好了", number));
        SetDraft(text, code: false);
        SetButtons(null, false, true, false, canFill, true);
    }

    /// 「运行命令」这一步：完整的命令放在框里给你看；「运行」在后台替你跑（不开窗口），「复制」你自己到 PowerShell 里跑
    public void ShowCommand(int number, string say, string command, bool canRun, string? note = null)
    {
        var msg = L.F("第 {0} 步：{1}", number, say);
        msg += "\n" + (note ?? L.T("（点「运行」，向导在后台替你跑这条命令，不开窗口；跑出来的结果交给 AI 看下一步）"));
        SetMessage(msg, Kind.Info, false, L.F("第 {0} 步 · 等你运行", number));
        SetDraft(command, code: true);
        SetButtons(null, false, true, false, canCopy: true, canRun: canRun);
    }

    private void SetDraft(string text, bool code)
    {
        draftIsCode = code;
        if ((code ? codeFont : textDraftFont) is { } f) draft.Font = f;
        draft.Text = text.Replace("\r\n", "\n").Replace("\n", "\r\n");
        draft.Select(0, 0);
        draftShown = true;
    }

    // MARK: 语音提问

    public bool Listening => listening;

    /// 在听：按着 Ctrl+Alt+G 说（松开就问），或者点了麦克风（再点一下、按回车就问）
    public void ShowListening(bool byKey, string? device = null)
    {
        listening = true;
        listenStartedAt = Environment.TickCount64;
        heardText = "";
        micLevel = 0;
        if (device != null) micName = device;
        StyleMic();
        field.Text = "";
        if (answering)
        {
            field.PlaceholderText = byKey ? L.T("在听…说完松开 Ctrl") : L.T("在听…直接说，说完按回车（也可以打字）");
            return;
        }
        SetMessage((byKey ? L.T("在听…说完松开 Ctrl 就问") : L.T("在听…直接说，说完按回车就问（也可以打字）")) +
                   (micName.Length > 0 ? "\n" + L.F("麦克风：{0}（说话时麦克风按钮下面的白线会动）", micName) : ""),
                   Kind.Info, false, L.T("在听…"));
        SetButtons(null, false, false, false);
    }

    /// 在听时的音量（0–1）：画在麦克风按钮下面
    public void SetLevel(float level)
    {
        if (!listening) { micLevel = 0; return; }
        level = Math.Clamp(level, 0, 1);
        if (Math.Abs(level - micLevel) < 0.02f) return;
        micLevel = level;
        mic.Invalidate();
    }

    public float LevelForTest => micLevel;

    /// 开始听了 3 秒还没有一点声音：说出现在用的是哪个麦克风，给「声音设置」（还在听，说话照样算）
    public void ShowNoSound(string? device)
    {
        if (!listening || answering) return;
        var name = device ?? micName;
        SetMessage((name.Length > 0 ? L.F("没听到声音：现在用的是「{0}」。", name) : L.T("没听到声音：这台电脑好像没有可用的麦克风。")) + "\n" +
                   L.T("看看麦克风是不是被静音了（有的笔记本有静音键）、输入音量是不是 0；要换麦克风，点「声音设置」。还在听，直接说也行。"),
                   Kind.Error, false, L.T("没听到声音"));
        shownButtons.Clear(); wideButton = null;
        openUrl = null;
        shownButtons.Add(sound);
        buttonsShown = true;
        Relayout();
        Present();
    }

    /// 用的是 Windows 语音输入（Win+H）：它把说的话打进输入框，回车照常是问
    public void ShowVoiceTyping(bool byKey)
    {
        listening = false;
        voiceTyping = true;
        StyleMic();
        if (answering)
        {
            field.PlaceholderText = L.T("在听（Windows 语音输入）…说完按回车（也可以打字）");
            return;
        }
        SetMessage(byKey ? L.T("在听（Windows 语音输入）…说完松开 Ctrl 就问")
                         : L.T("在听（Windows 语音输入）…直接说，说完按回车就问（也可以打字）"),
                   Kind.Info, false, L.T("在听…"));
        SetButtons(null, false, false, false);
    }

    public void VoiceTypingOff()
    {
        if (!voiceTyping) return;
        voiceTyping = false;
        StyleMic();
        if (answering) SetFieldPrompt(fieldPrompt);
    }

    /// 你开始打字了：不再显示「在听」
    public void StoppedForTyping()
    {
        listening = false;
        StyleMic();
        if (answering) { SetFieldPrompt(fieldPrompt); return; }   // 问题还留着
        messageShown = false;
        Relayout();
    }

    public string FieldText => this.field.Text;

    private int LineHeight() => TextRenderer.MeasureText("中Ag", field.Font).Height;

    /// 框里的字（空着时是提示语）换行后有几行：1 到 FieldMaxLines
    private int FieldLines(int width = 0)
    {
        if (width <= 0) width = field.Width;
        var text = field.Text.Length > 0 ? field.Text : field.PlaceholderText ?? "";
        if (text.Length == 0 || width <= 0) return 1;
        int w = Math.Max(20, width - (int)(10 * (fontScale > 0 ? fontScale : 1)));
        var size = TextRenderer.MeasureText(text, field.Font, new Size(w, int.MaxValue),
                                            TextFormatFlags.WordBreak | TextFormatFlags.TextBoxControl | TextFormatFlags.NoPrefix);
        int lines = (int)Math.Ceiling(size.Height / (double)Math.Max(1, LineHeight()));
        return Math.Clamp(lines, 1, FieldMaxLines);
    }

    /// 边说边把听到的字放进输入框
    public void SetHeard(string text)
    {
        heardText = text;
        field.Text = text;
        field.SelectionStart = field.TextLength;
    }

    public void StopListening()
    {
        if (!listening) return;
        listening = false;
        StyleMic();
        if (answering) SetFieldPrompt(fieldPrompt);
    }

    public void ShowStep(int number, string say, bool done, string? url, bool pointing, string? note = null, bool yours = false)
    {
        // 「一起做」「帮我做」里停下来要你自己做的一步：第一句就说清楚
        var text = done ? L.F("找到了：{0}", say) : yours ? L.F("需要你自己做（第 {0} 步）：{1}", number, say) : L.F("第 {0} 步：{1}", number, say);
        if (note != null) text += "\n" + note;
        if (!pointing) text += "\n" + L.T("（这一步圈不出来，照着做完点「下一步」）");
        else if (yours && !done) text += "\n" + L.T("做完点「下一步」，向导接着做。");
        SetMessage(text, done ? Kind.Done : Kind.Info, false,
                   done ? L.T("找到了 ✓") : yours ? L.F("第 {0} 步 · 等你自己做", number) : L.F("第 {0} 步 · 等你", number));
        SetButtons(url, true, !done, false);
    }

    /// 出了问题、有一页设置能解决：给你一个「直接打开这一页」（只打开，开关你自己拨）
    public void ShowProblem(string text, string? url)
    {
        SetMessage(text, Kind.Error, false, L.T("出了点问题"));
        SetButtons(url, false, false, false);
    }

    /// 做了很多步还没做完（stuck = false），或者好像卡住了（stuck = true，多一个「换个办法」）：等你选；右上角「结束」照样在
    public void ShowCheckpoint(string text, bool stuck)
    {
        SetMessage(text, Kind.Info, false, stuck ? L.T("好像卡住了") : L.T("还没做完"));
        shownButtons.Clear(); wideButton = null;
        openUrl = null;
        shownButtons.Add(goOn);
        if (stuck) shownButtons.Add(otherWay);
        buttonsShown = true;
        Relayout();
        Present();
    }

    public void ShowMessage(string text, Kind kind, bool? next = null)
    {
        SetMessage(text, kind, false, kind switch { Kind.Done => L.T("好了 ✓"), Kind.Error => L.T("出了点问题"), _ => L.T("等你") });
        SetButtons(null, false, next ?? kind == Kind.Error, false);
    }

    /// 提问框挡住了要点的地方：挪到屏幕另一头
    public void KeepClear(Rectangle target)
    {
        int pad = (int)(40 * fontScale);
        if (!Rectangle.Inflate(Bounds, pad, pad).IntersectsWith(target)) return;
        if (freePos is { } fp)
        {
            // 你拖到的地方挡住了：只这一次挪到屏幕另一半（不改你记住的位置）
            var wa = (screenRef ?? Screen.FromPoint(Cursor.Position)).WorkingArea;
            freePos = new Point(fp.X, fp.Y + Height / 2 < wa.Top + wa.Height / 2 ? wa.Bottom - Height - pad : wa.Top + pad);
            Relayout();
            return;
        }
        atBottom = !atBottom;
        Relayout();
    }

    public string CurrentMessage => messageShown ? fullMessage : "";

    private void SetMessage(string text, Kind kind, bool isBusy, string pillText)
    {
        StopCountdown();
        pendingPill = pillText;
        draftShown = false;
        choices.Clear();
        if (answering) { answering = false; SetFieldPrompt(null); }
        fullMessage = text;
        collapsedMessage = CollapseList(text);
        showAll = false;
        message.Text = collapsedMessage;
        // 长长的一段（步骤清单）不整段标红：只有短的出错提示是红的
        bool longText = text.Count(c => c == '\n') > 6;
        message.ForeColor = kind switch { Kind.Error when !longText => errorColor, Kind.Done => doneColor, _ => fore };
        busy = isBusy;
        messageShown = true;
    }

    /// 「1. … 2. …」超过 5 行：只留最后 5 行，前面换成一句「前面还有 N 步」
    private static string CollapseList(string text)
    {
        var lines = text.Split('\n').ToList();
        var numbered = new System.Text.RegularExpressions.Regex(@"^\s*\d+\.\s");
        for (int i = 0; i < lines.Count; i++)
        {
            if (!numbered.IsMatch(lines[i])) continue;
            int j = i;
            while (j < lines.Count && numbered.IsMatch(lines[j])) j++;
            int run = j - i;
            if (run > 5)
            {
                int hide = run - 5;
                lines.RemoveRange(i, hide);
                lines.Insert(i, L.F("…前面还有 {0} 步（点「展开全部」看）", hide));
                i += 6;
            }
            else i = j;
        }
        return string.Join("\n", lines);
    }

    private void SetButtons(string? url, bool follow, bool showNext, bool confirm, bool canFill = false, bool canCopy = false, bool canRun = false,
                            bool canStart = false)
    {
        openUrl = url;
        openFollows = follow;
        shownButtons.Clear(); wideButton = null;
        if (confirm) { shownButtons.Add(change); shownButtons.Add(keep); }
        if (canFill) shownButtons.Add(fill);
        if (canRun) shownButtons.Add(run);
        if (canCopy) shownButtons.Add(copy);
        if (url != null) shownButtons.Add(open);
        if (showNext) shownButtons.Add(next);
        if (showNext && OfferHandOver) shownButtons.Add(handOver);
        if (canStart) shownButtons.Add(start);
        buttonsShown = true;
        Relayout();
        Present();
    }

    // MARK: 排版（按这块屏幕的缩放算像素）

    private void ApplyFonts(float s)
    {
        fontScale = s;
        var family = UiFamily();
        Font F(float px, FontStyle style = FontStyle.Regular) => new(family, px * s, style, GraphicsUnit.Pixel);
        title.Font = F(13, FontStyle.Bold);
        hint.Font = F(11);
        field.Font = F(15);
        message.Font = F(14);
        foreach (var b in Buttons) b.Font = F(13);
        pause.Font = F(12);
        end.Font = F(12);
        var oldStop = end.Image;
        end.Image = GlyphArt.Image(Glyphs.Stop, (int)Math.Round(9 * s), GuideTheme.Danger);
        oldStop?.Dispose();
        StylePause();
        choiceFont = F(13);
        foreach (var b in choiceButtons) b.Font = choiceFont;
        textDraftFont = F(14);
        codeFont = new Font("Consolas", 13 * s, FontStyle.Regular, GraphicsUnit.Pixel);
        draft.Font = draftIsCode ? codeFont : textDraftFont;
        mic.Font = new Font(IconFamily(), 14 * s, FontStyle.Regular, GraphicsUnit.Pixel);
        attach.Font = new Font(IconFamily(), 14 * s, FontStyle.Regular, GraphicsUnit.Pixel);
        foreach (var c in fileChips) c.Font = F(12);
        foreach (var b in modeButtons) b.Font = F(12);
        modeHint.Font = F(12);
        footnote.Font = F(11);
    }

    /// 图标字体：Windows 11 是 Segoe Fluent Icons，Windows 10 是 Segoe MDL2 Assets
    private static string IconFamily()
    {
        using var fonts = new System.Drawing.Text.InstalledFontCollection();
        return fonts.Families.Any(f => f.Name == "Segoe Fluent Icons") ? "Segoe Fluent Icons" : "Segoe MDL2 Assets";
    }

    internal static string UiFamily()
    {
        var ui = System.Globalization.CultureInfo.CurrentUICulture.Name;
        if (ui.StartsWith("zh-TW") || ui.StartsWith("zh-HK") || ui.Contains("Hant")) return "Microsoft JhengHei UI";
        if (ui.StartsWith("zh")) return "Microsoft YaHei UI";
        if (ui.StartsWith("ja")) return "Yu Gothic UI";
        return "Microsoft YaHei UI";   // 界面文字是中文
    }

    private void Relayout()
    {
        var scr = screenRef ?? Screen.FromPoint(Cursor.Position);
        var wa = scr.WorkingArea;
        float s = Native.ScaleAt(new Point(wa.X + wa.Width / 2, wa.Y + wa.Height / 2));
        if (Math.Abs(s - fontScale) > 0.01f) ApplyFonts(s);
        int w = (int)(520 * s), pad = (int)(18 * s), gap = (int)(10 * s), inner = w - 2 * pad;
        int y = (int)(14 * s);
        var ts = TextRenderer.MeasureText(title.Text, title.Font);
        // 右上角：「结束」永远在最右边；向导在操作（或暂停了）时左边多一个「暂停 / 继续」。都是小的圆角按钮
        int bh = (int)(26 * s), img = (int)Math.Round(9 * s);
        int ew = TextRenderer.MeasureText(end.Text, end.Font).Width + img + (int)(22 * s);
        end.SetBounds(w - pad - ew, y, ew, bh);
        end.Visible = true;
        int right = end.Left;
        pause.Visible = canPause || paused;
        if (pause.Visible)
        {
            int pw = TextRenderer.MeasureText(pause.Text, pause.Font).Width + img + (int)(22 * s);
            pause.SetBounds(end.Left - (int)(6 * s) - pw, y, pw, bh);
            right = pause.Left;
        }
        int tw = bh;
        tuck.Font = title.Font;
        tuck.SetBounds(right - (int)(4 * s) - tw, y, tw, bh);
        tuck.Visible = true;
        right = tuck.Left;
        title.SetBounds(pad, y + (bh - ts.Height) / 2, Math.Min(ts.Width, Math.Max(1, right - pad - gap)), ts.Height);
        hint.Visible = false;   // 快捷键写在最下面那一行小字里
        y += bh + gap;
        // 输入框：圆角的灰底（OnPaint 画），字在里面；麦克风在框里的右边
        int micW = (int)(30 * s), ipx = (int)(12 * s), ipy = (int)(8 * s);
        int fieldW = inner - 2 * ipx - 2 * micW - (int)(6 * s), one = field.PreferredHeight;
        fieldLines = FieldLines(fieldW);
        int fieldH = one + (fieldLines - 1) * LineHeight();
        fieldBox = new Rectangle(pad, y, inner, fieldH + 2 * ipy);
        field.SetBounds(pad + ipx, y + ipy, fieldW, fieldH);
        mic.SetBounds(fieldBox.Right - micW - (int)(5 * s), y + (one + 2 * ipy - micW) / 2, micW, micW);
        attach.SetBounds(mic.Left - micW - (int)(2 * s), mic.Top, micW, micW);
        y += fieldBox.Height + gap + (int)(2 * s);
        // 放进来的文件：一排小块（放不下就换行）
        if (fileChips.Count > 0)
        {
            int cx = pad, ch = (int)(24 * s), cg = (int)(6 * s);
            foreach (var c in fileChips)
            {
                int cw = Math.Min(inner, TextRenderer.MeasureText(c.Text, c.Font).Width + (int)(18 * s));
                if (cx > pad && cx + cw > pad + inner) { cx = pad; y += ch + cg; }
                c.SetBounds(cx, y - gap / 2, cw, ch);
                c.Visible = true;
                cx += cw + cg;
            }
            y += ch + gap / 2;
        }

        messageHost.Visible = messageShown;
        message.Visible = messageShown;
        spinner.Visible = messageShown && busy;
        expandAll.Visible = messageShown && collapsedMessage != fullMessage;
        if (messageShown)
        {
            int off = busy ? (int)(26 * s) : 0;
            int mw = inner - off;
            var ms = TextRenderer.MeasureText(message.Text, message.Font, new Size(mw, int.MaxValue), TextFormatFlags.WordBreak | TextFormatFlags.NoPrefix);
            // 最多占屏幕的 45%：再多就在这一块里滚（滚到最后，看到最新的）
            int maxH = (int)(wa.Height * 0.45);
            int hostH = ms.Height + 2;
            messageHost.BackColor = BackColor;
            // 只在放不下时才能滚（只上下滚）；字一直按宽度换行，不会出横的滚动条
            messageHost.AutoScroll = hostH > maxH;
            if (hostH > maxH)
            {
                int bar = SystemInformation.VerticalScrollBarWidth;
                ms = TextRenderer.MeasureText(message.Text, message.Font, new Size(mw - bar, int.MaxValue), TextFormatFlags.WordBreak | TextFormatFlags.NoPrefix);
                messageHost.SetBounds(pad + off, y, mw, maxH);
                message.SetBounds(0, 0, mw - bar - 2, ms.Height + 2);
                messageHost.AutoScrollMinSize = new Size(0, ms.Height + 2);
                messageHost.AutoScrollPosition = new Point(0, ms.Height);
                hostH = maxH;
            }
            else
            {
                messageHost.AutoScrollMinSize = Size.Empty;
                messageHost.SetBounds(pad + off, y, mw, hostH);
                message.SetBounds(0, 0, mw, hostH);
            }
            int sp = (int)(18 * s);
            spinner.SetBounds(pad, y + (int)(2 * s), sp, sp);
            y += hostH + gap;
            if (expandAll.Visible)
            {
                expandAll.Text = showAll ? L.T("收起") : L.T("展开全部");
                expandAll.Font = modeHint.Font;
                expandAll.ForeColor = TitlePurple;
                expandAll.BackColor = BackColor;
                int xw = TextRenderer.MeasureText(expandAll.Text, expandAll.Font).Width + (int)(12 * s);
                expandAll.SetBounds(pad, y - gap / 2, xw, (int)(22 * s));
                y += (int)(22 * s);
            }
        }

        draft.Visible = messageShown && draftShown;
        if (draft.Visible)
        {
            // 最多 7 行高，再多就在框里滚
            var ds = TextRenderer.MeasureText(draft.Text, draft.Font, new Size(inner - (int)(44 * s), int.MaxValue), TextFormatFlags.WordBreak);
            int line = TextRenderer.MeasureText("中", draft.Font).Height;
            int dh = Math.Min(ds.Height, line * 7) + (int)(10 * s);
            var bars = ds.Height > line * 7 ? ScrollBars.Vertical : ScrollBars.None;   // 字多时才要滚动条
            if (draft.ScrollBars != bars) draft.ScrollBars = bars;
            int dpx = (int)(10 * s), dpy = (int)(6 * s);
            draftBox = new Rectangle(pad, y, inner, dh + 2 * dpy);
            draft.SetBounds(pad + dpx, y + dpy, inner - 2 * dpx, dh);
            y += draftBox.Height + gap;
        }

        // 答案按钮：一个一个排，排不下换行
        for (int i = 0; i < choiceButtons.Count; i++) choiceButtons[i].Visible = messageShown && i < choices.Count;
        if (messageShown && choices.Count > 0)
        {
            int x = pad, h = (int)(32 * s);
            for (int i = 0; i < choices.Count; i++)
            {
                var b = choiceButtons[i];
                b.Text = choices[i];
                b.Tag = choices[i];
                int bw = Math.Min(inner, TextRenderer.MeasureText(SizeText(b), b.Font).Width + (int)(30 * s));
                if (x > pad && x + bw > pad + inner) { x = pad; y += h + (int)(6 * s); }
                b.SetBounds(x, y, bw, h);
                x += bw + (int)(8 * s);
            }
            y += h + gap;
        }

        foreach (var b in Buttons) if (b != end) b.Visible = buttonsShown && shownButtons.Contains(b);
        if (buttonsShown && shownButtons.Any(b => b != end))
        {
            int x = pad, h = (int)(30 * s);
            foreach (var b in Buttons)
            {
                if (b == end || !shownButtons.Contains(b)) continue;
                int bw = TextRenderer.MeasureText(SizeText(b), b.Font).Width + (int)(30 * s);
                b.SetBounds(x, y, bw, h);
                x += bw + (int)(8 * s);
            }
            y += h + gap;
        }

        {
            // 三种做法：一个分段按钮（灰色的槽，选中的那块是白的）
            y += (int)(2 * s);
            int h = (int)(28 * s), ins = (int)(2 * s), x = pad + ins;
            foreach (var b in modeButtons)
            {
                int bw = TextRenderer.MeasureText(SizeText(b), b.Font).Width + (int)(26 * s);
                b.SetBounds(x, y + ins, bw, h - 2 * ins);
                x += bw;
            }
            segBox = new Rectangle(pad, y, x + ins - pad, h);
            autoPick.Font = modeHint.Font;
            int aw = TextRenderer.MeasureText(autoPick.Text, autoPick.Font).Width + (int)(16 * s);
            autoPick.SetBounds(pad + inner - aw, y, aw, h);
            y += h + (int)(6 * s);
            var mh = TextRenderer.MeasureText(modeHint.Text, modeHint.Font, new Size(inner, int.MaxValue), TextFormatFlags.WordBreak);
            modeHint.SetBounds(pad, y, inner, mh.Height + 2);
            y += mh.Height + (int)(8 * s);
        }
        var fs = TextRenderer.MeasureText(footnote.Text, footnote.Font, new Size(inner, int.MaxValue), TextFormatFlags.WordBreak);
        footnote.SetBounds(pad, y, inner, fs.Height + 2);
        y += fs.Height + (int)(16 * s);

        int top = atBottom ? wa.Bottom - y - (int)(36 * s) : wa.Top;   // 上边贴着屏幕顶：就是展开的刘海
        placed = new Rectangle(wa.X + (wa.Width - w) / 2, top, w, y);
        // 你拖到的地方：放在那里，但不出工作区（太高的从上往下放得下多少放多少）
        if (freePos is { } fp)
            placed = new Rectangle(Math.Clamp(fp.X, wa.Left, Math.Max(wa.Left, wa.Right - w)), Math.Clamp(fp.Y, wa.Top, Math.Max(wa.Top, wa.Bottom - y)), w, y);
        fullHeight = y;
        if (anim.Enabled)
        {
            if (!collapsing) animTo = fullHeight;   // 正在展开时内容变了：展开到新的高度
            Place(Height);
        }
        else Place(Visible || !Collapsed ? fullHeight : NotchHeight);
        Invalidate();
    }

    public bool Busy => busy;

    private int NotchHeight => Math.Min(fullHeight > 0 ? fullHeight : int.MaxValue, (int)Math.Round(30 * (fontScale > 0 ? fontScale : 1)));

    /// 放在排好的位置，只露出上面 height 那么高；形状：贴着屏幕顶时上边是直的、下面两个角圆，挪到下方时四个角都圆
    private void Place(int height)
    {
        int w = placed.Width, h = Math.Max(1, height);
        Bounds = new Rectangle(placed.X, placed.Y, w, h);
        int d = (int)Math.Round(32 * (fontScale > 0 ? fontScale : 1));
        using var path = new GraphicsPath();
        if (Floating) path.AddArc(0, 0, d, d, 180, 90);
        else path.AddLine(0, 0, 0, 0);
        if (Floating) path.AddArc(w - d, 0, d, d, 270, 90);
        else path.AddLine(w, 0, w, 0);
        path.AddArc(w - d, h - d, d, d, 0, 90);
        path.AddArc(0, h - d, d, d, 90, 90);
        path.CloseFigure();
        var old = Region;
        Region = new Region(path);
        old?.Dispose();
        outline?.Dispose();
        outline = (GraphicsPath)path.Clone();
        Invalidate();
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        base.OnPaint(e);
        var g = e.Graphics;
        float s = fontScale > 0 ? fontScale : 1;
        if (field.Visible) GuideTheme.FillRound(g, fieldBox, 10 * s, fieldBack);
        if (draft.Visible) GuideTheme.FillRound(g, draftBox, 8 * s, fieldBack);
        if (modeButtons[0].Visible) GuideTheme.FillRound(g, segBox, 8 * s, fieldBack);
        if (outline != null)
        {
            g.SmoothingMode = SmoothingMode.AntiAlias;
            using var pen = new Pen(border, Math.Max(1.5f, 1.5f * s));
            g.DrawPath(pen, outline);
        }
    }

    /// 出现：从刘海往下展开（已经开着就什么也不做；正在收起就掉头展开）
    private void Reveal()
    {
        if (Visible && !collapsing && !anim.Enabled) return;
        collapsing = false;
        if (!Visible)
        {
            if (fullHeight == 0) Relayout();
            Place(Floating ? fullHeight : NotchHeight);
            Show();
            if (Floating) return;
            Animate(NotchHeight, fullHeight);
            return;
        }
        Animate(Height, fullHeight);
    }

    private void Animate(int from, int to)
    {
        animFrom = from;
        animTo = to;
        animStep = 0;
        anim.Start();
    }

    private void AnimTick()
    {
        animStep++;
        double t = Math.Min(1, animStep / (double)AnimSteps), ease = 1 - Math.Pow(1 - t, 3);
        Place((int)Math.Round(animFrom + (animTo - animFrom) * ease));
        if (animStep < AnimSteps) return;
        anim.Stop();
        if (!collapsing) return;
        collapsing = false;
        Hide();
        Place(fullHeight);
        ShowNotch();
    }
}

/// 转圈的小图标（在看屏幕、在问 AI 的时候）
internal sealed class Spinner : Control
{
    private readonly System.Windows.Forms.Timer timer = new() { Interval = 40 };
    private float angle;

    public Spinner()
    {
        DoubleBuffered = true;
        timer.Tick += (_, _) => { angle = (angle + 18) % 360; Invalidate(); };
    }

    protected override void OnVisibleChanged(EventArgs e)
    {
        base.OnVisibleChanged(e);
        timer.Enabled = Visible;
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
        float w = Math.Max(1.5f, Width * 0.13f);
        var r = RectangleF.Inflate(ClientRectangle, -w, -w);
        using var pen = new Pen(ForeColor, w) { StartCap = LineCap.Round, EndCap = LineCap.Round };
        e.Graphics.DrawArc(pen, r, angle, 270);
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing) timer.Dispose();
        base.Dispose(disposing);
    }
}
