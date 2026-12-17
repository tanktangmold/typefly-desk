namespace TypeflyGuide;

/// 第一次用（和用的时候出了设置上的问题）：检查向导要的几样东西，缺什么就说清楚、给一个「去打开」，
/// 打开那一页设置以后，向导用「指给我看」把要点的开关圈出来（隐私开关永远是你自己点，向导不替你拨）。
internal enum SetupItem { AI, Capture, Microphone, Speech }

internal sealed class SetupCheck
{
    public SetupItem Item;
    public bool? Ok;               // null：看不出来（当成没问题）
    public bool Required = true;   // 不是必须的（联机语音识别）：没开只是建议
    public string Name = "";
    public string Problem = "";    // 没好的时候说什么
    public string Fix = "";        // 怎么弄好（一句话，点哪里）
    public string? Url;            // 能打开的那一页设置
    public bool CanOpen => Url != null || Item == SetupItem.AI;   // AI 服务：打开 Typefly Desk 自己的设置
    public string PointGoal = "";  // 打开那一页以后，让向导圈出来的目标（找不到开关时交给 AI 去找）
    public string Why = "";        // 一步一步带你设置时：向导为什么要它（向导自己说的一句话）
    public string Action = "";     // 现在点哪里（一句话）
    public string[] Switches = Array.Empty<string>();   // 设置页上那个开关旁边写的字（中、英、日），按先后找第一个关着的

    public bool Bad => Ok == false;
}

internal static class SetupChecks
{
    // 设置页上那几个开关旁边写的字（中、英、日）：从上往下，第一个关着的就是要你拨的
    public static readonly string[] MicSwitches =
    {
        "麦克风访问权限", "Microphone access", "マイクへのアクセス",
        "让应用访问你的麦克风", "让应用访问麦克风", "Let apps access your microphone", "アプリにマイクへのアクセスを許可する",
        "让桌面应用访问你的麦克风", "让桌面应用访问麦克风", "允许桌面应用访问你的麦克风", "Let desktop apps access your microphone",
        "デスクトップ アプリにマイクへのアクセスを許可する",
    };
    public static readonly string[] SpeechSwitches = { "在线语音识别", "联机语音识别", "Online speech recognition", "オンライン音声認識" };

    /// AI 服务接好了没有：自己接的看存下的设置；借键盘的问一下它在不在（没在跑会启动它，最多等 timeout）
    public static async Task<bool> AIReadyAsync(TimeSpan timeout, CancellationToken ct)
    {
        if (DeskAI.Own || !DeskAI.Ready) return DeskAI.Ready;
        try { return (await HostAI.SendAsync("ping", timeout, ct)).StartsWith("ok"); }
        catch (GuideException) { return false; }
    }

    /// 看一遍（不开麦克风、不问 AI）
    public static async Task<List<SetupCheck>> RunAsync(CancellationToken ct)
    {
        var list = new List<SetupCheck>();

        list.Add(new SetupCheck
        {
            Item = SetupItem.AI, Ok = await AIReadyAsync(TimeSpan.FromSeconds(45), ct), Name = L.T("AI 服务"),
            Problem = DeskAI.Own ? L.T("还没接上") : L.T("连不上 Typefly AI 键盘（现在借它的 AI）"),
            Fix = L.T("在 Typefly Desk 的设置里选一个：ChatGPT 订阅、Claude 或者别家都行。"),
            Why = L.T("我要一个 AI 来看懂屏幕、回答你。"),
            Action = L.T("点「打开设置」，选一个 AI 服务接上：ChatGPT 订阅、Claude 或者别家都行。"),
        });

        bool? capture;
        try
        {
            var p = Screen.PrimaryScreen!.Bounds.Location;
            using var bmp = ScreenShot.Grab(new Rectangle(p.X, p.Y, 32, 32));
            capture = true;
        }
        catch { capture = false; }
        list.Add(new SetupCheck
        {
            Item = SetupItem.Capture, Ok = capture, Name = L.T("截屏"),
            Problem = L.T("现在截不了屏幕"),
            Fix = L.T("屏幕锁着、或者正弹着「用户账户控制」的确认框时截不了：解锁、关掉那个框再试。"),
            Why = L.T("这样我才能看到你的屏幕，指给你看该点哪里。"),
            Action = L.T("屏幕锁着、或者正弹着「用户账户控制」的确认框时截不了：解锁、关掉那个框，向导自己会再试。"),
        });

        list.Add(new SetupCheck
        {
            Item = SetupItem.Microphone, Ok = Voice.MicrophoneAllowed(), Name = L.T("麦克风"),
            Problem = L.T("桌面程序不能用麦克风（说话提问用不了）"),
            Fix = L.T("在打开的「麦克风」设置里，把「麦克风访问权限」和「允许桌面应用访问你的麦克风」都打开。"),
            Url = "ms-settings:privacy-microphone",
            PointGoal = "让桌面应用可以用麦克风：在这一页把「麦克风访问权限」和「允许桌面应用访问你的麦克风」（Let desktop apps access your microphone）都打开。已经打开的就不用动。",
            Why = L.T("这样我才能听到你说话：不用打字，直接说就能问。"),
            Action = L.T("点「打开设置」，向导把要打开的开关圈给你，你自己拨一下。"),
            Switches = MicSwitches,
        });

        list.Add(new SetupCheck
        {
            Item = SetupItem.Speech, Ok = Voice.OnlineSpeechOn(), Required = false, Name = L.T("联机语音识别"),
            Problem = L.T("没开（建议打开：说话时字边说边出来；不开也能用，向导会改用 Win+H 那种语音输入）"),
            Fix = L.T("在打开的「语音」设置里，把「联机语音识别」打开。"),
            Url = "ms-settings:privacy-speech",
            PointGoal = "在这一页把「联机语音识别」（Online speech recognition）开关打开。",
            Why = L.T("打开后，你说话时字会边说边出来（建议，不开也能用）。"),
            Action = L.T("点「打开设置」，向导把「联机语音识别」的开关圈给你，你自己拨一下。"),
            Switches = SpeechSwitches,
        });
        return list;
    }

    /// 给你看的一张单子：✓ 好了；✗ 要弄好；！ 建议
    public static string Describe(IReadOnlyList<SetupCheck> checks, bool first)
    {
        var sb = new System.Text.StringBuilder();
        sb.Append(first ? L.T("第一次用，先看一下这几样准备好没有：") : L.T("检查了一下设置："));
        foreach (var c in checks)
        {
            sb.Append('\n');
            if (!c.Bad) sb.Append("✓ ").Append(c.Name);
            else sb.Append(c.Required ? "✗ " : "！ ").Append(c.Name).Append(L.T("：")).Append(c.Problem);
        }
        if (NextFix(checks) is { } next)
            sb.Append("\n\n").Append(next.Url != null
                ? L.F("点「去打开」：向导打开「{0}」那一页设置，再把要点的开关圈给你看（开关你自己拨）。", next.Name)
                : next.Fix);
        else if (checks.Any(c => c.Bad)) sb.Append("\n\n").Append(checks.First(c => c.Bad).Fix);
        else sb.Append("\n\n").Append(L.T("都准备好了 ✓"));
        return sb.ToString();
    }

    /// 下一样能帮你打开设置页的（先必须的，再建议的）
    public static SetupCheck? NextFix(IReadOnlyList<SetupCheck> checks) =>
        checks.Where(c => c.Bad && c.CanOpen).OrderBy(c => c.Required ? 0 : 1).FirstOrDefault();

    public static bool AllRequiredOk(IReadOnlyList<SetupCheck> checks) => !checks.Any(c => c.Bad && c.Required);

    /// 一步一步带你设置：还没好的几样，必须的在前
    public static List<SetupCheck> Steps(IReadOnlyList<SetupCheck> checks) =>
        checks.Where(c => c.Bad).OrderBy(c => c.Required ? 0 : 1).ToList();

    /// 不开麦克风、很快的再看一眼（等你在设置里拨开关时，每一秒半看一次）。AI 服务那一项用 AIReadyAsync：这里是 null
    public static bool? Quick(SetupCheck c)
    {
        switch (c.Item)
        {
            case SetupItem.Microphone: return Voice.MicrophoneAllowed();
            case SetupItem.Speech: return Voice.OnlineSpeechOn();
            case SetupItem.Capture:
                try
                {
                    var p = Screen.PrimaryScreen!.Bounds.Location;
                    using var bmp = ScreenShot.Grab(new Rectangle(p.X, p.Y, 32, 32));
                    return true;
                }
                catch { return false; }
            default: return null;
        }
    }

    /// 设置页上的一个开关：旁边写的字、开着没有、在屏幕上的位置
    internal sealed record Switch(string Label, bool? On, Rectangle Box);

    /// 在设置窗口里找这几行字旁边的开关（先找关着的）。items 是读到的这个窗口里看得见的东西
    public static Switch? FindSwitch(IReadOnlyList<Item> items, IReadOnlyList<string> labels, float scale)
    {
        var found = MatchSwitches(items, labels, scale);
        return found.FirstOrDefault(f => f.On == false) ?? found.FirstOrDefault(f => f.On == null);
    }

    /// 这几行字旁边看得见的开关（按 labels 的先后，同一个开关只算一次）
    public static List<Switch> MatchSwitches(IReadOnlyList<Item> items, IReadOnlyList<string> labels, float scale)
    {
        static string N(string s) => new string(s.Where(ch => !char.IsWhiteSpace(ch)).ToArray()).ToLowerInvariant();
        static bool? OnOf(Item i) => i.State.Split(", ") is var parts && parts.Contains("on") ? true : parts.Contains("off") ? false : null;
        var toggles = items.Where(i => i.State.Split(", ").Any(p => p is "on" or "off")).ToList();
        var found = new List<Switch>();
        foreach (var label in labels)
        {
            var key = N(label);
            if (key.Length == 0) continue;
            // 开关自己的名字就是那行字
            var own = toggles.FirstOrDefault(t => N(t.Name).Contains(key));
            if (own != null) { found.Add(new Switch(label, OnOf(own), own.Box)); continue; }
            // 那行字是一段文字，开关在它右边、同一行
            foreach (var text in items.Where(i => !toggles.Contains(i) && N(i.Name).Contains(key)))
            {
                int slack = (int)(60 * scale);
                int cy = text.Box.Y + text.Box.Height / 2;
                var near = toggles
                    .Where(t => t.Box.X > text.Box.X && t.Box.Y + t.Box.Height / 2 >= text.Box.Top - slack && t.Box.Y + t.Box.Height / 2 <= text.Box.Bottom + slack)
                    .OrderBy(t => Math.Abs(t.Box.Y + t.Box.Height / 2 - cy)).FirstOrDefault();
                if (near != null) { found.Add(new Switch(label, OnOf(near), near.Box)); break; }
            }
        }
        // 同一个开关可能被好几种写法找到：按位置去重
        return found.GroupBy(f => f.Box).Select(g => g.First()).ToList();
    }
}
