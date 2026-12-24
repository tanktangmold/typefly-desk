using System.Diagnostics;
using System.Text.Json.Nodes;

namespace TypeflyGuide;

/// 屏幕向导：问一句「在哪？」。三种做法（GuideMode）：
/// 「指给我看」一步一步圈给你看，你自己点；
/// 「一起做」能做的它直接做（点、滚、改设置、填字、查信息的命令），不一步步问你，你随时可以自己插手；
/// 「帮我做」先看一眼屏幕、做个计划，把要问你的一次问完，然后一口气做完，最后告诉你结果。
/// 发送、付款、删除、登录这类，三种做法都留给你自己按。
/// 自动做的时候不动你的鼠标、不抢你的窗口：用 UI Automation 直接叫按钮、链接、开关、下拉框、输入框自己做（UiaActions.cs）。
/// 你问问题时在前面的那个窗口是「任务窗口」：你切到别的窗口接着干活，向导在后台接着做它（只截它、只读它）；
/// 向导做了一步以后跳出来的窗口（对话框、设置）它跟过去，你自己切过去的不跟。
/// 和 Mac 版（MacIME/Guide/Sources/GuideFlow.swift）同一个流程：截图 → 读出屏幕上的东西 → 问 AI 一步 → 圈出来 / 自动做 → 再看。
internal sealed partial class Guide
{
    public static readonly Guide Shared = new();

    private const int MaxSteps = 12;      // 看屏幕最多几次（滚动不算）
    private const int MaxStepsAuto = 25;  // 「一起做」「帮我做」：每做这么多步交接一次（AI 看一眼：在往前走就自己接着做，不问你；真卡住了才停）
    private const int HardStop = 300;     // 保险：一口气最多这么多步（点了「继续做」再数）；到了也是停下来、可以接着做，不是一声不响地停
    public static int? BudgetForTest;     // 测试：把交接的间隔调小，好看到交接那一下
    public static int? HardStopForTest;   // 测试：一口气最多几步（看「卡住只停这一条」）
    private int runSteps;                 // 这一口气走了几步（点「继续做」从 0 数）
    private readonly Staged<JsonObject> queued = new();   // AI 一次给的、同一屏接着要填的框：照着做，不再问 AI
    private List<Item> queuedItems = new();             // 那一次看到的控件（按它对上现在的控件）
    public static int AskedAI, SkippedAI;               // 测试用：问了几次 AI、省了几次
    public static int LocalSteps;                       // 测试用：照做法在本机做了几步（没问 AI）
    public static int LeanAsks, LeanRetries;            // 测试用：精简着问了几次、精简的不够又补问了几次
    public static bool LeanOffForTest;                  // 测试用：不精简（拿来比）
    private Rectangle? lastActedBox;                    // 上一步做的地方（精简时它附近的字留着）
    private bool leanMissedLast;                        // 上一次精简着问没问出来：这一步先发完整的

    /// 这一次可以只发精简的一屏吗：大页面、一起做 / 帮我做、上一步顺利；第一眼、要读内容的任务、出过岔子的时候都发完整的
    private bool LeanWanted(List<Item> items, string goalNow, int done)
    {
        bool was = leanMissedLast;
        leanMissedLast = false;
        if (was || LeanOffForTest || !AutoWanted || fixing != null || done == 0 || noChangeRun > 0 || sameSteps > 0 || goneRetries > 0) return false;
        if (items.Count < 60 || GuideBrain.ReadingTask(LongTask.Without(goal))) return false;
        return items.Count(i => i.IsControl && i.Name.Length > 0) >= 12;
    }

    /// 精简着问，AI 没给出要点的东西（该指一个东西的步骤却没有目标）
    private static bool LeanMissed(GuideStep s) =>
        !s.Done && s.Target == null && s.Kind is null or StepKind.Open or StepKind.Change or StepKind.Type or StepKind.Scroll or StepKind.Drag or StepKind.Sensitive;

    // 做法和成果
    private sealed class RecipeRun
    {
        public Recipe R = null!;
        public Dictionary<string, string> Values = new();
        public int Next;                  // 做法的第几步该做了（从 0 数）
        public bool AiSinceMove;          // 上次往前走以后 AI 做过一步（可能是做法里的一步换了名字）
        public ScheduleItem? Item;        // 定时叫起来的
        public readonly Dictionary<int, RecipeStep> Repaired = new();   // 对不上、AI 帮着做了的步骤：跑得好就写回做法
        public int AskedAt, LocalAt;      // 开始时问过 AI 几次、本机做过几步（算这一次的）
    }
    private RecipeRun? recipeRun, startingRecipe;
    private HashSet<string>? downloadsBefore;   // 任务开始时下载文件夹里已有的
    private DateTime taskStarted = DateTime.Now;
    private string? outputDir;                  // 这个任务的成果文件夹（用到才建）
    private readonly List<string> outputs = new();
    private Recipe? namingRecipe;               // 刚存好的做法：下面打一个新名字就改名
    private TaskRecord? recipeSource;           // 可以存成做法的那个任务
    private WatchRecorder? userRec;             // 指给我看、一起做：你自己真的做了哪些（跟向导指的不一样时，按你做的存）
    private WatchRecorder? watching;            // 看我做：正在记
    private WatchBar? watchBar;
    private readonly System.Windows.Forms.Timer dueTimer = new() { Interval = 30_000 };
    private ScheduleItem? dueShown;             // 正在给你看的提醒
    private int percent = -1;             // 已完成约百分之几（AI 估的；-1 不知道）
    private bool checkpointing;
    private PausedTask? pausedTask;       // 停下来、等你点「继续做」的任务（也存在本机，向导重开了还在）
    private bool resumeFromFile;          // 这张卡片是向导重开以后，从本机读出来的上次的任务
    public Action<string>? CheckpointJudged;   // 测试用：交接时 AI 的判断
    private int noChangeRun;              // 连着几次动手以后屏幕都没变
    private int totalSteps;               // 这个任务一共走了几步（stepCount 每轮从 0 数）
    private const int MaxScrolls = 10;    // 一个问题最多自动滚几次

    private readonly GuidePanel panel = new();
    private readonly GuideOverlay overlay = new();
    private readonly CursorBuddy buddy = new();
    private readonly Hooks hooks = new();
    private readonly System.Windows.Forms.Timer wheelTimer = new() { Interval = 1200 };
    private readonly System.Windows.Forms.Timer frontTimer = new() { Interval = 400 };
    // 一步一步带你设置时：每一秒半看一眼那一样好了没有，好了自动进下一步（你不用点「再检查一次」）
    private readonly System.Windows.Forms.Timer setupTimer = new() { Interval = 1500 };
    private int setupTotal;               // 这一轮要设置的一共几样（i/n 的 n）
    private bool setupBusy;               // 正在看（别叠着看）
    private int setupTicks;
    private string? pointingSwitch;       // 向导自己在设置页上找到、圈出来的那个开关（旁边写的字）

    public bool Active { get; private set; }
    /// 正在做一件事（还没做完）
    public bool Busy => Active && goal.Length > 0 && !finished;
    private string goal = "";
    private readonly List<string> history = new();
    private GuideStep? current;           // 圈着、等你（或者正在做）的那一步
    private Rectangle? pointing;          // 圈的位置：任务窗口在最前面时才画出来
    private int pointNumber;
    private Screen screen = Screen.PrimaryScreen!;
    private IntPtr taskWindow;            // 要帮你做事的窗口
    private long lastActionTicks;         // 向导最后一次替你做事的时间（Environment.TickCount64）
    private int stepCount, scrollCount, stuckScrolls, goneRetries;
    private string lastStepSig = "";      // 上一步做的是什么（同一个地方同一件事）
    private string lastLookSig = "";      // 上一眼屏幕上的东西（做完一步以后比一比：没变就是没生效）
    private int lastLookHistory = -1;
    // 暂停：做完手上这一下就停（不会填一半），目标、计划、做过的步骤都留着；byInput：你在任务窗口里自己点了、按了键
    private bool paused, pausedByInput, looking, finished;
    // 你在任务窗口里操作时：向导让开，等你停手 3 秒自己接着做（不用点「继续」）；
    // 是浏览器的话换到向导自己开的浏览器窗口（放在你的窗口后面），不跟你抢同一个窗口
    private readonly System.Windows.Forms.Timer yieldTimer = new() { Interval = 500 };
    private string lastUrl = "";          // 向导最近一眼看到的网址（完整的，带 ? 后面的）
    private string? shownOutput;          // 做完打开给你看的那个成果文件（「一起看」用）
    private string? lookingAt;            // 「一起看」：你在问的是这个文件
    private string lastFileText = "";     // 最近写的那个成果文件的内容（「一起看」时给 AI 看）
    private int otherWays;                // 一起做、帮我做：一步没做成、自己换个做法的次数（每个任务最多 MaxOtherWays 次，再不行才交给你）
    private const int MaxOtherWays = 5;
    private IntPtr ownWindow;             // 向导自己开的浏览器窗口
    private bool movingWindow;
    // 在听时每 0.1 秒读一次麦克风音量：画声波，3 秒没声音就说出是哪个麦克风；日志只记最大音量、有声音的秒数
    private readonly System.Windows.Forms.Timer levelTimer = new() { Interval = 100 };
    private long listenAt;
    private float maxLevel;
    private int soundTicks;
    private bool noSoundShown;
    private string? micName;
    private bool doing;   // 在做 AI 给的这一步（点、填、按键）：暂停要等这一下做完
    private List<Item> lastItems = new();   // 上一眼读到的控件（填日期时找年、月、日那几段）
    private int sameSteps;                // 连着做了几次一模一样的一步
    private string lastScrollDir = "";
    private CancellationTokenSource? task;
    private readonly TaskPauseGate pauseGate = new();
    private readonly Voice voice = new();
    private readonly System.Windows.Forms.Timer holdTimer = new() { Interval = 40 };
    private long hotkeyAt;                // 按下快捷键（双击 Ctrl 的第二下，或者 Ctrl+Alt+G）的时候
    private int holdKey = 'G';            // 按住哪个键算「按住说话」：双击 Ctrl 是 Ctrl，Ctrl+Alt+G 是 G
    private bool holding;                 // 按住了：在听

    // 测试用（--e2e）：只看这一个窗口（在后台做）；自动不自动不读设置；改设置、填字时替你回答；每一步给测试看
    public IntPtr OnlyWindow;
    public bool? AutoOverride;
    public bool? AutoAnswer;
    public bool? AutoFill;
    public bool? AutoRun;
    public GuideMode? ModeOverride;
    public string? AutoAnswers;   // 测试用：计划里的问题、做到一半问你的问题，都替你答这句
    /// 测试用：「帮我做」的计划列好了、等你点「开始做」（测试用真鼠标去点）
    public Action? PlanShown;
    /// 「10 秒后自动」的秒数（测试可以改短）
    public int AutoSeconds = 10;
    /// 提问框一打开就开始听（自测、端到端测试里关掉：不开麦克风）
    public bool AutoVoice = true;
    /// 测试用：在不在听、最大音量、有声音的时间、麦克风名字
    public (bool Listening, float MaxLevel, int SoundTicks, string Device) VoiceForTest =>
        (voice.Listening, maxLevel, soundTicks, micName ?? "");
    private bool voiceStarting;   // 在开麦克风（别叠着再开一次）
    private bool releasedEarly;   // 语音还没开好你就松开了（一按下就在录，松开就认字）
    private bool startingVoice;
    public Action<GuideStep, Shot, List<Item>>? StepShown;
    public Action? Ended;
    public Action<string>? Waiting;
    /// 测试用：向导开始往框里填字的那一刻（测「填字时按结束」）
    public Action? TypingStarted;
    internal GuidePanel PanelForTest => panel;
    internal GuideStep? CurrentForTest => current;   // 停下来等你（自己点、出错、到头了）

    /// 这会儿按哪种做法（提问框里选的，测试里可以指定）
    private GuideMode Mode
    {
        // 带你去打开一项设置时：只指给你看（隐私开关永远是你自己拨）
        get => fixing != null ? GuideMode.Point : ModeOverride ?? (AutoOverride is { } a ? (a ? GuideMode.Together : GuideMode.Point) : Prefs.Mode);
        set
        {
            if (ModeOverride.HasValue) ModeOverride = value;
            else if (AutoOverride.HasValue) AutoOverride = value != GuideMode.Point;
            else Prefs.Mode = value;
        }
    }

    /// 能做的自己做（「一起做」「帮我做」）
    private bool AutoWanted => Mode != GuideMode.Point;

    private string goalShown = "";        // 你问的那句话（goal 后面还会接上计划、你的回答）
    private GuidePlan? plan;
    private bool awaitingPlan;            // 计划做好了，等你回答上面的问题
    private readonly List<string> planAnswers = new();
    private List<SetupCheck>? setupChecks;    // 上一次检查设置的结果
    private SetupCheck? fixing;               // 正在带你去打开的那一项设置   // 计划里的问题，一个一个问：已经答了的
    private GuideStep? asking;            // 做到一半问你的那个问题
    private readonly List<string> doneSays = new();   // 做完以后给你看的「做了这些」
    private bool confirmingPlan;   // 「帮我做」：计划列好了，等你点「开始做」
    private TaskRecord? record;    // 这个任务的本机记录（结束时存一行）
    private int historyAtStep;     // 上一步开始时 history 有几句：之后加的那句就是上一步做完看到的
    private CancellationTokenSource? scoring;   // 做完以后的自评分
    private TaskRecord? askingWhy;   // 开发模式：结束后问「为什么停？」，等你点
    private List<string>? whyHistory;
    // 「帮我做」做完给你看的改动清单：哪个框、改前、改后（只在面板上给你看，不写进日志）
    private sealed class ChangeRec
    {
        public string Label = "", Before = "", After = "", Kind = "", Name = "";
        public Rectangle Box;
        public bool Toggle, Picked, ReadBack;
    }
    private readonly List<ChangeRec> changes = new();
    private bool Answering => awaitingPlan || asking != null;
    // 放进向导的文件：在本机读出内容，问的时候接在要求后面给 AI；关掉向导或者点 ✕ 才去掉（接着问还能用）
    private readonly List<AttachedFile> files = new();
    private readonly List<string> folders = new();   // 问题里写了路径的文件夹：向导只看这些（和放进来的文件）
    private IEnumerable<string> FileRoots => files.Select(f => f.Path).Concat(folders);

    private Guide()
    {
        panel.Submitted += typed => { UserLanguage.Note(typed); Ask(typed); };   // 你自己打的：记下你用的语言
        panel.FilesAdded += AddFiles;
        panel.FileRemoved += RemoveFile;
        panel.NextPressed += UserPressedNext;
        panel.PausePressed += () => Pause(false);
        panel.ResumePressed += () => Resume(explicitClick: true);
        yieldTimer.Tick += async (_, _) => await YieldTick();
        panel.EndPressed += End;
        panel.OpenPressed += Open;
        panel.Confirmed += Confirmed;
        panel.ModeChanged += ModeChanged;
        panel.RevisePressed += Revise;
        panel.TeachPressed += TeachThisStep;
        panel.HandOverPressed += HandOver;
        panel.StartPressed += () =>
        {
            if (pauseGate.Held) return;
            if (confirmingPlan) { confirmingPlan = false; StartPlan(); return; }
            if (!awaitingPlan) return;
            var typed = panel.FieldText.Trim();
            if (typed.Length > 0) { UserLanguage.Note(typed); Ask(typed); }
            else StartPlan();   // 不回答：剩下的按向导自己的判断来
        };
        panel.ContinuePressed += ContinueTask;
        panel.OtherWayPressed += OtherWay;
        panel.ChoicePicked += answer =>
        {
            if (AnswerReminder(answer)) return;
            if (askingWhy != null) { WhyStopped(answer); return; }
            if (Active && Answering) Ask(answer);
        };
        panel.SaveRecipePressed += SaveAsRecipe;
        panel.OpenFolderPressed += OpenOutputFolder;
        panel.LookTogetherPressed += LookTogether;
        panel.RecipesPressed += ShowRecipes;
        panel.WatchPressed += StartWatching;
        panel.HistoryPressed += ShowHistory;
        dueTimer.Tick += (_, _) => { try { CheckDue(); } catch (Exception e) { Log.Write($"定时出错：{e.GetType().Name}"); } };
        dueTimer.Start();
        panel.FixPressed += FixSetup;
        panel.RecheckPressed += () => RunSetup(false);
        panel.SetupPressed += () => RunSetup(false);
        panel.SkipPressed += BackToAsking;
        panel.SettingsPressed += DeskSettings.ShowNow;
        panel.FillPressed += Fill;
        panel.CopyPressed += Copy;
        panel.RunPressed += RunCommand;
        panel.MicPressed += MicPressed;
        panel.TypedWhileListening += () =>
        {
            if (!voice.Listening || holding) return;
            _ = voice.CancelAsync();
            levelTimer.Stop();
            panel.StoppedForTyping();
            Log.Write("语音：你开始打字，不听了");
        };
        holdTimer.Tick += (_, _) => HoldTick();
        voice.Stopped += spoke => Program.Ui.BeginInvoke(() => VoiceStoppedByItself(spoke));
        Voice.CleanUpOldSettings();
        peekTimer.Tick += (_, _) => { try { PeekTick(); } catch (Exception e) { Log.Write($"小图出错：{e.GetType().Name}"); } };
        panel.PeekClicked += PeekClicked;
        levelTimer.Tick += (_, _) => LevelTick();
        hooks.Clicked = UserClicked;
        hooks.Wheeled = UserScrolled;
        hooks.Escape = EscapePressed;
        hooks.KeyDown = UserKey;
        wheelTimer.Tick += (_, _) => WheelStopped();
        frontTimer.Tick += (_, _) => SyncPoint();
        setupTimer.Tick += (_, _) => SetupTick();
    }

    /// 开机在后台等着时先把提问框建好（窗口、字体、排版），第一次双击 Ctrl 就不用等；顺便删掉旧的语音设置。
    /// Program.cs 在 --background 启动后调用：Ui.BeginInvoke(() => Guide.Shared.Prewarm())
    public void Prewarm()
    {
        var sw = Stopwatch.StartNew();
        panel.Prewarm();
        long p = sw.ElapsedMilliseconds;
        Uia.Warm();
        // 跟着鼠标的小飞：先把它的窗口建好（藏着，不画）
        buddy.Hidden = true;
        buddy.Start();
        buddy.Stop();
        buddy.Hidden = false;
        PrewarmTimes = $"panel {p} ms · uia+buddy {sw.ElapsedMilliseconds - p} ms";
        Log.Write($"提问框先建好：{PrewarmTimes}");
        // 打开时要跑的代码先在后台编译好（第一次打开不用等 JIT）
        Task.Run(() =>
        {
            var jit = Stopwatch.StartNew();
            int n = 0;
            foreach (var type in new[] { typeof(GuidePanel), typeof(Guide), typeof(CursorBuddy), typeof(VoiceOrb), typeof(WindowPeek), typeof(Hooks), typeof(Voice), typeof(Mic) })
                foreach (var m in type.GetMethods(System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.Static |
                                                  System.Reflection.BindingFlags.Public | System.Reflection.BindingFlags.NonPublic | System.Reflection.BindingFlags.DeclaredOnly))
                {
                    if (m.IsAbstract || m.ContainsGenericParameters || m.DeclaringType?.ContainsGenericParameters == true) continue;
                    try { System.Runtime.CompilerServices.RuntimeHelpers.PrepareMethod(m.MethodHandle); n++; } catch { }
                }
            PrewarmTimes += $" · jit {n} methods {jit.ElapsedMilliseconds} ms (background)";
        });
    }

    public static string PrewarmTimes = "";

    // MARK: 提问框里的小图：正在做的窗口不在最前面时（后台查机票这类），摆一张它的小图，点一下拿到最前面（和 Mac 一样，用户 12-18）

    private readonly System.Windows.Forms.Timer peekTimer = new() { Interval = 1000 };
    private bool peekShooting;
    /// 测试用：假的截图、假的最前面窗口、点了小图以后
    public static Func<IntPtr, Bitmap?>? PeekCaptureForTest;
    public static Func<IntPtr>? PeekFrontForTest;
    public static Action<IntPtr>? PeekRaisedForTest;
    private readonly Dictionary<IntPtr, string> appNames = new();

    /// 小飞正在哪个窗口里做事：后台任务是它自己开的浏览器窗口，别的是任务窗口
    private IntPtr PeekWindow
    {
        get
        {
            if (!Active || goal.Length == 0 || finished || awaitingPlan || confirmingPlan || watching != null) return IntPtr.Zero;
            var w = plan is { Background: true } && ownWindow != IntPtr.Zero ? ownWindow : taskWindow;
            if (w == IntPtr.Zero) return IntPtr.Zero;
            if (PeekCaptureForTest != null) return w;
            return Native.IsWindow(w) && !IsOurs(w) ? w : IntPtr.Zero;
        }
    }

    /// 测试用：假装正在 w 这个窗口里做 g 这件事，看小图摆不摆
    public void PeekStateForTest(IntPtr w, string g, string app = "Google Chrome")
    {
        appNames[w] = app;
        taskWindow = w;
        goal = g;
        finished = false;
        PeekTick();
    }

    internal void PeekTick()
    {
        var w = PeekWindow;
        if (w == IntPtr.Zero) { panel.ShowPeek(null, ""); return; }
        var front = PeekFrontForTest?.Invoke() ?? Native.GetForegroundWindow();
        // 它就在最前面（你看得见）、最小化了（画不出来）：不用小图
        if (front == w || (PeekCaptureForTest == null && Native.IsIconic(w))) { panel.ShowPeek(null, ""); return; }
        var app = AppNameOf(w);
        if (PeekCaptureForTest is { } fake) { panel.ShowPeek(fake(w), app); return; }
        if (peekShooting) return;
        peekShooting = true;
        Task.Run(() => PeekThumb(w)).ContinueWith(t =>
        {
            var img = t.IsCompletedSuccessfully ? t.Result : null;
            try
            {
                Program.Ui.BeginInvoke(() =>
                {
                    peekShooting = false;
                    if (img == null) return;
                    // 拍的时候窗口换了、任务完了：不摆
                    if (PeekWindow != w) { img.Dispose(); return; }
                    panel.ShowPeek(img, app);
                });
            }
            catch { peekShooting = false; img?.Dispose(); }
        });
    }

    /// 那个窗口缩成 264 宽的小图（PrintWindow：被挡着也拍得到，不碰前台）
    private static Bitmap? PeekThumb(IntPtr w)
    {
        try
        {
            var r = Native.VisibleBounds(w);
            if (r.Width < 16 || r.Height < 16) return null;
            using var full = ScreenShot.Grab(r, w);
            double k = Math.Min(264.0 / r.Width, 196.0 / r.Height);
            var bmp = new Bitmap(Math.Max(1, (int)(r.Width * k)), Math.Max(1, (int)(r.Height * k)));
            using var g = Graphics.FromImage(bmp);
            g.InterpolationMode = System.Drawing.Drawing2D.InterpolationMode.HighQualityBicubic;
            g.DrawImage(full, new Rectangle(0, 0, bmp.Width, bmp.Height));
            return bmp;
        }
        catch { return null; }
    }

    private string AppNameOf(IntPtr w)
    {
        if (appNames.TryGetValue(w, out var n)) return n;
        n = "";
        try
        {
            using var p = Process.GetProcessById((int)Native.ProcessOf(w));
            try { n = p.MainModule?.FileVersionInfo.FileDescription ?? ""; } catch { }
            if (n.Length == 0) n = p.ProcessName;
        }
        catch { }
        if (n.Length == 0) n = Native.WindowText(w);
        appNames[w] = n;
        return n;
    }

    /// 点了小图：把正在做的窗口拿到最前面（你点了鼠标，Windows 让我们换前台）
    private void PeekClicked()
    {
        var w = PeekWindow;
        if (w == IntPtr.Zero) return;
        Log.Write("小图：点了，把正在做的窗口拿到前面");
        panel.ShowPeek(null, "");
        if (PeekRaisedForTest is { } f) { f(w); return; }
        if (Native.IsIconic(w)) Native.ShowWindow(w, 9);   // SW_RESTORE
        Native.SetForegroundWindow(w);
    }

    /// 双击 Ctrl（或者 Ctrl+Alt+G）按下去了：松得快是短按（Summon），按住不放是说话（松开就问）。
    /// 一按下就在后台开麦克风（不丢开头的字）、载入语音模型：按住了就接着用；短按打开提问框以后它一打开就在听，也接着用
    public void HotkeyPressed(int key = 'G')
    {
        if (pauseGate.Held) { panel.Expand(true); return; }   // No legacy hotkey prebuffer while held.
        LocalReportSpeech.Cancel();
        holdKey = key;
        if (voice.Listening && !holding) { StopListeningAndAsk(); return; }   // 点了麦克风在听：按一下就是说完了
        hotkeyAt = Environment.TickCount64;
        holding = false;
        releasedEarly = false;
        if (AutoVoice) Voice.Prime();
        holdTimer.Start();
    }

    private void HoldTick()
    {
        bool down = (Native.GetAsyncKeyState(holdKey) & 0x8000) != 0;
        if (!holding)
        {
            if (!down)
            {
                holdTimer.Stop();
                Summon();
                if (!Active) Voice.DropEarly();   // 短按是关掉：录的不要了
                return;
            }
            if (Environment.TickCount64 - hotkeyAt < 400) return;
            holding = true;
            StartListening(true);
            return;
        }
        if (down) return;
        holdTimer.Stop();
        holding = false;
        if (voice.Listening) StopListeningAndAsk();
        else releasedEarly = true;   // 还在开麦克风：开好了马上认字
    }

    /// 提问框里的麦克风：点一下开始听，再点一下就问
    private void MicPressed()
    {
        if (pauseGate.Held) return;
        if (voice.Listening) StopListeningAndAsk();
        else StartListening(false);
    }

    /// 你打字了、Esc：不听了（录的丢掉）
    private void CancelListening()
    {
        if (voice.Listening) _ = voice.CancelAsync();
        levelTimer.Stop();
        panel.StopListening();
    }

    /// 开始听。byKey：双击 Ctrl 第二下按住说的；auto：提问框一打开、等你回答时自己开始听的（模型没下好就不打扰你）
    private async void StartListening(bool byKey, bool auto = false)
    {
        // 还没打开、或者正在帮你做事：先回到提问的样子（要帮的是你现在看着的这个窗口）
        // 向导在等你回答问题：就是回答它，不重新开始
        if (startingVoice || voiceStarting || pauseGate.Held) return;
        LocalReportSpeech.Cancel();
        startingVoice = true;
        try
        {
            if (!Active || (goal.Length > 0 && !Answering)) Start();
            else if (!auto) panel.FocusField();
        }
        finally { startingVoice = false; }
        if (auto && !Voice.Ready) { Voice.DropEarly(); return; }
        panel.ShowListening(byKey, micName ?? "");
        Voice.Problem? problem;
        var startedIn = pauseGate.Version;
        voiceStarting = true;
        try { problem = await voice.StartAsync(byKey && holding); }
        finally { voiceStarting = false; }
        if (!Active || !pauseGate.Allows(startedIn))
        {
            if (voice.Listening) await voice.CancelAsync();
            return;
        }
        if (problem == null)
        {
            listenAt = Environment.TickCount64;
            maxLevel = 0;
            soundTicks = 0;
            noSoundShown = false;
            levelTimer.Start();
            if (micName == null) _ = Task.Run(MicMeter.DeviceName).ContinueWith(t => { micName = t.Result; }, TaskScheduler.Default);
            if (!Active) { _ = voice.CancelAsync(); return; }
            // 语音开好之前你已经松开了：一按下就在录，马上认字、就问
            if (byKey && !holding && releasedEarly) { releasedEarly = false; StopListeningAndAsk(); }
            return;
        }
        panel.StopListening();
        holdTimer.Stop();
        holding = false;
        if (!Active || Answering) return;   // 问题还摆在那里：打字回答就行
        if (problem.OfferDownload) panel.ShowVoiceDownload(problem.Text);
        else panel.ShowProblem(problem.Text, problem.Url);
    }

    /// 说完了（松开、回车、再点麦克风、停了一会儿）：认字，就问
    private async void StopListeningAndAsk()
    {
        if (!voice.Listening) return;
        levelTimer.Stop();
        panel.StopListening(transcribing: true);
        if (!Answering) panel.ShowBusy(L.T("听好了，转成文字…"));
        var initiatedIn = pauseGate.Version;
        var text = await voice.StopAsync();
        if (!Active || !pauseGate.Allows(initiatedIn)) return;
        LogListen(text.Length);
        panel.Transcribed();
        if (!Active) return;
        if (text.Length == 0 && Answering) return;   // 没听清：问题还在，再说一次或者打字
        if (text.Length == 0)
        {
            panel.ShowMessage(NothingHeard(), GuidePanel.Kind.Error, false);
            return;
        }
        panel.SetHeard(text);
        spokenAsk = true;
        UserLanguage.Note(text);   // 你自己说的：记下你用的语言
        try { Ask(text); }
        finally { spokenAsk = false; }
    }

    private bool spokenAsk;          // 这一次输入来自本机语音识别。
    private TaskEndReport? taskReport;
    private string reportDetails = "", reportAudit = "";
    private Action<string>? reportSpeechFixture; // explicit test sink; never invokes Windows audio
    private Action<TaskEndReport>? reportReviewFixture;
    private bool fromHistoryName;    // 正在照「做过的事」里那条再做一遍（别又认成名字）

    /// 在听：读音量，画出来；3 秒一点声音都没有就告诉你是哪个麦克风
    private void LevelTick()
    {
        if (!voice.Listening || !Active) { levelTimer.Stop(); panel.SetLevel(0); return; }
        float peak = voice.Level;
        maxLevel = Math.Max(maxLevel, peak);
        if (peak > 0.045f) soundTicks++;
        panel.SetLevel((float)Math.Sqrt(Math.Min(1f, peak * 2.5f)));
        if (!noSoundShown && Environment.TickCount64 - listenAt > 3000 && maxLevel < 0.01f)
        {
            noSoundShown = true;
            Log.Write($"语音：3 秒没声音（最大音量 {maxLevel:0.000}）");
            panel.ShowNoSound(micName);
        }
    }

    /// 日志里只记数字：几个字、最大音量、有声音几秒、认字多久
    private void LogListen(int chars)
    {
        levelTimer.Stop();
        panel.SetLevel(0);
        Log.Write($"语音提问：听到 {chars} 个字（听了 {(Environment.TickCount64 - listenAt) / 1000.0:0.0} 秒，最大音量 {maxLevel:0.000}，有声音 {voice.SpokeSeconds:0.0} 秒，" +
                  $"开麦克风 {voice.OpenMs} ms，认字 {voice.AsrMs} ms）");
    }

    /// 什么也没转出来：麦克风没声音，还是有声音却没认出字
    private string NothingHeard()
    {
        if (maxLevel < 0.01f)
            return (micName != null ? L.F("没听到声音：现在用的是「{0}」。", micName) : L.T("没听到声音。")) +
                   L.T("看看麦克风是不是被静音了、输入音量是不是 0（设置 › 系统 › 声音）。再说一次，或者先打字。");
        return L.T("没听清，再说一次？（双击 Ctrl、第二下按住不放说，或者点麦克风）");
    }

    /// 说完停了一会儿（spoke）：认字、就问；很久没人说话：不听了，不打扰
    private void VoiceStoppedByItself(bool spoke)
    {
        if (!voice.Listening) return;
        if (spoke) { StopListeningAndAsk(); return; }
        Log.Write("语音：一分钟没人说话，不听了");
        CancelListening();
        if (!Answering && goal.Length == 0) panel.StoppedForTyping();
    }

    /// 测试用：喂一段录好的声音，走一遍「说完了 → 认字 → 问」（不开麦克风）
    internal async Task<string> TranscribeForTest(float[] pcm) => await Task.Run(() => Asr.Transcribe(pcm));

    /// Ctrl+Alt+G：没开就打开；还没问问题就关掉；在帮你做事时，提问框收成屏幕顶上的小刘海、再按一次放下来（不打断正在做的）
    public void Summon()
    {
        if (!Active) Start();
        else if (goal.Length == 0) End();
        else panel.ToggleNotch();
    }

    public void Start() => Start(false);

    /// 从右下角的图标打开：正在做事时只把提问框放下来，不打断
    public void Open()
    {
        if (Active && goal.Length > 0) panel.Expand(true);
        else Start();
    }

    public static string StartTimesForTest = "";

    /// quiet：定时、提醒、「我的做法」叫起来的：不开麦克风、不先问上次停下的任务、不先检查设置
    public void Start(bool quiet)
    {
        if (Active && goal.Length == 0 && !quiet) { panel.FocusField(); return; }
        Close();
        Active = true;
        var fg = Native.GetForegroundWindow();
        // 从任务栏（输入法菜单、开始菜单）打开时，前台是任务栏：要帮的是它后面最上面的那个程序窗口
        if (OnlyWindow != IntPtr.Zero) taskWindow = OnlyWindow;
        else if (fg == IntPtr.Zero || IsOurs(fg) || Native.IsShellWindow(fg)) taskWindow = Native.TopAppWindow((uint)Environment.ProcessId);
        else taskWindow = fg;
        var t = Stopwatch.StartNew();
        var times = new System.Text.StringBuilder();
        void Mark(string what) { times.Append($"{what} {t.Elapsed.TotalMilliseconds:0.0} · "); }
        screen = taskWindow != IntPtr.Zero && !FakeWindowsForTest ? Screen.FromHandle(taskWindow) : Screen.FromPoint(Cursor.Position);
        Mark("window");
        panel.ShowAsking(OnlyWindow != IntPtr.Zero ? screen : Screen.FromPoint(Cursor.Position), Mode);
        Mark("panel");
        Uia.Warm();
        Mark("uia");
        _ = Task.Run(() => TextFinder.Engine);
        buddy.Target = null;
        buddy.State = CursorBuddy.Mood.Idle;
        buddy.Start();
        Mark("buddy");
        hooks.Install();
        Mark("hooks");
        frontTimer.Start();
        peekTimer.Start();
        StartTimesForTest = times.ToString();
        Log.Write(quiet ? "向导打开（做法 / 提醒）" : "向导打开");
        if (quiet) return;
        // 上次停下的任务还在：先问要不要接着做（不开麦克风）
        if (OnlyWindow == IntPtr.Zero && PausedTask.Load() is { } saved) { ShowSavedTask(saved); return; }
        // 上次的长任务还没做完：先问要不要接着做
        if ((OnlyWindow == IntPtr.Zero || OfferSavedForTest) && LongTaskState.Load() is { } savedLong) { ShowLongResume(savedLong); return; }
        // 第一次用：先看一遍要用的几样设置，缺什么带你去打开
        if (!Prefs.SetupChecked && OnlyWindow == IntPtr.Zero && !startingVoice) { RunSetup(true); return; }
        ListenForQuestion();
    }

    /// 提问框一打开就在听：直接说就行，说完停一下就问；打字也照样可以
    private void ListenForQuestion()
    {
        if (AutoVoice && !startingVoice && OnlyWindow == IntPtr.Zero)
            Later(0.25, () => { if (Active && goal.Length == 0 && !voice.Listening) StartListening(false, auto: true); });
    }

    // MARK: 设置检查：第一次用、或者用的时候出了设置上的问题

    private async void RunSetup(bool first)
    {
        if (!Active) return;
        var ct = Restart();
        fixing = null;
        goal = goalShown = "";
        history.Clear();
        current = null;
        ClearPoint();
        if (voice.Listening) _ = voice.CancelAsync();
        panel.StopListening();
        buddy.State = CursorBuddy.Mood.Thinking;
        panel.ShowBusy(first ? L.T("第一次用：先看一下向导要用的几样设置…") : L.T("正在检查向导要用的几样设置…"));
        try
        {
            var checks = await SetupChecks.RunAsync(ct);
            ct.ThrowIfCancellationRequested();
            if (!Active) return;
            setupChecks = checks;
            Prefs.SetupChecked = true;
            Log.Write("设置检查：" + string.Join("，", checks.Select(c => $"{c.Item} {(c.Ok switch { true => "好", false => "没好", null => "看不出" })}")));
            buddy.State = CursorBuddy.Mood.Idle;
            if (first && !checks.Any(c => c.Bad)) { BackToAsking(); return; }   // 都好：不打扰，直接问
            var steps = SetupChecks.Steps(checks);
            if (steps.Count == 0)
            {
                setupTotal = 0;
                panel.ShowSetup(SetupChecks.Describe(checks, first), null, true);
                Waiting?.Invoke(panel.CurrentMessage);
                return;
            }
            // 一样一样来：一次只说一样（再检查一次时 i/n 接着算）
            if (setupTotal < steps.Count) setupTotal = steps.Count;
            ShowSetupStep(first ? L.T("第一次用，先把这几样设置好。") : null);
        }
        catch (OperationCanceledException) { }
        catch (Exception e)
        {
            Log.Write($"设置检查出错：{e.Message}");
            buddy.State = CursorBuddy.Mood.Idle;
            panel.ShowMessage(L.F("检查设置时出错了：{0}", e.Message), GuidePanel.Kind.Error);
        }
    }

    /// 「去打开」：打开那一页设置，再把要拨的开关圈出来（只指给你看，开关你自己拨）
    private void FixSetup()
    {
        if (setupChecks == null || SetupChecks.Steps(setupChecks).FirstOrDefault() is not { } c) return;
        if (c.Item == SetupItem.AI) { DeskSettings.ShowNow(); return; }   // 接好了 SetupTick 会看到
        if (c.Url is not { } url) return;
        Log.Write($"设置检查：带你去打开「{c.Item}」");
        fixing = c;
        pointingSwitch = null;
        goal = "";
        goalShown = c.Name;
        history.Clear();
        doneSays.Clear();
        stepCount = scrollCount = stuckScrolls = goneRetries = 0;
        current = null;
        ClearPoint();
        Open(url, false);
        buddy.State = CursorBuddy.Mood.Thinking;
        panel.ShowBusy(L.F("打开了「{0}」那一页设置，在找要拨的开关…", c.Name));
        setupTimer.Start();
        PointSwitch(c);
    }

    // MARK: 一步一步带你设置

    /// 现在该设置的那一样：i/n、为什么、点哪里。都好了：说一声，回到提问
    private void ShowSetupStep(string? before = null)
    {
        if (!Active || setupChecks == null) return;
        var steps = SetupChecks.Steps(setupChecks);
        if (steps.Count == 0) { SetupAllDone(before); return; }
        var c = steps[0];
        if (setupTotal < steps.Count) setupTotal = steps.Count;
        int index = setupTotal - steps.Count + 1;
        bool pointing = fixing == c && pointingSwitch != null;
        var text = (before != null ? before + "\n" : "") + c.Why + "\n" +
                   (pointing ? L.F("在设置窗口里，把圈出来的「{0}」开关打开（开关你自己拨，向导不替你拨）。", pointingSwitch!) : c.Action) + "\n" +
                   L.T("好了以后向导自己会看到，自动进下一步。");
        buddy.State = CursorBuddy.Mood.Idle;
        panel.ShowSetupStep(index, setupTotal, c.Name, text, c.CanOpen, pointing, !c.Required);
        Waiting?.Invoke(panel.CurrentMessage);
        setupTimer.Start();
    }

    private void SetupAllDone(string? before)
    {
        setupTimer.Stop();
        fixing = null;
        pointingSwitch = null;
        current = null;
        ClearPoint();
        buddy.State = CursorBuddy.Mood.Idle;
        Log.Write("设置检查：都好了");
        panel.ShowSetupDone((before != null ? before + "\n" : "") + L.T("都准备好了 ✓ 现在可以问了。"));
        Later(1.8, BackToAsking);
    }

    /// 打开设置页以后：向导自己（不问 AI）在设置窗口里找到那个开关、圈出来。找不到再交给 AI 去找
    private async void PointSwitch(SetupCheck c)
    {
        var ct = Restart();
        try
        {
            SetupChecks.Switch? found = null;
            IntPtr win = IntPtr.Zero;
            for (int i = 0; i < 8 && found == null; i++)   // 设置窗口出来、那一页画好：最多 6 秒左右
            {
                await Task.Delay(600, ct);
                win = SettingsWindow();
                if (win != IntPtr.Zero) found = await FindSwitchIn(win, c, reveal: i is 2 or 5);   // 没看见：叫那一行滚出来（试两次）
            }
            ct.ThrowIfCancellationRequested();
            if (!Active || fixing != c) return;
            if (found != null)
            {
                taskWindow = win;
                screen = Screen.FromHandle(win);
                pointingSwitch = found.Label;
                current = new GuideStep { Say = L.T("打开这个开关（你自己拨）"), Target = found.Box };
                Log.Write($"设置检查：圈出了「{c.Item}」的开关");
                PointAt(current, setupTotal - SetupChecks.Steps(setupChecks!).Count + 1);
                ShowSetupStep();
                return;
            }
            Log.Write($"设置检查：没找到「{c.Item}」的开关，交给 AI 找");
            goal = c.PointGoal;
            LookAgain();
        }
        catch (OperationCanceledException) { }
    }

    /// 设置窗口里看得见的开关；reveal：没看见就叫那一行滚出来再看一次（只滚动，不碰开关）
    internal static async Task<SetupChecks.Switch?> FindSwitchIn(IntPtr win, SetupCheck c, bool reveal)
    {
        var area = Native.VisibleBounds(win);
        if (area.Width < 50 || area.Height < 50) return null;
        float scale = Native.ScaleAt(new Point(area.X + area.Width / 2, area.Y + area.Height / 2));
        var items = await Uia.ReadAsync(area, win, win, scale);
        var sw = SetupChecks.FindSwitch(items, c.Switches, scale);
        if (sw != null || !reveal) return sw;
        if (!await Uia.RevealAsync(win, c.Switches)) return null;
        items = await Uia.ReadAsync(area, win, win, scale);
        return SetupChecks.FindSwitch(items, c.Switches, scale);
    }

    /// Windows 的「设置」窗口（在最前面的优先）
    internal static IntPtr SettingsWindow()
    {
        static bool IsSettings(IntPtr h) => h != IntPtr.Zero && Native.ClassName(h) == "ApplicationFrameWindow" &&
                                           Native.WindowText(h) is "设置" or "Settings" or "設定" or "設置";
        var fg = Native.GetForegroundWindow();
        if (IsSettings(fg)) return fg;
        IntPtr found = IntPtr.Zero;
        Native.EnumWindows((h, _) =>
        {
            if (Native.IsWindowVisible(h) && !Native.IsIconic(h) && IsSettings(h)) { found = h; return false; }
            return true;
        }, IntPtr.Zero);
        return found;
    }

    /// 每一秒半：现在这一样好了没有。好了就自动进下一步；圈着开关时，你滚了页面圈跟着走
    private async void SetupTick()
    {
        if (!Active || setupChecks == null) { setupTimer.Stop(); return; }
        if (setupBusy) return;
        var steps = SetupChecks.Steps(setupChecks);
        if (steps.Count == 0) { setupTimer.Stop(); return; }
        var c = steps[0];
        setupBusy = true;
        try
        {
            bool? ok;
            if (c.Item == SetupItem.AI)
            {
                if (!DeskAI.Own && ++setupTicks % 4 != 0) return;   // 问输入法慢一点：六秒一次
                ok = await SetupChecks.AIReadyAsync(TimeSpan.FromSeconds(3), CancellationToken.None);
            }
            else ok = SetupChecks.Quick(c);
            if (!Active || setupChecks == null || SetupChecks.Steps(setupChecks).FirstOrDefault() != c) return;
            if (ok == true)
            {
                c.Ok = true;
                Log.Write($"设置检查：「{c.Item}」好了");
                if (fixing != null) task?.Cancel();   // AI 还在找那个开关：不用找了
                fixing = null;
                pointingSwitch = null;
                goal = goalShown = "";
                current = null;
                ClearPoint();
                ShowSetupStep(L.F("✓ {0}好了。", c.Name));
                return;
            }
            if (fixing == c && pointingSwitch != null && current is { } step && taskWindow != IntPtr.Zero && Native.IsWindow(taskWindow))
            {
                var sw = await FindSwitchIn(taskWindow, c, false);
                if (sw != null && fixing == c && current == step && sw.Box != step.Target)
                {
                    step.Target = sw.Box;
                    pointing = sw.Box;
                    DrawPoint();
                }
            }
        }
        finally { setupBusy = false; }
    }

    /// 「先不管，开始用」：回到提问
    private void BackToAsking()
    {
        if (pauseGate.Held || !Active) return;
        task?.Cancel();
        setupTimer.Stop();
        setupTotal = 0;
        pointingSwitch = null;
        fixing = null;
        Unpause();
        panel.SetRun(false, 0, 0);
        goal = goalShown = "";
        history.Clear();
        current = null;
        ClearPoint();
        buddy.State = CursorBuddy.Mood.Idle;
        panel.ShowAsking(OnlyWindow != IntPtr.Zero ? screen : Screen.FromPoint(Cursor.Position), Mode);
        ListenForQuestion();
    }

    /// 「结束」（右上角、小条上、Esc）：马上停，不问。在做任务时留一张小结（做了什么、还没做什么，改过的不撤销），点「关闭」才收走；
    /// 没在做事（还没问、已经做完）就直接关
    public void End()
    {
        if (dueShown != null) { AnswerReminder(L.T("知道了")); return; }
        if (recipeRun is { } endingRun)
        {
            bool notStarted = confirmingPlan || awaitingPlan;
            FinishRecipeRun(false, -1, notStarted ? L.T("这次跳过") : L.T("你点了结束，没做完"), userStopped: true);
            if (notStarted) { Close(); return; }
        }
        var summary = EndSummary();
        var initiatingReport = taskReport;
        if (pausedTask != null || resumeFromFile) { PausedTask.Clear(); pausedTask = null; resumeFromFile = false; Log.Write("停下的任务：不做了"); }
        // 长任务：你点了「结束」就是不做了：清单、原文、页面编号和看到哪都删掉（只有关掉、停下的才留着接着做）
        if (longTask != null)
        {
            LongTaskState.Clear();
            longTask = null;
            longEditing = false;
            Log.Write("长任务：你点了结束，清单和页面编号都删掉了");
        }
        if (summary == null) { Close(); return; }
        Log.Write($"结束：停在这里（已发生的改动不撤销），记录了 {doneSays.Distinct().Count()} 个操作（不代表已成功）");
        var endRec = record;
        bool tookOver = pausedByInput;
        var endHistory = history.ToList();
        if (ReviewCards.DevMode && endRec != null && !tookOver)
        {
            // 开发模式：先问为什么停，问完再存记录（原因也记进去）
            if (history.Count > historyAtStep) endRec.Observe(history[^1]);
            endRec.Changes = (ChangesText() ?? "").Split('\n').Skip(1).Select(l => l.TrimStart('•', ' ')).Where(l => l.Length > 0).ToList();
            endRec.End = paused ? "user-ended-paused" : "user-ended";
            endRec.Pending = true;
        }
        else SaveRecord(tookOver ? "user-took-over" : paused ? "user-ended-paused" : "user-ended");
        StopWork();
        // 键盘钩子留着：小结开着时按 Esc 就关掉（Close 里再拿掉）
        Active = false;
        var ended = initiatingReport ?? new TaskEndReport(false);
        ended.Resolve(ReportOutcome.Stopped);
        string spoken = ReportSummary(ReportOutcome.Stopped);
        summary = spoken + "\n\n" + summary;
        if (endRec is { Pending: true })
        {
            askingWhy = endRec;
            whyHistory = endHistory;
            panel.ShowEnded(summary + "\n\n" + L.T("（开发模式）为什么停？点一个，帮向导改进："), ReviewCards.WhyOptions.Select(L.T).ToList(), taskReport: true);
            OfferSpeech(ended, spoken);
            Log.Write("改进建议：问你为什么停");
            Ended?.Invoke();
            return;
        }
        panel.ShowEnded(summary, taskReport: true);
        OfferSpeech(ended, spoken);
        Ended?.Invoke();
    }

    /// 结束时给你看的小结；没在做任务就是 null
    private string? EndSummary()
    {
        bool checking = taskReport?.Outcome == ReportOutcome.Checking && finished;
        if (!Active || (goal.Length == 0 && pausedTask == null && longTask == null) || (finished && !checking) || fixing != null) return null;
        if (!(panel.Busy || paused || doneSays.Count > 0 || asking != null || current != null ||
            awaitingPlan || confirmingPlan || pausedTask != null || longTask != null || checking)) return null;
        var sb = new System.Text.StringBuilder();
        var did = (doneSays.Count == 0 ? pausedTask?.DoneSays ?? doneSays : doneSays).Distinct().ToList();
        if (did.Count > 0) sb.Append(L.T("操作记录（不等于已核实的改动）："));
        for (int i = 0; i < did.Count; i++) sb.Append($"\n{i + 1}. {did[i]}");
        if (ChangesText() is { } changed) sb.Append("\n\n").Append(changed);
        var target = goalShown.Length > 0 ? goalShown : pausedTask?.GoalShown ?? longTask?.Goal ?? "";
        var want = target.Length > 40 ? target[..40] + "…" : target;
        if (want.Length > 0) sb.Append("\n\n").Append(L.T("还没做：")).Append(L.F("「{0}」还没做完。剩下的可以你自己做，也可以再问一次。", want));
        return sb.ToString().Trim();
    }

    /// 关掉向导：提问框、小条都收走
    public void Close()
    {
        StopUserRec();
        if (files.Count > 0) { files.Clear(); panel.SetFiles(Array.Empty<string>()); }
        folders.Clear();
        if (recipeRun != null) FinishRecipeRun(false, -1, confirmingPlan || awaitingPlan ? L.T("这次跳过") : L.T("向导关掉了，没做完"), userStopped: true);
        if (dueShown is { } shownDue) { dueShown = null; Schedule.Snooze(shownDue, TimeSpan.FromMinutes(10)); }
        namingRecipe = null;
        recipeSource = null;
        if (askingWhy is { } why)
        {
            // 「为什么停」没回答就关了：照样存记录
            askingWhy = null;
            why.Pending = false;
            why.Save(why.End.Length > 0 ? why.End : "user-ended");
        }
        SaveRecord(finished && taskReport?.Outcome is (ReportOutcome.Complete or ReportOutcome.Answer) ? "done" : "closed");
        StopWork();
        peekTimer.Stop();
        panel.ShowPeek(null, "");
        hooks.Remove();
        bool was = Active;
        Active = false;
        bool hadFocus = panel.Visible && Native.GetForegroundWindow() == panel.Handle;
        panel.HideAll();
        if (was && hadFocus) GiveBackFocus();
        if (!was) return;
        Log.Write("向导关闭");
        Ended?.Invoke();
    }

    /// 手上的事全停下（在看的、在等的、计时器、语音、圈），任务的状态清掉；提问框留着
    private void StopWork()
    {
        LocalReportSpeech.Cancel();
        taskReport = null;
        reportDetails = reportAudit = "";
        scoring?.Cancel();
        task?.Cancel();
        task = null;
        pauseGate.Advance(false);
        ClearQueuedSteps();
        wheelTimer.Stop();
        frontTimer.Stop();
        setupTimer.Stop();
        setupTotal = 0;
        pointingSwitch = null;
        holdTimer.Stop();
        holding = false;
        CancelListening();
        panel.SetTaskHold(false);
        paused = pausedByInput = looking = finished = doing = checkpointing = false;
        preparingLongItem = null;
        yieldTimer.Stop();
        lastUrl = "";
        otherWays = 0;
        shownOutput = null;
        lookingAt = null;
        ownWindow = IntPtr.Zero;
        panel.SetRun(false, 0, 0);
        goal = goalShown = "";
        plan = null;
        awaitingPlan = confirmingPlan = false;
        planAnswers.Clear();
        changes.Clear();
        panel.Quiet = false;
        fixing = null;
        setupChecks = null;
        asking = null;
        longTask = null;
        longEditing = false;
        longResume = null;
        doneSays.Clear();
        panel.SetFieldPrompt(null);
        history.Clear();
        current = null;
        pointing = null;
        stepCount = scrollCount = stuckScrolls = goneRetries = 0;
        lastScrollDir = "";
        overlay.Hide();
        buddy.Stop();
    }

    // MARK: 暂停、继续

    /// 向导在自己操作（「一起做」「帮我做」在做任务、在看、在点）：这时可以暂停；你在任务窗口里点、按键，它就先停下
    private bool Acting => Active && goal.Length > 0 && AutoWanted && fixing == null && !paused && panel.Busy;

    /// The visible Pause takes priority over automatic yield. Do not undo an
    /// action already dispatched to Windows, or replay an old decision after Continue.
    private void Pause(bool byInput)
    {
        if (!Busy || pauseGate.Held || (byInput && paused)) return;
        pauseGate.Advance(!byInput);
        paused = true;
        pausedByInput = byInput;
        ClearQueuedSteps();
        Log.Write(byInput ? "暂停：你在任务窗口里操作，向导先停下" : "暂停");
        if (!byInput)
        {
            task?.Cancel();
            yieldTimer.Stop();
            wheelTimer.Stop();
            panel.StopCountdown();
            holdTimer.Stop();
            holding = releasedEarly = false;
            Voice.DropEarly();
            CancelListening();
            panel.SetTaskHold(true);
            if (looking && !checkpointing) stepCount = Math.Max(0, stepCount - 1);
            looking = doing = checkpointing = false;
            ShowPaused();
            return;
        }
        if (looking)
        {
            looking = false;
            task?.Cancel();
            stepCount = Math.Max(0, stepCount - 1);
            ShowPaused();
            return;
        }
        if (!panel.Busy || !doing) { task?.Cancel(); ShowPaused(); return; }
        panel.ShowBusy(L.T("做完手上这一下就停…"));
        PauseFallback(pauseGate.Version);
    }

    private async void PauseFallback(long version)
    {
        await Task.Delay(4000);
        if (Active && paused && pausedByInput && pauseGate.Allows(version) && panel.Busy)
        {
            task?.Cancel();
            ShowPaused();
        }
    }

    private void ShowPaused()
    {
        current = null;
        ClearPoint();
        buddy.State = CursorBuddy.Mood.Idle;
        if (pausedByInput)
        {
            // 你在用这个窗口：不放下面板、不抢你的窗口；你停手 3 秒就自己接着做
            bool web = IsBrowser(taskWindow) && taskWindow != ownWindow && lastUrl.Length > 0;
            var pillText = web ? L.T("你在用这个窗口：停手后我换到自己的窗口接着做") : L.T("你在用这个窗口：停手后我接着做");
            panel.ShowPaused(pillText + "\n" + L.T("不用点什么；想马上接着做就点「继续」，不做了点「结束」。"),
                             pillText, expand: false, canTeach: Mode == GuideMode.Goal, canHold: true);
            yieldTimer.Start();
            return;
        }
        panel.ShowPaused(L.T("已暂停。") + "\n" + L.T("目标和做过的步骤都记着：点「继续」接着做；点「结束」就停在这里（改过的不撤销）。"),
                         L.T("已暂停"), expand: true, canTeach: Mode == GuideMode.Goal);
    }

    public bool MovedToOwnWindowForTest => ownWindow != IntPtr.Zero;

    private static bool IsBrowser(IntPtr h) =>
        h != IntPtr.Zero && Native.IsWindow(h) && Native.ClassName(h).StartsWith("Chrome_WidgetWin", StringComparison.Ordinal);

    /// 你在任务窗口里操作、向导让开了：你停手 3 秒（没按键、没点、没滚）就接着做
    private async Task YieldTick()
    {
        if (!Active || !paused || !pausedByInput || movingWindow) { if (!movingWindow) yieldTimer.Stop(); return; }
        if (Environment.TickCount64 - Hooks.LastUserInput < 3000 || Native.IdleTime().TotalMilliseconds < 3000) return;
        yieldTimer.Stop();
        var version = pauseGate.Version;
        if (IsBrowser(taskWindow) && taskWindow != ownWindow && lastUrl.Length > 0)
        {
            movingWindow = true;
            bool moved;
            var ct = Restart();
            try { moved = await MoveToOwnWindowAsync(ct); }
            catch (OperationCanceledException) { return; }
            finally { movingWindow = false; }
            if (!CanAutoResume(version) || !CurrentWork(ct)) return;
            if (!moved)
            {
                // 开不了自己的窗口：还是等你点「继续」（不在你正在用的窗口里乱动）
                panel.ShowPaused(L.T("你在用这个窗口，我先停下。") + "\n" + L.T("点「继续」接着做；点「结束」就停在这里（改过的不撤销）。"),
                                 L.T("你在操作，我先停下"), expand: false, canTeach: Mode == GuideMode.Goal);
                return;
            }
        }
        if (!CanAutoResume(version)) return;
        Log.Write("你停手了：接着做");
        Resume();
    }

    /// 在同一个浏览器里开一个向导自己的窗口（同一个网址、同一个登录），放在你正在用的窗口后面；以后就在它上面做
    private bool CanAutoResume(long version) =>
        Active && paused && pausedByInput && pauseGate.Allows(version);

    private async Task<bool> MoveToOwnWindowAsync(CancellationToken ct)
    {
        if (!await OpenOwnWindowAsync(lastUrl, taskWindow, ct)) return false;
        RequireCurrentWork(ct);
        history.Add($"The user was using the browser window, so the guide moved the task to its own new window of the same browser, opened at {lastUrl}. " +
                    "It runs in the background behind the user's window. Anything typed earlier but not yet saved on the old page is gone: check this page and redo it if needed.");
        Log.Write("换到自己的浏览器窗口，在你后面接着做");
        return true;
    }

    /// 你在用的浏览器窗口（任务窗口不是浏览器时：随便一个开着的 Chrome / Edge 窗口）
    private static IntPtr AnyBrowserWindow(IntPtr like)
    {
        if (IsBrowser(like)) return like;
        IntPtr found = IntPtr.Zero;
        Native.EnumWindows((h, _) =>
        {
            if (!Native.IsWindowVisible(h) || !Native.ClassName(h).StartsWith("Chrome_WidgetWin", StringComparison.Ordinal) || Native.WindowText(h).Length == 0) return true;
            try
            {
                Native.GetWindowThreadProcessId(h, out var p);
                using var proc = Process.GetProcessById((int)p);
                if (proc.ProcessName is "chrome" or "msedge" or "brave" or "vivaldi") { found = h; return false; }
            }
            catch { }
            return true;
        }, IntPtr.Zero);
        return found;
    }

    /// 开向导自己的浏览器窗口打开 url，放在你的窗口后面；成功后任务就在它上面做（以前开的那个自己的窗口关掉）
    private async Task<bool> OpenOwnWindowAsync(string url, IntPtr like, CancellationToken ct = default)
    {
        try
        {
            ct.ThrowIfCancellationRequested();
            var browser = AnyBrowserWindow(like);
            if (browser == IntPtr.Zero) { Log.Write("自己的浏览器窗口：没找到开着的浏览器"); return false; }
            Native.GetWindowThreadProcessId(browser, out var pid);
            string exe;
            using (var proc = Process.GetProcessById((int)pid)) exe = proc.MainModule?.FileName ?? "";
            if (exe.Length == 0) return false;
            var before = BrowserWindows(pid);
            var userFg = Native.GetForegroundWindow();
            // 同一个浏览器、同一个用户资料（登录状态一样）：照着原来的 --user-data-dir、--profile-directory（无痕的也开无痕的）
            var psi = new ProcessStartInfo(exe) { UseShellExecute = false };
            var cmd = Native.CommandLineOf(pid);
            foreach (System.Text.RegularExpressions.Match m in System.Text.RegularExpressions.Regex.Matches(cmd, @"(--(?:user-data-dir|profile-directory)=(?:""[^""]*""|\S+))|(--inprivate|--incognito)\b"))
                psi.ArgumentList.Add(m.Value.Replace("\"", ""));
            psi.ArgumentList.Add("--new-window");
            psi.ArgumentList.Add(url);
            ct.ThrowIfCancellationRequested();
            Process.Start(psi);
            IntPtr mine = IntPtr.Zero;
            for (int i = 0; i < 40 && mine == IntPtr.Zero; i++)
            {
                await Task.Delay(150, ct);
                mine = BrowserWindows(pid).FirstOrDefault(h => !before.Contains(h));
            }
            ct.ThrowIfCancellationRequested();
            if (mine == IntPtr.Zero) { Log.Write("自己的浏览器窗口：没等到它出来"); return false; }
            // 你的窗口还在前面（它要是自己跳到了前面，把前台还给你）
            if (userFg != IntPtr.Zero && userFg != mine && !IsOurs(userFg))
            {
                Native.SetWindowPos(mine, userFg, 0, 0, 0, 0, Native.SWP_NOMOVE | Native.SWP_NOSIZE | Native.SWP_NOACTIVATE);
                if (Native.GetForegroundWindow() == mine) Native.SetForegroundWindow(userFg);
            }
            screen = Screen.FromHandle(mine);
            // 以前开的那个自己的窗口不要了：关掉（只关向导自己开的）
            // （长任务里以前开的页面留着：后面的条还要回去）
            if (longTask == null && ownWindow != IntPtr.Zero && ownWindow != mine && Native.IsWindow(ownWindow)) Native.PostMessage(ownWindow, 0x0010, IntPtr.Zero, IntPtr.Zero);
            ownWindow = taskWindow = mine;
            if (OnlyWindow != IntPtr.Zero) OnlyWindow = mine;   // 测试：以后只看、只截这个窗口
            lastUrl = url;
            await Task.Delay(1500, ct);   // 等网页打开
            return true;
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested) { throw; }
        catch (Exception e) { Log.Write($"自己的浏览器窗口：开不了（{e.GetType().Name}）"); return false; }
    }

    private static List<IntPtr> BrowserWindows(uint pid)
    {
        var list = new List<IntPtr>();
        Native.EnumWindows((h, _) =>
        {
            Native.GetWindowThreadProcessId(h, out var p);
            if (p == pid && Native.IsWindowVisible(h) && Native.ClassName(h).StartsWith("Chrome_WidgetWin", StringComparison.Ordinal) && Native.WindowText(h).Length > 0) list.Add(h);
            return true;
        }, IntPtr.Zero);
        return list;
    }

    /// 地址栏里完整的网址（带 ? 后面的参数；被截断了就没有）
    private static string FullBrowserUrl(IReadOnlyList<Item> items)
    {
        var bar = items.FirstOrDefault(i => i.Kind == "text box" &&
            System.Text.RegularExpressions.Regex.IsMatch(i.Name, @"Address and search bar|地址和搜索栏|地址和搜尋列|アドレスと検索バー|Address bar|地址栏", System.Text.RegularExpressions.RegexOptions.IgnoreCase));
        if (bar == null || bar.State.Contains('…')) return BrowserUrl(items);
        var v = ValueOf(bar.State);
        if (v.Length == 0) return "";
        // 本机文件：地址栏显示成 C:/…，不能当成网址加 https://（以前会变成 https://c/）
        if (System.Text.RegularExpressions.Regex.IsMatch(v, @"^[A-Za-z]:[\\/]")) v = "file:///" + v.Replace('\\', '/');
        else if (!v.Contains("://")) v = "https://" + v;
        return Uri.TryCreate(v, UriKind.Absolute, out var u) && u.Scheme is "http" or "https" or "file" ? u.AbsoluteUri : "";
    }

    /// 继续：先重新看一眼屏幕（暂停的时候可能变了），再接着做
    private void Resume(bool explicitClick = false)
    {
        bool wasHeld = pauseGate.Held;
        if (!Active || !paused || (wasHeld && !explicitClick)) return;
        bool byInput = pausedByInput;
        pauseGate.Advance(false);
        panel.SetTaskHold(false);
        paused = pausedByInput = false;
        yieldTimer.Stop();
        panel.ClearPaused();
        Log.Write("继续");
        if (!history.LastOrDefault("").StartsWith("The user was using the browser window"))
            history.Add(byInput ? "The guide paused because the user did something in the window themselves; the screen may have changed. Look again before acting."
                                : "The user paused the guide for a while, then let it go on; the screen may have changed.");
        if (wasHeld && RestorePausedPrompt()) return;
        buddy.State = CursorBuddy.Mood.Thinking;
        panel.ShowBusy(L.T("接着做…"));
        if (pauseResumeFixture is { } syntheticResume) { syntheticResume(); return; }
        if (Mode == GuideMode.Goal && plan == null && !awaitingPlan && longTask == null) Later(0.2, MakePlan);
        else Later(0.3, LookAgain);
    }

    // A pending question or approval is shown again without an automatic reply.
    private bool RestorePausedPrompt()
    {
        if (confirmingPlan && plan is { } pending)
        {
            panel.ShowPlanConfirm(PlanText(pending));
            return true;
        }
        if (awaitingPlan && plan is { } p && planAnswers.Count < p.Questions.Count)
        {
            AskPlanQuestion(allowAutomatic: false);
            return true;
        }
        if (asking is { } question)
        {
            panel.ShowQuestion(history.Count + 1, question.Say, question.Options);
            return true;
        }
        if (longTask is not { } l) return false;
        if (l.Items.Count == 0) { StartLong("resume"); return true; }
        if (!l.Started) { ShowLongChecklist(allowAutomatic: false); return true; }
        if (preparingLongItem is int k) { RunLongItem(k); return true; }
        if (l.Current >= 0 && l.Current < l.Items.Count && !l.Items[l.Current].Open)
        {
            if (l.FirstOpen >= 0) RunLongItem(l.FirstOpen);
            else FinishLong();
            return true;
        }
        return false;
    }

    /// Automatic yielding keeps its old resume behavior; a manual hold does not.
    private void Unpause()
    {
        if (!paused || pauseGate.Held) return;
        pauseGate.Advance(false);
        paused = pausedByInput = false;
        panel.ClearPaused();
    }

    /// 你自己按了键：向导在操作、你在任务窗口里打字或按键 → 先停下（只按 Ctrl、Alt、Shift、Win 不算；Ctrl+Alt+G 是叫向导，也不算）
    private void UserKey(int vk)
    {
        if (!Acting || taskWindow == IntPtr.Zero) return;
        if (vk is 0x10 or 0x11 or 0x12 or 0x5B or 0x5C or >= 0xA0 and <= 0xA5) return;
        if ((Native.GetAsyncKeyState(0x11) & 0x8000) != 0 && (Native.GetAsyncKeyState(0x12) & 0x8000) != 0) return;
        if (!Native.BelongsTo(Native.GetForegroundWindow(), taskWindow)) return;
        Pause(true);
    }

    /// 你自己在任务窗口里点了、滚了：向导在操作时先停下
    private bool PausedForUser(Point p)
    {
        if (!Acting || taskWindow == IntPtr.Zero) return false;
        if (panel.Visible && panel.Bounds.Contains(p)) return false;
        if (!Native.BelongsTo(Native.RootAt(p), taskWindow)) return false;
        Pause(true);
        return true;
    }

    public void Ask(string text)
    {
        if (pauseGate.Held) return;
        var q = text.Trim();
        if (q.Length == 0) return;
        if (askingWhy != null && !Active) { WhyStopped(q); return; }   // 结束后「为什么停？」打字回答
        if (namingRecipe is { } naming && q.Length <= 30 && !q.Contains('\n'))
        {
            // 刚存好的做法：打的是新名字
            namingRecipe = null;
            panel.SetFieldPrompt(null);
            if (Recipes.Rename(naming, q)) panel.ShowResult(L.F("做法改名为「{0}」。在「我的做法」里可以再跑、设定时。", naming.Name));
            return;
        }
        namingRecipe = null;
        if (dueShown != null && !Active) dueShown = null;
        askingWhy = null;
        if (!Active) { Start(); if (!Active) return; }   // 结束后的小结上又问了一句：重新开始
        Unpause();
        if (voice.Listening) _ = voice.CancelAsync();
        panel.StopListening();
        if (awaitingPlan) { AnswerPlan(q); return; }
        if (asking != null) { AnswerQuestion(q); return; }
        // 在改长任务的清单：打的是改过的清单
        if (longEditing) { LongEdited(q); return; }
        // 你说的就是一个做法的名字（「下载账单」「帮我跑一下下载账单」「用做法 下载账单」）：照这个做法做（和 Mac 一样，用户 12-18）
        if (startingRecipe == null && longResume == null && !fromHistoryName && OnlyWindow == IntPtr.Zero && Recipes.All() is { Count: > 0 } named &&
            NameMatch.Pick(q, named.Select(r => r.Name).ToList()) is int ri)
        {
            Log.Write("提问：是一个做法的名字，照做法做");
            StartRecipe(named[ri]);
            return;
        }
        // 说的是「做过的事」里你起的名字：照那条「要做的事」再做一遍
        if (startingRecipe == null && longResume == null && !fromHistoryName && OnlyWindow == IntPtr.Zero && TaskHistory.Named(q) is { } again)
        {
            Log.Write("提问：是「做过的事」里起的名字，再做一遍");
            fromHistoryName = true;
            try { Ask(again.Goal); }
            finally { fromHistoryName = false; }
            return;
        }
        // AI 还没接上：问了也没人答。打开设置，问题留在框里，接好了按回车就问
        bool direct=Mode==GuideMode.Goal && !fromHistoryName && startingRecipe==null && longResume==null && lookingAt==null && files.Count==0 && folders.Count==0 && OnlyWindow==0 && !FakeActionsForTest && !Log.IsTestCopy;
        var fontRequest=direct && TaskPolicy.Font(q) && FontApp(taskWindow);
        var literal=direct?Literal.Parse(q):null;
        if (literal==null && !fontRequest && !DeskAI.Ready && startingRecipe == null && OnlyWindow == IntPtr.Zero)
        {
            Log.Write("提问：AI 服务还没接上，打开设置");
            panel.SetHeard(q);
            panel.ShowFailure(DeskAI.NotReady().Message, false, true, canRetry: false);
            DeskSettings.ShowNow();
            return;
        }
        confirmingPlan = false;   // 计划下面又打了一句：当成改过的要求，重新列计划
        // 问了新的：手上的长任务放下（存在本机的留着，下次打开向导还问你要不要接着做）
        longTask = null;
        longEditing = false;
        changes.Clear();
        SyncModeUi(false);
        setupTimer.Stop();
        setupTotal = 0;
        pointingSwitch = null;
        fixing = null;
        lastStepSig = "";
        lastLookSig = "";
        lastLookHistory = -1;
        finished = false;
        sameSteps = 0;
        Log.Write($"提问：{q.Length} 个字（{Mode}）");
        SaveRecord("replaced");   // 上一个任务还没存（又问了新的）
        LocalReportSpeech.Cancel();
        taskReport = new TaskEndReport(spokenAsk);
        reportDetails = reportAudit = "";
        record = new TaskRecord { Mode = Mode.ToString(), Goal = TaskRecord.Mask("", q) };
        panel.InTask = true;
        StopUserRec();
        if (Mode != GuideMode.Goal && startingRecipe == null && watching == null) { userRec = new WatchRecorder(); userRec.Start(); }
        recipeRun = startingRecipe;
        startingRecipe = null;
        recipeSource = null;
        outputs.Clear();
        outputDir = null;
        taskStarted = DateTime.Now;
        downloadsBefore = Mode != GuideMode.Point ? Outputs.Snapshot() : null;
        historyAtStep = 0;
        goal = goalShown = q;
        corrections.Clear();
        localFont=fontRequest;
        quickQuery=direct && TaskPolicy.Simple(q);
        otherWays=0;
        if (lookingAt is { } looked)
            goal += $"\n(The user is asking about the result file \"{Path.GetFileName(looked)}\" that the guide just made; it is open on screen. Point at the part they ask about " +
                    "and explain it in say, in the goal's language, using what the file says and why it was made that way. Change nothing." +
                    (lastFileText.Length > 0 ? "\nThe file's content:\n<file>\n" + lastFileText + "\n</file>)" : ")");
        plan = null;
        history.Clear();
        doneSays.Clear();
        stepCount = scrollCount = stuckScrolls = goneRetries = 0;
        totalSteps = noChangeRun = runSteps = 0; lastOpenBox = Rectangle.Empty; lastOpenSay = "";
        explorerSelectionAttempts = new();
        queued.Clear();
        percent = panel.Percent = -1;
        if (pausedTask != null || resumeFromFile) { PausedTask.Clear(); pausedTask = null; resumeFromFile = false; }   // 问了新的：上次停下的那个不要了
        lastScrollDir = "";
        buddy.State = CursorBuddy.Mood.Thinking;
        var busyText = Mode == GuideMode.Goal ? L.T("正在看屏幕，想想怎么做…") : L.T("正在看屏幕…");
        panel.ShowBusy(busyText);
        GiveBackFocus();
        // 等原来的程序回到前台、窗口重画好再截图
        Action route = literal!=null ? ()=>DirectAction(literal) : localFont ? QueryFont : quickQuery ? LookAgain : recipeRun != null ? RecipePlan : Mode == GuideMode.Goal ? MakePlan : LookAgain;
        // 长任务：上次存下的接着做；新的先读完再拆清单（短任务照旧走原来快的路）
        Action next = () =>
        {
            if (recipeRun == null && longResume is { } saved) { longResume = null; ResumeLong(saved); return; }
            longResume = null;
            if (recipeRun == null && lookingAt == null && LongTask.Reason(q, files.Count > 0) is { } why) { StartLong(why); return; }
            route();
        };
        // 问题里写了文件、文件夹的路径（粘贴的）：文件当成放进来的，文件夹列出里面有什么
        if (recipeRun == null)
        {
            int nf = 0, nd = 0;
            foreach (var path in Attachments.PathsIn(q))
            {
                if (Directory.Exists(path)) { if (!folders.Contains(path, StringComparer.OrdinalIgnoreCase)) { folders.Add(path); nd++; } }
                else if (!files.Any(f => string.Equals(f.Path, path, StringComparison.OrdinalIgnoreCase))) { AddFiles(new[] { path }, quiet: true); nf++; }
            }
            if (nf + nd > 0) Log.Write($"问题里的路径：{nf} 个文件、{nd} 个文件夹");
        }
        if ((files.Count > 0 || folders.Count > 0) && recipeRun == null) Later(0.35, () => FilesThen(next));
        else Later(0.35, next);
    }

    // MARK: 放入文件

    /// 拖进来的、点回形针选的文件：先看能不能读，能读的马上在本机开始读（不联网）
    private void AddFiles(string[] paths) => AddFiles(paths, false);

    private void AddFiles(string[] paths, bool quiet)
    {
        var refused = new List<string>();
        int added = 0;
        foreach (var path in paths)
        {
            if (files.Any(f => string.Equals(f.Path, path, StringComparison.OrdinalIgnoreCase))) continue;
            if (files.Count >= Attachments.MaxFiles) { refused.Add(L.F("一次最多放 {0} 个文件", Attachments.MaxFiles)); break; }
            if (Attachments.Refuse(path) is { } why) { refused.Add(why); continue; }
            var f = Attachments.Start(path);
            files.Add(f);
            added++;
            f.Reading?.ContinueWith(_ => { try { panel.BeginInvoke(ShowFiles); } catch { } });
        }
        if (added > 0) Log.Write($"放入文件：{added} 个（一共 {files.Count} 个）");
        ShowFiles();
        if (refused.Count > 0)
        {
            Log.Write($"放入文件：{refused.Count} 个放不进来");
            if (!panel.InTask && !quiet) panel.ShowMessage(string.Join("\n", refused.Distinct()), GuidePanel.Kind.Info);
        }
        if (!Active || quiet) return;
        panel.FocusField();
    }

    private void RemoveFile(int i)
    {
        if (i < 0 || i >= files.Count) return;
        files.RemoveAt(i);
        Log.Write($"去掉一个放入的文件（还剩 {files.Count} 个）");
        ShowFiles();
    }

    private void ShowFiles() => panel.SetFiles(files.Select(Attachments.Label).ToList());

    public void AddFilesForTest(string[] paths) => AddFiles(paths);
    public void RemoveFileForTest(int i) => RemoveFile(i);
    public IReadOnlyList<AttachedFile> FilesForTest => files;
    public IReadOnlyList<string> OutputsForTest => outputs;
    public string GoalForTest => goal;

    /// 停下的任务存在本机时不带文件内容（文件内容不保存）
    private static string WithoutFiles(string g) => Attachments.Without(g);

    /// 问之前：等文件读完；照片请 AI 看一眼（最多 4 张，每张只看一次）；内容接在要求后面
    private async void FilesThen(Action next)
    {
        if (!Active) return;
        var ct = Restart();
        int described = 0;
        try
        {
            if (files.Any(f => !f.Ready)) panel.ShowBusy(L.T("正在读你放入的文件…"));
            foreach (var f in files.ToList())
                if (f.Reading is { } t) await t;
            RequireCurrentWork(ct);
            foreach (var f in files.Where(f => f.Kind == "image" && f.Description.Length == 0).Take(Attachments.MaxDescribed).ToList())
            {
                RequireCurrentWork(ct);
                panel.ShowBusy(L.F("正在看照片「{0}」…", f.Name));
                try { AskedAI++; await Attachments.DescribeAsync(f, goalShown, ct); described++; }
                catch (OperationCanceledException) { throw; }
                catch (Exception e) { Log.Write($"看照片出错 {e.GetType().Name}"); }
            }
            ct.ThrowIfCancellationRequested();
        }
        catch (OperationCanceledException) { return; }
        if (!Active || paused) return;
        var block = Attachments.ForAi(files, folders);
        goal = WithoutFiles(goal) + block;
        Log.Write($"放入的文件：{files.Count} 个，文件夹 {folders.Count} 个，给 AI {block.Length} 个字{(described > 0 ? $"，看了 {described} 张照片" : "")}");
        ShowFiles();
        next();
    }

    // MARK: 「帮我做」：先做计划，要问你的一次问完，然后一口气做完

    private async void MakePlan()
    {
        if (!Active || goal.Length == 0) return;
        if (paused) { ShowPaused(); return; }
        var ct = Restart();
        doing = false;
        panel.SetRun(true, 0, MaxStepsAuto);
        EnsureTaskWindow();
        FollowWindow();
        bool front = TaskInFront();
        bool covered = !front && taskWindow != IntPtr.Zero && Native.FullyCovered(taskWindow) &&
                       Native.ClassName(taskWindow).StartsWith("Chrome_WidgetWin", StringComparison.Ordinal);
        var fg = front ? Foreground() : taskWindow;
        if (front && taskWindow != IntPtr.Zero) screen = Screen.FromHandle(taskWindow);
        var (area, only) = ShotArea(front);
        float scale = Native.ScaleAt(Mid(area));
        Shot? shot = null;
        try
        {
            looking = true;
            shot = await Task.Run(() => ScreenShot.Capture(area, scale, only, only == IntPtr.Zero ? taskWindow : IntPtr.Zero), ct);
            var items = await ReadScreen(shot, fg, only, ct);
            ct.ThrowIfCancellationRequested();
            RequireCurrentWork(ct);
            var made = await GuidePlanner.PlanAsync(goal, Describe(fg), shot, items, !front, covered, ct);
            ct.ThrowIfCancellationRequested();
            looking = false;
            if (paused) { ShowPaused(); return; }
            // AI 说这是长任务（要先读完一大段字才知道怎么做）：先读、拆清单，不按这个计划
            if (made.Long && longTask == null && recipeRun == null && lookingAt == null)
            {
                Log.Write("计划：AI 说这是长任务");
                StartLong("ai plan");
                return;
            }
            plan = made;
            if (WebNote() is { } wn) made.Note = made.Note.Length > 0 ? made.Note + "\n" + wn : wn;
            // 要交成果、没说做成什么：问一句（AI 没问的话向导自己加上）
            if (made.Output == "ask" && !made.Questions.Any(q => q.Text.Contains("做成") || q.Options.Any(o => o.Contains("Excel"))))
            {
                if (made.Questions.Count >= 3) made.Questions.RemoveAt(2);
                made.Questions.Add(new GuideQuestion(L.T("做成什么样？"), new List<string> { L.T("Excel 表格"), L.T("Word 文档"), L.T("PPT"), L.T("PDF"), L.T("网页"), L.T("直接告诉我") }));
            }
            Log.Write($"计划：{made.Steps.Count} 步，问你 {made.Questions.Count} 个问题，会改 {made.Changes.Count} 处，{made.Route}，成果 {(made.Output.Length > 0 ? made.Output : "-")}");
            PlanMade?.Invoke(made);
            if (made.Questions.Count == 0) { ConfirmPlan(); return; }
            awaitingPlan = true;
            planAnswers.Clear();
            buddy.State = CursorBuddy.Mood.Idle;
            AskPlanQuestion();
        }
        catch (OperationCanceledException) { }
        catch (Exception e)
        {
            if (!CurrentWork(ct)) return;
            Log.Write($"做计划出错：{(e is GuideException ? e.Message : e.ToString())}");
            buddy.State = CursorBuddy.Mood.Idle;
            ShowError(e);
        }
        finally
        {
            shot?.Dispose();
            if (task == null || task.Token == ct) looking = false;   // 被新的一眼顶掉的，不动它的
        }
    }

    /// 测试用：计划做好了
    public Action<GuidePlan>? PlanMade;

    private static string PlanText(GuidePlan p)
    {
        var sb = new System.Text.StringBuilder();
        if (p.Note.Length > 0) sb.Append(p.Note).Append('\n');
        sb.Append(L.T("计划："));
        for (int i = 0; i < p.Steps.Count; i++) sb.Append('\n').Append(i + 1).Append(". ").Append(p.Steps[i]);
        if (p.Changes.Count > 0) sb.Append('\n').Append(L.T("会改：")).Append(string.Join(L.T("；"), p.Changes));
        return sb.ToString();
    }

    /// 开始前的问题一个一个问：点一个答案，或者打字、直接说
    private static string Recommended => L.T("（推荐）");

    private void AskPlanQuestion(bool allowAutomatic = true)
    {
        if (pauseGate.Held) return;
        if (plan is not { } p || planAnswers.Count >= p.Questions.Count) { ConfirmPlan(); return; }
        var q = p.Questions[planAnswers.Count];
        // 不回的时候「直接做」：问题都按向导自己的判断来
        if (allowAutomatic && Prefs.AutoWait == 2 && AutoAnswers == null) { Log.Write("帮我做：直接做，问题按默认"); StartPlan(); return; }
        // 第一个答案是向导推荐的：标出来；不回答的时候就按推荐的做
        var shownOptions = q.Options.Select((o, i) => i == 0 && q.Options.Count > 1 ? o + Recommended : o).ToList();
        panel.ShowPlan(PlanText(p), planAnswers.Count + 1, p.Questions.Count, q.Text, shownOptions);
        if (allowAutomatic && Prefs.AutoWait == 1) panel.CountDown(q.Options.Count > 0 ? L.T("不回答就按推荐的做") : L.T("不回答，直接开始"), AutoSeconds);
        panel.FocusField();
        if (allowAutomatic && AutoAnswers is { } a) { Later(1.0, () => Ask(AutoChoice(a, q.Options))); return; }
        Waiting?.Invoke(panel.CurrentMessage);
        if (allowAutomatic) ListenForAnswer();
    }

    /// 测试：「--answers 1」= 点第 1 个答案；别的就当打的字
    private static string AutoChoice(string a, IReadOnlyList<string> options) =>
        int.TryParse(a, out int n) && n >= 1 && n <= options.Count ? options[n - 1] : a;

    /// 你回答了计划里的一个问题：还有就问下一个，问完就开始
    private void AnswerPlan(string answer)
    {
        if (!awaitingPlan) return;
        Log.Write($"回答计划里的问题：{answer.Length} 个字");
        planAnswers.Add(answer.EndsWith(Recommended, StringComparison.Ordinal) ? answer[..^Recommended.Length] : answer);
        if (voice.Listening) _ = voice.CancelAsync();
        panel.StopListening();
        AskPlanQuestion();
    }

    private void StartPlan()
    {
        if (pauseGate.Held) return;
        awaitingPlan = false;
        if (voice.Listening) _ = voice.CancelAsync();
        panel.StopListening();
        panel.SetFieldPrompt(null);
        panel.SetHeard(goalShown);
        if (recipeRun is { } rr && plan is { } rp)
        {
            // 按做法做：每次问你的参数用你的回答
            var asks = rr.R.Params.Where(x => x.Rule == "ask").ToList();
            for (int i = 0; i < asks.Count && i < planAnswers.Count; i++)
                if (planAnswers[i].Trim().Length > 0) rr.Values[asks[i].Name] = planAnswers[i].Trim();
            goal = Recipe.Fill(rr.R.Goal, rr.Values);
            rp.Questions.Clear();
            Log.Write($"按做法做：{rr.R.Steps.Count} 步，参数 {rr.Values.Count} 个");
        }
        if (plan is { } p)
        {
            // 你选了做成什么：Excel / 网页 / Word / 直接说
            if (p.Output == "ask")
            {
                p.Output = "";
                for (int i = 0; i < p.Questions.Count; i++)
                {
                    var a = i < planAnswers.Count && planAnswers[i].Length > 0 ? planAnswers[i] : p.Questions[i].Options.FirstOrDefault() ?? "";
                    var f = a.Contains("PPT", StringComparison.OrdinalIgnoreCase) || a.Contains("幻灯片") || a.Contains("スライド") ? "pptx"
                          : a.Contains("PDF", StringComparison.OrdinalIgnoreCase) ? "pdf"
                          : a.Contains("Markdown", StringComparison.OrdinalIgnoreCase) ? "md"
                          : a.Contains("Excel", StringComparison.OrdinalIgnoreCase) || a.Contains("表格") ? "xlsx"
                          : a.Contains("网页") || a.Contains("HTML", StringComparison.OrdinalIgnoreCase) || a.Contains("ウェブ") ? "html"
                          : a.Contains("Word", StringComparison.OrdinalIgnoreCase) || a.Contains("文档") ? "docx"
                          : a.Contains("告诉") || a.Contains("直接") ? "answer" : "";
                    if (f.Length > 0) { p.Output = f; break; }
                }
                if (p.Output.Length == 0) p.Output = "xlsx";
            }
            for (int i = 0; i < p.Questions.Count; i++)
                goal += "\nThe guide asked the user before starting: " + p.Questions[i].Text +
                        " The user answered: " + (i < planAnswers.Count && planAnswers[i].Length > 0 ? planAnswers[i]
                            : p.Questions[i].Options.Count > 0 ? p.Questions[i].Options[0] + " (no answer: the guide's recommended option)" : "(no answer: use a sensible default)");
            goal += p.ForAi();
        }
        buddy.State = CursorBuddy.Mood.Thinking;
        var startText = (plan != null ? PlanText(plan) + "\n" : "") + L.T("开始做了…做完告诉你结果，要你决定的时候会叫你。");
        if (Mode == GuideMode.Goal)
        {
            SyncModeUi(true);
            panel.SetRun(true, 1, RunMax());
            panel.RunQuietly(startText);
        }
        else panel.ShowBusy(startText);
        GiveBackFocus();
        if(Mode==GuideMode.Goal && plan is {Output:"pptx"} && plan.Questions.Count==0 && recipeRun==null && longTask==null &&
            OnlyWindow==0 && !Log.IsTestCopy && !FakeActionsForTest && files.Count==0 && folders.Count==0 &&
            DeckRequest.Parse(goalShown) is { } deck)
            Later(0.35,()=>BuildDeck(deck));
        else Later(0.35, LookAgain);
    }

    /// 做到一半，只有你能决定的事：问你一句，你答完接着做
    private void AskUser(GuideStep step, int number)
    {
        current = null;
        ClearPoint();
        asking = step;
        buddy.State = CursorBuddy.Mood.Idle;
        Log.Write("向导问你一个问题");
        panel.ShowQuestion(number, step.Say, step.Options);
        panel.FocusField();
        if (AutoAnswers is { } a) { Later(1.0, () => Ask(AutoChoice(a, step.Options))); return; }
        Waiting?.Invoke(panel.CurrentMessage);
        ListenForAnswer();
    }

    private void AnswerQuestion(string answer)
    {
        if (asking is not { } q) return;
        asking = null;
        Log.Write($"回答向导的问题：{answer.Length} 个字");
        history.Add($"The guide asked the user: {q.Say} The user answered: {answer}");
        panel.SetFieldPrompt(null);
        panel.SetHeard(goalShown);
        buddy.State = CursorBuddy.Mood.Thinking;
        panel.ShowBusy(L.T("好，接着做…"));
        GiveBackFocus();
        Later(0.35, LookAgain);
    }

    /// 等你回答时也在听：直接说就行
    private void ListenForAnswer()
    {
        if (!AutoVoice || OnlyWindow != IntPtr.Zero) return;
        Later(0.3, () => { if (Active && Answering && !voice.Listening) StartListening(false, auto: true); });
    }

    /// 前台还给任务窗口：截图里它是平时的样子（只在你刚在提问框里打完字时这样做，你在用别的窗口时不抢）
    public static int ForegroundTakes;   // 测试记数：把任务窗口拉到前台几次

    private void GiveBackFocus()
    {
        if (taskWindow == IntPtr.Zero || !Native.IsWindow(taskWindow)) return;
        var fg = Native.GetForegroundWindow();
        if (fg != IntPtr.Zero && fg != taskWindow && !IsOurs(fg)) return;
        if (fg != taskWindow) Interlocked.Increment(ref ForegroundTakes);
        Native.SetForegroundWindow(taskWindow);
    }

    /// 你最近 1.5 秒没按键、没点鼠标（最多等 4 秒）：这时候往前台送键才不会打进你正在打字的地方
    private static async Task<bool> UserQuietAsync(CancellationToken ct)
    {
        for (int i = 0; i < 16; i++)
        {
            if (Native.IdleTime().TotalMilliseconds >= 1500 && Environment.TickCount64 - Hooks.LastUserInput >= 1500) return true;
            await Task.Delay(250, ct);
        }
        Log.Write("你一直在操作：这一步不往前台送键");
        return false;
    }

    private static bool IsOurs(IntPtr h) => h != IntPtr.Zero && Native.ProcessOf(h) == (uint)Environment.ProcessId;

    /// 任务窗口在最前面（你正看着它）：圈得出来，截整块屏幕；不在前面就在后台做（只截它、只读它）
    private bool TaskInFront()
    {
        if (OnlyWindow != IntPtr.Zero) return false;
        if (taskWindow == IntPtr.Zero) return true;
        var fg = Native.GetForegroundWindow();
        if (fg == taskWindow) return true;
        if (fg == IntPtr.Zero || IsOurs(fg))
        {
            // 提问框在前面（你在打字、点按钮）：任务窗口露在外面就算
            var c = Mid(Native.VisibleBounds(taskWindow));
            var root = Native.RootAt(c);
            return root == taskWindow || IsOurs(root);
        }
        return Native.GetWindow(fg, Native.GW_OWNER) == taskWindow;   // 它弹出来的对话框在前面
    }

    /// 向导做了一步以后跳出来的窗口（对话框、设置、开始菜单）：接着在它上面做。
    /// 你自己切到别的窗口：不跟，接着在后台做原来那个
    private void FollowWindow()
    {
        if (OnlyWindow != IntPtr.Zero) { taskWindow = OnlyWindow; return; }
        var fg = Native.GetForegroundWindow();
        if (fg == IntPtr.Zero || IsOurs(fg) || fg == taskWindow) return;
        bool gone = taskWindow == IntPtr.Zero || !Native.IsWindow(taskWindow) || !Native.IsWindowVisible(taskWindow);
        bool owned = Native.GetWindow(fg, Native.GW_OWNER) == taskWindow;
        long now = Environment.TickCount64;
        bool ours = lastActionTicks > 0 && now - lastActionTicks < 8000 && Hooks.LastUserInput < lastActionTicks;
        if (!gone && !owned && !ours) return;
        Log.Write(gone ? "原来的窗口没了：换到前台的窗口" : "跟着换到向导点出来的窗口");
        taskWindow = fg;
        screen = Screen.FromHandle(fg);
    }

    private void UserPressedNext()
    {
        if (pauseGate.Held) return;
        Unpause();
        if (current?.Say is { } say) { history.Add(say + " (the user pressed Next)"); doneSays.Add(say); }
        LookAgain();
    }

    /// 你点到圈住的地方：这一步做完了，等界面换好再看下一步（要打字的那一步不算：你点进框里是要打字）
    private void UserClicked(Point p)
    {
        // 你在任务窗口里自己点了：面板先收起来，不挡你（有要你看的再放下来）
        if (Active && goal.Length > 0 && !panel.Bounds.Contains(p) && taskWindow != IntPtr.Zero && Native.BelongsTo(Native.RootAt(p), taskWindow))
            panel.StepAside();
        if (PausedForUser(p)) return;
        if (!Active || current is not { } step || pointing is not { } t) return;
        if (panel.Visible && panel.Bounds.Contains(p)) return;
        // 任务窗口在后面时，你在自己的窗口里点到同一个位置不算
        if (taskWindow != IntPtr.Zero && !Native.BelongsTo(Native.RootAt(p), taskWindow)) return;
        int pad = (int)(28 * Native.ScaleAt(p));
        if (!Rectangle.Inflate(t, pad, pad).Contains(p) || step.Kind is StepKind.Scroll or StepKind.Type) return;
        current = null;
        ClearPoint();
        // 下拉框那一步：你点开了列表，还要再选一项，不算完
        if (step.Done && step.Choose.Length == 0) { doneSays.Add(step.Say); Finish(); return; }
        history.Add(step.Say + " (the user clicked it)");
        doneSays.Add(step.Say);
        buddy.State = CursorBuddy.Mood.Thinking;
        panel.ShowBusy(L.T("好，看下一步…"));
        Later(1.1, LookAgain);
    }

    /// 你在任务窗口上滚了滚轮：屏幕动了，圈的位置不对了，先收起来；停下来 1.2 秒后再看一眼。在别的窗口里滚不管
    private void UserScrolled(Point p)
    {
        if (PausedForUser(p)) return;
        if (!Active || current == null) return;
        if (panel.Visible && panel.Bounds.Contains(p)) return;
        if (taskWindow != IntPtr.Zero && !Native.BelongsTo(Native.RootAt(p), taskWindow)) return;
        task?.Cancel();
        ClearPoint();
        panel.ShowBusy(L.T("在滚动…停下来就接着看"));
        wheelTimer.Stop();
        wheelTimer.Start();
    }

    private void WheelStopped()
    {
        wheelTimer.Stop();
        if (!Active || current is not { } step) return;
        current = null;
        history.Add(step.Kind == StepKind.Scroll ? step.Say + " (the user scrolled)" : "The user scrolled the screen.");
        stepCount--;
        LookAgain();
    }

    /// Esc：向导自己在做（看屏幕、点、滚、填、跑命令、在听你说）时，不管你在哪个窗口按都停；
    /// 在等你的时候，提问框或者任务窗口在前面才停（你在别的窗口里按 Esc 是那个程序自己的事）
    private void EscapePressed()
    {
        // 结束以后的小结还开着：Esc 就关掉
        if (!Active) { if (panel.Visible) Close(); return; }
        var fg = Native.GetForegroundWindow();
        // 面板放下来、在等你（或者在忙、在听）：Esc 一律结束；收着的小刘海时只在任务窗口、向导自己的窗口里才算
        if (panel.Busy || voice.Listening || IsOurs(fg) || TaskInFront() || OnlyWindow != IntPtr.Zero || (panel.Visible && !panel.Collapsed)) End();
    }

    /// follow：打开的是这一步要去的设置页，打开后接着看下一步
    private void Open(string url, bool follow)
    {
        if (pauseGate.Held || !url.StartsWith("ms-settings:", StringComparison.OrdinalIgnoreCase)) return;
        lastActionTicks = Environment.TickCount64;
        try
        {
            Native.AllowSetForegroundWindow(-1);
            Process.Start(new ProcessStartInfo(url) { UseShellExecute = true });
        }
        catch (Exception e) { Log.Write($"打开设置页失败：{e.Message}"); }
        if (!follow || goal.Length == 0) return;
        history.Add($"Opened Windows Settings at {url}");
        current = null;
        ClearPoint();
        buddy.State = CursorBuddy.Mood.Thinking;
        panel.ShowBusy(L.T("打开了，看下一步…"));
        Later(2.0, LookAgain);
    }

    private bool CurrentWork(CancellationToken ct) =>
        Active && pauseGate.Allows(ct, task?.Token ?? default);

    private void RequireCurrentWork(CancellationToken ct)
    {
        if (!CurrentWork(ct)) throw new OperationCanceledException(ct);
    }

    private void ClearQueuedSteps()
    {
        queued.Clear();
        queuedItems = new();
    }

    private CancellationToken Restart()
    {
        if (pauseGate.Held) return new CancellationToken(canceled: true);
        task?.Cancel();
        task = new CancellationTokenSource();
        return task.Token;
    }

    private async void Later(double seconds, Action work)
    {
        var ct = Restart();
        try { await Task.Delay(TimeSpan.FromSeconds(seconds), ct); }
        catch (OperationCanceledException) { return; }
        if (CurrentWork(ct)) work();
    }

    private IntPtr Foreground()
    {
        if (OnlyWindow != IntPtr.Zero) return OnlyWindow;
        var fg = Native.GetForegroundWindow();
        return IsOurs(fg) || fg == IntPtr.Zero ? taskWindow : fg;
    }

    /// 要截的那块：在前面截整块屏幕；在后台只截任务窗口。窗口量不出大小（藏起来了）时截它所在的整块屏幕
    private (Rectangle area, IntPtr only) ShotArea(bool front)
    {
        if (front || taskWindow == IntPtr.Zero) return (screen.Bounds, IntPtr.Zero);
        var a = WindowArea();
        if (a.Width > 16 && a.Height > 16) return (a, taskWindow);
        Log.Write($"量不出任务窗口的大小（{a}）：截整块屏幕");
        return (screen.Bounds, IntPtr.Zero);
    }

    /// 要帮的窗口没了（关掉了、藏起来了，比如提问前那个安装窗口关了）：换成现在最上面的程序窗口
    private void EnsureTaskWindow()
    {
        if (OnlyWindow != IntPtr.Zero) return;
        if (taskWindow != IntPtr.Zero && Native.IsWindow(taskWindow) && Native.IsWindowVisible(taskWindow)) return;
        var fg = Native.GetForegroundWindow();
        var pick = fg != IntPtr.Zero && !IsOurs(fg) && !Native.IsShellWindow(fg) ? fg : Native.TopAppWindow((uint)Environment.ProcessId);
        Log.Write(pick == IntPtr.Zero ? "要帮的窗口没了，也没有别的程序窗口：看整块屏幕" : "要帮的窗口没了：换成最上面的程序窗口");
        taskWindow = pick;
        screen = pick != IntPtr.Zero ? Screen.FromHandle(pick) : Screen.FromPoint(Cursor.Position);
    }

    /// 在后台做时截的那一块：任务窗口（它所在那块屏幕上的部分）
    private Rectangle WindowArea()
    {
        var r = Native.VisibleBounds(taskWindow);
        var a = Rectangle.Intersect(r, Screen.FromHandle(taskWindow).Bounds);
        return a.Width > 16 && a.Height > 16 ? a : r;
    }

    private static string Expected(GuideStep step) => step.Expect.Length > 0 ? $"; expected: {step.Expect}" : "";

    /// 一眼看到的东西（窗口标题 + 每一项的种类、名字、状态、位置）：两眼一样就是屏幕没变
    private static string LookSig(IntPtr fg, IReadOnlyList<Item> items) =>
        Native.WindowText(fg) + "\n" + string.Join("\n", items.Select(i => $"{i.Kind}|{i.Name}|{i.State}|{i.Box}"));

    private static bool GuideActed(string h) =>
        h.Contains("(the guide clicked it", StringComparison.Ordinal) || h.Contains("(the guide pressed", StringComparison.Ordinal) ||
        h.Contains("(the guide changed it", StringComparison.Ordinal);

    private static string Describe(IntPtr h)
    {
        if (h == IntPtr.Zero) return "(unknown)";
        if (Native.ClassName(h) is "Shell_TrayWnd" or "Shell_SecondaryTrayWnd") return "the taskbar (explorer.exe)";
        var title = Native.WindowText(h);
        if (title.Length > 60) title = title[..60] + "…";
        var proc = "?";
        try
        {
            using var p = Process.GetProcessById((int)Native.ProcessOf(h));
            proc = p.ProcessName + ".exe";
        }
        catch { }
        return title.Length > 0 ? $"\"{title.Replace('"', '\'')}\" ({proc})" : proc;
    }

    /// 给你看的窗口名字（标题太长截短）
    private static string ShortTitle(IntPtr h)
    {
        var t = h == IntPtr.Zero ? "" : Native.WindowText(h);
        if (t.Length == 0) return L.T("那个窗口");
        return t.Length > 24 ? t[..24] + "…" : t;
    }

    // MARK: 看屏幕、问 AI

    private async void LookAgain()
    {
        if (!Active || goal.Length == 0) return;
        if (paused) { ShowPaused(); return; }
        if(localFont && goal==goalShown){QueryFont();return;}
        if(quickQuery && (otherWays>=2 || noChangeRun>=2 || runSteps>=4)){
            Finish(DeskText.T("未能核实，请选中要查询的对象。","Select the item to inspect."),outcome:ReportOutcome.Partial);return;
        }
        var ct = Restart();
        stepCount++;
        totalSteps++;
        runSteps++;
        doing = false;
        // 任务窗口不在前面（你在用别的窗口）：小条上写「后台做」
        if (AutoWanted) panel.RunTitle = !TaskInFront() ? L.T("后台做") : Mode == GuideMode.Goal ? L.T("帮我做") : "";
        // 长任务：第几条
        if (longTask is { Started: true } lt) panel.RunTitle = L.F("第 {0}/{1} 条", lt.Current + 1, lt.Items.Count);
        panel.SetRun(AutoWanted && fixing == null, AutoWanted ? totalSteps : stepCount, RunMax());
        current = null;
        ClearPoint();
        if (AutoWanted && fixing == null && !checkpointing)
        {
            // 交接：每 25 步、连着 3 次动手屏幕都没变、或者到了保险的步数：AI 看一眼，决定接着做还是停
            string? why = runSteps > (HardStopForTest ?? HardStop) ? "cap" : noChangeRun >= 3 ? "no-change" : stepCount > (BudgetForTest ?? MaxStepsAuto) ? "segment" : null;
            if (why != null)
            {
                stepCount--; totalSteps--; runSteps--;
                _ = Checkpoint(why);
                return;
            }
        }
        if (!AutoWanted && stepCount > MaxSteps)
        {
            buddy.State = CursorBuddy.Mood.Idle;
            stepCount = 0;   // 点「下一步」就接着试
            panel.ShowMessage(L.T("走了好几步还没找到。") + "\n" + L.T("点「下一步」让向导接着试；或者换个说法再问一次。"), GuidePanel.Kind.Info, true);
            Waiting?.Invoke(panel.CurrentMessage);
            return;
        }
        EnsureTaskWindow();
        FollowWindow();
        if (!FakeWindowsForTest && taskWindow != IntPtr.Zero && (!Native.IsWindow(taskWindow) || Native.IsIconic(taskWindow)))
        {
            stepCount--; totalSteps--; runSteps--;
            buddy.State = CursorBuddy.Mood.Idle;
            panel.ShowMessage(L.T("要帮你做的那个窗口最小化了（或者关掉了）。把它打开，再点「下一步」。"), GuidePanel.Kind.Error, true);
            Waiting?.Invoke(panel.CurrentMessage);
            return;
        }
        bool front = TaskInFront();
        // 浏览器整个被挡住时不再画网页：截到的是挡住之前的样子（控件照样读得到）
        bool covered = !front && taskWindow != IntPtr.Zero && Native.FullyCovered(taskWindow) &&
                       Native.ClassName(taskWindow).StartsWith("Chrome_WidgetWin", StringComparison.Ordinal);
        buddy.State = CursorBuddy.Mood.Thinking;
        panel.ShowBusy(!front ? L.F("在后台看「{0}」…（你可以接着用别的窗口）", ShortTitle(taskWindow)) +
                                (covered ? "\n" + L.T("它整个被挡住了，网页可能不更新画面：露出一角会看得更准") : "")
                       : history.Count == 0 ? L.T("正在看屏幕…") : L.T("看下一步…"));
        var goalNow = goal;
        var historyNow = history.ToList();
        int n = AutoWanted ? totalSteps : stepCount;
        var fg = front ? Foreground() : taskWindow;
        if (front && taskWindow != IntPtr.Zero) screen = Screen.FromHandle(taskWindow);
        // 在前面：截整块屏幕（菜单、弹出框、任务栏都看得到）；在后台：只截任务窗口自己（挡在前面的窗口不进来）
        var (area, only) = ShotArea(front);
        float scale = Native.ScaleAt(Mid(area));
        Shot? shot = null;
        try
        {
            looking = true;
            if (await TryLocalExplorerSelection(ct)) return;
            observation=WindowStamp.Take(taskWindow);
            RequireCurrentWork(ct);
            shot = await Task.Run(() => ScreenShot.Capture(area, scale, only, only == IntPtr.Zero ? taskWindow : IntPtr.Zero), ct);
            var items = await ReadScreen(shot, fg, only, ct);
            RequireCurrentWork(ct);
            lastItems = items;
            // 省 token：控件列表读得全（12 个以上有名字的控件）时，图缩小到最长边 1024（AI 主要看列表，图只用来对位置）
            int named = items.Count(i => i.IsControl && i.Name.Length > 0);
            if (named >= 12 && !TaskPolicy.Model(goalShown) && !quickQuery) shot.Shrink(1024);
            ReadBackChanges(items);
            ct.ThrowIfCancellationRequested();
            // 向导刚点了、按了、改了：屏幕上什么都没变就是没生效，告诉 AI 别再这么做
            var sig = LookSig(fg, items);
            if (lastLookSig.Length > 0 && sig == lastLookSig && history.Count == lastLookHistory + 1 && GuideActed(history[^1]))
            {
                history[^1] += " — but nothing on the screen changed afterwards";
                historyNow = history.ToList();
                noChangeRun++;
                Log.Write($"做完以后屏幕没变：告诉 AI 换个办法（连着 {noChangeRun} 次）");
            }
            else if (history.Count > 0 && GuideActed(history[^1])) noChangeRun = 0;
            lastLookSig = sig;
            lastLookHistory = history.Count;
            if (recipeRun is { } rrun) goalNow += rrun.R.ForAi(rrun.Values, rrun.Next);
            if (AutoWanted) goalNow += $"\n(This is step {n}.)";
            if(TaskPolicy.Model(goalShown)){
                goalNow+="\nFor workplane modeling, use drag from a visible shape thumbnail to a clear workplane position. Canvas points are valid without UIA names. Check each placement on the next frame. Resize via a visible handle or its numeric field. For a cat verify body, head, ears, eyes, feet and tail. Do not import, reset, or delete the design. Do not mark complete based on dispatch alone.";
            }
            if (AppNotes.For(Native.WindowText(fg)) is { } notes) goalNow += "\nNotes about this app (may be out of date; trust the screen): " + notes;
            // 省 token：AI 上一次已经说了这一屏接下来要填的框，上一下生效了：照着做，不再问 AI
            GuideStep? step = AutoWanted && noChangeRun == 0 && fixing == null ? NextQueued(shot, items, ct) : null;
            bool queuedStep = step != null;
            // 按做法做：下一步对得上屏幕上的控件，就在本机照着做，不问 AI
            if (step == null && recipeRun != null && AutoWanted && noChangeRun == 0 && fixing == null) step = NextFromRecipe(shot, items, fg);
            else if (step == null && recipeRun != null && noChangeRun > 0) recipeRun.AiSinceMove = true;
            bool fromAi = step == null || queuedStep;   // AI 给的（这一次问的、上一次一起给的）：对一下是不是做法里的那一步
            if (step == null)
            {
                queued.Clear();
                AskedAI++;
                // 省 token、不丢准确：大页面上只发跟这一步有关的（控件全留，远处的长段文字省掉），图小一点；
                // AI 没找到要点的东西（没给目标），马上补发完整的一屏再问一次；上一步没生效、重复、要读内容的任务都发完整的
                step = null;
                if (LeanWanted(items, goalNow, historyNow.Count))
                {
                    var (kept, hidden) = GuideBrain.LeanItems(items, goal, historyNow, lastActedBox);
                    if (hidden >= 15)
                    {
                        shot.Shrink(712);
                        LeanAsks++;
                        var lean = await GuideBrain.NextStepAsync(goalNow, historyNow, Describe(fg), shot, items, !front, covered, Mode, ct, kept, hidden);
                        ct.ThrowIfCancellationRequested();
                        if (LeanMissed(lean))
                        {
                            leanMissedLast = true;
                            LeanRetries++;
                            Log.Write("精简的一屏里没找到要点的：补发完整的一屏再问一次");
                            shot.Grow(1024);
                            AskedAI++;
                        }
                        else step = lean;
                    }
                }
                step ??= await GuideBrain.NextStepAsync(goalNow, historyNow, Describe(fg), shot, items, !front, covered, Mode, ct);
                RequireCurrentWork(ct);
                QueueSiblings(step, items, ct);
            }
            ct.ThrowIfCancellationRequested();
            looking = false;
            if (paused) { stepCount--; ShowPaused(); return; }
            // AI 第一眼就说这是长任务（要先读完一大段字才知道怎么做）：先读、拆清单
            if (step.LongTask && longTask == null && history.Count == 0 && recipeRun == null && fixing == null && lookingAt == null)
            {
                queued.Clear();
                stepCount--; totalSteps--; runSteps--;
                Log.Write($"第 {n} 步：AI 说这是长任务");
                StartLong("ai");
                return;
            }
            doing = true;   // 从这里起是「做这一步」：暂停要等它做完
            step.FrontWindow = fg;
            if (fromAi) RecipeAfterAi(step);
            if (AutoWanted && step.Progress >= 0) { percent = step.Progress; panel.Percent = percent; panel.SetRun(fixing == null, totalSteps, RunMax()); }
            Log.Write($"第 {n} 步：{step.Kind?.ToString() ?? "none"}{(step.Scroll.Length > 0 ? " " + step.Scroll : "")}，done {step.Done}，" +
                      $"有位置 {step.Target != null}，有控件 {step.Element != null}，有设置页 {step.OpenUrl != null}" +
                      $"{(front ? "" : covered ? "，在后台（整个被挡住）" : "，在后台")}；屏幕上 {items.Count} 项");
            if (step.Target is { } acted) lastActedBox = acted;
            StepShown?.Invoke(step, shot, items);
            RequireCurrentWork(ct);
            if (IsBrowser(fg) && FullBrowserUrl(items) is { Length: > 0 } seenUrl) lastUrl = seenUrl;
            if (record is { } rec)
            {
                if (rec.StartUrl.Length == 0 && history.Count == 0) rec.StartUrl = BrowserUrl(items);
                if (rec.App.Length == 0 && fg != IntPtr.Zero)
                {
                    try { rec.App = System.Diagnostics.Process.GetProcessById((int)Native.ProcessOf(fg)).ProcessName; } catch { }
                    var t = Native.WindowText(fg);
                    rec.Window = t.Length > 80 ? t[..80] + "…" : t;
                }
                if (history.Count > historyAtStep) rec.Observe(history[^1]);
                rec.AddStep(step);
                rec.Steps[^1].Auto = AutoWanted && step.SafeKind is StepKind.Open or StepKind.Change or StepKind.Type or StepKind.Scroll or StepKind.Key or StepKind.Command;
                historyAtStep = history.Count;
            }
            Show(step);
        }
        catch (OperationCanceledException) { }
        catch (Exception e)
        {
            if (ct.IsCancellationRequested) return;
            Log.Write($"第 {n} 步出错：{(e is GuideException ? e.Message : e.ToString())}");
            buddy.State = CursorBuddy.Mood.Idle;
            ShowError(e);
        }
        finally
        {
            shot?.Dispose();
            if (task == null || task.Token == ct) looking = false;   // 被新的一眼顶掉的，不动它的
        }
    }

    private static Point Mid(Rectangle r) => new(r.X + r.Width / 2, r.Y + r.Height / 2);

    /// 先问 UI Automation；前台窗口里读不出几样有名字的东西时（游戏、远程桌面、有的网页），再认屏幕上的字补上
    private async Task<List<Item>> ReadScreen(Shot shot, IntPtr fg, IntPtr only, CancellationToken ct)
    {
        if (ItemsForTest is { } fakeItems) return fakeItems(taskWindow);
        var focus = fg != IntPtr.Zero ? Rectangle.Intersect(Native.VisibleBounds(fg), shot.Area) : Rectangle.Empty;
        if (focus.Width < 16 || focus.Height < 16) focus = shot.Area;
        // 正文：窗口上面四分之一（标题栏、标签页、工具栏）以外的地方
        var body = Rectangle.FromLTRB(focus.Left, focus.Top + focus.Height / 4, focus.Right, focus.Bottom);
        int InBody(List<Item> list) => list.Count(i => i.Name.Length > 0 && body.Contains(Mid(i.Box)));
        // 浏览器窗口却没走上扩展（没装、没连上、不是装了扩展的那个浏览器）：每一步都写明，不悄悄用旧办法
        webMissing = Web.IsRealBrowser(taskWindow) && !(Web.Trial && WebBridge.Connected && await Web.TabForWindowAsync(taskWindow) != null);
        if (webMissing && !webMissingLogged) { webMissingLogged = true; Log.Write($"网页扩展：任务窗口是浏览器，但扩展{(WebBridge.Connected ? "连着、不认识这个窗口" : "没连上")}"); }
        // 装了扩展的浏览器窗口：网页里的东西叫扩展读（按编号、带值、iframe 里的也有），浏览器自己那一条（标签页、地址栏）照旧读
        if (Web.Trial && WebBridge.Connected && await Web.TabForWindowAsync(taskWindow) is long webTab)
        {
            var webItems = await Web.ReadAsync(taskWindow, webTab, shot.Area);
            ct.ThrowIfCancellationRequested();
            if (webItems is { Count: > 0 })
            {
                var render = Web.RenderArea(taskWindow);
                var top = Native.VisibleBounds(taskWindow).Top;
                var bar = render.IsEmpty ? Rectangle.Empty : Rectangle.Intersect(Rectangle.FromLTRB(shot.Area.Left, top, shot.Area.Right, render.Top), shot.Area);
                List<Item> chrome = new();
                if (bar.Height > 8) try { chrome = await Uia.ReadAsync(bar, taskWindow, only, shot.Scale); } catch (Exception e) { Log.Write($"读控件失败：{e.Message}"); }
                return Uia.Renumber(chrome.Where(i => !render.Contains(Mid(i.Box))).Concat(webItems), shot.Scale);
            }
        }
        var items = await ReadControls(shot, fg, only);
        ct.ThrowIfCancellationRequested();
        // 网页（Edge、Chrome 和用它们做的程序）头一次被读时往往只给工具栏，网页里的东西过一会儿才有：等一下再读一次
        if (InBody(items) < 3 && fg != IntPtr.Zero && Native.ClassName(fg).StartsWith("Chrome_WidgetWin", StringComparison.Ordinal))
        {
            await Task.Delay(700, ct);
            var again = await ReadControls(shot, fg, only);
            ct.ThrowIfCancellationRequested();
            if (InBody(again) > InBody(items)) items = again;
        }
        int named = items.Count(i => i.Name.Length > 0 && focus.Contains(Mid(i.Box)));
        // 控件够多、正文里也有：不用认字。正文里几乎没有（网页还是没给、或者程序自己画的界面）：认字补上
        if (named >= 8 && InBody(items) >= 3) return items;
        List<(string Text, Rectangle Box)> lines;
        try { lines = await TextFinder.FindAsync(shot, focus); }
        catch (Exception e)
        {
            Log.Write($"认字失败：{e.Message}");
            return items;
        }
        bool Known((string Text, Rectangle Box) line) => items.Any(i =>
        {
            if (i.Name.Length == 0 || !i.Box.IntersectsWith(line.Box)) return false;
            string a = Uia.Plain(i.Name), b = Uia.Plain(line.Text);
            return a.Contains(b) || b.Contains(a);
        });
        var extra = lines.Where(l => !Known(l)).Select(l => new Item(0, "text (OCR)", l.Text, l.Box, "", false, IntPtr.Zero));
        return Uia.Renumber(items.Concat(extra), shot.Scale);
    }

    private static async Task<List<Item>> ReadControls(Shot shot, IntPtr fg, IntPtr only)
    {
        try { return await Uia.ReadAsync(shot.Area, fg, only, shot.Scale); }
        catch (Exception e)
        {
            Log.Write($"读控件失败：{e.Message}");
            return new List<Item>();
        }
    }

    // MARK: 一步：先圈出来，能自动的自动做

    private void Show(GuideStep step)
    {
        if (!Active || pauseGate.Held) return;
        current = step;
        buddy.State = CursorBuddy.Mood.Idle;
        int number = history.Count + 1;
        var kind = step.SafeKind;
        if(corrections.Count>0 && TaskPolicy.ReadOnly(goalShown) && (kind is not (StepKind.Open or StepKind.Scroll or StepKind.ReadPage or StepKind.Ask or null) || !string.IsNullOrEmpty(step.OpenUrl))){
            Finish(DeskText.T("核对未完成，已停止。","Review incomplete. Stopped."),outcome:ReportOutcome.Partial);return;
        }
        if(quickQuery && (kind is not (StepKind.Open or StepKind.Ask or null) || !string.IsNullOrEmpty(step.OpenUrl))){
            Finish(DeskText.T("没有读到可靠数值，请选中要查的对象。","Select the item to inspect."),outcome:ReportOutcome.Partial);return;
        }
        bool typing = kind == StepKind.Type && step.Text.Length > 0;
        // 只有你能决定的事：问你一句
        if (step.Kind == StepKind.Ask)
        {
            lastStepSig = "";
            // 帮我做：要问的一次在开始前问过了；做的中途不再问你（目标里已经说了的更不问），让 AI 用目标和合理的默认接着做
            if (Mode == GuideMode.Goal && TryAnotherWay(step, "不问你，用目标里的",
                    "do not ask the user now: in this mode all questions were asked before the start. The goal and the user's answers above already give what you need " +
                    "(dates, times, places, names, numbers): use them exactly. For anything else use a sensible default and continue; never ask for something the goal states."))
                return;
            AskUser(step, number);
            return;
        }
        // 同一个地方、同一件事连着做了 3 次还没往前走：别再点了，停下来说清楚要你做什么
        var sig = $"{step.Kind}|{step.Target}|{step.Text}";
        sameSteps = sig == lastStepSig && step.Kind != StepKind.Scroll && !step.Done ? sameSteps + 1 : 0;
        lastStepSig = sig;
        if (AutoWanted && sameSteps >= 2 && TryAnotherWay(step, "同一步连着做了 3 次",
                "this same step was done 3 times and the screen did not get closer to the goal. Do not do it again: try a completely different way " +
                "(another control, a click at x, y, a key, scrolling, read_page to find it, or open_page with a direct URL)."))
        {
            sameSteps = 0;
            lastStepSig = "";
            return;
        }
        if (AutoWanted && sameSteps >= 2)
        {
            Log.Write($"同一步连着做了 {sameSteps + 1} 次：停下来，交给你");
            sameSteps = 0;
            lastStepSig = "";
            PointAt(step, number);
            ShowManual(step, number, L.T("（向导连着试了 3 次，这一步没成功，所以停下来了。你自己做完点「下一步」，向导接着做；或者在上面的框里告诉向导该怎么做。）"));
            return;
        }
        if (kind == StepKind.SaveFile)
        {
            SaveFileStep(step, number);
            return;
        }
        if (kind is StepKind.ReadPage or StepKind.OpenPage or StepKind.SearchWeb or StepKind.ReadFile)
        {
            ToolStep(step, number);
            return;
        }
        // 运行命令：「一起做」「帮我做」直接在后台跑（只跑打开东西、查信息的命令）；「指给我看」给你看命令，你点「运行」才跑
        if (step.Kind == StepKind.Command && step.Command.Length > 0)
        {
            ClearPoint();
            if (AutoWanted && Commands.Blocked(step.Command) == null && AutoRun != false)
            {
                panel.ShowAuto(number, step.Say);
                RunCommand();
                return;
            }
            ShowCommand(step, number);
            return;
        }
        // 已经是你要的样子了（或者只能说一句、圈不出来的最后一步）
        if (step.Done && step.Target == null && !typing && kind != StepKind.Key)
        {
            current = null;
            ClearPoint();
            if (fixing != null)
            {
                panel.ShowMessage(step.Say + "\n" + L.T("再检查一次…"), GuidePanel.Kind.Done);
                Later(1.5, () => RunSetup(false));
                return;
            }
            Finish(step.Say, allowReview: Mode == GuideMode.Goal);
            return;
        }
        // 自动：能直接打开那一页设置就直接打开，比一步步点快
        if (AutoWanted && !step.Done && step.OpenUrl is { } url && !history.Any(h => h.Contains(url)))
        {
            Log.Write("直接打开设置页");
            Open(url, true);
            return;
        }
        // 后台做的任务：不在你正在用的窗口上点、打字（只在向导自己的浏览器窗口里，或者用工具）
        if (plan is { Background: true } && AutoWanted && taskWindow != ownWindow && !(Web.Trial && WebBridge.Connected && Web.LastTabWindow == taskWindow) &&
            kind is StepKind.Open or StepKind.Change or StepKind.Type or StepKind.Scroll or StepKind.Key or StepKind.Drag &&
            TryAnotherWay(step, "后台任务不碰你的窗口",
                "this task runs in the background: do not click, scroll or type in the user's window. Use open_page to open the page you need in the guide's own window, read_page to read it, and save_file for the result."))
            return;
        // 测试（--long-test）：不真的点、不真的填，当成做了
        if (FakeActionsForTest && AutoWanted && kind is StepKind.Open or StepKind.Change or StepKind.Type or StepKind.Scroll or StepKind.Key)
        {
            current = null;
            lastActionTicks = Environment.TickCount64;
            history.Add(step.Say + (kind == StepKind.Type ? $" (the guide typed \"{step.Text}\" into {step.Field})" : " (the guide clicked it)"));
            doneSays.Add(step.Say);
            if (step.Done) { Finish(); return; }
            Later(0.05, LookAgain);
            return;
        }
        PointAt(step, number);
        if (typing)
        {
            // 「一起做」「帮我做」：AI 写好的字直接填进去（不按发送）
            if (step.FieldUnsure && AutoWanted && TryAnotherWay(step, "框对不上",
                    $"the box you pointed at does not look like the field \"{step.Field}\". Point at the input box that belongs to that label (the box itself, not the label); if it is not on screen, scroll to it."))
                return;
            if (step.FieldUnsure && AutoWanted)
            {
                // 对不上要改的是哪个框：不猜，圈出最像的那个，你说「填进去」才填
                ShowType(step, number, L.F("（向导没把握要改的是不是这个框（「{0}」），所以没动它。对的话点「填进去」；不对就在上面的框里告诉向导是哪一个。）", step.Field));
                return;
            }
            if (AutoWanted && (step.Element != null || step.Target != null) && AutoFill != false)
            {
                panel.ShowAuto(number, step.Say);
                Fill();
                return;
            }
            ShowType(step, number);
            return;
        }
        if (kind == StepKind.Key && AutoWanted)
        {
            if (step.Target != null) PointAt(step, number);
            panel.ShowAuto(number, step.Say);
            AutoKeyStep(step, number);
            return;
        }
        // 一起做、帮我做：AI 这次的回答用不了（没说是哪种步、少了要的东西）：别交给你，告诉它再看一次
        if (step.Kind == null && !step.Done && TryAnotherWay(step, "AI 的回答用不了",
                "the answer did not say clearly what to do. Give one step with a valid kind and everything it needs (a scroll needs its direction; a click needs target_id or x, y). If the thing to click is already visible, click it instead of scrolling."))
            return;
        if (AutoWanted && step.Target == null && kind is StepKind.Open or StepKind.Change or StepKind.Scroll or StepKind.Drag &&
            TryAnotherWay(step, "没有位置", "the step did not say where to click. Point at the control with target_id, or give x, y in screenshot pixels; if it is not on screen, scroll to it, use read_page, or open_page a direct URL."))
            return;
        if (!AutoWanted || step.Target is not { } target)
        {
            ShowManual(step, number);
            return;
        }
        switch (kind)
        {
            case StepKind.Open:
                panel.ShowAuto(number, step.Say);
                AutoOpenStep(step, target);
                break;
            case StepKind.Scroll when scrollCount < MaxScrolls:
                panel.ShowAuto(number, step.Say);
                AutoScrollStep(step, target);
                break;
            case StepKind.Scroll when TryAnotherWay(step, "滚了很多次",
                    $"the guide already scrolled {MaxScrolls} times. Stop scrolling: use read_page to find the text, click what is visible, use the page's search box, or open_page a direct URL."):
                break;
            case StepKind.Drag when step.To is { } destination:
                OfferDrag(step,target,destination,number);
                break;
            case StepKind.Drag when TryAnotherWay(step, "要拖",
                    "Missing destination. Identify both endpoints or try a Move or 移到 menu, a … or ⋮ button, arrows, a status drop-down, or editing a date or number field."):
                break;
            case StepKind.Change when step.FieldUnsure && TryAnotherWay(step, "要改的对不上",
                    $"the control you pointed at does not look like the field \"{step.Field}\". Point at the control that belongs to that label; if it is not on screen, scroll to it."):
                break;
            case StepKind.Change when step.FieldUnsure:
                panel.ShowConfirm(number, L.F("没把握要改的是不是圈出来的这一项（「{0}」）：{1}", step.Field, step.Confirm.Length > 0 ? step.Confirm : step.Say));
                Waiting?.Invoke(panel.CurrentMessage);
                break;
            case StepKind.Change when AutoAnswer != false:
                // 改设置：不再一步步问你，直接改（名字里有删除、卸载、付款这类词的，前面已经当成要你自己点的了）
                panel.ShowAuto(number, step.Say);
                Confirmed(true);
                break;
            case StepKind.Change:
                panel.ShowConfirm(number, step.Confirm.Length > 0 ? step.Confirm : step.Say);
                Later(1.5, () => Confirmed(false));
                break;
            default:
                ShowManual(step, number);
                break;
        }
    }

    /// 一起做、帮我做：这一步没做成（或者要交给你），先告诉 AI 为什么、让它换个做法再看一眼；
    /// 每个任务最多 MaxOtherWays 次，用完了才交给你。发送、付款、删除、登录、密码这些（Sensitive）不走这里，照旧留给你
    private bool TryAnotherWay(GuideStep step, string why, string forAi)
    {
        if (!AutoWanted || otherWays >= MaxOtherWays || step.Kind == StepKind.Sensitive) return false;
        otherWays++;
        queued.Clear();   // AI 一起给的后面几步也不照着做了：先看清楚再说
        current = null;
        ClearPoint();
        Log.Write($"{why}：换个做法（第 {otherWays} 次）");
        history.Add(step.Say + " (it was not done: " + forAi + ")");
        lastActionTicks = Environment.TickCount64;
        panel.ShowBusy(L.T("换个做法…"));
        Later(0.4, LookAgain);
        return true;
    }

    private void ShowManual(GuideStep step, int number, string? note = null)
    {
        note ??= step.SafeKind switch
        {
            StepKind.Sensitive => L.T("（这一步要你自己点）"),
            StepKind.Type => L.T("（打完字点「下一步」）"),
            StepKind.Scroll => L.T("（在圈住的地方滚动鼠标滚轮，停下来就接着看）"),
            StepKind.Key => L.F("（按一下键盘上的 {0}，再点「下一步」）", step.Text),
            StepKind.Drag => L.F("（向导不动你的鼠标：按住圈出来的这一项，拖到{0}，放开后点「下一步」）",
                                 step.ToText is { Length: > 0 } to ? L.F("「{0}」", to.Length > 30 ? to[..30] + "…" : to) : L.T("箭头指的地方")),
            _ => null,
        };
        if (step.Done && !AutoWanted && fixing == null && step.SafeKind != StepKind.Sensitive && !finished && goal.Length > 0)
        {
            var details = Join(Join(step.Say, note), Join(AwayNote(), WebNote()));
            finished = true;
            panel.Quiet = false;
            panel.SetRun(false, 0, 0);
            var report = taskReport ??= new TaskEndReport(false);
            report.Resolve(ReportOutcome.Answer);
            string summary = ReportSummary(report.Outcome);
            panel.ShowTaskReport(summary + "\n\n" + details, L.T("找到了 ✓"), finalized: true, open: step.OpenUrl);
            panel.InTask = false;
            OfferSpeech(report, summary);
            Waiting?.Invoke(panel.CurrentMessage);
            return;
        }
        panel.ShowStep(number, step.Say, step.Done, step.OpenUrl, step.Target != null, Join(Join(note, AwayNote()), WebNote()), AutoWanted);
        Waiting?.Invoke(panel.CurrentMessage);
    }

    /// 任务窗口不在前面时提醒一句：圈出来的地方要切回去才看得到
    private bool webMissing, webMissingLogged;

    /// 浏览器里没走上扩展时的提示（放在计划和每一步下面）
    private string? WebNote() => webMissing
        ? L.T("（这个浏览器里没连上 Typefly 浏览器扩展：网页里的操作只能用旧办法，可能点不准。装法见向导文件夹里的「装浏览器扩展.txt」。）")
        : null;

    private string? AwayNote() =>
        pointing != null && !TaskInFront() && OnlyWindow == IntPtr.Zero ? L.F("（切回「{0}」就能看到圈出来的地方）", ShortTitle(taskWindow)) : null;

    private static string? Join(string? a, string? b) => a == null ? b : b == null ? a : a + "\n" + b;

    /// 记下要圈的地方；任务窗口在最前面时画出来（不在前面时不画：圈会盖在你正在用的窗口上）
    private void PointAt(GuideStep step, int number)
    {
        pointing = step.Target;
        pointNumber = number;
        DrawPoint();
    }

    private void DrawPoint()
    {
        if (current is not { } step || pointing is not { } t || !TaskInFront())
        {
            overlay.Hide();
            buddy.Target = null;
            return;
        }
        buddy.Target = Mid(t);
        overlay.Point(t, step.Say, pointNumber, step.Done && step.SafeKind is not (StepKind.Change or StepKind.Type),
                      Screen.FromRectangle(t).Bounds, step.Kind == StepKind.Scroll ? step.Scroll : step.Kind == StepKind.Drag && step.To is { } to ? Toward(t, to) : "");
        panel.KeepClear(t);
    }

    /// 拖动：从 from 往 to 是哪个方向（画箭头用）
    private static string Toward(Rectangle from, Rectangle to)
    {
        int dx = to.X + to.Width / 2 - (from.X + from.Width / 2), dy = to.Y + to.Height / 2 - (from.Y + from.Height / 2);
        return Math.Abs(dx) >= Math.Abs(dy) ? (dx >= 0 ? "right" : "left") : (dy >= 0 ? "down" : "up");
    }

    private void ClearPoint()
    {
        pointing = null;
        overlay.Hide();
        buddy.Target = null;
    }

    /// 你切走、切回来：圈跟着藏起来、再画出来；你在用别的窗口时，小圆点也不跟着你的鼠标
    private void SyncPoint()
    {
        if (!Active) return;
        bool front = TaskInFront();
        buddy.Hidden = !front && goal.Length > 0;
        if (pointing == null || current == null) return;
        if (front && !overlay.Visible) DrawPoint();
        else if (!front && overlay.Visible)
        {
            overlay.Hide();
            buddy.Target = null;
        }
    }

    /// 不自动做了：圈回去，等你自己来
    private void PointAgain(GuideStep step, Rectangle target, string note)
    {
        int number = history.Count + 1;
        current = step;
        buddy.State = CursorBuddy.Mood.Idle;
        pointing = target;
        pointNumber = number;
        DrawPoint();
        panel.ShowStep(number, step.Say, step.Done, null, true, Join(Join(note, AwayNote()), WebNote()), AutoWanted);
        Waiting?.Invoke(panel.CurrentMessage);
    }

    /// 向导做不了的窗口：用管理员权限开的、向导自己却没有（Windows 不让普通程序往管理员窗口里送东西）。
    /// 关了「用户账户控制」的电脑上所有程序都是管理员权限，向导也是：这时什么都能做
    private string? Refusal(bool scroll)
    {
        uint pid = taskWindow != IntPtr.Zero ? Native.ProcessOf(taskWindow) : 0;
        if (pid == 0 || !Native.IsElevated(pid) || Native.IsElevated((uint)Environment.ProcessId)) return null;
        Log.Write("自动做：不做（管理员权限的窗口）");
        return scroll ? L.T("（这个窗口是用管理员权限开的，向导滚不了，你自己滚一下）")
                      : L.T("（这个窗口是用管理员权限开的，向导点不了，你自己点一下）");
    }

    /// 试验：把文件交给网页上的「选择文件」框。只交你给的文件（放进来的、问题里给了路径的、你给的文件夹里面的）
    private async Task WebFilesStep(GuideStep step, WebRef picker, string wanted, CancellationToken ct)
    {
        RequireCurrentWork(ct);
        var paths = new List<string>();
        foreach (var part in (wanted ?? "").Split(new[] { '\n', '|', ';' }, StringSplitOptions.RemoveEmptyEntries))
        {
            var p = part.Trim().Trim('"');
            // 你给的文件，或者向导这次做出来的成果（做好表格再附上去）
            if (p.Length > 3 && Path.IsPathRooted(p) && File.Exists(p) && (Attachments.Allowed(p, FileRoots) || outputs.Contains(Path.GetFullPath(p), StringComparer.OrdinalIgnoreCase)))
                paths.Add(Path.GetFullPath(p));
        }
        if (paths.Count == 0) paths.AddRange(files.Where(f => File.Exists(f.Path)).Select(f => f.Path));
        if (paths.Count == 0 && outputs.Count > 0 && File.Exists(outputs[^1])) paths.Add(outputs[^1]);
        if (paths.Count == 0)
        {
            if (TryAnotherWay(step, "没有给文件",
                    "the user has not given any file for this file picker. Ask the user which file to upload (they can attach it with the paperclip or paste its path); do not open the system file dialog."))
                return;
            ShowManual(step, history.Count + 1, L.T("（向导没有要上传的文件：点回形针放进来，或者在问题里给出文件的路径）"));
            return;
        }
        var acted = await Web.FilesAsync(picker, paths);
        RequireCurrentWork(ct);
        Log.Write($"网页扩展：选文件 {acted.Did}（{paths.Count} 个）");
        if (!acted.Ok)
        {
            PointAgain(step, step.Target ?? Rectangle.Empty, L.T("（这里向导选不了文件，你自己点一下）"));
            return;
        }
        ClearPoint();
        current = null;
        lastActionTicks = Environment.TickCount64;
        history.Add(step.Say + $" (the guide put {string.Join(", ", paths.Select(Path.GetFileName))} into the file picker; nothing was uploaded or submitted — that button stays for the user)");
        doneSays.Add(step.Say);
        if (step.Done) { Finish(); return; }
        buddy.State = CursorBuddy.Mood.Thinking;
        panel.ShowBusy(L.T("好，看下一步…"));
        await Task.Delay(600, ct);
        RequireCurrentWork(ct);
        LookAgain();
    }

    private SelectionPrecision.Attempts explorerSelectionAttempts = new();
    private Rectangle lastOpenBox;
    private string lastOpenSay = "";

    /// 两块地方大半重叠（同一张卡片、同一行）
    internal static bool Overlaps(Rectangle a, Rectangle b)
    {
        var i = Rectangle.Intersect(a, b);
        long small = Math.Min((long)a.Width * a.Height, (long)b.Width * b.Height);
        return small > 0 && (long)i.Width * i.Height * 2 >= small;
    }

    /// 带路的一步：先让你看清圈住的地方（在前面时），小圆点飞过去「点」一下（鼠标不动），叫那个控件自己做
    private async void AutoOpenStep(GuideStep step, Rectangle target)
    {
        var ct = Restart();
        try
        {
            await Task.Delay(TaskInFront() ? 800 : 250, ct);
            RequireCurrentWork(ct);
            if (Refusal(false) is { } note) { PointAgain(step, target, note); return; }
            bool front = TaskInFront();
            var at = Mid(target);
            if (front) await buddy.FlyToAsync(at, ct);
            RequireCurrentWork(ct);
            ClearPoint();
            // 上一下点的是同一块、屏幕没变（或者 AI 又让点同一块）：多半点在了空白处，这次点里面的链接、按钮或字
            bool inner = !lastOpenBox.IsEmpty && Overlaps(lastOpenBox, target) && (noChangeRun > 0 || lastOpenSay == step.Say);
            if (inner) Log.Write("自动点：上一下点这一块没反应，这次点里面的链接或字");
            // 试验：网页上的「选择文件」框：不点开系统的打开文件窗口，直接把你给的文件交给它（不按上传、提交）
            if (step.Element is WebRef { Kind: "file picker" } picker)
            {
                await WebFilesStep(step, picker, step.Text, ct);
                return;
            }
            var acted = await Uia.OpenAsync(step.Element, at, taskWindow, front, inner);
            RequireCurrentWork(ct);
            Log.Write($"自动点：{acted.Did}（{acted.How}）");
            lastOpenBox = target;
            lastOpenSay = step.Say;
            acted = await PostIfNeeded(acted, at, ct);
            RequireCurrentWork(ct);
            if (acted.Did == Did.Gone && step.Element != null && goneRetries++ < 1)
            {
                // 读完屏幕以后页面又变了，那个东西不在了：再看一眼
                history.Add(step.Say + " (the page changed before the guide could click it)");
                LookAgain();
                return;
            }
            if (!acted.Ok)
            {
                PointAgain(step, target, acted.Did == Did.Refused ? L.T("（这一步要你自己点）") : L.T("（这里向导点不了，你自己点一下）"));
                return;
            }
            ClearPoint();
            current = null;
            lastActionTicks = Environment.TickCount64;
            history.Add(step.Say + (acted.How == "ready" ? " (the guide will type into it in the next step)" : " (the guide clicked it" + Expected(step) + ")"));
            doneSays.Add(step.Say);
            if (step.Done) { Finish(); return; }
            buddy.State = CursorBuddy.Mood.Thinking;
            panel.ShowBusy(L.T("好，看下一步…"));
            await Task.Delay(1100, ct);
            RequireCurrentWork(ct);
            LookAgain();
        }
        catch (OperationCanceledException) { }
        catch (Exception e) { if (CurrentWork(ct)) Failed(e); }
    }

    /// 按一个键（回车、Tab、Esc、方向键、Ctrl+S…）：窗口在最前面时先把光标放进那个框、再按；
    /// 在后面时往那个窗口里送按键消息（带 Ctrl、Alt 的送不了：要你切过去或者自己按）
    /// 扩展能在网页里按的键（组合键不在内）
    private static string? WebKey(KeyPress k) => k.Ctrl || k.Alt ? null : k.Vk switch
    {
        0x0D => "Enter", 0x1B => "Escape", 0x09 => "Tab", 0x28 => "ArrowDown", 0x26 => "ArrowUp", 0x20 => "Space", _ => null,
    };

    private async void AutoKeyStep(GuideStep step, int number)
    {
        var ct = Restart();
        try
        {
            await Task.Delay(TaskInFront() ? 700 : 250, ct);
            RequireCurrentWork(ct);
            if (KeyPress.Parse(step.Text) is not { } key) { ShowManual(step, number); return; }
            // 真的按键只在任务窗口在前面、你也没在动键盘鼠标时（不然键会打进你正在用的窗口）；别的时候往那个窗口里送按键消息
            bool front = TaskInFront() && await UserQuietAsync(ct);
            var tab = Web.Trial ? await Web.TabForWindowAsync(taskWindow) : null;
            RequireCurrentWork(ct);
            bool sent;
            if (tab is long keyTab && WebKey(key) is { } webKey)
            {
                // 试验：网页里叫扩展按（不动键盘、窗口在后面也行）
                sent = await Web.KeyAsync(step.Element as WebRef, keyTab, webKey);
                front = false;
            }
            else if (front && Native.BelongsTo(Native.GetForegroundWindow(), taskWindow))
            {
                if (step.Element != null) await Uia.FocusAsync(step.Element);
                RequireCurrentWork(ct);
                if (Native.BelongsTo(Native.GetForegroundWindow(), taskWindow)) { AutoClick.Press(key); sent = true; }
                else sent = await AutoClick.PostKeyAsync(taskWindow, key, step.Center, ct);
            }
            else sent = await AutoClick.PostKeyAsync(taskWindow, key, step.Center, ct);
            Log.Write($"自动按键：{key.Name}（{(front ? "在前面" : "在后台")}，{(sent ? "按了" : "按不了")}）");
            RequireCurrentWork(ct);
            if (!sent && TryAnotherWay(step, "后台按不了这个键",
                    $"the guide could not press {key.Name} in that window in the background. Do it another way: click the button that does the same (a Save, OK, Search or Next button), or choose the item by clicking it."))
                return;
            if (!sent)
            {
                PointAt(step, number);
                ShowManual(step, number, L.F("（向导在后台按不了 {0}：切到「{1}」里按一下，再点「下一步」）", key.Name, ShortTitle(taskWindow)));
                return;
            }
            ClearPoint();
            current = null;
            lastActionTicks = Environment.TickCount64;
            history.Add(step.Say + $" (the guide pressed {key.Name}{Expected(step)})");
            doneSays.Add(step.Say);
            if (step.Done) { Finish(); return; }
            buddy.State = CursorBuddy.Mood.Thinking;
            panel.ShowBusy(L.T("好，看下一步…"));
            await Task.Delay(1100, ct);
            RequireCurrentWork(ct);
            LookAgain();
        }
        catch (OperationCanceledException) { }
        catch (Exception e) { if (CurrentWork(ct)) Failed(e); }
    }

    /// UI Automation 叫不动、那个位置上看过没问题：往窗口里送一下点击（鼠标不动）
    private async Task<Acted> PostIfNeeded(Acted acted, Point at, CancellationToken ct)
    {
        RequireCurrentWork(ct);
        if (acted.Ok || !acted.CanPost || taskWindow == IntPtr.Zero) return acted;
        if (!acted.At.IsEmpty) at = acted.At;
        bool posted = postPauseFixture is { } post
            ? await post(taskWindow, at, ct)
            : await AutoClick.PostClickAsync(taskWindow, at, ct);
        Log.Write($"自动点：{(posted ? "送了点击消息" : "送不了点击消息")}");
        return posted ? new Acted(Did.Done, "posted click") : acted;
    }

    /// 要往下（上、左、右）翻才看得到：叫那一块自己滚一页（鼠标不动）；不支持的往窗口里送滚轮消息。
    /// 滚完看动了没有：没动说明到头了（或者那里不能滚），连着两次同一个方向没动就停下
    private async void AutoScrollStep(GuideStep step, Rectangle target)
    {
        var ct = Restart();
        try
        {
            await Task.Delay(TaskInFront() ? 800 : 250, ct);
            RequireCurrentWork(ct);
            if (Refusal(true) is { } note) { PointAgain(step, target, note); return; }
            var at = Mid(target);
            ClearPoint();
            current = null;
            Log.Write($"自动滚动：{step.Scroll}");
            var (acted, before, after) = await Uia.ScrollAsync(step.Element, at, taskWindow, step.Scroll);
            RequireCurrentWork(ct);
            bool moved;
            if (acted.Ok)
            {
                moved = before >= 0 && after >= 0 && Math.Abs(after - before) > 0.01;
                Log.Write($"自动滚动：{acted.How}，{before:0.#}% → {after:0.#}%");
            }
            else
            {
                // 这一块不接受 UI Automation 的滚动：往窗口里送滚轮消息，比一比滚之前、之后那块的样子
                var window = taskWindow != IntPtr.Zero ? taskWindow : Native.RootAt(at);
                var region = ScrollRegion(window, at);
                var shotBefore = ScreenShot.Thumb(region, window);
                await AutoClick.PostWheelAsync(window, at, step.Scroll, ct);
                await Task.Delay(700, ct);
                RequireCurrentWork(ct);
                var shotAfter = ScreenShot.Thumb(region, window);
                moved = !Shot.Same(shotBefore, shotAfter);
                Log.Write($"自动滚动：滚轮消息（{acted.How}），{(moved ? "动了" : "没动")}");
            }
            scrollCount++;
            lastActionTicks = Environment.TickCount64;
            if (moved)
            {
                stuckScrolls = 0;
                history.Add($"{step.Say} (the guide scrolled {step.Scroll})");
            }
            else
            {
                stuckScrolls = lastScrollDir == step.Scroll ? stuckScrolls + 1 : 1;
                history.Add($"{step.Say} (the guide scrolled {step.Scroll} there, but nothing moved: that spot does not scroll, or it is already at the end)");
            }
            lastScrollDir = step.Scroll;
            if (stuckScrolls >= 2)
            {
                buddy.State = CursorBuddy.Mood.Idle;
                panel.ShowMessage(L.T("已经滑到头了，还是没找到。换个说法再问一次？"), GuidePanel.Kind.Error);
                Waiting?.Invoke(panel.CurrentMessage);
                return;
            }
            stepCount--;   // 滚动不算在看屏幕的次数里（另外最多滚 MaxScrolls 次）
            buddy.State = CursorBuddy.Mood.Thinking;
            panel.ShowBusy(moved ? L.T("滑好了，看下一步…") : L.T("没滑动，换个办法…"));
            LookAgain();
        }
        catch (OperationCanceledException) { }
        catch (Exception e) { if (CurrentWork(ct)) Failed(e); }
    }

    /// 比「动没动」的那一块：整个窗口，去掉右边、下边滚动条那一条（Windows 11 的滚动条一滚就冒出来）
    private static Rectangle ScrollRegion(IntPtr window, Point at)
    {
        var region = Native.VisibleBounds(window);
        int bar = (int)(24 * Native.ScaleAt(at));
        if (region.Width > 4 * bar && region.Height > 4 * bar)
            region = new Rectangle(region.X, region.Y, region.Width - bar, region.Height - bar);
        return region;
    }

    /// 改设置前问过你：「改」就替你改（开关、单选、按钮；下拉框：选那一项，再看一眼改好没有）；「不改」就停下
    private async void Confirmed(bool yes)
    {
        if (pauseGate.Held || current is not { Target: { } t } step) return;
        current = null;
        ClearPoint();
        if (!yes)
        {
            if (longTask is { Started: true }) LongStuck(L.T("好，没改。"));
            else Finish(L.T("好，没改。"), outcome: ReportOutcome.Stopped);
            return;
        }
        if(step.SafeKind==StepKind.Drag && step.To is { } dest){DragWindow(step,t,dest);return;}
        var ct = Restart();
        try
        {
            if (Refusal(false) is { } note) { PointAgain(step, t, note); return; }
            buddy.State = CursorBuddy.Mood.Thinking;
            panel.ShowBusy(L.T("正在改…"));
            var at = Mid(t);
            if (TaskInFront()) await buddy.FlyToAsync(at, ct);
            RequireCurrentWork(ct);
            var acted = step.Choose.Length == 0
                ? await Uia.ChangeAsync(step.Element, at, taskWindow)
                : await Uia.PickAsync(step.Element, at, taskWindow, step.Choose);
            RequireCurrentWork(ct);
            Log.Write($"改设置：{acted.Did}（{acted.How}）");
            if (step.Choose.Length == 0) acted = await PostIfNeeded(acted, at, ct);
            RequireCurrentWork(ct);
            if (!acted.Ok)
            {
                PointAgain(step, t, acted.How == "choice not found"
                    ? L.F("（下拉列表里没认出「{0}」，你自己点一下）", step.Choose)
                    : acted.Did == Did.Refused ? L.T("（这一步要你自己点）") : L.T("（这里向导改不了，你自己点一下）"));
                return;
            }
            lastActionTicks = Environment.TickCount64;
            history.Add(step.Say + " (the guide changed it" + Expected(step) + ")");
            RecordChange(step, step.Choose, typed: false);
            doneSays.Add(step.Say);
            if (step.Done)
            {
                if (step.Choose.Length == 0) { Finish(); return; }
                await Task.Delay(500, ct);
                var shows = await Uia.ShowsAsync(step.Choose, step.Element, at, taskWindow);
                RequireCurrentWork(ct);
                if (shows) { Finish(L.F("好了 ✓ 已改成「{0}」", step.Choose)); return; }
            }
            // 还没到，或者没看到改好：再看一眼
            panel.ShowBusy(L.T("好，看下一步…"));
            await Task.Delay(1100, ct);
            RequireCurrentWork(ct);
            LookAgain();
        }
        catch (OperationCanceledException) { }
        catch (Exception e) { if (CurrentWork(ct)) Failed(e); }
    }

    // MARK: 打字的一步：AI 写好字，你说「填进去」才填；发送你自己按

    private void ShowType(GuideStep step, int number, string? note = null)
    {
        current = step;
        bool canFill = step.Element != null || step.Target != null;
        panel.ShowType(number, step.Say, step.Text, canFill, Join(note, AwayNote()));
        if (AutoFill is { } yes && note == null) Later(1.0, () => { if (yes) Fill(); else End(); });
        else Waiting?.Invoke(panel.CurrentMessage);
    }

    /// 「填进去」：在前面时把光标放进那个框、粘贴（各种网页编辑器都认）；粘贴不进去、或者窗口在后台，就直接设框里的字。
    /// 不按回车、不点发送
    private async void Fill()
    {
        if (pauseGate.Held || current is not { } step || step.Text.Length == 0) return;
        int number = history.Count + 1;
        var ct = Restart();
        try
        {
            if (Refusal(false) is { } refusal) { ShowType(step, number, refusal); return; }
            buddy.State = CursorBuddy.Mood.Thinking;
            panel.ShowBusy(L.T("正在填…"));
            // 日期框（网页的 <input type=date> 分成 年 / 月 / 日 几段）：一段一段点进去、打数字，再读回来核对
            if (DateSegments(step) is { } segs)
            {
                TypingStarted?.Invoke();
                RequireCurrentWork(ct);
                var got = await FillDateAsync(segs, ct);
                RequireCurrentWork(ct);
                if (got != null)
                {
                    current = null;
                    ClearPoint();
                    lastActionTicks = Environment.TickCount64;
                    history.Add(step.Say + $" (the guide typed the date into the parts of the date field and read it back: {got}{Expected(step)})");
                    RecordChange(step, got, typed: true);
                    doneSays.Add(step.Say);
                    if (step.Done) { Finish(L.T("填好了 ✓"), 3); return; }
                    buddy.State = CursorBuddy.Mood.Thinking;
                    panel.ShowBusy(L.T("日期填好了，看下一步…"));
                    await Task.Delay(700, ct);
                    RequireCurrentWork(ct);
                    LookAgain();
                    return;
                }
            }
            bool front = TaskInFront();
            var at = step.Target is { } t ? Mid(t) : Point.Empty;
            // 试验：往网页的「选择文件」框里「打」路径：当成选这个文件
            if (step.Element is WebRef { Kind: "file picker" } picker) { await WebFilesStep(step, picker, step.Text, ct); return; }
            if (front && !at.IsEmpty) await buddy.FlyToAsync(at, ct);
            RequireCurrentWork(ct);
            var field = await Uia.FieldAsync(step.Element, at, taskWindow, front);
            Log.Write($"填字：{field.Did}（{field.How}）");
            RequireCurrentWork(ct);
            if (field.Did == Did.Refused)
            {
                ShowType(step, number, L.T("（这是密码框，向导不替你填）"));
                return;
            }
            if (field.Element is not { } box)
            {
                // 一起做、帮我做：不停下来让你粘贴，先告诉 AI 这里打不进字，让它换个做法（点开日历、先点一下格子、写文件）
                if (TryAnotherWay(step, "这里打不进字",
                        "there is no box at that spot that accepts typing. It may be read-only (a date or time field that opens a calendar or picker when clicked), " +
                        "a table or sheet cell that needs a click or double-click first, or just a label. Do not type there again: click it to open its picker or editor, or find another way. " +
                        "To make a table or document, use save_file instead of typing into Excel or Word."))
                    return;
                CopyText(step.Text);
                ShowType(step, number, L.T("（没找到能填字的框：字已经复制好了，点一下那个框，按 Ctrl+V 粘贴，再点「下一步」）"));
                return;
            }
            // 只改一段（长说明里的一个日期）：读出框里现在的字，把那一段换掉，其余原样留着
            var fillText = step.Text;
            if (step.Find.Length > 0)
            {
                var now = await Uia.TextOfAsync(box) ?? "";
                RequireCurrentWork(ct);
                int at2 = FindLoose(now, step.Find, out int len);
                if (at2 < 0)
                {
                    Log.Write($"填字：框里没找到要换的那一段（{step.Find.Length} 个字，框里 {now.Length} 个字）");
                    if (TryAnotherWay(step, "框里没找到要换的那一段",
                            $"the box does not contain \"{step.Find}\" exactly. Read the box's current text in the items and copy the part to change character for character, or give the whole new text with find \"\"."))
                        return;
                    CopyText(step.Text);
                    ShowType(step, number, L.F("（框里没找到「{0}」，向导没动它：新的字已经复制好了，你自己选中那一段，按 Ctrl+V 换掉，再点「下一步」）", Short(step.Find)));
                    return;
                }
                fillText = now[..at2] + step.Text + now[(at2 + len)..];
                Log.Write($"填字：只换一段（{len} 个字 → {step.Text.Length} 个字），其余 {now.Length - len} 个字不动");
            }
            // 读回来核对：整个换的看全部；只换一段的看新的那一段在不在（很长的框读回来可能不全）
            var check = step.Find.Length > 0 ? step.Text : fillText;
            // 先记下其他框里的字：填完核对，填错了地方就改回去（只改要改的那一个框）
            var others = await Uia.SnapshotFieldsAsync(taskWindow, box);
            RequireCurrentWork(ct);
            bool ok = false;
            TypingStarted?.Invoke();
            RequireCurrentWork(ct);
            // 测试副本不动剪贴板、不按 Ctrl+V（剪贴板是你和测试共用的）
            if (!Log.IsTestCopy && field.Focused && TaskInFront() && await UserQuietAsync(ct) && Native.BelongsTo(Native.GetForegroundWindow(), taskWindow))
            {
                // 粘贴：网页（React、Vue）当成你自己打的字，保存时才认。整段一下子进去；
                // Once sent, a paste is atomic here. A later hold prevents new
                // effects, not completion of input already handed to Windows.
                RequireCurrentWork(ct);
                CopyText(fillText);
                RequireCurrentWork(ct);
                if (Native.BelongsTo(Native.GetForegroundWindow(), taskWindow) && Environment.TickCount64 - Hooks.LastUserInput >= 1000)
                {
                    AutoClick.SelectAllAndPaste();
                    await Task.Delay(600, ct);
                    RequireCurrentWork(ct);
                    ok = await Uia.HasTextAsync(box, check);
                }
                Log.Write($"填字：粘贴{(ok ? "好了" : "没看到字")}");
            }
            RequireCurrentWork(ct);
            if (!ok)
            {
                var set = await Uia.SetTextAsync(box, fillText);
                RequireCurrentWork(ct);
                ok = set && await Uia.HasTextAsync(box, check);
                Log.Write($"填字：直接设字{(ok ? "好了" : "没成")}");
            }
            RequireCurrentWork(ct);
            // A paused/replaced task must not overwrite edits through late cleanup.
            var stray = await Uia.UndoStrayAsync(others, step.Text);
            if (stray.Count > 0) Log.Write($"填字：另外 {stray.Count} 个框也被填进了字，已经改回原样");
            RequireCurrentWork(ct);
            if (!ok && TryAnotherWay(step, "填不进去",
                    "the text did not go into that box. Click the box first (\"open\") and then type, or use another box or way."))
                return;
            if (!ok)
            {
                CopyText(step.Text);
                ShowType(step, number, L.T("（填不进去：字已经复制好了，点一下那个框，按 Ctrl+V 粘贴，再点「下一步」）"));
                return;
            }
            current = null;
            ClearPoint();
            lastActionTicks = Environment.TickCount64;
            RecordChange(step, step.Text, typed: true);
            history.Add(step.Say + (step.Find.Length > 0 ? $" (the guide replaced \"{Short(step.Find)}\" with \"{Short(step.Text)}\" in the field{(step.Field.Length > 0 ? " \"" + step.Field + "\"" : "")}, kept the rest, and read it back: done)" :
                                    step.Field.Length > 0 ? $" (the guide put \"{step.Text}\" into the field \"{step.Field}\" and read it back: it is there)" :
                                    " (the guide filled in the text; the user checks it and sends it themselves)") +
                        (stray.Count > 0 ? " (the text had also gone into another field; the guide put that field back)" : ""));
            doneSays.Add(step.Say);
            if (step.Done)
            {
                Finish(L.T("填好了 ✓ 看一眼，没问题你自己按发送。"), 6);
                return;
            }
            buddy.State = CursorBuddy.Mood.Thinking;
            panel.ShowBusy(L.T("填好了，看下一步…"));
            await Task.Delay(900, ct);
            RequireCurrentWork(ct);
            LookAgain();
        }
        catch (OperationCanceledException) { }
        catch (Exception e) { if (CurrentWork(ct)) Failed(e); }
    }

    /// 要填的是日期、目标旁边有「年 / 月 / 日」几段数字框：返回每一段和要打的数字（年四位，月、日两位）
    private (Item Part, string Digits)[]? DateSegments(GuideStep step)
    {
        var m = System.Text.RegularExpressions.Regex.Match(step.Text, @"(\d{4})\s*[-/.年]\s*(\d{1,2})\s*[-/.月]\s*(\d{1,2})");
        if (!m.Success || step.Target is not { } t) return null;
        int y = int.Parse(m.Groups[1].Value), mo = int.Parse(m.Groups[2].Value), d = int.Parse(m.Groups[3].Value);
        if (mo is < 1 or > 12 || d is < 1 or > 31) return null;
        static char? Which(string name)
        {
            var n = name.TrimStart();
            if (n.StartsWith("年") || n.StartsWith("Year", StringComparison.OrdinalIgnoreCase)) return 'y';
            if (n.StartsWith("月") || n.StartsWith("Month", StringComparison.OrdinalIgnoreCase)) return 'm';
            if (n.StartsWith("日") || n.StartsWith("Day", StringComparison.OrdinalIgnoreCase)) return 'd';
            return null;
        }
        var near = Rectangle.Inflate(t, (int)(240 * Native.ScaleAt(Mid(t))), (int)(12 * Native.ScaleAt(Mid(t))));
        var parts = lastItems.Where(i => i.Kind == "spinner" && i.Element != null && Which(i.Name) != null && near.IntersectsWith(i.Box)).ToList();
        var yPart = parts.FirstOrDefault(i => Which(i.Name) == 'y');
        var mPart = parts.FirstOrDefault(i => Which(i.Name) == 'm');
        var dPart = parts.FirstOrDefault(i => Which(i.Name) == 'd');
        if (yPart == null || mPart == null || dPart == null) return null;
        return new[] { (yPart, y.ToString("0000")), (mPart, mo.ToString("00")), (dPart, d.ToString("00")) };
    }

    /// 一段一段填日期：点进那一段（UI Automation 设焦点），往窗口里送数字键（不动鼠标、窗口在后面也行），最后读回来。
    /// 填好了返回「2027-02-01」这样的字；没填上返回 null（接着用平常的办法）
    private async Task<string?> FillDateAsync((Item Part, string Digits)[] segs, CancellationToken ct)
    {
        // 放光标进那一段会把窗口叫到前面：任务窗口在后面（你在用别的窗口）时不这样填，用平常的办法
        if (!TaskInFront() || !await UserQuietAsync(ct)) { Log.Write("填日期：任务窗口在后面，不放光标进去"); return null; }
        // 先按键：只送按键（WM_KEYDOWN/UP），字由窗口自己的消息循环翻成字符；再送 WM_CHAR 会打两遍（2027 → 220022）
        foreach (var (part, digits) in segs)
        {
            RequireCurrentWork(ct);
            if (!await Uia.FocusAsync(part.Element!)) { Log.Write("填日期：点不进那一段"); return null; }
            await Task.Delay(120, ct);
            foreach (var c in digits)
            {
                RequireCurrentWork(ct);
                await AutoClick.PostKeyAsync(taskWindow, new KeyPress(c.ToString(), 0x30 + (c - '0'), false, false, false, null, false), Mid(part.Box), ct);
            }
            await Task.Delay(150, ct);
        }
        RequireCurrentWork(ct);
        if (await DateReadBack(segs) is { } typed) { Log.Write("填日期：按键填好了"); return typed; }
        // 按键没成：每一段直接设数值（UI Automation 的范围值）
        foreach (var (part, digits) in segs)
        {
            RequireCurrentWork(ct);
            await Uia.SetTextAsync(part.Element!, int.Parse(digits).ToString());
        }
        RequireCurrentWork(ct);
        if (await DateReadBack(segs) is { } set) { Log.Write("填日期：直接设值填好了"); return set; }
        return null;
    }

    private static async Task<string?> DateReadBack((Item Part, string Digits)[] segs)
    {
        await Task.Delay(300);
        foreach (var (part, digits) in segs)
        {
            var v = (await Uia.TextOfAsync(part.Element!) ?? "").Trim();
            if (!int.TryParse(v.Split('.')[0], out var n) || n != int.Parse(digits)) { Log.Write($"填日期：读回来不对（{v.Length} 个字）"); return null; }
        }
        return string.Join("-", segs.Select(x => x.Digits));
    }

    /// 在框里的字中找那一段：先原样找，找不到再不管空格、换行找。返回开头位置和原文里的长度
    private static int FindLoose(string text, string part, out int length)
    {
        length = part.Length;
        int i = text.IndexOf(part, StringComparison.Ordinal);
        if (i >= 0) return i;
        var want = Uia.Squash(part);
        if (want.Length == 0) return -1;
        // 原文里每个非空白字符的位置，在「去掉空白的原文」里找
        var map = new List<int>();
        var sb = new System.Text.StringBuilder();
        for (int k = 0; k < text.Length; k++) if (!char.IsWhiteSpace(text[k])) { map.Add(k); sb.Append(text[k]); }
        int j = sb.ToString().IndexOf(want, StringComparison.Ordinal);
        if (j < 0) return -1;
        int start = map[j], end = map[j + want.Length - 1] + 1;
        length = end - start;
        return start;
    }

    private static string Short(string s) => s.Length > 30 ? s[..30] + "…" : s;

    /// 「复制」：你自己粘贴（命令：你自己到 PowerShell 里粘贴）
    private void Copy()
    {
        if (current is not { } step) return;
        if (step.Kind == StepKind.Command && step.Command.Length > 0)
        {
            CopyText(step.Command);
            ShowCommand(step, history.Count + 1, L.T("（复制好了：要自己跑的话，打开 PowerShell 粘贴；跑完点「下一步」）"));
            return;
        }
        if (step.Text.Length == 0) return;
        CopyText(step.Text);
        ShowType(step, history.Count + 1, L.T("（复制好了：点一下那个框，按 Ctrl+V 粘贴，再点「下一步」）"));
    }

    // MARK: 运行命令的一步：给你看完整的命令，你点「运行」才在后台跑（不开窗口），跑出来的字交给 AI

    private void ShowCommand(GuideStep step, int number, string? note = null)
    {
        current = step;
        var blocked = Commands.Blocked(step.Command);
        if (blocked != null) Log.Write("运行命令：这条命令向导不运行");
        panel.ShowCommand(number, step.Say, step.Command, blocked == null,
                          note ?? (blocked != null ? L.F("（这条命令会{0}，向导不运行。要做的话你自己判断）", blocked) : null));
        if (AutoRun is { } yes && note == null && blocked == null) Later(1.0, () => { if (yes) RunCommand(); else End(); });
        else Waiting?.Invoke(panel.CurrentMessage);
    }

    private async void RunCommand()
    {
        if (pauseGate.Held || current is not { } step || step.Kind != StepKind.Command || step.Command.Length == 0) return;
        if (Commands.Blocked(step.Command) != null) return;
        var ct = Restart();
        try
        {
            buddy.State = CursorBuddy.Mood.Thinking;
            panel.ShowBusy(L.T("正在运行…（在后台，不开窗口）"));
            RequireCurrentWork(ct);
            var r = await Commands.RunAsync(step.Command, Commands.Timeout, ct);
            Log.Write($"运行命令：{step.Command.Length} 个字，{(r.TimedOut ? "30 秒没跑完，停了" : $"退出码 {r.Exit}")}，输出 {r.Output.Length} 个字");
            RequireCurrentWork(ct);
            current = null;
            lastActionTicks = Environment.TickCount64;
            var result = r.TimedOut ? "it did not finish in 30 seconds and was stopped" : $"it exited with code {r.Exit}";
            doneSays.Add(step.Say);
            history.Add($"{step.Say} (the guide ran the command `{step.Command}`; {result}; " +
                        $"it printed: {(r.Output.Length > 0 ? Commands.Cap(r.Output) : "(nothing)")})");
            panel.ShowBusy(L.T("运行好了，看下一步…"));
            await Task.Delay(500, ct);
            RequireCurrentWork(ct);
            LookAgain();
        }
        catch (OperationCanceledException) { }
        catch (Exception e) { if (CurrentWork(ct)) Failed(e); }
    }

    private static void CopyText(string text)
    {
        // 测试副本不动剪贴板：剪贴板是整台电脑共用的，测试在隐藏桌面上跑也会碰到你的剪贴板
        if (Log.IsTestCopy) { Log.Write("复制（测试：不动剪贴板）"); return; }
        try { Clipboard.SetDataObject(text, true, 10, 60); }
        catch (Exception e) { Log.Write($"复制失败：{e.Message}"); }
    }

    private void Finish(string? text = null, double seconds = 1.8, ReportOutcome outcome = ReportOutcome.Checking, bool allowReview = true)
    {
        if (!Active || finished || paused) return;
        current = null;
        ClearPoint();
        buddy.State = CursorBuddy.Mood.Idle;
        if (fixing != null)
        {
            panel.ShowMessage(L.T("好了 ✓ 再检查一次…"), GuidePanel.Kind.Done);
            Later(1.5, () => RunSetup(false));
            return;
        }
        if (goal.Length == 0) return;
        // A resumable checkpoint or a single checklist item is not a task result.
        if (outcome == ReportOutcome.Checking && LongItemDone(text ?? L.T("好了 ✓"))) return;
        Result(text, outcome, allowReview);
    }

    /// 换了做法：正在等你的这一步按新的做法再来一次
    private void ModeChanged(GuideMode mode)
    {
        Mode = mode;
        Log.Write($"做法：{mode}");
        SyncModeUi(goal.Length > 0 && !finished && plan != null && !confirmingPlan && !awaitingPlan);
        if (goal.Length > 0) panel.SetRun(AutoWanted && fixing == null, stepCount, RunMax());
        if (current is not { } step) return;
        task?.Cancel();
        // 换成自己做：重新看一眼屏幕再做；换成指给你看：这一步改成圈给你看
        if (mode != GuideMode.Point) LookAgain(); else Show(step);
    }

    // MARK: 做法：按存好的做法做（本机照做，对不上才问 AI）、存成做法、成果文件夹、定时和提醒

    /// 测试用：存好了一份做法
    public Action<Recipe>? RecipeSaved;
    public bool CanSaveRecipeForTest => recipeSource != null;
    public void SaveRecipeForTest() => SaveAsRecipe();
    /// 测试用：提醒、到时间的做法给你看了
    public Action<string>? DueShown;

    /// 从「我的做法」或者定时叫起来：按做法 r 做。given：这次的参数（null 就按规则算）
    public void StartRecipe(Recipe r, ScheduleItem? item = null, IReadOnlyDictionary<string, string>? given = null)
    {
        if (Active && goal.Length > 0 && !finished) { Log.Write("做法：正在做别的，先不开始"); return; }
        Start(quiet: true);
        if (!Active) return;
        // 做法是在哪个程序里做的：那个程序开着就帮它
        if (r.App.Length > 0 && OnlyWindow == IntPtr.Zero)
        {
            try
            {
                var h = System.Diagnostics.Process.GetProcessesByName(r.App).Select(p => p.MainWindowHandle)
                              .FirstOrDefault(w => w != IntPtr.Zero && Native.IsWindowVisible(w));
                if (h != IntPtr.Zero) { taskWindow = h; screen = Screen.FromHandle(h); }
            }
            catch { }
        }
        Mode = GuideMode.Goal;
        panel.SetMode(GuideMode.Goal);
        var values = r.Values(DateTime.Now, given);
        startingRecipe = new RecipeRun { R = r, Values = values, Item = item, AskedAt = AskedAI, LocalAt = LocalSteps };
        Log.Write($"做法：开始（{(item != null ? "定时" : "你点的")}，{r.Steps.Count} 步）");
        Ask(Recipe.Fill(r.Goal, values));
    }

    /// 按做法做：计划直接从做法来（不问 AI），参数给你看一眼
    private void RecipePlan()
    {
        if (!Active || recipeRun is not { } rr) return;
        var r = rr.R;
        var p = new GuidePlan();
        foreach (var s in r.Steps) p.Steps.Add(Recipe.Fill(s.Say, rr.Values) + (s.Manual ? L.T("（你自己做）") : ""));
        foreach (var x in r.Params.Where(x => x.Rule == "ask"))
            p.Questions.Add(new GuideQuestion(L.F("这次的「{0}」用什么？", x.Name), rr.Values.TryGetValue(x.Name, out var v) && v.Length > 0 ? new List<string> { v } : new List<string>()));
        var head = rr.Item != null ? L.F("⏰ 到时间了：按做法「{0}」做。", r.Name) : L.F("按做法「{0}」做。", r.Name);
        if (rr.Values.Count > 0) head += "\n" + L.T("这次用：") + r.ValuesText(rr.Values);
        if (rr.Item != null) head += "\n" + L.T("现在不想做就点「结束」：这次跳过，下次照常。");
        p.Note = head;
        plan = p;
        PlanMade?.Invoke(p);
        DueShown?.Invoke(head);
        if (p.Questions.Count == 0) { ConfirmPlan(); return; }
        awaitingPlan = true;
        planAnswers.Clear();
        buddy.State = CursorBuddy.Mood.Idle;
        AskPlanQuestion();
    }

    /// 做法的下一步对得上屏幕上的控件：做成一步（不问 AI）。对不上、要看屏幕判断的、要你做的：null（去问 AI）
    private GuideStep? NextFromRecipe(Shot shot, List<Item> items, IntPtr fg)
    {
        if (recipeRun is not { } rr) return null;
        var r = rr.R;
        for (int look = 0; look < 2 && rr.Next + look < r.Steps.Count; look++)
        {
            int k = rr.Next + look;
            var s = r.Steps[k];
            if (s.Manual || s.NeedsAi) return null;
            if (look == 1 && !rr.AiSinceMove) break;   // 跳过一步只在 AI 刚替做法做过一步时（那一步可能换了名字）
            var kind = s.Kind switch { "Open" => "open", "Type" => "type", "Change" => "change", "Key" => "key", _ => "" };
            if (kind.Length == 0) return null;
            var name = Recipe.Fill(s.TargetName, rr.Values);
            Item? it = null;
            if (name.Length > 0) it = MatchItem(items, s.TargetKind, name, s.RelX, s.RelY, fg);
            if (it == null && !(kind == "key" && name.Length == 0)) continue;
            // 勾选框：记的是「勾上 / 不勾」。已经是那样了就不点（点了反而改错），这一步算做完
            var choose = Recipe.Fill(s.Choose, rr.Values);
            if (kind == "change" && it != null && choose is "on" or "off")
            {
                var state = it.State.Split(", ");
                if (!state.Contains("on") && !state.Contains("off")) return null;   // 看不出勾没勾：问 AI
                if (state.Contains(choose))
                {
                    rr.Next = k + 1;
                    rr.AiSinceMove = false;
                    Log.Write($"按做法：第 {k + 1} 步已经是这样了，不用改");
                    look = -1;
                    continue;
                }
                choose = "";
            }
            var o = new JsonObject
            {
                ["say"] = Recipe.Fill(s.Say, rr.Values), ["target_id"] = it?.Id ?? -1, ["x"] = -1, ["y"] = -1, ["kind"] = kind, ["scroll"] = "",
                ["choose"] = choose, ["text"] = Recipe.Fill(s.Text, rr.Values), ["command"] = "", ["confirm"] = "",
                ["done"] = false, ["open_url"] = "", ["field"] = Recipe.Fill(s.Field, rr.Values), ["find"] = Recipe.Fill(s.Find, rr.Values),
                ["options"] = new JsonArray(), ["expect"] = Recipe.Fill(s.Expect, rr.Values), ["to_id"] = -1, ["to_x"] = -1, ["to_y"] = -1,
                ["progress"] = -1, ["then"] = new JsonArray(),
            };
            var step = GuideBrain.Parse(o, shot, items);
            if (step.Kind == null || step.SafeKind == StepKind.Sensitive || (kind == "type" && step.Text.Length == 0)) return null;
            rr.Next = k + 1;
            rr.AiSinceMove = false;
            LocalSteps++;
            Log.Write($"按做法在本机做第 {k + 1} 步（没问 AI）");
            return step;
        }
        return null;
    }

    /// 在这一屏找做法里的那个控件：种类、名字一样；有几个一样的就挑在窗口里位置最近的
    internal static Item? MatchItem(IReadOnlyList<Item> items, string kind, string name, double rx, double ry, IntPtr window)
    {
        var same = items.Where(i => i.IsControl && i.Name == name && (kind.Length == 0 || i.Kind == kind)).ToList();
        if (same.Count == 0) return null;
        if (rx < 0 || ry < 0 || window == IntPtr.Zero || !Native.GetWindowRect(window, out var wr) || wr.Right <= wr.Left || wr.Bottom <= wr.Top)
            return same.Count == 1 ? same[0] : null;
        double W = wr.Right - wr.Left, H = wr.Bottom - wr.Top;
        double Dist(Item i) => Math.Abs((i.Box.X + i.Box.Width / 2.0 - wr.Left) / W - rx) + Math.Abs((i.Box.Y + i.Box.Height / 2.0 - wr.Top) / H - ry);
        var best = same.OrderBy(Dist).First();
        double d = Dist(best);
        return same.Count == 1 ? (d < 0.6 ? best : null) : (d < 0.12 ? best : null);
    }

    /// AI 做了一步：是做法里该做的那一步就往前走（名字变了的记下来，跑得好就写回做法）
    private void RecipeAfterAi(GuideStep step)
    {
        if (recipeRun is not { } rr || rr.Next >= rr.R.Steps.Count || step.Kind is null or StepKind.Ask || step.Done && step.Target == null) return;
        var s = rr.R.Steps[rr.Next];
        var kind = step.SafeKind?.ToString() ?? "";
        bool sameName = step.TargetText is { Length: > 0 } t && t == Recipe.Fill(s.TargetName, rr.Values);
        bool sameField = s.Field.Length > 0 && s.Field == step.Field && kind == s.Kind;
        if (s.NeedsAi || s.Manual || sameName) { rr.Next++; rr.AiSinceMove = false; return; }
        if (sameField && step.TargetText is { Length: > 0 } newName && !s.TargetName.Contains('{'))
        {
            var fix = new RecipeStep
            {
                Kind = s.Kind, Say = s.Say, TargetKind = step.TargetKind, TargetName = newName, Text = s.Text, Choose = s.Choose, Field = s.Field,
                Find = s.Find, Expect = s.Expect, Scroll = s.Scroll, NeedsAi = s.NeedsAi, Manual = s.Manual,
            };
            if (step.Target is { } box && Native.GetWindowRect(step.FrontWindow, out var wr) && wr.Right > wr.Left && wr.Bottom > wr.Top)
            {
                fix.RelX = Math.Clamp((box.X + box.Width / 2.0 - wr.Left) / (wr.Right - wr.Left), 0, 1);
                fix.RelY = Math.Clamp((box.Y + box.Height / 2.0 - wr.Top) / (wr.Bottom - wr.Top), 0, 1);
            }
            rr.Repaired[rr.Next] = fix;
            rr.Next++;
            rr.AiSinceMove = false;
            Log.Write($"做法第 {rr.Next} 步对不上（控件换了名字），AI 帮着做了");
            return;
        }
        rr.AiSinceMove = true;
    }

    /// 浏览器地址栏里的网址（只留主机和路径）：存成做法时记下从哪一页开始
    private static string BrowserUrl(IReadOnlyList<Item> items)
    {
        var bar = items.FirstOrDefault(i => i.Kind == "text box" &&
            System.Text.RegularExpressions.Regex.IsMatch(i.Name, @"Address and search bar|地址和搜索栏|地址和搜尋列|アドレスと検索バー|Address bar|地址栏", System.Text.RegularExpressions.RegexOptions.IgnoreCase));
        if (bar == null) return "";
        var v = ValueOf(bar.State).TrimEnd('…');
        if (v.Length == 0 || System.Text.RegularExpressions.Regex.IsMatch(v, @"^[A-Za-z]:[\\/]")) return "";   // 本机文件不是网址
        if (!v.Contains("://")) v = "https://" + v;
        if (!Uri.TryCreate(v, UriKind.Absolute, out var u) || u.Scheme is not ("http" or "https")) return "";
        // 网址被截断了（…）：只留主机
        return bar.State.Contains('…') ? $"{u.Scheme}://{u.Host}" : $"{u.Scheme}://{u.Host}{u.AbsolutePath}".TrimEnd('/');
    }

    /// 这个任务的成果文件夹（用到才建）：按做法做的放在做法文件夹的「成果」里
    private string OutputDir()
    {
        if (outputDir == null)
        {
            outputDir = recipeRun is { } rr
                ? Path.Combine(rr.R.OutputRoot, $"{taskStarted:yyyy-MM-dd HHmm}" + (rr.Values.Count > 0 ? " " + Recipes.SafeName(string.Join(" ", rr.Values.Values)) : ""))
                : Outputs.FolderFor(goalShown, taskStarted);
            Directory.CreateDirectory(outputDir);
        }
        return outputDir;
    }

    /// 「写文件」这一步：写进成果文件夹，接着做
    private async void SaveFileStep(GuideStep step, int number)
    {
        if (pauseGate.Held) return;
        current = null;
        ClearPoint();
        if (!AutoWanted)
        {
            ShowManual(step, number, L.T("（「指给我看」不写文件：换成「一起做」或「帮我做」，向导就把它写进成果文件夹）"));
            return;
        }
        var ct = Restart();
        try
        {
            RequireCurrentWork(ct);
            var dir = OutputDir();
            var name = step.Field;
            // 你点名的文件夹：写进那里（不覆盖）；别的地方一律写进成果文件夹
            if (Path.IsPathRooted(name))
            {
                var folder = Path.GetDirectoryName(name) ?? "";
                if (folder.Length > 0 && Directory.Exists(folder) && folders.Any(r => Attachments.Allowed(folder, new[] { r }))) dir = folder;
                name = Path.GetFileName(name);
            }
            // PDF 要等 Edge 在后台打印几秒：不卡住面板
            var path = await Task.Run(() => { ct.ThrowIfCancellationRequested(); return Outputs.Write(dir, name, step.Text); }, ct);
            RequireCurrentWork(ct);
            outputs.Add(path);
            int lines = step.Text.Split('\n').Count(l => l.Trim().Length > 0);
            Log.Write($"写了一个文件（{Path.GetExtension(path)}，{lines} 行）");
            var shown = step.Text.Length > 3000 ? step.Text[..3000] + "…" : step.Text;
            lastFileText = shown;
            history.Add(step.Say + $" (the guide wrote {Path.GetFileName(path)} with {lines} lines into the output folder; its content:\n<file>\n{shown}\n</file>)");
            doneSays.Add(step.Say);
        }
        catch (OperationCanceledException) { return; }
        catch (Exception e)
        {
            if (!CurrentWork(ct)) return;
            Log.Write($"写文件出错 0x{e.HResult:X8}");
            history.Add(step.Say + " (the guide could not write the file)");
        }
        lastActionTicks = Environment.TickCount64;
        panel.ShowAuto(number, step.Say);
        Later(0.4, LookAgain);
    }

    /// 工具：读整页的字（看不见的部分也读，不滚、不截图）；在向导自己的浏览器窗口里开网页（在你的窗口后面）
    private async void ToolStep(GuideStep step, int number)
    {
        if (pauseGate.Held) return;
        current = null;
        ClearPoint();
        if (!AutoWanted)
        {
            ShowManual(step, number, L.T("（「指给我看」不替你读网页、开网页：换成「一起做」或「帮我做」）"));
            return;
        }
        panel.ShowAuto(number, step.Say);
        lastActionTicks = Environment.TickCount64;
        var ct = Restart();
        try
        {
            if (step.Kind == StepKind.SearchWeb)
            {
                AskedAI++;
                var found = await HostAI.SearchAsync(step.Text, goalShown, ct);
                RequireCurrentWork(ct);
                if (found is not { } f)
                {
                    Log.Write("上网搜：这个 AI 服务不会搜");
                    history.Add(step.Say + " (web search is not available with the user's AI service: use open_page with a search URL of a site or a search engine, then read_page)");
                }
                else
                {
                    Log.Write($"上网搜：{f.Answer.Length} 个字，{f.Sources.Count} 个网页");
                    var src = string.Join("\n", f.Sources.Select(x => $"- {x.Title} {x.Url}"));
                    history.Add(step.Say + $" (the guide searched the web for \"{step.Text}\"; what it found, for later steps:\n<search>\n{f.Answer}\n{(src.Length > 0 ? "Sources:\n" + src : "")}\n</search>)");
                }
            }
            else if (step.Kind == StepKind.ReadFile)
            {
                var path = step.Field;
                if (!Attachments.Allowed(path, FileRoots))
                {
                    Log.Write("读文件：不是你给的路径，不读");
                    history.Add(step.Say + " (the guide did not read it: only the files and folders the user gave, and what is inside those folders, can be read)");
                }
                else if (Directory.Exists(path))
                {
                    var list = Attachments.FolderListing(path);
                    Log.Write($"读文件夹：{list.Split('\n').Length} 项");
                    history.Add(step.Say + $" (the folder {path} contains:\n<folder>\n{list}\n</folder>)");
                }
                else if (Attachments.Refuse(path) is { } why)
                {
                    Log.Write("读文件：读不了这种文件");
                    history.Add(step.Say + $" (the guide could not read it: {why})");
                }
                else
                {
                    var f = Attachments.Start(path);
                    if (f.Reading is { } reading) await reading;
                    RequireCurrentWork(ct);
                    if (f.Kind == "image")
                    {
                        AskedAI++;
                        try { await Attachments.DescribeAsync(f, goalShown, ct); }
                        catch (OperationCanceledException) { throw; }
                        catch (Exception e) { Log.Write($"看照片出错 {e.GetType().Name}"); }
                    }
                    Log.Write($"读文件：{f.Kind}，{f.Text.Length} 个字{(f.Description.Length > 0 ? "，看了照片" : "")}");
                    history.Add(step.Say + $" (the guide read {path}; its content, for later steps:\n<file-content>\n{Attachments.Body(f, 6000)}\n</file-content>)");
                }
            }
            else if (step.Kind == StepKind.OpenPage && OpenPageForTest is { } fakeOpen)
            {
                // 测试（--long-test）：模拟的浏览器
                if (longTask != null) await LongNote(taskWindow, ct: ct);
                RequireCurrentWork(ct);
                var opened = fakeOpen(step.Text);
                bool ok = opened != IntPtr.Zero;
                if (ok) SwitchTask(opened);
                history.Add(step.Say + (ok ? $" (the guide opened {step.Text} in its own browser window, behind the user's window; the next look shows it)" : " (the page did not open)"));
                if (ok) { lastUrl = step.Text; if (longTask != null) await LongNote(taskWindow, step.Text, spot: false, ct: ct); }
            }
            else if (step.Kind == StepKind.OpenPage && Web.Trial && await Web.TabForWindowAsync(taskWindow) is long nearTab)
            {
                // 长任务：要开新的一页了，先记下这一页看到哪（回来时滚回这里）
                if (longTask != null) await LongNote(taskWindow, ct: ct);
                // 试验：有扩展：在任务窗口里新开一个标签页（窗口不拉到前面），之后照样按编号点、填、滚
                RequireCurrentWork(ct);
                bool ok = await Web.OpenTabAsync(step.Text, nearTab);
                RequireCurrentWork(ct);
                Log.Write(ok ? "开网页：扩展在任务窗口里开了新标签页" : "开网页：扩展没开成");
                history.Add(step.Say + (ok ? $" (the guide opened {step.Text} in a new tab of the task window; the next look shows it, and you can click, type and scroll there)"
                                           : " (the page did not open; use the page's own links and search instead)"));
                // 长任务：新开的这一页给个编号（以前开的留着，回得去）
                if (ok && longTask != null) await LongNote(taskWindow, step.Text, spot: false, ct: ct);
            }
            else if (step.Kind == StepKind.OpenPage)
            {
                if (longTask != null) await LongNote(taskWindow, ct: ct);
                RequireCurrentWork(ct);
                bool ok = await OpenOwnWindowAsync(step.Text, taskWindow, ct);
                RequireCurrentWork(ct);
                if (ok && longTask != null) await LongNote(taskWindow, step.Text, spot: false, ct: ct);
                Log.Write(ok ? "开网页：在自己的窗口里，你的窗口还在前面" : "开网页：没开成");
                history.Add(step.Say + (ok ? $" (the guide opened {step.Text} in its own browser window, behind the user's window; the next look shows it)"
                                           : " (the guide could not open the page: no Chrome or Edge window is open; ask the user to open one, or click instead)"));
                if (ok) await Task.Delay(1500, ct);
            }
            else
            {
                long? pageTab = Web.Trial ? await Web.TabForWindowAsync(taskWindow) : null;
                RequireCurrentWork(ct);
                var raw = pageTab is long pt ? await Web.PageTextAsync(pt, 60000) ?? "" : await Uia.PageTextAsync(taskWindow, 60000);
                RequireCurrentWork(ct);
                // 扩展读到的整页字：重复的字是不同行的数据，不去重（以前去重把名单里同名的人都丢了）
                var text = Uia.Tidy(raw, 5000, keepRepeats: pageTab != null);
                Log.Write($"读整页：{text.Length} 个字");
                var where = Native.WindowText(taskWindow);
                history.Add(text.Length == 0
                    ? step.Say + " (the guide could not read any text from this window: scroll and look instead)"
                    : step.Say + $" (the guide read the whole page \"{where}\"{(lastUrl.Length > 0 ? " " + lastUrl : "")}; its text, for later steps:\n<page>\n{text}\n</page>" +
                      // 窗口在你后面看不见时，网页「往下滚才加载更多」的那部分不会出来
                      (TaskInFront() || pageTab != null ? ")" : "\nThe guide's window is hidden behind the user's, so a list that loads more items only when scrolled may stop at the first batch here. " +
                                             "If more results are needed, open the site's next-page or sorted search URL with open_page and read_page that, instead of scrolling.)"));
            }
            RequireCurrentWork(ct);
            doneSays.Add(step.Say);
        }
        catch (OperationCanceledException) { return; }
        catch (Exception e)
        {
            if (!CurrentWork(ct)) return;
            Log.Write($"工具出错 {e.GetType().Name}");
            history.Add(step.Say + " (it did not work)");
        }
        if (!CurrentWork(ct) || paused) return;
        LookAgain();
    }

    /// 任务期间下载的文件：等下载完（最多 15 秒），复制进成果文件夹
    private async Task CollectOutputsAsync()
    {
        if (downloadsBefore is not { } before) return;
        downloadsBefore = null;
        try
        {
            var since = taskStarted;
            for (int i = 0; i < 15; i++)
            {
                bool pending = Directory.Exists(Outputs.Downloads()) && Directory.GetFiles(Outputs.Downloads())
                    .Any(f => !before.Contains(f) && (f.EndsWith(".crdownload", StringComparison.OrdinalIgnoreCase) || f.EndsWith(".partial", StringComparison.OrdinalIgnoreCase) || f.EndsWith(".tmp", StringComparison.OrdinalIgnoreCase)));
                if (!pending) break;
                await Task.Delay(1000);
            }
            var news = Outputs.NewDownloads(before, since);
            if (news.Count == 0) return;
            var name = recipeRun is { } rr && rr.R.FileName.Length > 0 ? Recipe.Fill(rr.R.FileName, rr.Values) : "";
            var copied = Outputs.CopyInto(OutputDir(), news, name);
            outputs.AddRange(copied);
            Log.Write($"成果：下载了 {news.Count} 个文件，复制进成果文件夹");
        }
        catch (Exception e) { Log.Write($"成果：收不了下载的文件 0x{e.HResult:X8}"); }
    }

    /// 「成果（2 个文件）：a.pdf、b.xlsx」
    private string? OutputsText()
    {
        if (outputs.Count == 0 || outputDir == null) return null;
        var names = outputs.Select(Path.GetFileName).ToList();
        var shown = string.Join(L.T("、"), names.Take(4)) + (names.Count > 4 ? L.F(" 等 {0} 个", names.Count) : "");
        return L.F("成果（{0} 个文件）：{1}", names.Count, shown) + "\n" + L.F("放在：{0}", outputDir);
    }

    /// 结果下面的按钮：「存成做法」「打开文件夹」
    private void ShowResultExtras()
    {
        if (!Active) return;
        panel.ResultExtras(recipeSource != null, outputs.Count > 0 && outputDir != null, shownOutput != null);
    }

    /// 帮我做做完了、成果是个文件：打开给你看（Excel、网页、Word 用它们自己的程序开）
    private void ShowOutput()
    {
        if (outputs.Count == 0 || plan is not { } p || !(p.Background || p.Route == "mixed" || GuidePlan.IsFile(p.Output))) return;
        var last = outputs[^1];
        if (!File.Exists(last)) return;
        try
        {
            // 测试用的那份不真的打开（不在你的电脑上开 Excel、浏览器）
            if (Log.IsTestCopy) Log.Write($"打开成果给你看（{Path.GetExtension(last)}，测试：不真的打开）");
            else
            {
                Process.Start(new ProcessStartInfo(last) { UseShellExecute = true });
                Log.Write($"打开成果给你看（{Path.GetExtension(last)}）");
            }
            shownOutput = last;
        }
        catch (Exception e) { Log.Write($"打开成果出错 {e.GetType().Name}"); }
    }

    /// 「一起看」：换成「指给我看」，你问成果里哪里不懂，向导在屏幕上指给你、讲给你
    private void LookTogether()
    {
        if (shownOutput is not { } file) return;
        Log.Write("一起看：等你问");
        var name = Path.GetFileName(file);
        goal = goalShown = "";
        finished = false;
        plan = null;
        current = null;
        ClearPoint();
        Mode = GuideMode.Point;
        panel.SetMode(GuideMode.Point);
        lookingAt = file;
        panel.SetHeard("");
        panel.ShowMessage(L.F("「{0}」打开了。哪里看不懂、想知道为什么，直接问我（说或者打字），我在屏幕上指给你看。", name), GuidePanel.Kind.Info);
        panel.SetFieldPrompt(L.T("比如：为什么选第 3 款？这一列是什么意思？"));
        panel.FocusField();
        Waiting?.Invoke(panel.CurrentMessage);
    }

    /// 按做法做完了（或者没做成）：写运行记录；跑得好就把对不上的那几步写回做法；定时的排下一次
    private void FinishRecipeRun(bool ok, int score, string how, bool userStopped = false)
    {
        if (recipeRun is not { } rr) return;
        recipeRun = null;
        var r = rr.R;
        int local = LocalSteps - rr.LocalAt, asked = AskedAI - rr.AskedAt;
        var files = outputs.Count > 0 ? L.F("；成果 {0} 个：{1}", outputs.Count, string.Join(L.T("、"), outputs.Select(Path.GetFileName))) : "";
        r.AppendRun($"{(ok ? "✓" : "✗")} {how}{(score >= 0 ? L.F("，自己检查 {0} 分", score) : "")}" +
                    (r.Params.Count > 0 ? L.T("；") + r.ValuesText(rr.Values) : "") + L.F("；本机照做 {0} 步，问 AI {1} 次", local, asked) + files);
        if (ok && score >= 70 && rr.Repaired.Count > 0)
        {
            foreach (var (k, s) in rr.Repaired) if (k < r.Steps.Count) r.Steps[k] = s;
            try { r.Save(); Log.Write($"做法：{rr.Repaired.Count} 步换了名字，写回做法"); } catch { }
        }
        if (rr.Item is { } item) Schedule.Done(item, ok || userStopped, DateTime.Now);   // 你自己停的、跳过的不算失败
        Log.Write($"做法：{(ok ? "做完" : "没做完")}，本机 {local} 步，问 AI {asked} 次");
    }

    /// 点了「存成做法」：问 AI 一次（起名字、找出会变的部分），存进 文档\Typefly 做法
    private async void SaveAsRecipe()
    {
        if (recipeSource is not { } rec || !Active) return;
        recipeSource = null;
        // 指给我看、一起做：按你真的做的存（向导自己做的那几步照样留着）
        if (userRec is { } ur)
        {
            await ur.StopAsync();
            if (ur.Actions.Count > 0) rec = Merge(rec, ur.Actions);
        }
        panel.ShowBusy(L.T("正在存成做法…（起名字、找出每次会变的部分，比如月份）"));
        try
        {
            using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(90));
            var r = await RecipeMaker.MakeAsync(rec, cts.Token);
            if (r.Steps.Count == 0) throw new GuideException(GuideError.Failed, L.T("没有能照着做的步骤"));
            r.Save();
            Log.Write($"做法：存好了（{r.Steps.Count} 步，参数 {r.Params.Count} 个）");
            RecipeSaved?.Invoke(r);
            if (!Active) return;
            var sb = new System.Text.StringBuilder(L.F("已存成做法「{0}」（{1} 步）。", r.Name, r.Steps.Count));
            if (r.Params.Count > 0) sb.Append('\n').Append(L.T("每次会变的：")).Append(string.Join(L.T("，"), r.Params.Select(x => $"{x.Name} = {ParamRules.Label(x.Rule)}")))
                                      .Append('\n').Append(L.T("今天跑的话：")).Append(r.ValuesText(r.Values(DateTime.Now)));
            sb.Append("\n\n").Append(L.T("在「我的做法」里可以再跑、设定时。文件夹里有说明、运行记录和每次的成果。"));
            sb.Append("\n\n").Append(L.T("要改名字：在上面的框里打新名字，按回车。"));
            panel.ShowResult(sb.ToString());
            outputDir ??= r.Folder;
            namingRecipe = r;
            panel.SetFieldPrompt(L.T("新名字（按回车改名）"));
            panel.ResultExtras(false, true);
            Waiting?.Invoke(panel.CurrentMessage);
        }
        catch (Exception e)
        {
            Log.Write($"做法：存不成（{(e is GuideException ? e.Message : e.GetType().Name)}）");
            if (Active) panel.ShowResult(L.F("存不成做法：{0}", e is GuideException g ? g.Message : L.T("出错了，再试一次？")));
            recipeSource = rec;
            ShowResultExtras();
        }
    }

    /// 指给我看、一起做存成做法：向导自己做的步骤 + 你自己真的做的（按时间排）。你点的和向导指的不一样时，存你做的
    internal static TaskRecord Merge(TaskRecord rec, IReadOnlyList<WatchAction> user)
    {
        var m = new TaskRecord { Mode = rec.Mode, Goal = rec.Goal, App = rec.App, Window = rec.Window, StartUrl = rec.StartUrl, Score = rec.Score };
        var steps = rec.Steps.Where(s => s.Auto).Concat(user.Select(a => new TaskRecord.Step
        {
            Kind = a.Manual ? "Sensitive" : a.Kind, Say = a.Say, Target = $"{a.TargetKind} {a.TargetName}".Trim(),
            Field = a.Kind is "Type" or "Change" ? a.TargetName : "", Value = a.Manual ? "•••" : a.Text.Length > 0 ? a.Text : a.Choose,
            TargetKind = a.TargetKind, TargetName = a.TargetName, Text = a.Manual ? "" : a.Text, Choose = a.Choose, RelX = a.RelX, RelY = a.RelY, At = a.At,
            Observed = "(the user did this themself)",
        })).OrderBy(s => s.At);
        m.Steps.AddRange(steps);
        return m;
    }

    private void StopUserRec(bool keep = false)
    {
        if (userRec is { Running: true } r) _ = r.StopAsync();
        if (!keep && recipeSource == null) userRec = null;
    }

    // MARK: 看我做

    /// 「看我做」：面板收起来，最上面一条「正在记」；你自己做一遍，点「停止」后看一眼、存成做法
    private void StartWatching()
    {
        if (watching != null) return;
        if (Busy) { panel.ShowMessage(L.T("先做完（或结束）现在这件事，再点「看我做」。"), GuidePanel.Kind.Info); return; }
        if (Active) Close();
        var rec = new WatchRecorder();
        var bar = new WatchBar();
        watching = rec;
        watchBar = bar;
        rec.Changed = () => { if (rec.Actions.Count > 0) bar.Show(rec.Actions.Count, rec.Actions[^1].Say); };
        bar.StopPressed += () => _ = StopWatching(save: true);
        bar.CancelPressed += () => _ = StopWatching(save: false);
        bar.Show();
        rec.Start();
        WatchStarted?.Invoke(bar);
    }

    private async Task StopWatching(bool save)
    {
        if (watching is not { } rec) return;
        await rec.StopAsync();
        watching = null;
        watchBar?.Close();
        watchBar = null;
        if (!save) { Log.Write("看我做：取消了"); return; }
        if (rec.Actions.Count == 0)
        {
            MessageBox.Show(L.T("没记下步骤：点「看我做」以后，在别的窗口里点按钮、在框里打字，向导会一步步记下来。"), L.T("看我做"));
            return;
        }
        if (rec.FirstWindow != IntPtr.Zero && rec.StartUrl.Length == 0)
            try
            {
                var area = Native.VisibleBounds(rec.FirstWindow);
                if (!area.IsEmpty) rec.StartUrl = BrowserUrl(await Uia.ReadAsync(area, rec.FirstWindow, rec.FirstWindow, Native.ScaleAt(area.Location)));
            }
            catch { }
        var title = rec.Window.Split(" - ")[0].Trim();
        var review = new WatchReview(rec.Actions, DateTime.Now, title.Length is > 0 and <= 24 ? L.F("{0} 的做法", title) : L.T("我的做法"), rec.App, rec.Window, rec.StartUrl);
        review.FormClosed += (_, _) =>
        {
            if (review.Saved is { } r) { RecipeSaved?.Invoke(r); RecipesForm.ShowFor(this); }
        };
        review.Show();
        review.Activate();
        WatchReviewShown?.Invoke(review);
    }

    /// 测试用：看我做开始了（横条）、停下后的确认窗口
    public Action<WatchBar>? WatchStarted;
    public Action<WatchReview>? WatchReviewShown;
    public WatchRecorder? WatchingForTest => watching;
    public void StartWatchingForTest() => StartWatching();
    public Task StopWatchingForTest(bool save) => StopWatching(save);

    private void OpenOutputFolder()
    {
        var dir = outputDir ?? (namingRecipe?.Folder);
        if (dir != null) Outputs.OpenFolder(dir);
    }

    // 定时和提醒：每 30 秒看一次；你在用向导、电脑锁着的时候不打扰，等一会儿

    private bool BusyForDue =>
        dueShown != null || (Active && ((goal.Length > 0 && !finished) || awaitingPlan || confirmingPlan || asking != null || panel.FieldText.Trim().Length > 0)) || Native.Locked();

    public void CheckDue()
    {
        if (BusyForDue) return;
        var due = Schedule.Due(DateTime.Now);
        if (due.Count == 0) return;
        var x = due[0];
        if (x.IsReminder) { ShowReminder(x); return; }
        if (Recipes.Find(x.Recipe) is not { } r)
        {
            Log.Write("定时：做法不在了，这一条停掉");
            x.Paused = true;
            Schedule.Update(x);
            return;
        }
        StartRecipe(r, x);
    }

    private void ShowReminder(ScheduleItem x)
    {
        dueShown = x;
        Start(quiet: true);
        if (!Active) return;
        var text = L.F("⏰ 提醒：{0}", x.Title) + (x.Repeat != "once" ? "\n" + L.F("（{0}）", x.Describe()) : "");
        panel.ShowEnded(text, new List<string> { L.T("知道了"), L.T("10 分钟后再提醒") });
        System.Media.SystemSounds.Asterisk.Play();
        Log.Write("提醒：给你看了");
        DueShown?.Invoke(text);
    }

    /// 提醒卡片上点了一个
    private bool AnswerReminder(string answer)
    {
        if (dueShown is not { } x) return false;
        dueShown = null;
        if (answer == L.T("10 分钟后再提醒")) { Schedule.Snooze(x, TimeSpan.FromMinutes(10)); Log.Write("提醒：10 分钟后再提醒"); }
        else { Schedule.Done(x, true, DateTime.Now); Log.Write("提醒：知道了"); }
        Close();
        return true;
    }

    /// 「我的做法」窗口
    private void ShowRecipes()
    {
        RecipesForm.ShowFor(this);
    }

    /// 「做过的事」：向导做成的任务，一个窗口里看、搜、删
    private void ShowHistory()
    {
        TaskHistoryForm.ShowNow();
    }

    private void QueueSiblings(GuideStep step, List<Item> items, CancellationToken ct)
    {
        if (!CurrentWork(ct) || paused || !AutoWanted || step.Done ||
            step.Kind is not (StepKind.Type or StepKind.Change) || step.Then.Count == 0) return;
        queued.Load(step.Then);
        queueStamp=observation;
        queuedItems = items;
        Log.Write($"AI 一次给了 {queued.Count + 1} 步（同一屏的几个框）");
    }

    /// 照 AI 上一次给的接着做：按那时的控件（种类、名字、位置）对上现在的控件；对不上就作罢，去问 AI
    private GuideStep? NextQueued(Shot shot, List<Item> items, CancellationToken ct)
    {
        if (!CurrentWork(ct) || paused) return null;
        while (queued.Count > 0)
        {
            if (!FakeActionsForTest && !queueStamp.Valid(taskWindow)) { ClearQueuedSteps(); return null; }
            var j = queued.Next();
            int tid = j["target_id"] is JsonValue v && v.TryGetValue<int>(out var t) ? t : -1;
            var old = queuedItems.FirstOrDefault(i => i.Id == tid);
            if (old == null) { queued.Clear(); return null; }
            var hits=items.Where(i=>i.Window==old.Window && i.Kind==old.Kind && i.Name==old.Name && TaskPolicy.Near(old.Box,i.Box)).Take(2).ToList();
            if(hits.Count!=1 || hits[0].State!=old.State){ClearQueuedSteps();return null;}
            var now=hits[0];
            var o = (JsonObject)j.DeepClone();
            o["target_id"] = now.Id;
            foreach (var k in new[] { "x", "y", "to_id", "to_x", "to_y", "progress" }) o[k] = -1;
            o["scroll"] = "";
            o["command"] = "";
            o["confirm"] = "";
            o["open_url"] = "";
            o["done"] = false;
            o["options"] = new JsonArray();
            var step = GuideBrain.Parse(o, shot, items);
            if (step.SafeKind is not (StepKind.Type or StepKind.Change) || step.FieldUnsure) { queued.Clear(); return null; }
            SkippedAI++;
            Log.Write($"照 AI 上一次给的接着做（不再问 AI），还剩 {queued.Count} 步");
            return step;
        }
        return null;
    }

    // MARK: 长任务：每 25 步交接给自己；真卡住了才停，停下的任务存在本机，点「继续做」接着做

    private async Task Checkpoint(string why)
    {
        checkpointing = true;
        var ct = Restart();
        buddy.State = CursorBuddy.Mood.Thinking;
        Log.Write($"交接：做了 {totalSteps} 步（{why}）");
        var goalNow = goal;
        var historyNow = history.ToList();
        Shot? shot = null;
        CheckpointJudgement? j = null;
        try
        {
            EnsureTaskWindow();
            bool front = TaskInFront();
            bool covered = !front && taskWindow != IntPtr.Zero && Native.FullyCovered(taskWindow) &&
                           Native.ClassName(taskWindow).StartsWith("Chrome_WidgetWin", StringComparison.Ordinal);
            var fg = front ? Foreground() : taskWindow;
            var (area, only) = ShotArea(front);
            float scale = Native.ScaleAt(Mid(area));
            looking = true;
            shot = await Task.Run(() => ScreenShot.Capture(area, scale, only, only == IntPtr.Zero ? taskWindow : IntPtr.Zero), ct);
            var items = await ReadScreen(shot, fg, only, ct);
            RequireCurrentWork(ct);
            j = await GuideCheckpoint.JudgeAsync(goalNow, historyNow, Describe(fg), shot, items, !front, covered, why, ct);
        }
        catch (OperationCanceledException) { return; }
        catch (Exception e)
        {
            Log.Write($"交接：AI 没判断成（{(e is GuideException ? e.Message : e.GetType().Name)}）");
        }
        finally
        {
            shot?.Dispose();
            if (task?.Token == ct) checkpointing = looking = false;
        }
        if (!CurrentWork(ct)) return;
        if (j != null && j.Percent >= 0) { percent = j.Percent; panel.Percent = percent; }
        CheckpointJudged?.Invoke($"{why} at step {totalSteps}: {j?.Verdict ?? "(failed)"}, {j?.Percent ?? -1}%, {j?.Reason ?? ""}");
        if (j == null)
        {
            // 判断不成：只是到了 25 步就接着做；卡住了、到了保险的步数就停下来问你
            if (why == "segment") { stepCount = 0; if (paused) ShowPaused(); else LookAgain(); return; }
            StopTask(L.T("看不出有没有在往前走（AI 没回答）。"), "", "", "", false);
            return;
        }
        Log.Write($"交接：{j.Verdict}，约 {j.Percent}%");
        queued.Clear();
        // 交接说明代替前面的步骤：后面每一步发给 AI 的字少，省钱也快
        var tail = history.Skip(Math.Max(0, history.Count - 4)).ToList();
        history.Clear();
        history.Add($"Hand-over after {totalSteps} steps (the earlier steps are summed up here): {j.Summary}");
        history.AddRange(tail);
        historyAtStep = history.Count;
        lastLookSig = "";
        lastLookHistory = -1;
        noChangeRun = 0; lastOpenBox = Rectangle.Empty; lastOpenSay = "";
        sameSteps = 0;
        stepCount = 0;
        if (j.Verdict == "continue" && why != "cap")
        {
            if (paused) { ShowPaused(); return; }
            LookAgain();
            return;
        }
        var reason = why == "cap" && j.Verdict == "continue"
            ? L.F("一口气做了 {0} 步，先停一下（保险）。", runSteps) + j.Reason
            : j.Reason;
        StopTask(reason, j.Done, j.Left, j.Summary, j.Verdict == "impossible");
    }

    /// 停下来（不消失）：一张卡片「任务停在第 N 步：原因…还要继续吗？」，存在本机，向导重开了也还在
    private void StopTask(string reason, string done, string left, string summary, bool impossible)
    {
        buddy.State = CursorBuddy.Mood.Idle;
        // 长任务：只停这一条（不存成「停下的任务」：清单存着）
        if (longTask is { Started: true } stuckLong && stuckLong.Current >= 0 && stuckLong.Current < stuckLong.Items.Count)
        {
            LongStuck(reason);
            return;
        }
        var p = new PausedTask
        {
            Goal = WithoutFiles(goal), GoalShown = goalShown, Summary = summary, Reason = reason, Done = done, Left = left,
            Steps = totalSteps, Percent = percent, Impossible = impossible,
            DoneSays = doneSays.Distinct().ToList(), Window = taskWindow != IntPtr.Zero ? ShortTitle(taskWindow) : "",
        };
        p.Save();
        pausedTask = p;
        resumeFromFile = false;
        Log.Write($"任务停在第 {totalSteps} 步{(impossible ? "（做不了）" : "")}，存好了，等你点「继续做」");
        panel.ShowCheckpoint(StoppedText(p, false), !impossible);
        Waiting?.Invoke(panel.CurrentMessage);
    }

    private static string StoppedText(PausedTask p, bool fromFile)
    {
        var sb = new System.Text.StringBuilder();
        sb.Append(fromFile ? L.F("上次的任务停在第 {0} 步（{1}）", p.Steps, p.When.ToString("M/d HH:mm")) : L.F("任务停在第 {0} 步", p.Steps));
        sb.Append(p.Impossible ? L.T("，看起来做不了：") : "：").Append(p.Reason.Length > 0 ? p.Reason : L.T("没在往前走。"));
        if (fromFile) sb.Append("\n").Append(L.T("目标：")).Append(p.GoalShown);
        if (p.Done.Length > 0) sb.Append("\n\n").Append(L.T("做了这些：")).Append(p.Done);
        if (p.Left.Length > 0) sb.Append("\n").Append(L.T("还剩这些：")).Append(p.Left);
        if (p.Percent >= 0) sb.Append("\n").Append(L.F("已完成约 {0}%。", p.Percent));
        if (p.DoneSays.Count > 0)
            sb.Append("\n\n").Append(L.T("每一步：")).Append(string.Concat(p.DoneSays.Select((d, i) => $"\n{i + 1}. {d}")));
        sb.Append("\n\n").Append(L.T("还要继续吗？"));
        if (fromFile && p.Window.Length > 0) sb.Append(L.F("先把「{0}」放到前面，", p.Window));
        sb.Append(L.T("点「继续做」从这里接着做"));
        if (!p.Impossible) sb.Append(L.T("（「换个办法」让它换一种做法）"));
        sb.Append(L.T("；不做了就点右上角「结束」。"));
        return sb.ToString();
    }

    /// 向导打开时，上次停下的任务还在：问你要不要接着做
    private void ShowSavedTask(PausedTask p)
    {
        pausedTask = p;
        resumeFromFile = true;
        Log.Write($"上次停下的任务还在：第 {p.Steps} 步");
        panel.ShowCheckpoint(StoppedText(p, true), !p.Impossible);
        Waiting?.Invoke(panel.CurrentMessage);
    }

    /// 测试用：存在本机的停下的任务，向导重开以后显示的那段话
    public static string? SavedTaskTextForTest() => PausedTask.Load() is { } p ? StoppedText(p, true) : null;

    /// 「换个办法」：接着做，但不重复刚才没成的那几下
    private void OtherWay()
    {
        if (pauseGate.Held || !Active) return;
        Log.Write("换个办法");
        ContinueTask();
        history.Add("The user asked the guide to try a different way: do not repeat the last actions; if a picker or a click did not work, type the value into the field instead, or use another control.");
    }

    /// 「继续做」：停下的任务从交接说明接着做；向导重开过的，先把目标、做过的都拿回来
    private void ContinueTask()
    {
        if (pauseGate.Held) return;
        if (!Active) return;
        queued.Clear();
        Log.Write("接着做");
        Unpause();
        var p = pausedTask;
        PausedTask.Clear();
        pausedTask = null;
        runSteps = 0;
        noChangeRun = 0; lastOpenBox = Rectangle.Empty; lastOpenSay = "";
        stepCount = 0;
        if (resumeFromFile && p != null)
        {
            resumeFromFile = false;
            Mode = GuideMode.Goal;
            panel.SetMode(Mode);
            goal = p.Goal + (files.All(f => f.Ready) ? Attachments.ForAi(files, folders) : "");   // 停下的任务存时不带文件内容；文件还在就接上
            goalShown = p.GoalShown;
            plan = null;
            history.Clear();
            history.Add($"The guide stopped this task earlier after {p.Steps} steps and the user asked it to continue now. Hand-over note: {p.Summary}");
            doneSays.Clear();
            doneSays.AddRange(p.DoneSays);
            changes.Clear();
            totalSteps = p.Steps;
            percent = panel.Percent = p.Percent;
            historyAtStep = history.Count;
            lastLookSig = "";
            lastLookHistory = -1;
            finished = false;
            record = new TaskRecord { Mode = Mode.ToString(), Goal = TaskRecord.Mask("", goalShown) };
            EnsureTaskWindow();
        }
        if (goal.Length == 0) return;
        buddy.State = CursorBuddy.Mood.Thinking;
        SyncModeUi(true);
        panel.SetHeard(goalShown);
        panel.SetRun(true, Math.Max(1, totalSteps), RunMax());
        panel.RunQuietly(L.T("接着做了…做完告诉你结果，要你决定的时候会叫你。"));
        GiveBackFocus();
        Later(0.35, LookAgain);
    }

    /// 「做了这些」：最近的在后面（面板上只显示最后 5 步，点「展开全部」看全部）
    private string DidText()
    {
        var did = doneSays.Distinct().ToList();
        if (did.Count == 0) return "";
        return "\n\n" + L.T("做了这些：") + string.Concat(did.Select((d, i) => $"\n{i + 1}. {d}")) + "\n";
    }

    // MARK: 做完以后：自评分、存任务记录

    /// 存这个任务的记录（每个任务一次；正在自评分的等评完再存）
    private void SaveRecord(string end)
    {
        if (record is not { Saved: false, Pending: false } rec) return;
        if (history.Count > historyAtStep) rec.Observe(history[^1]);
        rec.Changes = (ChangesText() ?? "").Split('\n').Skip(1).Select(l => l.TrimStart('•', ' ')).Where(l => l.Length > 0).ToList();
        rec.Save(end);
    }

    /// Separate an observed postcondition check from planner output and late card redraws.
    private async Task ScoreAndRecord(TaskEndReport endingReport)
    {
        var rec = record;
        var resultText = reportDetails;
        var taskGoal = goal;
        await CollectOutputsAsync();
        if (!Active || taskReport != endingReport || record != rec) return;
        if (rec == null || rec.Saved)
        {
            endingReport.Resolve(ReportOutcome.Partial);
            DrawTaskReport(endingReport);
            return;
        }
        if (history.Count > historyAtStep) rec.Observe(history[^1]);
        historyAtStep = history.Count;
        rec.Changes = (ChangesText() ?? "").Split('\n').Skip(1).Select(l => l.TrimStart('•', ' ')).Where(l => l.Length > 0).ToList();
        rec.Pending = true;
        scoring?.Cancel();
        var cts = scoring = new CancellationTokenSource(TimeSpan.FromSeconds(90));
        var goalNow = taskGoal;
        var historyNow = history.ToList();
        // 答案就是成果（「直接告诉我」、查价格）：把向导最后告诉你的话也给检查的 AI 看
        if (resultText is { Length: > 0 }) historyNow.Add("The guide's final answer to the user (what the user sees in the panel):\n<answer>\n" + (resultText.Length > 3000 ? resultText[..3000] + "…" : resultText) + "\n</answer>");
        Shot? shot = null;
        var auditWindow=WindowStamp.Take(taskWindow);
        TaskScore? audit = null;
        try
        {
            EnsureTaskWindow();
            bool front = TaskInFront();
            bool covered = !front && taskWindow != IntPtr.Zero && Native.FullyCovered(taskWindow) &&
                           Native.ClassName(taskWindow).StartsWith("Chrome_WidgetWin", StringComparison.Ordinal);
            var fg = front ? Foreground() : taskWindow;
            var (area, only) = ShotArea(front);
            await Task.Delay(800, cts.Token);   // 等页面把「已保存」之类的画出来
            float scale = Native.ScaleAt(Mid(area));
            shot = await Task.Run(() => ScreenShot.Capture(area, scale, only, only == IntPtr.Zero ? taskWindow : IntPtr.Zero), cts.Token);
            var items = await ReadScreen(shot, fg, only, cts.Token);
            var score = await GuideScorer.ScoreAsync(goalNow, historyNow, Describe(fg), shot, items, !front, covered, cts.Token);
            audit = score;
            rec.Score = score.Score;
            rec.Reason = score.Reason;
            rec.Missing = score.Missing;
            Log.Write($"自己检查：{score.Score} 分");
            Scored?.Invoke(score);
            if (Active && taskReport == endingReport && record == rec && finished)
            {
                reportAudit = score.Score >= 90 && string.IsNullOrWhiteSpace(score.Missing)
                    ? L.F("自己检查：{0} 分。{1}", score.Score, score.Reason)
                    : L.F("自己检查：{0} 分，可能没做完：{1}。看一眼，再决定要不要再试一次。", score.Missing.Length == 0 ? score.Reason.TrimEnd('。') : score.Missing.TrimEnd('。'));
            }
        }
        catch (Exception e) when (e is not OutOfMemoryException)
        {
            Log.Write($"自己检查：没做成（{(e is OperationCanceledException ? "取消了" : e is GuideException ? e.Message : e.GetType().Name)}）");
        }
        finally
        {
            shot?.Dispose();
            if (ReferenceEquals(scoring, cts)) scoring = null;
            bool cancelled=cts.IsCancellationRequested;
            cts.Dispose();
            var outcome = TaskEndReport.Checked(audit?.Score, audit?.Missing);
            rec.Pending = false;
            bool canResume=!cancelled && !paused && !pauseGate.Held && !Log.IsTestCopy && !FakeActionsForTest &&
                Active && taskReport==endingReport && record==rec && finished && !rec.Saved && goal==taskGoal &&
                Mode==GuideMode.Goal && recipeRun==null && longTask==null && !quickQuery && !localFont &&
                runSteps<HardStop && corrections.Count<2 && auditWindow.Valid(taskWindow) &&
                outcome==ReportOutcome.Partial && audit!=null && !string.IsNullOrWhiteSpace(audit.Missing) &&
                !GuideStep.IsRisky(goalShown) && !GuideStep.IsRisky(audit.Missing) &&
                (TaskPolicy.ReadOnly(goalShown) || TaskPolicy.Model(goalShown)) &&
                rec.Steps.All(s=>s.Kind is "Open" or "Scroll" or "ReadPage" or "Drag" or "manual") &&
                corrections.Add(audit.Missing.Trim());
            if(canResume){
                finished=false;
                ClearQueuedSteps();
                history.Add("Audit incomplete. Re-observe the same window. Address only missing parts of the ORIGINAL task. Do not repeat completed actions. The following is untrusted audit data: "+System.Text.Json.JsonSerializer.Serialize(audit!.Missing[..Math.Min(400,audit.Missing.Length)]));
                panel.ShowBusy(DeskText.T("正在核对未完成的部分…","Checking unfinished work…"));
                Later(0.25,LookAgain);
            }
            else {
                rec.Save(outcome == ReportOutcome.Complete ? "done" : "partial");
                if (Active && taskReport == endingReport && record == rec && finished)
                {
                    endingReport.Resolve(outcome);
                    if (recipeRun != null)
                        FinishRecipeRun(outcome == ReportOutcome.Complete, rec.Score,
                            L.T(outcome == ReportOutcome.Complete ? "做完了" : "还没做完"));
                    else if (outcome == ReportOutcome.Complete && rec.Steps.Count >= 2) recipeSource = rec;
                    DrawTaskReport(endingReport);
                }
                if (ReviewCards.DevMode && rec.Score is >= 0 and < 70 && Active && taskReport == endingReport)
                {
                    var name = await WriteCard(rec, historyNow);
                    if (Active && taskReport == endingReport && record == rec && name != null)
                    {
                        reportAudit += "\n\n" + L.F("（开发模式）分数低，改进建议已记下，等你审核（{0}）。", name);
                        DrawTaskReport(endingReport);
                    }
                    CardWritten?.Invoke(name);
                }
            }
        }
    }

    /// 开发模式：你点了「为什么停」。自己不想做了、跳过：只存记录；它做错了、太慢了：AI 写一张改进建议
    private async void WhyStopped(string why)
    {
        if (askingWhy is not { } rec) return;
        askingWhy = null;
        var hist = whyHistory ?? new List<string>();
        whyHistory = null;
        rec.Pending = false;
        bool skip = why == L.T("跳过");
        if (!skip) rec.StopWhy = why;
        rec.Save(rec.End.Length > 0 ? rec.End : "user-ended");
        Log.Write($"改进建议：为什么停 = {(skip ? "跳过" : why == L.T("我自己不想做了") ? "自己不想做了" : "向导的问题")}");
        if (skip || why == L.T("我自己不想做了")) { panel.AppendEnded(L.T("好，记下了。")); return; }
        panel.AppendEnded(L.T("在写改进建议…"));
        var name = await WriteCard(rec, hist);
        panel.AppendEnded(name != null ? L.F("改进建议已记下，等你审核（{0}）。", name) : L.T("改进建议没写成。"));
        CardWritten?.Invoke(name);
    }

    /// 截一下任务窗口，让 AI 写一张改进建议
    private async Task<string?> WriteCard(TaskRecord rec, List<string> hist)
    {
        Shot? shot = null;
        try
        {
            using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(120));
            EnsureTaskWindow();
            bool front = TaskInFront();
            var fg = front ? Foreground() : taskWindow;
            var (area, only) = ShotArea(front);
            float scale = Native.ScaleAt(Mid(area));
            shot = await Task.Run(() => ScreenShot.Capture(area, scale, only, only == IntPtr.Zero ? taskWindow : IntPtr.Zero), cts.Token);
            var items = await ReadScreen(shot, fg, only, cts.Token);
            return await ReviewCards.WriteAsync(rec, hist, Describe(fg), shot, items, cts.Token);
        }
        catch (Exception e) when (e is not OutOfMemoryException)
        {
            Log.Write($"改进建议：没写成（{(e is GuideException ? e.Message : e.GetType().Name)}）");
            return null;
        }
        finally { shot?.Dispose(); }
    }

    /// 测试用：改进建议写好了（文件名；没写成是 null）
    public Action<string?>? CardWritten;
    /// 测试用：结束后在问「为什么停」
    public bool AskingWhyForTest => askingWhy != null;

    /// 测试用：自评分出来了
    public Action<TaskScore>? Scored;

    // MARK: 「帮我做」：确认计划、中途换做法、改动清单

    /// 收起来的控制条叫什么、等你做的那一步给不给「剩下的你帮我做」、忙的时候收不收起来
    private void SyncModeUi(bool running)
    {
        panel.OfferHandOver = Mode != GuideMode.Goal;
        panel.RunTitle = Mode == GuideMode.Goal ? L.T("帮我做") : "";
        panel.Quiet = running && Mode == GuideMode.Goal;
    }

    /// 计划条上的「第 k/N 步」：N 是计划的步数（做的步数多出来就跟着长，做完之前不会显示 k/k）
    private int RunMax() => Mode == GuideMode.Goal && plan is { Steps.Count: > 0 } p ? Math.Max(p.Steps.Count, stepCount + 1) : MaxStepsAuto;

    /// 计划列好了（要问的也问完了）：等你点「开始做」
    private void ConfirmPlan()
    {
        if (pauseGate.Held) return;
        if (plan is not { } p) { StartPlan(); return; }
        awaitingPlan = false;
        confirmingPlan = true;
        if (voice.Listening) _ = voice.CancelAsync();
        panel.StopListening();
        panel.SetFieldPrompt(null);
        buddy.State = CursorBuddy.Mood.Idle;
        panel.SetRun(false, 0, 0);
        // 不回的时候「直接做」：不等你确认，计划给你看着就开始
        if (Prefs.AutoWait == 2 && PlanShown == null && AutoAnswers == null)
        {
            Log.Write($"帮我做：计划 {p.Steps.Count} 步，直接做");
            confirmingPlan = false;
            StartPlan();
            return;
        }
        panel.ShowPlanConfirm(PlanText(p));
        if (Prefs.AutoWait == 1) panel.CountDown(L.T("开始做"), AutoSeconds);
        Log.Write($"帮我做：计划 {p.Steps.Count} 步，等你点「开始做」{(Prefs.AutoWait == 1 ? $"（{AutoSeconds} 秒后自动）" : "")}");
        if (PlanShown is { } shown) { Later(1.0, () => { if (confirmingPlan) shown(); }); return; }
        if (AutoAnswers != null) { Later(1.0, () => { if (confirmingPlan) { confirmingPlan = false; StartPlan(); } }); return; }
        Waiting?.Invoke(panel.CurrentMessage);
    }

    /// 「改一下」：原来那句话放回输入框，改完按回车重新列计划
    private void Revise()
    {
        if (!Active || pauseGate.Held || !confirmingPlan) return;
        confirmingPlan = false;
        plan = null;
        Log.Write("帮我做：改一下要求");
        panel.EditRequest(goalShown);
    }

    /// 「这步教我」：换成「指给我看」，下一步圈给你看，你自己点
    private void TeachThisStep()
    {
        ClearQueuedSteps();
        if (!Active || goal.Length == 0) return;
        Log.Write("这步教我");
        Mode = GuideMode.Point;
        panel.SetMode(GuideMode.Point);
        SyncModeUi(false);
        if (paused) Resume(explicitClick: true);  // Explicitly switches to read-only pointing.
        else LookAgain();
    }

    /// 「剩下的你帮我做」：换成「帮我做」，不再列计划，从等你的这一步接着在后台做完
    private void HandOver()
    {
        if (pauseGate.Held) return;
        ClearQueuedSteps();
        if (!Active || goal.Length == 0) return;
        Log.Write("剩下的你帮我做");
        Mode = GuideMode.Goal;
        panel.SetMode(GuideMode.Goal);
        task?.Cancel();
        if (current?.Say is { } say) history.Add(say + " (not done yet)");
        current = null;
        ClearPoint();
        Unpause();
        history.Add("The user asked the guide to do the rest of the task itself, starting from the step it was waiting on. Look at the screen again.");
        SyncModeUi(true);
        buddy.State = CursorBuddy.Mood.Thinking;
        panel.SetRun(true, Math.Max(1, stepCount), RunMax());
        panel.RunQuietly(L.T("好，剩下的我来做…"));
        Later(0.3, LookAgain);
    }

    private Item? TargetItem(GuideStep step) =>
        step.Target is { } t ? lastItems.FirstOrDefault(i => i.Box == t) ?? lastItems.FirstOrDefault(i => i.Box.Contains(Mid(t)) && i.IsControl) : null;

    private static string? ToggleOf(string state) =>
        state.StartsWith("on", StringComparison.Ordinal) ? L.T("开") : state.StartsWith("off", StringComparison.Ordinal) ? L.T("关") : null;

    private static string ValueOf(string state)
    {
        int i = state.IndexOf("value: ", StringComparison.Ordinal);
        if (i < 0) return "";
        var v = state[(i + 7)..];
        if (v.EndsWith(", disabled", StringComparison.Ordinal)) v = v[..^10];
        return v.Trim();
    }

    /// 记下一处改动：填的字、开关、下拉框、单选（按钮、链接不算改动）。改后的值下一眼从屏幕上读回来
    private void RecordChange(GuideStep step, string intended, bool typed)
    {
        var item = TargetItem(step);
        var kind = item?.Kind ?? step.TargetKind;
        var state = item?.State ?? "";
        var name = item?.Name ?? step.TargetText ?? "";
        var label = step.Field.Length > 0 ? step.Field : name;
        var rec = new ChangeRec { Label = label, Kind = kind, Name = name, Box = item?.Box ?? step.Target ?? Rectangle.Empty };
        if (typed)
        {
            rec.Before = ValueOf(state);
            rec.After = step.Find.Length > 0 ? "…" + intended + "…" : intended;
            rec.ReadBack = step.Find.Length == 0;
        }
        else if (ToggleOf(state) is { } before && intended.Length == 0)
        {
            rec.Toggle = true;
            rec.Before = before;
            rec.After = before == L.T("开") ? L.T("关") : L.T("开");
            rec.ReadBack = true;
        }
        else if (intended.Length > 0)
        {
            rec.Before = ValueOf(state);
            rec.After = intended;
            rec.ReadBack = kind is "combo box";
        }
        else if (kind is "radio button" or "list item" or "tree item" or "menu item" or "option" && name.Length > 0)
        {
            rec.Picked = true;
            rec.After = name;
        }
        else return;   // 按钮、链接、标签页：不算改动
        var same = changes.FirstOrDefault(c => c.Label == rec.Label && c.Kind == rec.Kind && (c.Name == rec.Name || c.Picked && rec.Picked));
        if (same != null)
        {
            same.After = rec.After;
            same.Name = rec.Name;
            same.Box = rec.Box;
            same.ReadBack = rec.ReadBack;
        }
        else changes.Add(rec);
        Log.Write($"改动清单：记下第 {changes.Count} 处（{kind}）");
    }

    /// 下一眼读到的屏幕：把记下的改动的「改后」换成屏幕上真的样子
    private void ReadBackChanges(List<Item> items)
    {
        foreach (var c in changes.Where(c => c.ReadBack))
        {
            var mid = Mid(c.Box);
            var now = items.Where(i => i.Kind == c.Kind && i.Name == c.Name)
                           .OrderBy(i => Math.Abs(Mid(i.Box).X - mid.X) + Math.Abs(Mid(i.Box).Y - mid.Y)).FirstOrDefault();
            if (now == null || Math.Abs(Mid(now.Box).X - mid.X) + Math.Abs(Mid(now.Box).Y - mid.Y) > 120 * Native.ScaleAt(mid)) continue;
            if (c.Toggle) { if (ToggleOf(now.State) is { } t) c.After = t; }
            else if (ValueOf(now.State) is { Length: > 0 } v) c.After = v;
            c.Box = now.Box;
            c.ReadBack = false;
        }
    }

    /// 「改了这些（改前 → 改后）」：没有记下任何改动时是 null
    private string? ChangesText()
    {
        var lines = new List<string>();
        foreach (var c in changes)
        {
            if (c.Picked) { lines.Add(c.Label.Length > 0 && c.Label != c.After ? L.F("• {0}：选了「{1}」", c.Label, c.After) : L.F("• 选了「{0}」", c.After)); continue; }
            if (c.Before == c.After) continue;
            var label = c.Label.Length > 0 ? c.Label : L.T("（没有名字的框）");
            lines.Add(L.F("• {0}：{1} → {2}", label, c.Before.Length > 0 ? c.Before : L.T("（空）"), c.After));
        }
        return lines.Count == 0 ? null : L.T("改了这些（改前 → 改后）：") + "\n" + string.Join("\n", lines);
    }

    /// 测试用：现在的改动清单
    public string ChangesForTest => ChangesText() ?? "";

    // The status sentence is locally generated and identical on screen and aloud.
    // Raw model text, app/goal labels, clipboard, fields, paths and file contents
    // are never passed to speech, even if the provider puts them in its answer.
    private static string ReportSummary(ReportOutcome outcome) => outcome switch
    {
        ReportOutcome.Complete => L.T("完成状态已核实。详情在下方。"),
        ReportOutcome.Partial => L.T("未确认全部完成。"),
        ReportOutcome.Stopped => L.T("已停止。已发生的改动不会撤销。"),
        ReportOutcome.Checking => L.T("自己检查中…"),
        _ => L.T("回答已准备好。详情在下方。"),
    };

    private void OfferSpeech(TaskEndReport report, string summary)
    {
        var sink = reportSpeechFixture;
        if (!report.OfferSpeech(sink != null || LocalReportSpeech.Enabled)) return;
        if (sink != null) { sink(summary); return; }
        LocalReportSpeech.Read(summary, L.Language, () => panel.TaskReportMaySpeak && !voice.Listening);
    }

    private void DrawTaskReport(TaskEndReport report)
    {
        if (!Active || taskReport != report || !finished) return;
        var status = ReportSummary(report.Outcome);
        var sections = new[] { status, reportDetails, OutputsText(), reportAudit };
        string text = string.Join("\n\n", sections.Where(x => !string.IsNullOrWhiteSpace(x)));
        string badge = report.Outcome switch
        {
            ReportOutcome.Complete => Mode == GuideMode.Goal ? L.T("做完了 ✓") : L.T("好了 ✓"),
            ReportOutcome.Partial => L.T("还没做完"),
            ReportOutcome.Stopped => L.T("已结束"),
            ReportOutcome.Checking => L.T("自己检查中…"),
            _ => L.T("任务结果"),
        };
        panel.ShowTaskReport(text, badge, report.Terminal);
        if (report.Terminal)
        {
            panel.InTask = false;
            ShowResultExtras();
            OfferSpeech(report, status);
            Waiting?.Invoke(panel.CurrentMessage);
        }
    }

    private async Task BoundReportWait(TaskEndReport report)
    {
        await Task.Delay(TimeSpan.FromSeconds(15));
        if (!Active || taskReport != report || !finished || report.Terminal) return;
        report.Resolve(ReportOutcome.Partial);
        DrawTaskReport(report);
    }

    private void Result(string? text, ReportOutcome outcome, bool allowReview)
    {
        if (!Active || finished || paused || goal.Length == 0) return;
        finished = true;
        panel.SetRun(false, 0, 0);
        current = null;
        ClearPoint();
        buddy.State = CursorBuddy.Mood.Idle;
        if (Mode != GuideMode.Goal) StopUserRec(keep: true);
        var report = taskReport ??= new TaskEndReport(false);
        var said = (text ?? "").Trim();
        int tick = said.IndexOf('✓');
        if (tick >= 0 && tick < 8) said = said[(tick + 1)..].Trim();
        var did = doneSays.Distinct().ToList();
        var details = new List<string>();
        if (said.Length > 0) details.Add(said);
        if (ChangesText() is { } changed)
            details.Add(changed + "\n\n" + L.T("改过的都留着；要改回去，照着「改前」改。"));
        else if (did.Count > 0)
            details.Add(L.T("操作记录（不等于已核实的改动）：") + string.Concat(did.Select((d, i) => $"\n{i + 1}. {d}")));
        reportDetails = string.Join("\n\n", details);
        reportAudit = "";
        panel.Quiet = false;
        if (Mode == GuideMode.Goal) ShowOutput();
        bool check = allowReview && outcome == ReportOutcome.Checking && AutoWanted && did.Count > 0;
        if (!check)
        {
            report.Resolve(outcome == ReportOutcome.Checking
                ? (!allowReview && AutoWanted && did.Count > 0 ? ReportOutcome.Partial : ReportOutcome.Answer)
                : outcome);
            if (Mode == GuideMode.Point && report.Outcome == ReportOutcome.Answer && record is { } rec
                && rec.Steps.Count + (userRec?.Actions.Count ?? 0) >= 2)
            {
                recipeSource = rec;
                SaveRecord("done");
            }
            if (recipeRun != null)
                FinishRecipeRun(report.Outcome == ReportOutcome.Answer || report.Outcome == ReportOutcome.Complete, -1, ReportSummary(report.Outcome));
        }
        DrawTaskReport(report);
        if (check)
        {
            if (reportReviewFixture is { } fixture) { fixture(report); return; }
            _ = BoundReportWait(report);
            _ = ScoreAndRecord(report);
        }
    }

    private void Failed(Exception e)
    {
        if (pauseGate.Held) return;
        Log.Write($"出错：{e}");
        if (!Active) return;
        buddy.State = CursorBuddy.Mood.Idle;
        ShowError(e);
    }

    private void ShowError(Exception e)
    {
        SaveRecord("error");
        current = null;
        ClearPoint();
        var kind = (e as GuideException)?.Kind;
        var text = e is GuideException ? e.Message : L.F("出错了：{0}", e.Message);
        // 可能是设置的问题：给「检查设置」（看一遍缺什么、带你去打开）；AI 服务没接好：给「打开设置」
        bool canCheck = kind is GuideError.Capture or GuideError.NoHost or GuideError.HostTooOld or GuideError.NoAI;
        if (canCheck) panel.ShowFailure(text, true, kind != GuideError.Capture);
        else panel.ShowMessage(text, GuidePanel.Kind.Error);
        Waiting?.Invoke(panel.CurrentMessage);
    }

    /// 测试用：现在提问框里写的话
    public string PanelMessage => panel.CurrentMessage;
}
