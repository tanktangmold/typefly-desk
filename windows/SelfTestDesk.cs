using System.Drawing.Imaging;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.Json.Nodes;

namespace TypeflyGuide;

/// 自己接的 AI、设置窗口、右下角菜单的自测（--self-test 的一部分，也能单独跑：--desk-test <目录>）。
/// 不连外网、不用真 Key：Claude 和「其他」两条路都问这台电脑上的假服务器；存东西用临时文件夹
internal static class SelfTestDesk
{
    /// 单独跑：结果写在 <目录>\desktest.txt
    public static async Task<int> RunAloneAsync(string[] args)
    {
        var dir = args.Length > 1 ? args[1] : Path.Combine(Path.GetTempPath(), "typefly-desk-test");
        Directory.CreateDirectory(dir);
        var lines = new List<string> { $"Typefly Desk {Program.Version}  {GuideBrain.OsName()}" };
        int failed = 0;
        await RunAsync(dir, (name, ok, detail) =>
        {
            lines.Add($"{(ok ? "PASS" : "FAIL")}  {name}{(detail.Length > 0 ? "  — " + detail : "")}");
            if (!ok) failed++;
        }, n => lines.Add("      " + n));
        lines.Add(failed == 0 ? "ALL PASSED" : $"{failed} FAILED");
        File.WriteAllLines(Path.Combine(dir, "desktest.txt"), lines, new UTF8Encoding(false));
        return failed == 0 ? 0 : 1;
    }

    public static async Task RunAsync(string dir, CheckFn check, Action<string> note)
    {
        DeskStore.FolderForTest = Path.Combine(dir, "desk-store-" + Guid.NewGuid().ToString("N")[..8]);
        DeskStore.ForgetForTest();
        int sends = HostAI.Sends;
        using var fake = new FakeAI();
        L.UseForTest("zh-Hans");   // 下面对的都是中文原文
        try
        {
            Prompts(check);
            Store(check, note);
            await ClaudeRoute(fake, check);
            await OtherRoute(fake, check);
            await ChatGPTRoute(fake, check);
            await Window(fake, dir, check);
            if (Unseen) await AskWithoutAI(check);
            else note("没测「没接 AI 时提问会打开设置」：只在看不见的会话里测，不占你的屏幕");
        }
        catch (Exception e) { check("Typefly Desk 自测没跑完", false, e.ToString()); }
        finally
        {
            DeskAI.ClaudeUrlForTest = ChatGPTClient.UrlForTest = null;
            try { Directory.Delete(DeskStore.Folder, true); } catch { }
            DeskStore.FolderForTest = null;
            DeskStore.ForgetForTest();
            HostAI.Sends = sends;
            L.UseForTest(null);
        }
    }

    private static bool Unseen => !Native.OnInputDesktop() || !Environment.UserInteractive;

    private static void Prompts(CheckFn check)
    {
        check("说明里写的是 Typefly Desk，不再说是键盘", GuideBrain.System.Contains("inside Typefly Desk, an app on the user's PC") &&
              GuidePlanner.System.Contains("inside Typefly Desk, an app on the user's PC") && !(GuideBrain.System + GuidePlanner.System).Contains("keyboard app"));
        check("默认用哪家：装了输入法借它的，没装是 ChatGPT", DeskAI.Default(true) == AIService.Keyboard && DeskAI.Default(false) == AIService.ChatGPT);
    }

    private static void Store(CheckFn check, Action<string> note)
    {
        const string secret = "test-secret-汉字-1234567890";
        DeskStore.Set("other.model", "m1");
        bool kept = DeskStore.SetSecret("other.key", secret);
        var raw = File.ReadAllText(DeskStore.FilePath);
        check("存 Key：文件里没有明文", !raw.Contains("1234567890") && raw.Contains("m1"));
        DeskStore.ForgetForTest();
        if (kept) check("存 Key：加密存下，重新打开读得回来", DeskStore.GetSecret("other.key") == secret && DeskAI.OtherModel == "m1");
        else
        {
            note("Windows 的加密（DPAPI）在这个会话里用不了（SSH 用密钥登录时就是这样）：没测「重新打开读得回来」");
            check("存 Key：加密不了时不写进文件", !raw.Contains("other.key"));
        }
        DeskStore.SetSecret("other.key", "");
        DeskStore.Set("other.model", "");
        check("删 Key：文件里也没了", !File.ReadAllText(DeskStore.FilePath).Contains("other.key"));
    }

    private static readonly byte[] Jpeg = { 0xFF, 0xD8, 0xFF, 0xD9 };
    private static Task<JsonObject> Look() => HostAI.LookAsync("SYS", "USER", Jpeg, new JsonObject { ["type"] = "object" }, CancellationToken.None);
    private static async Task<GuideException?> Refused()
    {
        try { await Look(); return null; } catch (GuideException e) { return e; }
    }

    private static async Task ClaudeRoute(FakeAI fake, CheckFn check)
    {
        DeskAI.Service = AIService.Claude;
        check("Claude：没填 Key 就是没接好", !DeskAI.Ready && (await Refused())?.Kind == GuideError.NoAI && fake.Seen.Count == 0);
        DeskAI.ClaudeUrlForTest = fake.Url;
        DeskStore.SetSecret("claude.key", "fake-claude-key");
        fake.Answers.Enqueue(FakeAI.Claude("{\"say\":\"你好\",", "\"done\":true}"));
        var o = await Look();
        var r = fake.Seen[^1];
        check("Claude：流式的回答拼成一个 JSON", DeskHttp.Str(o["say"]) == "你好" && o["done"]!.GetValue<bool>(), o.ToJsonString());
        check("Claude：请求的地址、Key、版本、图片、格式都对", r.Path == "/v1/messages" && r.Headers["x-api-key"] == "fake-claude-key" && r.Headers["anthropic-version"].Length == 10 &&
              DeskHttp.Str(r.Body["model"]) == DeskAI.ClaudeModel && r.Body["stream"]!.GetValue<bool>() && DeskHttp.Str(r.Body["output_config"]?["effort"]) == "low" &&
              r.Body["output_config"]?["format"]?["schema"] != null && DeskHttp.Str(r.Body["messages"]![0]!["content"]![0]!["source"]!["data"]) == Convert.ToBase64String(Jpeg), r.Path);

        int before = fake.Seen.Count;
        fake.Answers.Enqueue(FakeAI.Claude("这次没有按格式写"));
        fake.Answers.Enqueue(FakeAI.Claude("好的：{\"a\":1} 就这样"));
        o = await Look();
        check("回答看不懂：自己再问一次；前后多写的话不要", fake.Seen.Count == before + 2 && o["a"]!.GetValue<int>() == 1);

        fake.Answers.Enqueue((400, "{\"error\":{\"message\":\"This model does not support the effort parameter.\"}}"));
        fake.Answers.Enqueue(FakeAI.Claude("{\"a\":2}"));
        o = await Look();
        check("Claude：老模型不收推理档，就不带它再问", o["a"]!.GetValue<int>() == 2 && fake.Seen[^1].Body["output_config"] == null);

        fake.Answers.Enqueue((401, "{\"error\":{\"message\":\"invalid x-api-key\"}}"));
        var e = await Refused();
        check("Key 不对：说清楚原因，提问框会给「打开设置」", e?.Kind == GuideError.NoAI && e.Message.Contains("API Key 不对") && e.Message.Contains("invalid x-api-key"), e?.Message ?? "");
        fake.Answers.Enqueue((200, "data: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"refusal\"}}\n\n"));
        e = await Refused();
        check("AI 不愿意做：说出来", e?.Message == "AI 不愿意做这件事。", e?.Message ?? "");
        check("Claude 这条路不上网搜，也不白问一次", await NoSearch(fake));
    }

    private static async Task<bool> NoSearch(FakeAI fake)
    {
        int before = fake.Seen.Count;
        return await HostAI.SearchAsync("q", "g", CancellationToken.None) == null && fake.Seen.Count == before;
    }

    private static async Task OtherRoute(FakeAI fake, CheckFn check)
    {
        DeskAI.Service = AIService.Other;
        DeskAI.OtherUrl = "https://example.invalid/v1";
        DeskAI.OtherModel = "m";
        check("其他：外面的地址没有 Key 就是没接好", !DeskAI.Ready);
        DeskAI.OtherUrl = fake.Url + "/v1";
        check("其他：这台电脑上自己跑的模型不用 Key", DeskAI.Ready);
        DeskStore.SetSecret("other.key", "fake-other-key");
        fake.Answers.Enqueue(FakeAI.Other("{\"say\":", "\"ok\"}"));
        var o = await Look();
        var r = fake.Seen[^1];
        check("其他：流式的回答拼成一个 JSON", DeskHttp.Str(o["say"]) == "ok", o.ToJsonString());
        check("其他：请求的地址、Key、图片都对", r.Path == "/v1/chat/completions" && r.Headers["authorization"] == "Bearer fake-other-key" && DeskHttp.Str(r.Body["model"]) == "m" &&
              DeskHttp.Str(r.Body["messages"]![1]!["content"]![1]!["image_url"]!["url"]) == "data:image/jpeg;base64," + Convert.ToBase64String(Jpeg), r.Path);
        fake.Answers.Enqueue((429, "[{\"error\":{\"message\":\"quota\"}}]"));
        var e = await Refused();
        check("额度用完：说清楚原因（Gemini 的报错包在数组里也认）", e?.Kind == GuideError.Failed && e.Message.Contains("额度用完了") && e.Message.Contains("quota"), e?.Message ?? "");
        fake.Answers.Enqueue((200, "data: {\"choices\":[{\"delta\":{\"content\":\"{\"},\"finish_reason\":\"length\"}]}\n\n"));
        e = await Refused();
        check("回答太长被截断：说出来", e?.Message.Contains("截断") == true, e?.Message ?? "");
        fake.Answers.Enqueue((302, ""));
        e = await Refused();
        check("不跟着跳转走（Key 只发给你选的地址）", e?.Message.Contains("302") == true, e?.Message ?? "");
        var idle = DeskHttp.Idle;
        DeskHttp.Idle = TimeSpan.FromSeconds(1);
        fake.Answers.Enqueue((-1, ""));
        e = await Refused();
        DeskHttp.Idle = idle;
        check("一直没回答：到时间就停", e?.Message.Contains("太久没回答") == true, e?.Message ?? "");
        using var cts = new CancellationTokenSource(300);
        fake.Answers.Enqueue((-1, ""));
        bool stopped = false;
        try { await HostAI.LookAsync("SYS", "USER", Jpeg, new JsonObject(), cts.Token); } catch (OperationCanceledException) { stopped = true; }
        check("你按了停：马上停，不当成出错", stopped);
        check("「其他」这条路不上网搜，也不白问一次", await NoSearch(fake));
    }

    private static async Task ChatGPTRoute(FakeAI fake, CheckFn check)
    {
        DeskAI.Service = AIService.ChatGPT;
        check("ChatGPT：没连接时不问、说去设置里接", !DeskAI.Ready && !DeskAI.CanSearch && (await Refused())?.Kind == GuideError.NoAI);
        var ai = (await SetupChecks.RunAsync(CancellationToken.None)).First(c => c.Item == SetupItem.AI);
        check("设置检查：第一样就是 AI 服务，能点「打开设置」", ai.Bad && ai.Required && ai.CanOpen && SetupChecks.Steps(new[] { ai })[0] == ai);

        var listener = new TcpListener(IPAddress.Loopback, 0);
        listener.Start();
        try
        {
            var back = $"http://127.0.0.1:{((IPEndPoint)listener.LocalEndpoint).Port}/auth/callback";
            var (url, pending) = ChatGPTAuth.MakeAuthorization(back);
            check("ChatGPT 登录网址：官方地址、名字是 Typefly Desk、带 PKCE", url.StartsWith("https://auth.openai.com/") && url.Contains("agent_name_hint=Typefly%20Desk") &&
                  url.Contains("code_challenge_method=S256") && url.Contains("client_id=dynamic_agent_client") && !url.Contains(pending.Verifier));
            var waiting = ChatGPTAuth.WaitForCallbackAsync(listener, pending.State, CancellationToken.None);
            using var http = new HttpClient();
            var wrong = await http.GetAsync(back + "?code=x&state=wrong");
            bool still = !waiting.IsCompleted;
            var right = await http.GetAsync(back + "?code=test-code&client_id=oaiapp_test&state=" + pending.State);
            var q = await waiting.WaitAsync(TimeSpan.FromSeconds(5));
            check("ChatGPT 登录回调：state 不对的不收，对的收下", wrong.StatusCode == HttpStatusCode.NotFound && still && right.IsSuccessStatusCode && q["code"] == "test-code" &&
                  (await right.Content.ReadAsStringAsync()).Contains("Typefly Desk"));
        }
        finally { listener.Stop(); }
        // 请求和流式的回答：问假服务器，用假的凭证
        ChatGPTClient.UrlForTest = fake.Url + "/v1";
        fake.Answers.Enqueue((200, FakeAI.Sse(new[]
        {
            "{\"type\":\"response.output_item.done\",\"item\":{\"type\":\"web_search_call\"}}",
            "{\"type\":\"response.output_text.delta\",\"delta\":\"{\\\"a\\\"\"}", "{\"type\":\"response.output_text.delta\",\"delta\":\":3}\"}",
            "{\"type\":\"response.output_text.annotation.added\",\"annotation\":{\"type\":\"url_citation\",\"url\":\"https://example.com/a\",\"title\":\"A\"}}",
            "{\"type\":\"response.completed\",\"response\":{\"usage\":{\"input_tokens\":5,\"output_tokens\":9}}}",
        })));
        var web = new WebSearches();
        var text = await ChatGPTClient.StreamAsync("m", "SYS", "USER", Convert.ToBase64String(Jpeg), web, "fake-token", CancellationToken.None);
        var r = fake.Seen[^1];
        check("ChatGPT：流式的回答、搜了几次、引用的网页都对", text == "{\"a\":3}" && web.Count == 1 && web.Sources.Count == 1, $"{text} {web.Count} {web.Sources.ToJsonString()}");
        check("ChatGPT：请求的地址、凭证、图片、不保存都对", r.Path == "/v1/responses" && r.Headers["authorization"] == "Bearer fake-token" && !r.Body["store"]!.GetValue<bool>() &&
              DeskHttp.Str(r.Body["input"]![0]!["content"]![1]!["image_url"]) == "data:image/jpeg;base64," + Convert.ToBase64String(Jpeg) && r.Body["tools"] != null);
        fake.Answers.Enqueue((200, FakeAI.Sse(new[] { "{\"type\":\"response.output_text.delta\",\"delta\":\"{\"}" })));
        string cut = "";
        try { await ChatGPTClient.StreamAsync("m", "SYS", "USER", "", null, "fake-token", CancellationToken.None); } catch (GuideException e) { cut = e.Message; }
        check("ChatGPT：说到一半断了，说出来，不拿半句当回答", cut.Contains("中断"), cut);
        check("ChatGPT 模型列表：只要 visibility 是 list 的", ChatGPTClient.ParseModels("{\"models\":[{\"slug\":\"a\",\"visibility\":\"hide\"},{\"slug\":\"b\",\"visibility\":\"list\"}]}").SequenceEqual(new[] { "b" }));
        var limit = ChatGPTClient.Classify(429, JsonNode.Parse("{\"code\":\"subscription_sharing_usage_limit_exceeded\"}"), "") as GuideException;
        check("ChatGPT 额度用完：说清楚", limit?.Message.Contains("额度暂时用完了") == true, limit?.Message ?? "");
    }

    private static async Task Window(FakeAI fake, string dir, CheckFn check)
    {
        DeskAI.Service = AIService.Other;
        DeskAI.OtherUrl = fake.Url + "/old";
        DeskAI.OtherModel = "old-model";
        DeskStore.SetSecret("other.key", "old-key");
        using var f = new DeskSettings();
        if (Unseen) f.Show(); else _ = f.Handle;   // 不占你的屏幕：只在看不见的会话里真的显示、画出来
        check("设置：写明截图和打的字从这台电脑直接发给你选的 AI", f.PrivacyForTest.Contains("截图") && f.PrivacyForTest.Contains("你打的字") && f.PrivacyForTest.Contains("直接从这台电脑"));
        await Until(() => f.ModelsForTest.Count == 2);
        fake.Seen.Clear();
        await f.SaveForTest(fake.Url + "/new/", "new-key");
        check("设置：存好就能用，自动选上一个模型", DeskAI.Ready && DeskAI.OtherUrl == fake.Url + "/new" && DeskAI.OtherModel == "fake-a" && f.ModelForTest == "fake-a" &&
              f.ModelsForTest.SequenceEqual(new[] { "fake-a", "fake-b" }) && f.KeyBoxEmptyForTest, f.NoteForTest);
        check("设置：模型列表用新的 Key 去拿", fake.Seen.Count > 0 && fake.Seen.All(r => r.Path == "/new/models" && r.Headers["authorization"] == "Bearer new-key"));
        f.TypeModelForTest("fake-b");
        check("设置：换模型马上记住", DeskAI.OtherModel == "fake-b");
        await f.SaveForTest("https://example.invalid/v1", "");
        check("设置：换了服务商又没填 Key，上一家的 Key 不会发过去", DeskAI.OtherKey.Length == 0 && !DeskAI.Ready && f.NoteForTest.Contains("API Key"), f.NoteForTest);
        await f.SaveForTest("example", "x");
        check("设置：地址不对就不存", DeskAI.OtherUrl == "https://example.invalid/v1" && f.NoteForTest.Contains("接口地址不对"), f.NoteForTest);
        await f.SaveForTest(fake.Url + "/v1", "new-key");   // 图里看得到「已存好」、模型
        foreach (var s in Enum.GetValues<AIService>())
        {
            if (s == AIService.Keyboard && HostAI.HostExe() == null) continue;   // 没装输入法：不列它
            f.PickForTest(s);
            await Task.Delay(300);
            check($"设置：选「{DeskAI.Title(s)}」马上记住", DeskAI.Service == s);
            if (Unseen) Shot(f, Path.Combine(dir, $"desk-settings-{s}.png".ToLowerInvariant()));
        }
        f.PickForTest(AIService.Other);
        check("设置：自己填的地址，「服务商」写着「自己填」", f.ProviderForTest == "自己填", f.ProviderForTest);
        Pages(f, dir, check);
        check("手机版链接", PhoneApp.Url == "https://apps.apple.com/app/apple-store/id6838579900?pt=129798777&ct=desk-win&mt=8");
        using (var qr = QrCode.Encode(PhoneApp.Url).ToBitmap(6)) qr.Save(Path.Combine(dir, "desk-qr.png"), ImageFormat.Png);
        bool quit = false;
        using var menu = DeskTray.BuildMenu(() => quit = true);
        var names = menu.Items.OfType<ToolStripMenuItem>().Select(i => i.Text).ToList();
        menu.Items[^1].PerformClick();
        var want = new List<string> { "叫小飞来（双击 Ctrl）", "做过的事…" };
        if (DeskSettings.StepsLeft() > 0) want.Add("开始使用…");
        want.AddRange(new[] { "设置…", "iPhone 上的 Typefly AI 输入法…", "退出 Typefly Desk" });
        check("右下角的菜单：和 Mac 菜单栏一样（叫小飞、做过的事、开始使用、设置、手机版、退出）", names.SequenceEqual(want) && quit, string.Join(" / ", names));
        using var icon = typeof(DeskTray).Assembly.GetManifestResourceStream("Typefly.ico");
        check("右下角的图标在程序里", icon != null);
        Languages(check);
    }

    /// 每一页：浅色和深色，中文、英文、日文各画一张（desk-<语言>-<浅/深>-<页>.png），和 Mac 的图对着看
    private static void Pages(DeskSettings f, string dir, CheckFn check)
    {
        var titles = f.NavForTest.Select(n => n.Text).ToList();
        check("设置左栏：开始使用、AI 服务、快捷键、声音、接入其他 AI、通用、推荐用 Typefly AI 输入法",
              titles.SequenceEqual(new[] { "开始使用", "AI 服务", "快捷键", "声音", "接入其他 AI", "通用", "推荐用 Typefly AI 输入法" }), string.Join(" / ", titles));
        foreach (var id in DeskSettings.PageIds)
        {
            f.ShowPage(id);
            check($"设置：「{id}」这一页有内容", f.PageForTest == id && f.ContentForTest.Any());
        }
        f.ShowPage("voice");
        check("声音：回答的语气七种，默认通顺", f.ContentForTest.OfType<DeskCard>().SelectMany(c => c.Rows).OfType<DeskPickRow>()
              .Any(r => r.Title == "回答的语气" && r.Items.Count == 7 && r.Value == "通顺") && ReplyStyles.Current == "smooth");
        f.ShowPage("general");
        var langRow = f.ContentForTest.OfType<DeskCard>().SelectMany(c => c.Rows).OfType<DeskPickRow>().FirstOrDefault(r => r.Title == "界面语言");
        check("通用：界面语言有「跟随系统」和 12 种", langRow?.Items.Count == 13 && langRow.Value == "跟随系统", langRow?.Value ?? "（没有这一行）");
        L.UseForTest(null);
        langRow?.Pick(2);   // English（菜单里点了以后稍后才换：等一下）
        for (int i = 0; i < 10 && L.Chosen != "en"; i++) Pump();
        Pump();
        check("换成 English：存下来，设置窗口马上换成英文", L.Chosen == "en" && L.Language == "en" && f.Text == "Typefly Desk Settings" && f.NavForTest[0].Text != "开始使用", f.Text + " / " + f.NavForTest[0].Text);
        L.Chosen = "auto";
        L.UseForTest("zh-Hans");
        bool mcp = Mcp.On;
        if (!mcp) Mcp.On = true;   // 图里看得到怎么接
        bool wasDark = DeskUi.Dark;
        try
        {
            if (!Unseen) return;
            foreach (var dark in new[] { false, true })
                foreach (var lang in new[] { "zh-Hans", "en", "ja" })
                {
                    DeskUi.Dark = dark;
                    L.UseForTest(lang);
                    f.RebuildForTest();
                    foreach (var id in DeskSettings.PageIds)
                    {
                        f.ShowPage(id);
                        Shot(f, Path.Combine(dir, $"desk-{lang}-{(dark ? "dark" : "light")}-{id}.png"));
                    }
                }
        }
        finally
        {
            if (!mcp) Mcp.On = false;
            DeskUi.Dark = wasDark;
            L.UseForTest("zh-Hans");
            f.RebuildForTest();
        }
    }

    /// 界面语言：每条界面文字 11 种语言都有译文（表是编译进程序的）；占位符对得上
    private static void Languages(CheckFn check)
    {
        int missing = 0, bad = 0;
        var first = new List<string>();
        foreach (var (code, _) in L.Languages)
        {
            if (code == "zh-Hans") continue;
            L.UseForTest(code);
            foreach (var zh in new[] { "开始使用", "接上 AI", "让其他 AI 用小飞操作这台电脑", "AI 服务", "通用", "界面语言", "做过的事…", "共 {0} 次" })
            {
                if (!L.Has(code, zh)) { missing++; if (first.Count < 5) first.Add($"{code}:{zh}"); }
                else if (zh.Contains("{0}") && !L.T(zh).Contains("{0}")) { bad++; if (first.Count < 5) first.Add($"{code}:{zh}"); }
            }
        }
        L.UseForTest("zh-Hans");
        check("界面语言：设置窗口的字 11 种语言都有译文", missing == 0 && bad == 0, string.Join(" ", first));
    }

    private static void Pump()
    {
        for (int i = 0; i < 6; i++) { Application.DoEvents(); Thread.Sleep(15); }
    }

    private static void Shot(Form f, string path)
    {
        Pump();
        using var bmp = new Bitmap(f.Width, f.Height);   // 输入框里的提示字画不进这种图（系统的限制）
        f.DrawToBitmap(bmp, new Rectangle(Point.Empty, f.Size));
        bmp.Save(path, ImageFormat.Png);
    }

    /// 没接 AI 时提问：不截屏、不问，打开设置，问题留在框里
    private static async Task AskWithoutAI(CheckFn check)
    {
        DeskAI.Service = AIService.ChatGPT;
        var g = Guide.Shared;
        g.Start(true);
        g.Ask("怎么关掉通知");
        await Task.Delay(500);
        var form = Application.OpenForms.OfType<DeskSettings>().FirstOrDefault();
        check("没接 AI 时提问：打开设置，提问框说清楚，没有开始做", form != null && g.PanelMessage.Contains("还没接上 AI 服务") && g.GoalForTest.Length == 0, g.PanelMessage);
        form?.Close();
        g.Close();
    }

    private static async Task Until(Func<bool> done)
    {
        for (int i = 0; i < 50 && !done(); i++) await Task.Delay(100);
    }

    /// 假的 AI 服务器（只在 127.0.0.1）：记下每个请求，按 Answers 一个一个回；GET 回模型列表。状态 -1：收了不回
    private sealed class FakeAI : IDisposable
    {
        public sealed record Request(string Path, Dictionary<string, string> Headers, JsonObject Body);
        public readonly List<Request> Seen = new();
        public readonly Queue<(int Status, string Body)> Answers = new();
        private readonly TcpListener listener = new(IPAddress.Loopback, 0);
        public string Url { get; }

        public FakeAI()
        {
            listener.Start();
            Url = $"http://127.0.0.1:{((IPEndPoint)listener.LocalEndpoint).Port}";
            _ = Task.Run(async () =>
            {
                while (true)
                {
                    TcpClient c;
                    try { c = await listener.AcceptTcpClientAsync(); } catch { return; }
                    _ = Task.Run(() => Serve(c));
                }
            });
        }

        public static string Sse(IEnumerable<string> events) => string.Concat(events.Select(e => "data: " + e + "\n\n"));
        public static (int, string) Claude(params string[] parts) => (200, Sse(
            parts.Select(p => new JsonObject { ["type"] = "content_block_delta", ["delta"] = new JsonObject { ["type"] = "text_delta", ["text"] = p } }.ToJsonString())
                 .Prepend("{\"type\":\"message_start\",\"message\":{\"usage\":{\"input_tokens\":5,\"cache_read_input_tokens\":100}}}")
                 .Append("{\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"end_turn\"},\"usage\":{\"output_tokens\":9}}")));
        public static (int, string) Other(params string[] parts) => (200, Sse(
            parts.Select(p => new JsonObject { ["choices"] = new JsonArray(new JsonObject { ["delta"] = new JsonObject { ["content"] = p } }) }.ToJsonString())
                 .Append("{\"choices\":[],\"usage\":{\"prompt_tokens\":50,\"completion_tokens\":9}}").Append("[DONE]")));

        private async Task Serve(TcpClient client)
        {
            using var c = client;
            try
            {
                var s = c.GetStream();
                var got = new List<byte>();
                var buf = new byte[16384];
                string head;
                int end, length;
                while (true)
                {
                    int n = await s.ReadAsync(buf);
                    if (n == 0) return;
                    got.AddRange(buf.AsSpan(0, n).ToArray());
                    head = Encoding.ASCII.GetString(got.ToArray());
                    end = head.IndexOf("\r\n\r\n", StringComparison.Ordinal);
                    if (end < 0) continue;
                    var m = System.Text.RegularExpressions.Regex.Match(head[..end], @"(?i)content-length: (\d+)");
                    length = m.Success ? int.Parse(m.Groups[1].Value) : 0;
                    if (got.Count >= end + 4 + length) break;
                }
                var lines = head[..end].Split("\r\n");
                var first = lines[0].Split(' ');
                var headers = lines.Skip(1).Select(l => l.Split(": ", 2)).ToDictionary(p => p[0].ToLowerInvariant(), p => p.Length > 1 ? p[1] : "");
                var body = length > 0 ? JsonNode.Parse(Encoding.UTF8.GetString(got.ToArray(), end + 4, length)) as JsonObject : null;
                (int Status, string Body) a;
                lock (Seen)
                {
                    Seen.Add(new Request(first[1], headers, body ?? new()));
                    a = first[0] == "GET" ? (200, "{\"data\":[{\"id\":\"fake-b\"},{\"id\":\"fake-a\"}]}") : Answers.Count > 0 ? Answers.Dequeue() : (500, "");
                }
                if (a.Status < 0) { await Task.Delay(5000); return; }
                var bytes = Encoding.UTF8.GetBytes(a.Body);
                await s.WriteAsync(Encoding.ASCII.GetBytes($"HTTP/1.1 {a.Status} X\r\nLocation: {Url}/elsewhere\r\nContent-Length: {bytes.Length}\r\nConnection: close\r\n\r\n"));
                await s.WriteAsync(bytes);
            }
            catch { }
        }

        public void Dispose() => listener.Stop();
    }
}
