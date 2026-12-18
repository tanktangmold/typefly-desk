using System.Text.RegularExpressions;

namespace TypeflyGuide;

/// 你用什么语言问，小飞就用什么语言回答（0.10.0，和 Mac 的 UserLanguage.swift 一样）。
/// 屏幕、网页、任务原文是外文（比如在日本工作的人看日文公告）也不跟着换：只有你自己换了语言说话，回答才换。
/// 按钮、标签名照原文放在「」里给你找，旁边的话用你的语言。（Windows 版不朗读回答，所以没有 Mac 的「念之前去掉外文」那一段。）
internal static class UserLanguage
{
    private static string? said;

    /// 最近一次你说的、打的话是什么语言（zh-CN、ja-JP、en-US…）；还没说过就按界面语言
    public static string Current => said ?? L.Language switch
    {
        "zh-Hans" => "zh-CN", "zh-Hant" => "zh-TW", "ja" => "ja-JP", "ko" => "ko-KR", "de" => "de-DE", "fr" => "fr-FR", "es" => "es-ES",
        "pt-BR" => "pt-BR", "ru" => "ru-RU", "th" => "th-TH", "vi" => "vi-VN", _ => "en-US",
    };

    /// 你说了一句、打了一句：认出语言就记下（太短、认不出就不改）。只对你自己打的、说的话叫它，清单里的条、做法的目标不算
    public static void Note(string text)
    {
        if (Detect(text) is { } l) said = l;
    }

    public static void ResetForTest() => said = null;

    /// 认语言：先看文字（假名＝日、谚文＝韩、泰、俄），只有汉字＝中文，拉丁字母按常用词和带符号的字母分
    public static string? Detect(string text)
    {
        var t = text.Trim();
        int letters = t.Count(char.IsLetter);
        if (letters < 2) return null;
        // 平假名（の、を、は…）才算日语；中文句子里夹着片假名的名字（「参加ポイント原資キャンペーン的活动」）仍是中文
        bool hira = t.Any(c => c is >= 'ぁ' and <= 'ゟ'), kata = t.Any(c => c is >= '゠' and <= 'ヿ'), han = t.Any(c => c is >= '一' and <= '鿿');
        if (hira || kata && !han) return "ja-JP";
        if (t.Any(c => c is >= '가' and <= '힣')) return "ko-KR";
        if (t.Any(c => c is >= '฀' and <= '๿')) return "th-TH";
        if (t.Any(c => c is >= 'Ѐ' and <= 'ӿ')) return "ru-RU";
        if (t.Any(c => c is >= '一' and <= '鿿'))
        {
            var ui = L.Language == "zh-Hant" || L.SystemLanguage == "zh-Hant";
            return ui ? "zh-TW" : "zh-CN";
        }
        // 拉丁字母：「ok」「yes」这种一两个词不算换语言（中国人也常这么回）
        if (t.Split(' ', StringSplitOptions.RemoveEmptyEntries).Length < 2 || letters < 6) return null;
        return Latin(t);
    }

    // 拉丁字母的几种语言：数常用的小词、看只有这种语言才有的字母（Windows 没有系统自带的语言识别，规则只按词和字母，不认具体的句子）
    private static readonly (string Lang, string[] Words, string Marks)[] LatinLangs =
    {
        ("en-US", new[] { "the", "a", "to", "and", "of", "in", "is", "this", "that", "it", "for", "on", "my", "me", "please", "how", "what", "with", "do", "can", "you", "i", "down", "up", "open", "turn" }, ""),
        ("es-ES", new[] { "el", "la", "los", "las", "de", "que", "y", "en", "un", "una", "por", "favor", "para", "con", "es", "cómo", "mi", "del", "al", "lo", "se", "esta", "este" }, "ñ¿¡"),
        ("fr-FR", new[] { "le", "la", "les", "de", "des", "et", "un", "une", "du", "est", "pour", "dans", "ce", "cette", "que", "je", "il", "vous", "s'il", "plaît", "avec", "sur", "mon", "au" }, "çœêèàùîôû"),
        ("de-DE", new[] { "der", "die", "das", "und", "ist", "nicht", "ein", "eine", "zu", "mit", "für", "auf", "den", "dem", "bitte", "ich", "wie", "diese", "dieser", "von", "im", "mach", "etwas" }, "äöüß"),
        ("pt-BR", new[] { "o", "os", "as", "de", "que", "e", "um", "uma", "para", "com", "não", "por", "favor", "em", "do", "da", "isso", "esta", "este", "como", "meu", "você", "no", "na" }, "ãõç"),
        ("vi-VN", new[] { "và", "của", "là", "có", "không", "cho", "tôi", "này", "một", "các", "được", "trong", "giúp", "hãy", "vào", "mở", "đi" }, "ăâđêôơưạảấầẩẫậắằẳẵặẹẻẽếềểễệỉịọỏốồổỗộớờởỡợụủứừửữựỳỵỷỹ"),
        ("it-IT", new[] { "il", "lo", "la", "gli", "le", "di", "che", "e", "un", "una", "per", "non", "con", "è", "questo", "questa", "come", "mi", "del", "della", "favore", "nel", "sono" }, ""),
        ("id-ID", new[] { "yang", "dan", "di", "ini", "itu", "untuk", "dengan", "tidak", "saya", "ke", "dari", "tolong", "bisa", "apa", "pada", "akan", "buka" }, ""),
    };

    private static string Latin(string t)
    {
        var lower = t.ToLowerInvariant();
        var words = Regex.Split(lower, @"[^\p{L}']+").Where(w => w.Length > 0).ToList();
        string best = "en-US";
        double top = 0;
        foreach (var (lang, list, marks) in LatinLangs)
        {
            double score = words.Count(w => list.Contains(w)) + 1.5 * lower.Count(c => marks.Contains(c));
            if (score > top) { top = score; best = lang; }
        }
        return best;
    }

    /// 给 AI 的语言名（英文写，AI 最不会看错）
    public static string Name
    {
        get
        {
            var c = Current;
            var table = new (string, string)[]
            {
                ("zh-TW", "Traditional Chinese"), ("zh-HK", "Traditional Chinese"), ("zh", "Simplified Chinese"), ("ja", "Japanese"), ("ko", "Korean"),
                ("th", "Thai"), ("ru", "Russian"), ("es", "Spanish"), ("fr", "French"), ("de", "German"), ("pt", "Portuguese"), ("vi", "Vietnamese"),
                ("it", "Italian"), ("id", "Indonesian"), ("en", "English"),
            };
            foreach (var (prefix, name) in table) if (c.StartsWith(prefix, StringComparison.Ordinal)) return name;
            return "English";
        }
    }

    /// 每次问 AI 都加上（HostAI.LookAsync、SearchAsync 里加，已经有了不重复加）
    public static string WithRule(string system) => system.Contains("Language: the user speaks", StringComparison.Ordinal) ? system : system + Rule;

    /// 加在每次给 AI 的要求最后：回答一律用你的语言
    public static string Rule =>
        $"\n\nLanguage: the user speaks {Name}. Write everything meant for the user (say, message, question, choices, plan, checklist, summary, results) in {Name}, "
        + "even when the screen, the web page, a file, the task text or the checklist is in another language. "
        + $"Keep on-screen button and label names in their original form inside 「」 so the user can find them, but write the sentence around them in {Name}. "
        + "Text you type into the app's fields is different: it uses the language that field needs.";
}
