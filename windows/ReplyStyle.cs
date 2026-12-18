namespace TypeflyGuide;

/// 回答的语气用在哪（和 Mac 版 ReplyStyle.swift 的 rule、yes 一样，用户 12-18：「好的，关完了」太干，要能选温柔、幽默这些语气）。
/// 选的是哪一种、名字、例子在 Loc.cs 的 ReplyStyles（设置里的选择框用它，存在 HKCU\Software\Typefly\Desk 的 ReplyStyle）。
/// 这里管给 AI 的要求（加在规则后面）和小飞自己回的「好的」。只改口气，不改内容
internal static class ReplyTone
{
    /// 测试用：不读设置
    public static string? OverrideForTest;

    public static string Current => OverrideForTest ?? ReplyStyles.Current;

    /// 给 AI 的要求（和 Mac 一字不差）
    public static string Instruction(string id) => id switch
    {
        "polite" => "Sound polite and courteous; in Chinese address the user as 您.",
        "warm" => "Sound warm and friendly, like a helpful friend (Chinese particles like 啦、哦 are fine). No emoji.",
        "eq" => "Sound considerate and encouraging: acknowledge the user briefly, keep it kind. No emoji.",
        "concise" => "Be as short as possible: a few words, no pleasantries.",
        "formal" => "Sound formal and professional, like an assistant at work; in Chinese address the user as 您.",
        "playful" => "Be light and a little playful where it fits (a small joke about the app or the task, never about the user). No emoji.",
        _ => "",
    };

    /// 加在 AI 规则后面的一段（通顺：什么都不加）
    public static string Rule(string id) => Instruction(id) is { Length: > 0 } i
        ? "\n- Voice of every sentence you write for the user (say, confirm, questions): " + i + " "
          + "Only the tone changes: keep the facts, labels and numbers exactly, and keep it short enough to say aloud."
        : "";

    public static string Rule() => Rule(Current);

    /// 「好的」：按语气、按你说的语言（zh / ja / ko / 别的）
    public static string Yes(string id, string lang)
    {
        var p = lang.Length >= 2 ? lang[..2] : lang;
        switch (p)
        {
            case "zh":
                return id switch { "warm" => "好嘞。", "concise" => "好。", "playful" => "收到！", "eq" => "好呀。", _ => "好的。" };
            case "ja":
                return id == "concise" ? "はい。" : id is "formal" or "polite" ? "かしこまりました。" : id is "warm" or "playful" ? "りょうかい！" : "はい。";
            case "ko":
                return id is "formal" or "polite" ? "알겠습니다." : "네.";
            default:
                return id switch { "warm" or "eq" => "Sure.", "playful" => "On it!", "formal" or "polite" => "Certainly.", _ => "OK." };
        }
    }

    /// 你说的话是哪种语言（只分 zh / ja / ko / en）
    public static string LanguageOf(string text)
    {
        if (text.Any(c => c is >= '぀' and <= 'ヿ')) return "ja";
        if (text.Any(c => c is >= '가' and <= '힯')) return "ko";
        if (text.Any(c => c is >= '一' and <= '鿿')) return "zh";
        return "en";
    }

    /// 「好的」：跟着你说的那句话的语言、你选的语气
    public static string YesFor(string said) => Yes(Current, LanguageOf(said));

    /// 「好的」：用你一直在说的语言（UserLanguage：短短一句「ok」不会把它换掉）
    public static string YesNow() => Yes(Current, UserLanguage.Current);
}
