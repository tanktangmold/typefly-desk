using System.Text;
using Microsoft.Win32;

namespace TypeflyGuide;

/// 日志：%APPDATA%\Typefly\guide-log.txt。只记状态和出错，不记屏幕上的内容、不记问题。
internal static class Log
{
    /// 测试用的那一份（放在 ...\TypeflyTest\ 下面）：日志、任务记录、改进建议都写在测试自己的文件夹里，碰不到你正在用的那一份
    public static string Folder { get; } = TestFolder() ??
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Typefly");

    public static bool IsTestCopy => TestFolder() != null;

    private static string? TestFolder()
    {
        var dir = AppContext.BaseDirectory;
        int i = dir.IndexOf(@"\TypeflyTest\", StringComparison.OrdinalIgnoreCase);
        return i < 0 ? null : Path.Combine(dir[..(i + @"\TypeflyTest".Length)], "appdata");
    }

    private static readonly string FilePath = Path.Combine(Folder, "guide-log.txt");
    private static readonly object Gate = new();

    /// 测试时把每一步的详细内容也写下来（只在 --e2e 里打开）
    public static Action<string>? Trace;

    public static void Write(string message)
    {
        try
        {
            lock (Gate)
            {
                Directory.CreateDirectory(Folder);
                if (File.Exists(FilePath) && new FileInfo(FilePath).Length > 1_000_000) File.Delete(FilePath);
                File.AppendAllText(FilePath, $"{DateTime.Now:yyyy-MM-dd HH:mm:ss.fff}  {message}{Environment.NewLine}", Encoding.UTF8);
            }
        }
        catch { }
    }
}

/// 向导怎么帮你：
/// Point：圈出来，你自己点；
/// Together：一起做，能做的向导直接做（点、滚、改设置、填字、查信息的命令），不一步步问你，你随时可以自己插手；
/// Goal：帮我做，先把计划和要问你的问题一次说完，你答完它一口气做到底，最后告诉你结果。
/// 后两种都不替你发送、付款、删除、登录：这些留给你自己按。
internal enum GuideMode { Point, Together, Goal }

/// 向导自己的设置：HKCU\Software\Typefly\Guide
internal static class Prefs
{
    private const string Key = @"Software\Typefly\Guide";

    /// 第一次打开时检查过设置了（以后只在用的时候出了设置上的问题才再检查）
    public static bool SetupChecked
    {
        get => (Registry.CurrentUser.OpenSubKey(Key)?.GetValue("SetupChecked") as int? ?? 0) != 0;
        set
        {
            try { using var k = Registry.CurrentUser.CreateSubKey(Key); k.SetValue("SetupChecked", value ? 1 : 0, RegistryValueKind.DWord); }
            catch { }
        }
    }

    /// 提问框里选的做法，记住；没选过时按以前的「自动帮我做」：勾着是「一起做」
    public static GuideMode Mode
    {
        get
        {
            var v = Registry.CurrentUser.OpenSubKey(Key)?.GetValue("Mode") as int?;
            if (v is >= 0 and <= 2) return (GuideMode)v.Value;
            return AutoClick ? GuideMode.Together : GuideMode.Point;
        }
        set
        {
            try { using var k = Registry.CurrentUser.CreateSubKey(Key); k.SetValue("Mode", (int)value, RegistryValueKind.DWord); }
            catch { }
        }
    }

    /// 不回的时候：0 每步等我确认；1 10 秒后自动（默认）；2 直接做
    public static int AutoWait
    {
        get => Registry.CurrentUser.OpenSubKey(Key)?.GetValue("AutoWait") as int? is int v and >= 0 and <= 2 ? v : 1;
        set
        {
            try { using var k = Registry.CurrentUser.CreateSubKey(Key); k.SetValue("AutoWait", value, RegistryValueKind.DWord); }
            catch { }
        }
    }

    /// 这台电脑上向导自己的语音识别听不出字（有声音、却一个字都识别不出来），Win+H 却能用：以后直接用 Windows 语音输入。
    /// 测试用的那一份不记（不改你的设置）
    public static bool VoiceTyping
    {
        get => (Registry.CurrentUser.OpenSubKey(Key)?.GetValue("VoiceTyping") as int? ?? 0) != 0;
        set
        {
            if (Log.Folder.Contains(@"\TypeflyTest\", StringComparison.OrdinalIgnoreCase)) return;
            try { using var k = Registry.CurrentUser.CreateSubKey(Key); k.SetValue("VoiceTyping", value ? 1 : 0, RegistryValueKind.DWord); }
            catch { }
        }
    }

    public static readonly string[] AutoWaitNames = { "每步等我确认", "10 秒后自动", "直接做" };

    // 测试用的那一份不写注册表（不改你的设置），记在这里
    private static readonly Dictionary<string, object> testPrefs = new();
    private static object? Get(string name) => Log.IsTestCopy ? testPrefs.GetValueOrDefault(name) : Registry.CurrentUser.OpenSubKey(Key)?.GetValue(name);
    private static void Set(string name, object value, RegistryValueKind kind)
    {
        if (Log.IsTestCopy) { testPrefs[name] = value; return; }
        try { using var k = Registry.CurrentUser.CreateSubKey(Key); k.SetValue(name, value, kind); }
        catch { }
    }

    /// 做事的时候面板怎么放：0 展开；1 收成小条；2 隐藏（Ctrl+Alt+G 叫回来）。记住你上次选的
    public static int PanelLook
    {
        get => Get("PanelLook") is int v and >= 0 and <= 2 ? v : 0;
        set => Set("PanelLook", value, RegistryValueKind.DWord);
    }
    public static readonly string[] PanelLookNames = { "展开", "收成小条", "隐藏" };

    /// 你把面板拖到哪里（每块屏幕各记一个）：「屏幕名=x,y」；没有就是屏幕顶上正中间
    public static Point? PanelPos(string screen) => Pos("PanelPos", screen);
    public static void SetPanelPos(string screen, Point? p) => SetPos("PanelPos", screen, p);
    /// 小条放在哪：y=0 顶上，1 下边；x 离左边多远
    public static Point? PillPos(string screen) => Pos("PillPos", screen);
    public static void SetPillPos(string screen, Point? p) => SetPos("PillPos", screen, p);

    private static Dictionary<string, Point> Positions(string name)
    {
        var d = new Dictionary<string, Point>();
        foreach (var part in (Get(name) as string ?? "").Split(';', StringSplitOptions.RemoveEmptyEntries))
        {
            int eq = part.LastIndexOf('=');
            if (eq <= 0) continue;
            var xy = part[(eq + 1)..].Split(',');
            if (xy.Length == 2 && int.TryParse(xy[0], out var x) && int.TryParse(xy[1], out var y)) d[part[..eq]] = new Point(x, y);
        }
        return d;
    }
    private static Point? Pos(string name, string screen) => Positions(name).TryGetValue(screen, out var p) ? p : null;
    private static void SetPos(string name, string screen, Point? p)
    {
        var d = Positions(name);
        if (p is { } v) d[screen] = v; else d.Remove(screen);
        Set(name, string.Join(";", d.Select(kv => $"{kv.Key.Replace(";", "").Replace("=", "")}={kv.Value.X},{kv.Value.Y}")), RegistryValueKind.String);
    }

    /// 「自动帮我点」：提问框里的勾，记住；默认打开
    public static bool AutoClick
    {
        get => (Registry.CurrentUser.OpenSubKey(Key)?.GetValue("AutoClick") as int? ?? 1) != 0;
        set
        {
            try { using var k = Registry.CurrentUser.CreateSubKey(Key); k.SetValue("AutoClick", value ? 1 : 0, RegistryValueKind.DWord); }
            catch { }
        }
    }
}
