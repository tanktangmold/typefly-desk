using System.Text;
using System.Text.Json.Nodes;

namespace TypeflyGuide;

/// --long-test <目录>：长任务走一遍（和 Mac 的 LongTaskTest.swift 同一套）。模拟的页面 + 假的 AI：不发真的 AI 请求，不点你的窗口。
/// 1. 短 / 长任务分得对  2. 清单、改清单、带走的值、存盘  3. 页面编号：关掉的、挪走的、滚走的
/// 4. 整个流程（第 1 页记下的值在第 3 页用、上传、回到第 2 页、关掉的第 1 页重新打开）  5. 卡住只停一条、跳过  6. 关了再开接着做、结束就删。
/// 4–6 要把提问框摆出来：只在看不见的会话里（SSH）跑，不占你的屏幕。结果写到 <目录>\longtest.txt
internal static class LongTaskTest
{
    private static readonly List<string> lines = new();
    private static int fails, passed;
    private static string outFile = "";

    private static void Check(string what, bool ok, string detail = "")
    {
        if (ok) passed++; else fails++;
        lines.Add($"{(ok ? "PASS" : "FAIL")}  {what}{(!ok && detail.Length > 0 ? "  — " + detail.Replace("\r", "").Replace("\n", " ⏎ ") : "")}");
        Flush();
    }

    private static void Note(string s) { lines.Add("      " + s); Flush(); }

    private static void Flush()
    {
        try { File.WriteAllLines(outFile, lines, new UTF8Encoding(false)); } catch { }
    }

    private static bool Unseen => !Native.OnInputDesktop() || !Environment.UserInteractive;

    public static async Task<int> RunAsync(string[] args)
    {
        var dir = args.Length > 1 ? args[1] : Path.Combine(Path.GetTempPath(), "typefly-long-test");
        Directory.CreateDirectory(dir);
        outFile = Path.Combine(dir, "longtest.txt");
        lines.Add($"Typefly Desk {Program.Version}  {GuideBrain.OsName()}  --long-test");
        L.UseForTest("zh-Hans");   // 下面对的都是中文原文
        var data = Path.Combine(dir, "long-data-" + Guid.NewGuid().ToString("N")[..8]);
        LongTaskState.FolderForTest = data;
        TaskRecord.FolderOverride = Path.Combine(data, "records");
        int sends = HostAI.Sends;
        try
        {
            Classification();
            Checklist();
            await Labels();
            Prompts();
            Language();
            if (Unseen) await Flow(dir, data);
            else Note("第 4–6 部分（整个流程）要把提问框摆出来：这里是你看得见的桌面，没跑（在看不见的会话里跑才测）。");
        }
        catch (Exception e) { Check("测试没出错", false, e.ToString()); }
        finally
        {
            HostAI.FakeForTest = null;
            try { Directory.Delete(data, true); } catch { }
        }
        Check("整个测试没有发过真的 AI 请求", HostAI.Sends == sends, $"{HostAI.Sends - sends}");
        lines.Add(fails == 0 ? $"ALL PASSED ({passed})" : $"{fails} FAILED ({passed} passed)");
        Flush();
        return fails == 0 ? 0 : 1;
    }

    // MARK: 1. 短任务还是长任务

    private static void Classification()
    {
        var shortOnes = new[]
        {
            "关掉 ChatGPT", "把这个调大", "把音量调到 40", "打开蓝牙", "把价格改成 39", "帮我回复这条消息，说明天到", "按这个按钮",
            "ChatGPTを閉じて", "Wi-Fiをオフにして", "文字を大きくして", "close Safari", "make the font bigger", "turn on dark mode",
        };
        var longOnes = new (string Q, bool Files, string Why)[]
        {
            ("参加楽天原資的活动", false, "join"), ("照这个做", false, "follow"), ("看看这个页面写的，帮我弄好", false, "follow"), ("按公告参加", false, "follow"),
            ("按步骤做：先登录再导出", false, "steps"), ("帮我调研一下三家竞品的价格", false, "research"),
            ("このページの通りに設定して", false, "follow"), ("お知らせを読んで対応して", false, "follow"), ("キャンペーンにエントリーして", false, "join"),
            ("follow the instructions on this page", false, "follow"), ("do what this announcement says", false, "follow"),
            ("research the best budget laptops", false, "research"), ("总结一下", true, "file"),
        };
        var wrongShort = shortOnes.Where(q => LongTask.Reason(q, false) != null).ToList();
        Check($"短任务（{shortOnes.Length} 句，中日英）都不当成长任务", wrongShort.Count == 0, string.Join(" / ", wrongShort));
        var wrongLong = longOnes.Where(x => LongTask.Reason(x.Q, x.Files) != x.Why).Select(x => $"{x.Q} → {LongTask.Reason(x.Q, x.Files) ?? "short"}").ToList();
        Check($"长任务（{longOnes.Length} 句：照着做、按公告、参加活动、调研、按步骤、放了文件）都认得出，原因也对", wrongLong.Count == 0, string.Join(" / ", wrongLong));
        Check("粘了一大段说明（300 字以上）是长任务", LongTask.Reason(new string('字', 320), false) == "long text");
    }

    // MARK: 2. 清单、改清单、带走的值、存盘

    private static JsonObject ItemJson(string where, string what, string doneWhen, string page, string[] gives, string[] takes, string upload) => new()
    {
        ["where"] = where, ["what"] = what, ["done_when"] = doneWhen, ["page"] = page,
        ["gives"] = new JsonArray(gives.Select(x => (JsonNode?)JsonValue.Create(x)).ToArray()),
        ["takes"] = new JsonArray(takes.Select(x => (JsonNode?)JsonValue.Create(x)).ToArray()), ["upload"] = upload,
    };

    private static JsonObject Split(string summary, params JsonObject[] items) =>
        new() { ["items"] = new JsonArray(items.Select(x => (JsonNode?)x).ToArray()), ["summary"] = summary };

    private static void Checklist()
    {
        var none = Array.Empty<string>();
        var (items, summary) = LongSplitter.Parse(Split("12 月 31 日截止",
            ItemJson("公告最下面「立即报名」", "打开报名页", "报名页打开", "页面1", new[] { "活动编号" }, none, ""),
            ItemJson("", "", "x", "", none, none, ""),
            ItemJson("报名表", "填活动编号", "编号填好", "页面3", none, new[] { "活动编号" }, "营业执照")));
        Check("拆清单的回答：空的那条去掉，页面、带走的值、要用的值、上传都在", items.Count == 2 && items[0].Page == "页面1"
              && items[0].Gives.SequenceEqual(new[] { "活动编号" }) && items[1].Takes.SequenceEqual(new[] { "活动编号" }) && items[1].Upload == "营业执照"
              && summary == "12 月 31 日截止", string.Join(" ", items));
        var edited = LongTask.ParseEdited("1. 去哪里：公告最下面「立即报名」 | 做什么：打开报名页 | 做成什么样：报名页打开\r\n☐ 报名表 | 填店铺名\n看一眼活动规则\n\n", items);
        Check("改清单：一行一条，编号、勾、「去哪里：」去掉；原来那条的页面、值照旧；加的那行也在", edited.Count == 3
              && edited[0].Place == "公告最下面「立即报名」" && edited[0].Action == "打开报名页" && edited[0].DoneWhen == "报名页打开"
              && edited[0].Gives.SequenceEqual(new[] { "活动编号" }) && edited[1].Place == "报名表" && edited[1].Action == "填店铺名" && edited[2].Action == "看一眼活动规则",
              string.Join(" ", edited));
        var v = LongTask.Values("找到了 ✓「活动编号」=CP-2026-0415；报名页打开了", new[] { "活动编号" });
        var v2 = LongTask.Values("Campaign code: AB12, done", new[] { "Campaign code" });
        Check("带走的值：「活动编号」=CP-2026-0415、Campaign code: AB12", v.Count > 0 && v[0].Name == "活动编号" && v[0].Value == "CP-2026-0415" && v2.Count > 0 && v2[0].Value == "AB12",
              string.Join(" ", v.Concat(v2)));
        var capped = LongTask.Cap(new string('あ', 40_000) + "入口はこちら");
        Check("原文截到 3 万字：开头、结尾都留（入口常在最下面）", capped.Length < 30_100 && capped.EndsWith("入口はこちら") && capped.Contains("中间省略"));
        var src = string.Join("\n", Enumerable.Range(1, 200).Select(i => $"第{i}段：普通的说明文字，和任务无关。")) + "\n报名入口：点「立即报名」\n活动编号 CP-9";
        var ex = LongTask.Excerpt(src, new LongItem("立即报名", "打开报名入口", ""), 400);
        Check("跟这一条有关的原文：长文里挑出报名入口那段", ex.Contains("立即报名") && ex.Length <= 500, ex);

        // 存盘、接着做
        var l = new LongTaskState { Goal = "参加活动", Source = "原文", Items = items, Started = true };
        l.Items[0].Done = true;
        l.Labels.Add(new LongLabel { Url = "https://a.test/1", Anchor = "第三章", Fraction = 0.4, ListPage = 3 });
        l.SetValue("活动编号", "CP-1");
        l.Save();
        var back = LongTaskState.Load();
        Check("存盘再读：清单、勾、页面编号和看到哪、值、从第 2 条接着做", back != null && back.Items.Count == 2 && back.Items[0].Done && back.FirstOpen == 1
              && back.Labels[0].Anchor == "第三章" && back.Labels[0].ListPage == 3 && Math.Abs(back.Labels[0].Fraction - 0.4) < 0.001
              && back.Value("活动编号") == "CP-1" && back.Label("页面1") != null);
        l.When = DateTime.UtcNow.AddDays(-16);
        l.Save();
        Check("正在做的任务按最后存盘计时，不会因为两周前开始而消失", LongTaskState.Load() is { } fresh && DateTime.UtcNow - fresh.When < TimeSpan.FromSeconds(10));
        var disk = JsonNode.Parse(File.ReadAllText(LongTaskState.FilePath))!.AsObject();
        disk["when"] = DateTime.UtcNow.AddDays(-16).ToString("o");
        File.WriteAllText(LongTaskState.FilePath, disk.ToJsonString());
        Check("真正过期的检查点不能恢复", LongTaskState.Load() == null);
        var win = new LongLabel { Kind = "window" };
        l.Labels.Add(win);
        Check("同号按类型解析，未知类型和歧义裸编号不能执行", l.Label("Window #1")?.Kind == "window" && l.Label("页面1")?.Kind == "page"
              && l.Label("file 1") == null && l.Label("1") == null && l.Label("unknown1") == null);
        l.Labels = new List<LongLabel> { win };
        Check("老版本裸编号仅在唯一时可用", l.Label("#1")?.Kind == "window");
        l.Items[1].Done = true;
        l.Save();
        Check("都打勾了的不再拿出来（文件也删了）", LongTaskState.Load() == null && !File.Exists(LongTaskState.FilePath));
        if (back == null) return;
        var goal = LongTask.ItemGoal(back, 1, "", new[] { @"C:\放进来\营业执照.png" });
        Check("给 AI 的一条：只做第 2 条、清单、要用的值、上传（带文件的完整路径）、页面编号和看到哪", goal.Contains("Do ONLY item 2 of 2") && goal.Contains("活动编号 = CP-1")
              && goal.Contains("uploads a file: 营业执照") && goal.Contains(@"full path: C:\放进来\营业执照.png") && goal.Contains("页面1") && goal.Contains("list page 3") && goal.Contains("第三章"), goal);
        Check("看你要什么时不看原文那段（原文里的「送信」不算你说的）", LongTask.Without(goal) == "参加活动");
        // 清单里「用」那一格写成了值本身（AI 偶尔会）：照写的用，不说「还没找到」
        back.Items[1].Takes = new List<string> { "CP-2026-0415" };
        var literal = LongTask.ItemGoal(back, 1);
        Check("「用」那一格写的是值本身时：照写的用，不当成没找到的名字", literal.Contains("\"CP-2026-0415\" (use it as written)") && !literal.Contains("CP-2026-0415 = (not found yet)"));
        var card = LongTask.ChecklistText(new LongTaskState { Origin = "页面「公告」", SourceChars = 1234, Items = edited });
        Check("清单给你看的样子：先读完了（出处、字数）、拆成几条、去哪里 / 做什么 / 做成什么样、记下", card.Contains("先读完了：页面「公告」（1234 字）") && card.Contains("拆成 3 条：")
              && card.Contains("☐ 1. 去哪里：公告最下面「立即报名」 · 做什么：打开报名页 · 做成什么样：报名页打开") && card.Contains("记下：活动编号"), card);
    }

    // MARK: 3. 页面编号：关掉的、挪走的、滚走的

    private static async Task Labels()
    {
        var urls = new Dictionary<long, string> { [11] = "https://shop.test/notice/1", [13] = "https://shop.test/entry", [14] = "https://shop.test/other" };
        var revealed = new List<string>();
        var env = new LongEnv
        {
            Windows = () => urls.Keys.OrderBy(k => k).Select(k => (IntPtr)k).ToList(),
            Url = w => Task.FromResult(urls.GetValueOrDefault((long)w, "")),
            Pid = _ => 77,
            Reveal = (_, a) => { revealed.Add(a); return Task.FromResult(true); },
            ScrollTo = (_, _) => Task.FromResult(true),
        };
        var a = new LongLabel { N = 1, Url = "https://shop.test/notice/1", Window = 11, Pid = 77 };
        var b = new LongLabel { N = 2, Url = "https://shop.test/entry", Window = 12, Pid = 77, Anchor = "参加条件" };
        var cur = (IntPtr)14;
        Check("还开着、窗口号没变：找到它（不重新打开）", await LongPages.MoveAsync(a, cur, env) == LongMove.To((IntPtr)11, true));
        urls.Remove(11);   // 你把页面1关掉了
        Check("关掉了：重新打开它的网址", await LongPages.MoveAsync(a, cur, env) == LongMove.Reopen("https://shop.test/notice/1"));
        // 页面2 记的是窗口 12，你把它拖到了另一个窗口（现在是 13）：按网址找，不信旧窗口号
        Check("挪到别的窗口了：按网址找到（不信旧窗口号）", await LongPages.MoveAsync(b, cur, env) == LongMove.To((IntPtr)13, true));
        Check("就在这一页：不动", await LongPages.MoveAsync(b, (IntPtr)13, env) == LongMove.Stay);
        var c = new LongLabel { N = 3, Url = "https://shop.test/form", Title = "申请表", Pid = 77 };
        var tabEnv = new LongEnv
        {
            Windows = env.Windows, Url = env.Url, Title = _ => "别的标题", Pid = _ => 77,
            PressTab = (w, t) => Task.FromResult((long)w == 14 && t == "申请表"), Reveal = env.Reveal, ScrollTo = env.ScrollTo,
        };
        Check("在一个窗口的另一个标签里：按那个标签", await LongPages.MoveAsync(c, (IntPtr)13, tabEnv) == LongMove.Tab((IntPtr)14, "申请表"));
        // 浏览器扩展说这个网址开在一个没显示着的标签里：换到那个标签（不新开）
        var extEnv = new LongEnv { Windows = env.Windows, Url = env.Url, Pid = _ => 77, ActivateUrl = u => Task.FromResult(u.EndsWith("/form") ? (IntPtr)13 : IntPtr.Zero) };
        Check("扩展按网址在没显示着的标签里找到：换到那个标签，不重新打开", (await LongPages.MoveAsync(c, (IntPtr)14, extEnv)).Kind == "tab");
        Check("同标题的标签切换成功不等于到达指定网址", !await LongPages.MatchesAsync(c, cur, tabEnv));
        Check("网址只允许主机名大小写和默认端口差异，不能混用路径、查询、片段、协议",
              LongPages.SameUrl("https://SHOP.test:443/form?q=A#first", "https://shop.test/form?q=A#first")
              && !LongPages.SameUrl("https://shop.test/Form", "https://shop.test/form")
              && !LongPages.SameUrl("https://shop.test/app#doc-A", "https://shop.test/app#doc-B")
              && !LongPages.SameUrl("https://shop.test/?id=AB", "https://shop.test/?id=ab")
              && !LongPages.SameUrl("http://shop.test/", "https://shop.test/")
              && LongPages.NormalAddress("shop.test/entry") == "https://shop.test/entry" && LongPages.NormalAddress("搜索 一些 字") == "");
        var duplicate = new LongLabel { Kind = "window", Title = "Untitled", Window = 14, Pid = 77 };
        var namedEnv = new LongEnv { Title = _ => "Untitled", Pid = w => (long)w == 15 ? 78u : 77u };
        Check("同标题窗口必须与保存的进程和窗口一致", await LongPages.MatchesAsync(duplicate, cur, namedEnv)
              && !await LongPages.MatchesAsync(duplicate, (IntPtr)13, namedEnv) && !await LongPages.MatchesAsync(duplicate, (IntPtr)15, namedEnv));
        Check("恢复时快照不随正在看的标签改变", c.Snapshot().Pid == 77 && c.Snapshot().N == 3 && !ReferenceEquals(c.Snapshot().Expanded, c.Expanded));
        var path = Path.Combine(Path.GetTempPath(), $"long-test-{Environment.ProcessId}.txt");
        File.WriteAllText(path, "x");
        var f = new LongLabel { Kind = "file", N = 1, Path = path };
        Check("文件也编号（文件1）；关掉了重新打开那个文件", f.Tag == "文件1" && await LongPages.MoveAsync(f, cur, env) == LongMove.Reopen(path));
        var fileEnv = new LongEnv { Windows = () => new List<IntPtr> { (IntPtr)21, (IntPtr)22 }, Title = w => (long)w == 22 ? Path.GetFileName(path) + " - 记事本" : "别的", Pid = _ => 5 };
        Check("只有文件名相同，不是打开了正确路径的证据", !await LongPages.MatchesAsync(f, (IntPtr)22, fileEnv));
        fileEnv.Url = _ => Task.FromResult(new Uri(path).AbsoluteUri);
        Check("浏览器展示的本地文件按 file: 完整路径确认", await LongPages.MatchesAsync(f, (IntPtr)22, fileEnv));
        fileEnv.Url = _ => Task.FromResult("");
        fileEnv.Path = w => (long)w == 22 ? path : "";
        Check("有完整路径时才自动找回文件", await LongPages.MoveAsync(f, cur, fileEnv) == LongMove.To((IntPtr)22, true));
        try { File.Delete(path); } catch { }
        // 看到哪：最上面那行字、列表第几页、展开了哪块
        var s = new LongLabel();
        var items = new List<Item>
        {
            new(1, "button", "検索", new Rectangle(0, 200, 40, 20), "", true, IntPtr.Zero),
            new(2, "text", "第3章 参加条件について", new Rectangle(0, 260, 200, 20), "", false, IntPtr.Zero),
            new(3, "text", "下のほうの段落", new Rectangle(0, 500, 200, 20), "", false, IntPtr.Zero),
            new(4, "button", "注意事項", new Rectangle(0, 300, 20, 20), "expanded", true, IntPtr.Zero),
            new(5, "button", "よくある質問", new Rectangle(0, 340, 20, 20), "collapsed", true, IntPtr.Zero),
        };
        LongPages.Spot(s, items, 100, "https://shop.test/list?page=4", 0.35);
        Check("记下看到哪：最上面那行字、滚到 35%、列表第 4 页、展开的「注意事項」", s.Anchor == "第3章 参加条件について" && s.ListPage == 4
              && s.Expanded.SequenceEqual(new[] { "注意事項" }) && Math.Abs(s.Fraction - 0.35) < 0.001, s.ForAi);
        Check("只露出字的才按：「もっと見る」「展开」「Read more」算，「送信」「購入する」「次へ」不算",
              new[] { "もっと見る", "展开", "Read more", "続きを読む ▼", "显示更多" }.All(LongGather.IsExpandWord)
              && !new[] { "送信", "購入する", "次へ", "申請する", "Delete", "More options and settings" }.Any(LongGather.IsExpandWord));
        // 读不到整页时：滚着认字，到没有新字为止
        LongGather.ScreensForTest = new List<List<string>> { new() { "第一屏", "共通の行" }, new() { "共通の行", "第二屏" }, new() { "第二屏", "最下面：エントリーはこちら" }, new() { "最下面：エントリーはこちら" }, new() };
        var read = await LongGather.ScrollReadAsync(IntPtr.Zero, CancellationToken.None);
        LongGather.ScreensForTest = null;
        Check("读不到整页时滚着认字：读到最下面，重复的行不重复记", read == "第一屏\n共通の行\n第二屏\n最下面：エントリーはこちら", read);
    }

    // MARK: 提示词

    private static void Prompts()
    {
        Check("AI 第一眼可以说「这是长任务」：格式里有 long_task，规则说只在还没做过步骤、要先读一大段字时用",
              GuideBrain.Schema().ToJsonString().Contains("\"long_task\"") && GuideBrain.System.Contains("- long_task: ONLY when no steps are done yet"));
        var inItem = GuideBrain.SystemFor(GuideMode.Goal, "", "参加活动" + LongTask.Mark + "…)", new List<Item>());
        var fresh = GuideBrain.SystemFor(GuideMode.Goal, "", "参加活动", new List<Item>());
        Check("已经在做清单里的一条了：不再给 AI 那条 long_task 规则；短任务的提示词里有", !inItem.Contains("- long_task:") && fresh.Contains("- long_task:"));
        Check("「帮我做」的计划也能说是长任务（long）", GuidePlanner.Schema().ToJsonString().Contains("\"long\"") && GuidePlanner.System.Contains("- long: true when"));
        Check("拆清单的提示词：「用」那一格只写名字（照前面「记下」的名字抄），不写值本身；付款、发送、最后提交留给你",
              LongSplitter.Rules.Contains("Write only the NAME, copied exactly from the gives of an earlier item; never the value itself")
              && LongSplitter.Rules.Contains("Paying, sending, final submitting and signing in stay with the user"));
    }

    // MARK: 你用什么语言问，就用什么语言回答（和 Mac 的 UserLanguageTest 同一套；Windows 不朗读，没有「念之前去掉外文」那几条）

    private static void Language()
    {
        var cases = new (string Text, string? Want)[]
        {
            ("参加楽天原資的活动", "zh-CN"), ("帮我把音量调小一点", "zh-CN"), ("参加ポイント原資キャンペーン的活动", "zh-CN"), ("エントリーボタン", "ja-JP"), ("音量を少し下げて", "ja-JP"), ("このお知らせの通りに参加して", "ja-JP"),
            ("Turn the volume down a little", "en-US"), ("볼륨 좀 줄여 줘", "ko-KR"), ("Baja el volumen, por favor", "es-ES"), ("好", null), ("ok", null),
            ("yes", null), ("Сделай звук потише", "ru-RU"), ("ลดเสียงลงหน่อย", "th-TH"), ("Mach bitte die Lautstärke etwas leiser", "de-DE"),
            ("Baisse un peu le volume s'il vous plaît", "fr-FR"), ("Abaixe o volume um pouco, por favor, não está bom", "pt-BR"), ("Hãy giảm âm lượng giúp tôi", "vi-VN"),
        };
        var wrong = cases.Where(c => UserLanguage.Detect(c.Text) != c.Want).Select(c => $"{c.Text} → {UserLanguage.Detect(c.Text) ?? "null"}").ToList();
        Check($"认你说的语言（{cases.Length} 句：中、日、英、韩、西、俄、泰、德、法、葡、越；「好」「ok」「yes」太短不算）", wrong.Count == 0, string.Join(" / ", wrong));
        // 中国人看日文页面：用中文问 → 一直是中文，屏幕上的日文不改它
        UserLanguage.ResetForTest();
        UserLanguage.Note("参加楽天原資的活动");
        Check("中国人看日文页面、用中文问：一直是中文", UserLanguage.Current == "zh-CN", UserLanguage.Current);
        Check("给 AI 的规则说的是简体中文；按钮名照原文放在「」里，旁边的话用你的语言", UserLanguage.Rule.Contains("the user speaks Simplified Chinese")
              && UserLanguage.Rule.Contains("in their original form inside 「」") && UserLanguage.Rule.Contains("even when the screen, the web page, a file, the task text or the checklist is in another language"));
        Check("「好的」用你的语言（中文）", ReplyTone.Yes("smooth", UserLanguage.Current) == "好的。");
        // 日本人：全程日语
        UserLanguage.Note("このお知らせの通りに参加して");
        Check("日本人用日语问：换成日语", UserLanguage.Current == "ja-JP" && UserLanguage.Rule.Contains("speaks Japanese") && ReplyTone.Yes("smooth", UserLanguage.Current) == "はい。");
        // 英语
        UserLanguage.Note("Join the campaign in this announcement");
        Check("用英语问：换成英语", UserLanguage.Current == "en-US" && UserLanguage.Rule.Contains("speaks English") && ReplyTone.Yes("smooth", UserLanguage.Current) == "OK.");
        // 短的「好」「ok」不改语言
        UserLanguage.Note("好");
        UserLanguage.Note("ok");
        Check("短短一句「好」「ok」不换语言", UserLanguage.Current == "en-US");
        Check("规则只加一次", UserLanguage.WithRule(UserLanguage.WithRule("x")).Split("Language: the user speaks").Length == 2);
        UserLanguage.ResetForTest();
        Check("还没说过话：按界面语言（测试里是简体中文）", UserLanguage.Current == "zh-CN", UserLanguage.Current);
    }

    // MARK: 4–6. 整个流程（看不见的会话里）

    private sealed record Page(string Url, string Title, string Text);

    private static async Task<bool> Until(double seconds, Func<bool> cond)
    {
        var end = DateTime.UtcNow.AddSeconds(seconds);
        while (DateTime.UtcNow < end)
        {
            if (cond()) return true;
            await Task.Delay(50);
        }
        return cond();
    }

    private static JsonObject Step(string say, string kind, bool done = false, string text = "", string field = "", int target = -1) => new()
    {
        ["say"] = say, ["target_id"] = target, ["x"] = -1, ["y"] = -1, ["kind"] = kind, ["scroll"] = "", ["choose"] = "", ["text"] = text, ["command"] = "",
        ["confirm"] = "", ["done"] = done, ["open_url"] = "", ["field"] = field, ["find"] = "", ["options"] = new JsonArray(), ["expect"] = "",
        ["to_id"] = -1, ["to_x"] = -1, ["to_y"] = -1, ["progress"] = -1, ["then"] = new JsonArray(),
    };

    private static async Task Flow(string dir, string data)
    {
        var g = Guide.Shared;
        var panel = g.PanelForTest;
        var tmp = Path.Combine(dir, "long-files-" + Guid.NewGuid().ToString("N")[..8]);
        Directory.CreateDirectory(tmp);

        // 模拟的三页：长公告（入口、活动编号在最下面）、入口页、申请表
        var filler = string.Join("\n", Enumerable.Range(1, 60).Select(i => $"第{i}項：店舗運営に関する一般的なご案内です。本キャンペーンとは関係ありません。"));
        var pages = new[]
        {
            new Page("https://shop.test/notice/2026", "お知らせ一覧", "【重要】ポイント原資キャンペーンのご案内\n" + filler
                     + "\n参加方法\nキャンペーン番号：CP-2026-0415\n下の「エントリーはこちら」から申請フォームへ進み、キャンペーン番号と店舗画像を登録してください。\nエントリーはこちら"),
            new Page("https://shop.test/entry", "エントリー画面", "エントリー画面\n注意事項：締切は12月31日です。\n申請フォームを開く"),
            new Page("https://shop.test/form", "申請フォーム", "申請フォーム\nキャンペーン番号\n店舗画像\n確認する"),
        };
        Page PageOf(string u) => pages.FirstOrDefault(p => p.Url == u) ?? pages[0];

        // 假的任务窗口（一个不存在的窗口句柄：向导不会碰到你的任何窗口）、假的截图、不真的点
        var task = (IntPtr)0x7E57_0001;
        Guide.FakeWindowsForTest = true;
        Guide.FakeActionsForTest = true;
        ScreenShot.FakeForTest = (_, _) =>
        {
            var bmp = new Bitmap(600, 500);
            using (var gr = Graphics.FromImage(bmp)) gr.Clear(Color.White);
            return new Shot(bmp, new Rectangle(60, 60, 600, 500), 1f);
        };
        g.AutoVoice = false;
        g.AutoAnswers = "（测试）";   // 清单摆出来以后等测试点「开始」（不管你设的「不回的时候」）
        g.AutoSeconds = 3600;

        // 模拟的浏览器：一个窗口，几个标签（开过的页），现在在哪一页
        var cur = pages[0].Url;
        var tabs = new List<string> { pages[0].Url };
        var opened = new List<string>();
        var revealed = new List<string>();
        var moves = new List<(string Tag, LongMove Move)>();
        Guide.OpenPageForTest = u =>
        {
            opened.Add(u); cur = u;
            if (!tabs.Contains(u)) tabs.Add(u);
            return task;
        };
        LongGather.PageForTest = _ => PageOf(cur).Text;
        LongGather.ExpandedForTest = new List<string> { "もっと見る" };
        LongEnv.Test = new LongEnv
        {
            Windows = () => new List<IntPtr> { task },
            Url = _ => Task.FromResult(cur),
            Title = _ => PageOf(cur).Title,
            Pid = _ => 77,
            PressTab = (_, t) =>
            {
                var p = pages.FirstOrDefault(x => x.Title == t);
                if (p == null || !tabs.Contains(p.Url)) return Task.FromResult(false);
                cur = p.Url;
                return Task.FromResult(true);
            },
            Reveal = (_, a) => { revealed.Add(a); return Task.FromResult(true); },
            ScrollTo = (_, _) => Task.FromResult(true),
        };
        Guide.OnLongMoveForTest = (mv, tag) =>
        {
            moves.Add((tag, mv));
            // 回到页面2 的时候，你顺手把页面1（公告）那个标签关掉了
            if (tag == "页面2" && mv.Kind == "tab") tabs.Remove(pages[0].Url);
        };
        // 屏幕上的东西：跟着现在这一页（最上面那行字 = 看到哪）
        Guide.ItemsForTest = _ =>
        {
            var p = PageOf(cur);
            var list = new List<Item>
            {
                new(1, "button", "検索", new Rectangle(80, 10, 50, 20), "", true, task),
                new(2, "text", p.Title + "：いま読んでいる所", new Rectangle(80, 60, 300, 20), "", false, task),
            };
            int i = 0;
            foreach (var line in p.Text.Split('\n').Where(x => x.Length > 0).Take(12))
                list.Add(new Item(10 + i, "text", line, new Rectangle(80, 100 + 24 * i++, 400, 20), "", false, task));
            if (cur == pages[0].Url) list.Add(new Item(40, "link", "エントリーはこちら", new Rectangle(80, 420, 120, 20), "", true, task));
            if (cur == pages[2].Url) list.Add(new Item(41, "edit", "キャンペーン番号", new Rectangle(80, 440, 200, 22), "", true, task));
            return list;
        };

        // 假的 AI：按要的格式回答（拆清单、下一步、计划、自评分、交接）；记下每次收到的话
        var splits = new Queue<JsonObject>();
        var steps = new Queue<JsonObject>();
        var messages = new List<(string System, string User)>();
        HostAI.FakeForTest = (system, user, schema) =>
        {
            messages.Add((system, user));
            var need = (schema["required"] as JsonArray)?.Select(x => x?.GetValue<string>() ?? "").ToList() ?? new List<string>();
            if (need.Contains("items")) return splits.Count > 0 ? splits.Dequeue() : Split("", ItemJson("", "（测试）没有清单", "", "", Array.Empty<string>(), Array.Empty<string>(), ""));
            if (need.Contains("target_id")) return steps.Count > 0 ? steps.Dequeue() : Step("（测试）没有下一步了", "open", done: true);
            if (need.Contains("plan"))
                return new JsonObject { ["plan"] = new JsonArray(), ["questions"] = new JsonArray(), ["changes"] = new JsonArray(), ["route"] = "", ["output"] = "", ["long"] = false };
            if (need.Contains("score")) return new JsonObject { ["score"] = 95, ["reason"] = "（测试）都对上了。", ["missing"] = "" };
            if (need.Contains("verdict"))
                return new JsonObject { ["verdict"] = "continue", ["percent"] = 10, ["reason"] = "（测试）一直在点检索。", ["done"] = "", ["left"] = "", ["summary"] = "S" };
            return new JsonObject { ["description"] = "（测试）" };
        };
        string Message(string marker) => messages.Select(m => m.User).FirstOrDefault(u => u.Contains(marker)) ?? "";
        void Ask(string q, GuideMode mode, JsonObject? split, params JsonObject[] answers)
        {
            if (g.Active) g.End();
            g.Close();
            splits.Clear(); steps.Clear(); messages.Clear();
            if (split != null) splits.Enqueue(split);
            foreach (var s in answers) steps.Enqueue(s);
            g.ModeOverride = mode;
            g.OnlyWindow = task;
            g.Start();
            panel.SetFieldTextForTest(q);
            panel.PressEnterForTest();
        }
        var none = Array.Empty<string>();
        try
        {
            // ---------- 4. 整个长任务 ----------
            bool checklistShown = false;
            Guide.OnLongChecklistForTest = () => checklistShown = true;
            Ask("参加ポイント原資キャンペーン的活动", GuideMode.Goal, Split("キャンペーン番号 CP-2026-0415、入口はお知らせ最下部、締切 12/31",
                    ItemJson("お知らせの一番下「エントリーはこちら」", "キャンペーン番号を控えてエントリー画面を開く", "エントリー画面が開く", "页面1", new[] { "キャンペーン番号" }, none, ""),
                    ItemJson("エントリー画面「申請フォームを開く」", "申請フォームを開く", "申請フォームが開く", "页面2", none, none, ""),
                    ItemJson("申請フォーム", "キャンペーン番号を入力", "番号が入っている", "页面3", none, new[] { "キャンペーン番号" }, ""),
                    ItemJson("申請フォーム「店舗画像」", "店舗画像をアップロード", "画像が選ばれている", "页面3", none, none, "店舗画像"),
                    ItemJson("エントリー画面", "注意事項（締切）を確認", "締切を確認した", "页面2", none, none, ""),
                    ItemJson("お知らせ", "お知らせに戻って参加方法をもう一度確認", "参加方法が見える", "页面1", none, none, "")),
                Step("エントリー画面を開く", "open_page", text: "https://shop.test/entry"),
                Step("「キャンペーン番号」=CP-2026-0415；エントリー画面を開いた", "open", done: true),
                Step("申請フォームを開く", "open_page", text: "https://shop.test/form"),
                Step("申請フォームが開いた", "open", done: true),
                Step("キャンペーン番号を入力", "type", text: "CP-2026-0415", field: "キャンペーン番号", target: 41),
                Step("番号を入力した", "open", done: true),
                Step("店舗画像を選んだ", "open", done: true),
                Step("締切は12月31日", "open", done: true),
                Step("参加方法が見える", "open", done: true));
            Check("任务窗口是测试用的假窗口（不是你的窗口）", await Until(2, () => g.TaskWindowForTest == task), g.TaskWindowForTest.ToString());
            if (g.TaskWindowForTest != task) return;
            var buttons3 = new[] { "开始", "改清单", "看原文" };
            Check("长任务：读完、拆成清单、摆出来（开始 / 改清单 / 看原文）", await Until(10, () => checklistShown && panel.CardTitlesForTest.SequenceEqual(buttons3)),
                  panel.CurrentMessage + " | " + string.Join(",", panel.CardTitlesForTest));
            var l = g.LongForTest;
            Check("先读完：原文里有最下面的入口和活动编号（不读到底就看不到的）", l != null && l.Source.Contains("エントリーはこちら") && l.Source.Contains("CP-2026-0415"),
                  l == null ? "null" : l.Source[^Math.Min(200, l.Source.Length)..]);
            Check("原文和出处存下来；只按了只露出字的「もっと見る」", l != null && l.Origin.Contains("お知らせ一覧") && l.Labels.Count > 0 && l.Labels[0].Expanded.SequenceEqual(new[] { "もっと見る" })
                  && File.Exists(LongTaskState.FilePath), l?.Origin ?? "");
            Check("拆清单那次 AI 拿到的是原文和你的要求", Message("<source>").Contains("エントリーはこちら") && Message("<source>").Contains("参加ポイント原資"));
            Check("当前这一页编成「页面1」（网址记下）", l != null && l.Labels.Count > 0 && l.Labels[0].Tag == "页面1" && l.Labels[0].Url == pages[0].Url);
            var card = panel.CurrentMessage;
            Check("清单上：去哪里、做什么、做成什么样、页面、要记下的值、要上传的", card.Contains("去哪里：お知らせの一番下") && card.Contains("做什么：キャンペーン番号を控えて")
                  && card.Contains("做成什么样：エントリー画面が開く") && card.Contains("页面3") && card.Contains("记下：キャンペーン番号") && card.Contains("上传：店舗画像"), card);
            try
            {
                for (int i = 0; i < 40; i++) { Application.DoEvents(); await Task.Delay(20); }
                using var bmp = new Bitmap(panel.Width, panel.Height);
                panel.DrawToBitmap(bmp, new Rectangle(Point.Empty, panel.Size));
                bmp.Save(Path.Combine(dir, "long-checklist.png"), System.Drawing.Imaging.ImageFormat.Png);
                Note("清单面板画成了图：long-checklist.png");
            }
            catch (Exception e) { Note("清单面板没画成图：" + e.GetType().Name); }
            // 改清单：放进框里、原样回车，清单还是 6 条
            panel.ClickButtonForTest("改清单");
            Check("改清单：一行一条放进框里", panel.FieldText.Replace("\r", "").Split('\n').Length == 6, panel.FieldText);
            panel.PressEnterForTest();
            Check("改完回车：清单还在（6 条）", await Until(3, () => panel.CardTitlesForTest.FirstOrDefault() == "开始") && g.LongForTest?.Items.Count == 6);
            panel.ClickButtonForTest("看原文");
            Check("看原文：原文开头和出处，能回到清单", panel.CurrentMessage.Contains("【重要】ポイント原資キャンペーンのご案内") && panel.CurrentMessage.Contains("出处：页面「お知らせ一覧」")
                  && panel.CardTitlesForTest.SequenceEqual(new[] { "回到清单" }), panel.CurrentMessage);
            panel.ClickButtonForTest("回到清单");
            panel.ClickButtonForTest("开始");
            Check("第 1 条做好：打勾，记下「キャンペーン番号」= CP-2026-0415；新开的入口页编成页面2", await Until(15, () => g.LongForTest?.Items[0].Done == true)
                  && g.LongForTest?.Value("キャンペーン番号") == "CP-2026-0415" && g.LongForTest?.Label("页面2")?.Url == pages[1].Url,
                  string.Join(" ", g.LongForTest?.Values.Select(v => v.ToString()) ?? none) + " | " + panel.CurrentMessage);
            Check("每一条只发这一条（第 1/6 条），带着这条的原文", Message("Do ONLY item 1 of 6").Contains("エントリーはこちら"));
            Check("第 4 条要上传，还没放文件：请你把文件拖进来", await Until(20, () => panel.CardTitlesForTest.SequenceEqual(new[] { "继续", "跳过这条" })), panel.CurrentMessage);
            var m3 = Message("Do ONLY item 3 of 6");
            Check("第 3 条（页面3 的申请表）拿到第 1 条在页面1 记下的值", m3.Contains("キャンペーン番号 = CP-2026-0415") && m3.Contains("页面3"), m3[..Math.Min(600, m3.Length)]);
            Check("第 3 条（填编号）做好打勾", g.LongForTest?.Items[2].Done == true);
            var photo = Path.Combine(tmp, "店舗画像.txt");
            File.WriteAllText(photo, "（测试）店舗画像の代わりのファイル");
            g.AddFilesForTest(new[] { photo });
            await Task.Delay(300);
            panel.ClickButtonForTest("继续");
            var m4ok = await Until(12, () => g.LongForTest?.Items[3].Done == true);
            var m4 = Message("Do ONLY item 4");
            Check("放了文件点「继续」：第 4 条带着文件走原来的上传路（上传那条规则、放入文件那段、文件的完整路径都在）", m4ok && m4.Contains(Attachments.StartMark)
                  && m4.Contains("full path: " + photo) && messages.Any(m => m.System.Contains("To upload a file")), m4[..Math.Min(500, m4.Length)]);
            Check("第 5 条回到页面2：在开着的标签里找到它（按标签，不新开窗口），滚回上次看到的地方", await Until(12, () => g.LongForTest?.Items[4].Done == true || g.LongForTest == null)
                  && moves.Any(m => m.Tag == "页面2" && m.Move.Kind == "tab") && opened.Count <= 3 && revealed.Contains("エントリー画面：いま読んでいる所")
                  && Message("Do ONLY item 5").Contains("went back to 页面2"), $"{string.Join(",", moves)} opened {string.Join(",", opened)} revealed {string.Join(",", revealed)}");
            var all = await Until(15, () => g.LongForTest == null && panel.CurrentMessage.Contains("长任务做完了"));
            Check("第 6 条回到页面1：它被关掉了，重新打开那个网址，滚回看到的地方", moves.Any(m => m.Tag == "页面1" && m.Move == LongMove.Reopen(pages[0].Url))
                  && opened.LastOrDefault() == pages[0].Url && opened.Count == 3 && revealed.Contains("お知らせ一覧：いま読んでいる所"),
                  $"{string.Join(",", moves)} opened {string.Join(",", opened)} revealed {string.Join(",", revealed)}");
            Check("都做完：结果里有每一条和记下的值", all && panel.CurrentMessage.Contains("✓ 6.") && panel.CurrentMessage.Contains("キャンペーン番号 = CP-2026-0415"), panel.CurrentMessage);
            Check("做完以后：清单、原文、页面编号和看到哪都删掉了", !File.Exists(LongTaskState.FilePath));

            // ---------- 5. 一条卡住只停这一条，跳过 ----------
            Guide.HardStopForTest = 1;
            cur = pages[0].Url;
            Ask("按公告参加", GuideMode.Goal, Split("", ItemJson("公告", "找入口", "入口页", "", none, none, ""), ItemJson("入口页", "看条件", "条件", "", none, none, "")),
                Step("点「検索」", "open", target: 1),
                Step("条件を見た", "open", done: true));
            await Until(8, () => panel.CardTitlesForTest.FirstOrDefault() == "开始");
            panel.ClickButtonForTest("开始");
            Check("卡住了：只停这一条（换个办法 / 再试一次 / 跳过这条），清单存着", await Until(12, () => panel.CardTitlesForTest.SequenceEqual(new[] { "换个办法", "再试一次", "跳过这条" }))
                  && LongTaskState.Load()?.Items[0].Stuck == true && panel.CurrentMessage.Contains("第 1/2 条卡住了"), panel.CurrentMessage);
            Guide.HardStopForTest = null;
            panel.ClickButtonForTest("跳过这条");
            Check("你用中文问（页面是日文的）：每一次问 AI（拆清单、每一步、交接）都带着「回答用简体中文」，只带一次", messages.Count >= 3
                  && messages.All(m => m.System.Split("Language: the user speaks Simplified Chinese").Length == 2), $"{messages.Count}");
            Check("跳过这条：接着做下一条，最后如实显示有未完成的项",
                await Until(12, () => panel.CurrentMessage.Contains("未确认全部完成。")) && panel.CurrentMessage.Contains("跳过 1 条"), panel.CurrentMessage);

            // ---------- 6. 关了再开：从第一条没打勾的接着做；点「结束」就删掉 ----------
            LongTaskState Saved()
            {
                var s = new LongTaskState { Goal = "按公告参加", Source = "原文", Origin = "页面「公告」", Started = true, Mode = (int)GuideMode.Goal };
                s.Items = new List<LongItem> { new("", "第一件", ""), new("", "第二件", ""), new("", "第三件", "") };
                s.Items[0].Done = true;
                s.Labels.Add(new LongLabel { Url = pages[0].Url, Title = "お知らせ一覧", Anchor = "参加方法" });
                return s;
            }
            if (g.Active) g.End();
            g.Close();
            Saved().Save();
            Guide.OfferSavedForTest = true;
            splits.Clear(); steps.Clear(); messages.Clear();
            steps.Enqueue(Step("第二件做好", "open", done: true));
            steps.Enqueue(Step("第三件做好", "open", done: true));
            g.Start();
            Check("重开向导：问要不要从第 2/3 条接着做", await Until(4, () => panel.CardTitlesForTest.SequenceEqual(new[] { "接着做", "不要了" })) && panel.CurrentMessage.Contains("第 2/3 条"),
                  panel.CurrentMessage);
            panel.ClickButtonForTest("接着做");
            Check("接着做：从第 2 条做起，做完；页面编号跟着删掉", await Until(12, () => panel.CurrentMessage.Contains("长任务做完了"))
                  && Message("Do ONLY item 2 of 3").Contains("第二件") && !File.Exists(LongTaskState.FilePath), panel.CurrentMessage);
            if (g.Active) g.End();
            g.Close();
            var bad = Saved();
            bad.Items[1].Page = "页面1";
            bad.Labels[0].Url = "https://different.test/doc";
            bad.Labels[0].Title = "Different document";
            var oldOpen = Guide.OpenPageForTest;
            var countRevealed = revealed.Count;
            Guide.OpenPageForTest = _ => task;
            bad.Save();
            messages.Clear();
            g.Start();
            await Until(4, () => panel.CardTitlesForTest.FirstOrDefault() == "接着做");
            panel.ClickButtonForTest("接着做");
            Check("重开错页：停在原步骤，不滚动也不向模型提交下一步",
                  await Until(6, () => g.LongForTest?.Items[1].Stuck == true)
                  && panel.CardTitlesForTest.SequenceEqual(new[] { "再试一次", "跳过这条" })
                  && revealed.Count == countRevealed && Message("Do ONLY item 2 of 3").Length == 0);
            Guide.OpenPageForTest = oldOpen;
            if (g.Active) g.End();
            g.Close();
            Saved().Save();
            steps.Clear();
            steps.Enqueue(Step("点「検索」", "open", target: 1));
            steps.Enqueue(Step("点「エントリーはこちら」", "open", target: 40));
            steps.Enqueue(Step("もう一度「検索」", "open", target: 1));
            g.Start();
            await Until(4, () => panel.CardTitlesForTest.FirstOrDefault() == "接着做");
            panel.ClickButtonForTest("接着做");
            await Until(4, () => g.LongForTest != null);
            g.End();
            Check("做到一半点「结束」：清单和页面编号、看到哪都删掉", await Until(3, () => !File.Exists(LongTaskState.FilePath)) && g.LongForTest == null);
            Saved().Save();
            g.Close();
            g.Start();
            await Until(4, () => panel.CardTitlesForTest.FirstOrDefault() == "接着做");
            panel.ClickButtonForTest("不要了");
            Check("重开时点「不要了」：存下的长任务删掉", !File.Exists(LongTaskState.FilePath) && panel.CurrentMessage.Contains("不要了"), panel.CurrentMessage);
            Guide.OfferSavedForTest = false;

            // ---------- 短任务照旧走快的路 ----------
            Ask("把音量调到 40", GuideMode.Together, null, Step("（测试）好了", "open", done: true));
            await Until(6, () => messages.Count >= 1);
            await Task.Delay(800);
            Check("短任务：不读、不拆清单（照旧走原来的路，第一次问 AI 就是看屏幕做一步）", g.LongForTest == null && !messages.Any(m => m.User.Contains("<source>"))
                  && messages.Count >= 1 && !File.Exists(LongTaskState.FilePath), $"{messages.Count} | {g.PanelMessage}");
            // AI 第一眼说是长任务（规则没认出来的说法）：也先读、拆清单
            checklistShown = false;
            Ask("把这个弄好", GuideMode.Together, Split("", ItemJson("公告", "照公告做", "做好", "页面1", none, none, "")), Step("要先读完这篇公告", "long_task"));
            Check("规则没认出来、AI 第一眼说是长任务：也先读完、拆清单", await Until(8, () => checklistShown && g.LongForTest?.Items.Count == 1), panel.CurrentMessage);
            g.End();
        }
        finally
        {
            if (g.Active) g.End();
            g.Close();
            g.OnlyWindow = IntPtr.Zero;
            g.ModeOverride = null;
            g.AutoAnswers = null;
            Guide.FakeWindowsForTest = Guide.FakeActionsForTest = Guide.OfferSavedForTest = false;
            Guide.ItemsForTest = null; Guide.OpenPageForTest = null; Guide.OnLongChecklistForTest = null; Guide.OnLongMoveForTest = null; Guide.HardStopForTest = null;
            ScreenShot.FakeForTest = null; LongGather.PageForTest = null; LongGather.ExpandedForTest = null; LongEnv.Test = null;
            try { Directory.Delete(tmp, true); } catch { }
        }
    }
}
