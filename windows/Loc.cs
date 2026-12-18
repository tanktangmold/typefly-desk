using System.Globalization;
using System.Text.Json;
using Microsoft.Win32;

namespace TypeflyGuide;

/// 界面文字：源文是简体中文，按界面语言查表。
/// 表 Localization/strings.json 由 Localization/make_table.py 生成：先用 Mac 版 Typefly Desk 的 Localization/<语言>.json，
/// Mac 没有的用 Windows 自己的补充表 guide/Localization/<语言>.json。Localization/check.py 检查每条 L 文字都有译文。
internal static class L
{
    /// 设置里能选的界面语言（顺序就是菜单里的顺序）；"auto" = 跟随系统
    public static readonly (string Code, string Name)[] Languages =
    {
        ("zh-Hans", "简体中文"), ("en", "English"), ("ja", "日本語"), ("ko", "한국어"), ("zh-Hant", "繁體中文"),
        ("de", "Deutsch"), ("fr", "Français"), ("es", "Español"), ("pt-BR", "Português"), ("ru", "Русский"),
        ("th", "ไทย"), ("vi", "Tiếng Việt"),
    };

    private static string? overrideForTest;
    private static readonly Dictionary<string, Dictionary<string, string>> tables = new();

    /// 换了界面语言：开着的设置窗口马上重排
    public static event Action? Changed;

    /// 存下的选择：auto 或者 Languages 里的一个
    public static string Chosen
    {
        get
        {
            var v = DeskPrefs.Get("UiLanguage") as string;
            return v != null && Languages.Any(l => l.Code == v) ? v : "auto";
        }
        set
        {
            if (value == Chosen) return;
            DeskPrefs.Set("UiLanguage", value);
            Log.Write($"界面语言换成 {value}");
            Changed?.Invoke();
        }
    }

    /// 现在用的界面语言
    public static string Language => overrideForTest ?? (Chosen == "auto" ? SystemLanguage : Chosen);

    /// 测试用：临时换界面语言（不存）；null 恢复
    public static void UseForTest(string? lang) { overrideForTest = lang; Changed?.Invoke(); }

    public static string SystemLanguage
    {
        get
        {
            var name = CultureInfo.CurrentUICulture.Name.ToLowerInvariant();
            if (name.StartsWith("zh-tw") || name.StartsWith("zh-hk") || name.StartsWith("zh-mo") || name.StartsWith("zh-hant")) return "zh-Hant";
            if (name.StartsWith("zh")) return "zh-Hans";
            if (name.StartsWith("pt")) return "pt-BR";
            foreach (var code in new[] { "ja", "ko", "de", "fr", "es", "ru", "th", "vi" })
                if (name.StartsWith(code)) return code;
            return "en";
        }
    }

    /// 这种语言的字用哪个字体好看（雅黑里没有韩文、泰文；日文用雅黑会是中文字形）
    public static string FontName => Language switch
    {
        "zh-Hans" => "Microsoft YaHei UI",
        "zh-Hant" => "Microsoft JhengHei UI",
        "ja" => "Yu Gothic UI",
        "ko" => "Malgun Gothic",
        "th" => "Leelawadee UI",
        _ => "Segoe UI",
    };

    public static string T(string zh)
    {
        var lang = Language;
        if (lang == "zh-Hans" || zh.Length == 0) return zh;
        return Table(lang).TryGetValue(zh, out var s) && s.Length > 0 ? s : zh;
    }

    /// 带参数的：源文里写 {0} {1}
    public static string F(string zh, params object[] args)
    {
        try { return string.Format(T(zh), args); }
        catch (FormatException) { return string.Format(zh, args); }   // 译文的占位符写坏了：用中文，不崩
    }

    /// 这条有没有译文（检查用）
    public static bool Has(string lang, string zh) => lang == "zh-Hans" || Table(lang).ContainsKey(zh);

    private static Dictionary<string, string> Table(string lang)
    {
        lock (tables)
        {
            if (tables.TryGetValue(lang, out var t)) return t;
            t = new Dictionary<string, string>();
            try
            {
                using var s = typeof(L).Assembly.GetManifestResourceStream("desk-strings.json");
                if (s != null)
                {
                    using var doc = JsonDocument.Parse(s);
                    if (doc.RootElement.TryGetProperty(lang, out var col))
                        foreach (var p in col.EnumerateObject()) t[p.Name] = p.Value.GetString() ?? "";
                }
            }
            catch (Exception e) { Log.Write($"读界面文字表失败：{e.Message}"); }
            tables[lang] = t;
            return t;
        }
    }
}

/// Typefly Desk 自己的几样设置：HKCU\Software\Typefly\Desk（界面语言、回答的语气、设置停在哪一页…）。
/// 测试用的那一份不写注册表（不改你的设置），记在内存里
internal static class DeskPrefs
{
    public const string Key = @"Software\Typefly\Desk";
    private static readonly Dictionary<string, object> testValues = new();

    public static object? Get(string name)
    {
        if (Log.IsTestCopy) lock (testValues) return testValues.GetValueOrDefault(name);
        try { using var k = Registry.CurrentUser.OpenSubKey(Key); return k?.GetValue(name); }
        catch { return null; }
    }

    public static void Set(string name, object value)
    {
        if (Log.IsTestCopy) { lock (testValues) testValues[name] = value; return; }
        try
        {
            using var k = Registry.CurrentUser.CreateSubKey(Key);
            k.SetValue(name, value, value is int ? RegistryValueKind.DWord : RegistryValueKind.String);
        }
        catch (Exception e) { Log.Write($"存设置 {name} 失败：{e.GetType().Name}"); }
    }

    public static string Str(string name, string fallback = "") => Get(name) as string ?? fallback;
    public static bool Flag(string name) => Get(name) is int v && v != 0;
}

/// 回答的语气：名字、顺序和 Mac 版、Typefly AI 输入法的「说话风格」前七种一样。存在 HKCU\Software\Typefly\Desk\ReplyStyle
internal static class ReplyStyles
{
    public static readonly string[] Ids = { "smooth", "polite", "warm", "eq", "concise", "formal", "playful" };

    public static string Current
    {
        get { var v = DeskPrefs.Str("ReplyStyle"); return Array.IndexOf(Ids, v) >= 0 ? v : "smooth"; }
        set { if (Array.IndexOf(Ids, value) >= 0) DeskPrefs.Set("ReplyStyle", value); }
    }

    public static string Name(string id) => id switch
    {
        "polite" => L.T("礼貌"),
        "warm" => L.T("亲切"),
        "eq" => L.T("高情商"),
        "concise" => L.T("简洁"),
        "formal" => L.T("正式"),
        "playful" => L.T("幽默"),
        _ => L.T("通顺"),
    };

    /// 例子：你说「关掉 ChatGPT」，它做完了这样回你
    public static string Example(string id) => id switch
    {
        "polite" => L.T("好的，已经帮您把 ChatGPT 关掉了。"),
        "warm" => L.T("好嘞，ChatGPT 已经关掉啦！"),
        "eq" => L.T("搞定啦，ChatGPT 关好了，你可以专心忙别的了。"),
        "concise" => L.T("关了。"),
        "formal" => L.T("已为您关闭 ChatGPT。"),
        "playful" => L.T("ChatGPT 已经下班啦，让它歇会儿。"),
        _ => L.T("好的，ChatGPT 已经关了。"),
    };
}
