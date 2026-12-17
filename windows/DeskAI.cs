using System.Net;
using System.Net.Http.Headers;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace TypeflyGuide;

// 自己接的 AI（不用装输入法）。
// 选一种就能用：ChatGPT 订阅（官方登录，走你自己的套餐额度）、Claude 的 API Key、别家 OpenAI 兼容的接口（DeepSeek、通义、Kimi、Gemini……）。
// 装了 Typefly AI 键盘的人不用再接一次：默认借它接好的那个（HostAI 的管道）。
// 钥匙和登录凭证只存在这台电脑上（DeskStore，用 Windows 给你这个用户加密）；请求从这台电脑直接发给你选的那家，不经过我们。

internal enum AIService { Keyboard, ChatGPT, Claude, Other }

internal static class DeskAI
{
    public static string Title(AIService s) => s switch
    {
        AIService.Keyboard => L.T("用 Typefly AI 键盘里接好的"),
        AIService.ChatGPT => L.T("ChatGPT 订阅（不用 Key）"),
        AIService.Claude => "Claude（API Key）",
        _ => L.T("其他（OpenAI 兼容接口）"),
    };

    /// 别家的接口：名字、地址、去哪里拿 Key
    public static readonly (string Name, string Url, string Keys)[] Presets =
    {
        ("OpenAI", "https://api.openai.com/v1", "https://platform.openai.com/api-keys"),
        ("Google Gemini", "https://generativelanguage.googleapis.com/v1beta/openai", "https://aistudio.google.com/apikey"),
        ("DeepSeek", "https://api.deepseek.com/v1", "https://platform.deepseek.com/api_keys"),
        ("通义千问", "https://dashscope.aliyuncs.com/compatible-mode/v1", "https://bailian.console.aliyun.com/"),
        ("Kimi", "https://api.moonshot.cn/v1", "https://platform.moonshot.cn/console/api-keys"),
        ("智谱 GLM", "https://open.bigmodel.cn/api/paas/v4", "https://open.bigmodel.cn/"),
        ("豆包", "https://ark.cn-beijing.volces.com/api/v3", "https://console.volcengine.com/ark"),
        ("OpenRouter", "https://openrouter.ai/api/v1", "https://openrouter.ai/keys"),
    };
    public const string ClaudeKeyPage = "https://console.anthropic.com/settings/keys";
    private const string ClaudeHost = "https://api.anthropic.com";
    private const string ClaudeVersion = "2026-10-21";

    // MARK: 你选了什么

    /// 没选过：装了输入法就借它的，没装就是 ChatGPT（还没连接）
    public static AIService Service
    {
        get => Enum.TryParse<AIService>(DeskStore.Get("service"), out var s) ? s : Default(HostAI.HostExe() != null);
        set => DeskStore.Set("service", value.ToString());
    }
    public static AIService Default(bool keyboardInstalled) => keyboardInstalled ? AIService.Keyboard : AIService.ChatGPT;

    public static string ChatGPTModel { get => DeskStore.Get("chatgpt.model"); set => DeskStore.Set("chatgpt.model", value); }
    public static string ClaudeModel { get => DeskStore.Get("claude.model") is { Length: > 0 } m ? m : "claude-opus-5-5"; set => DeskStore.Set("claude.model", value); }
    public static string OtherModel { get => DeskStore.Get("other.model"); set => DeskStore.Set("other.model", value); }
    public static string OtherUrl { get => DeskStore.Get("other.url") is { Length: > 0 } u ? u : Presets[0].Url; set => DeskStore.Set("other.url", value); }
    public static string ClaudeKey => DeskStore.GetSecret("claude.key");
    public static string OtherKey => DeskStore.GetSecret("other.key");

    /// 测试时指到这台电脑上的假服务器；平时永远是 Claude 的官方地址
    public static string? ClaudeUrlForTest;
    private static string ClaudeUrl => ClaudeUrlForTest ?? ClaudeHost;

    /// 这台电脑上自己跑的模型（Ollama、LM Studio）：不用 Key
    public static bool IsLocal(string url) => Uri.TryCreate(url, UriKind.Absolute, out var u) && u.IsLoopback;

    public static string Model(AIService s) => s switch
    {
        AIService.ChatGPT => ChatGPTModel, AIService.Claude => ClaudeModel, AIService.Other => OtherModel, _ => "",
    };
    public static void SetModel(AIService s, string m)
    {
        if (s == AIService.ChatGPT) ChatGPTModel = m;
        else if (s == AIService.Claude) ClaudeModel = m;
        else if (s == AIService.Other) OtherModel = m;
    }

    /// 用自己接的（不借键盘的）
    public static bool Own => Service != AIService.Keyboard;

    public static bool Ready => Service switch
    {
        AIService.Keyboard => HostAI.HostExe() != null,
        AIService.ChatGPT => ChatGPTAuth.IsConnected && ChatGPTModel.Length > 0,
        AIService.Claude => ClaudeKey.Length > 0 || IsLocal(ClaudeUrl),
        _ => OtherModel.Length > 0 && (OtherKey.Length > 0 || IsLocal(OtherUrl)),
    };

    /// 能不能在服务器那边上网搜（自己接的只有 ChatGPT 订阅那条路有）
    public static bool CanSearch => Service == AIService.ChatGPT && Ready;

    public static GuideException NotReady() =>
        new(GuideError.NoAI, L.T("还没接上 AI 服务：在「设置」里选一个，ChatGPT 订阅、Claude 或者别家都行，接好了再问一次。"));

    // MARK: 问

    /// 和借输入法时一样的请求、一样的回答（一个 JSON 对象），上面的代码不用管是谁答的
    public static async Task<JsonObject> LookAsync(string system, string user, byte[] jpeg, JsonObject? schema, CancellationToken ct)
    {
        // 偶尔多写了几句、JSON 没写完：再问一次
        for (int i = 0; i < 2; i++)
            if (Json(await AskAsync(system, user, jpeg, schema, null, ct)) is { } o) return o;
        throw new GuideException(GuideError.Failed, L.T("AI 的回答看不懂，再试一次？"));
    }

    /// 带网页搜索的一问：回答里附上 _web（搜了几次、引用的网页），和输入法管道回来的一样
    public static async Task<JsonObject> SearchAsync(string system, string user, CancellationToken ct)
    {
        var web = new WebSearches();
        var raw = await AskAsync(system, user, Array.Empty<byte>(), null, web, ct);
        var o = Json(raw) ?? new JsonObject { ["text"] = raw };
        o["_web"] = new JsonObject { ["searches"] = web.Count, ["sources"] = web.Sources };
        return o;
    }

    private static async Task<string> AskAsync(string system, string user, byte[] jpeg, JsonObject? schema, WebSearches? web, CancellationToken ct)
    {
        if (!Ready) throw NotReady();
        HostAI.CountSend();
        system += "\nReturn only the JSON object.";
        var service = Service;
        // 图片转码、发、收都不占界面线程
        return await Task.Run(() =>
        {
            var image = jpeg.Length > 0 ? Convert.ToBase64String(jpeg) : "";
            return service switch
            {
                AIService.ChatGPT => ChatGPTClient.CompleteAsync(ChatGPTModel, system, user, image, web, ct),
                AIService.Claude => ClaudeAsync(system, user, image, schema, ct),
                AIService.Other => OtherAsync(system, user, image, ct),
                _ => throw NotReady(),
            };
        }, ct);
    }

    /// 回答里的那个 JSON 对象（前后多写的话不要）
    public static JsonObject? Json(string s)
    {
        int a = s.IndexOf('{'), b = s.LastIndexOf('}');
        if (a < 0 || b <= a) return null;
        try { return JsonNode.Parse(s[a..(b + 1)]) as JsonObject; } catch (JsonException) { return null; }
    }

    private static void Used(string model, int input, int output, int cached) =>
        Log.Write($"AI 用量：{Service} {model}，输入 {input}（缓存 {cached}），输出 {output}");

    // MARK: Claude（POST /v1/messages，流式）

    private static async Task<string> ClaudeAsync(string system, string user, string image, JsonObject? schema, CancellationToken ct)
    {
        try { return await ClaudeOnceAsync(system, user, image, schema, true, ct); }
        // 老一点的模型不收推理档、JSON 格式约束：不带这两样再问（说明里已经要求只回 JSON）
        catch (OptionRejected) { return await ClaudeOnceAsync(system, user, image, schema, false, ct); }
    }

    private sealed class OptionRejected : Exception { }

    private static async Task<string> ClaudeOnceAsync(string system, string user, string image, JsonObject? schema, bool options, CancellationToken ct)
    {
        var model = ClaudeModel;
        var content = new JsonArray();
        if (image.Length > 0)
            content.Add(new JsonObject
            {
                ["type"] = "image",
                ["source"] = new JsonObject { ["type"] = "base64", ["media_type"] = "image/jpeg", ["data"] = image },
            });
        content.Add(new JsonObject { ["type"] = "text", ["text"] = user });
        var body = new JsonObject
        {
            ["model"] = model,
            ["max_tokens"] = 16000,
            ["stream"] = true,
            // 说明每次一字不差：让服务器记着，省钱也快
            ["system"] = new JsonArray(new JsonObject { ["type"] = "text", ["text"] = system, ["cache_control"] = new JsonObject { ["type"] = "ephemeral" } }),
            ["messages"] = new JsonArray(new JsonObject { ["role"] = "user", ["content"] = content }),
        };
        if (options)
        {
            var config = new JsonObject { ["effort"] = "low" };
            if (schema != null) config["format"] = new JsonObject { ["type"] = "json_schema", ["schema"] = schema.DeepClone() };
            body["output_config"] = config;
        }
        using var req = new HttpRequestMessage(HttpMethod.Post, ClaudeUrl + "/v1/messages");
        ClaudeHeaders(req);
        var text = new StringBuilder();
        int input = 0, cached = 0, output = 0;
        string stop = "";
        await DeskHttp.StreamAsync(req, body, o =>
        {
            switch (DeskHttp.Str(o["type"]))
            {
                case "message_start":
                    var u = o["message"]?["usage"] as JsonObject;
                    cached = DeskHttp.Int(u?["cache_read_input_tokens"]);
                    input = DeskHttp.Int(u?["input_tokens"]) + DeskHttp.Int(u?["cache_creation_input_tokens"]) + cached;
                    break;
                case "content_block_delta":
                    text.Append(DeskHttp.Str(o["delta"]?["text"]));
                    break;
                case "message_delta":
                    stop = DeskHttp.Str(o["delta"]?["stop_reason"]) is { Length: > 0 } s ? s : stop;
                    output = DeskHttp.Int(o["usage"]?["output_tokens"]);
                    break;
                case "error":
                    throw new GuideException(GuideError.Failed, "Claude：" + DeskHttp.Str(o["error"]?["message"]));
            }
            return true;
        }, (status, raw) => options && status == 400 && (raw.Contains("effort") || raw.Contains("output_config") || raw.Contains("output format"))
                                ? new OptionRejected() : Why(status, raw), ct);
        Used(model, input, output, cached);
        if (stop == "refusal") throw new GuideException(GuideError.Failed, L.T("AI 不愿意做这件事。"));
        if (stop == "max_tokens") throw new GuideException(GuideError.Failed, L.T("AI 的回答太长，被截断了：把事情分小一点再说。"));
        if (text.Length == 0) throw NoAnswer();
        return text.ToString();
    }

    private static void ClaudeHeaders(HttpRequestMessage req)
    {
        req.Headers.Add("x-api-key", ClaudeKey);
        req.Headers.Add("anthropic-version", ClaudeVersion);
    }

    // MARK: OpenAI 兼容（POST /chat/completions，流式）

    /// 接口地址去掉空格和最后的 /；不是 http(s) 的地址就是 null
    public static string? BaseUrl(string s)
    {
        var b = s.Trim().TrimEnd('/');
        return Uri.TryCreate(b, UriKind.Absolute, out var u) && u.Scheme is "http" or "https" ? b : null;
    }

    private static string OtherBase() => BaseUrl(OtherUrl) ?? throw new GuideException(GuideError.NoAI, L.T("接口地址不对：要以 https:// 开头。在「设置」里改一下。"));

    private static async Task<string> OtherAsync(string system, string user, string image, CancellationToken ct)
    {
        var model = OtherModel;
        JsonNode content = image.Length == 0 ? JsonValue.Create(user) : new JsonArray(
            new JsonObject { ["type"] = "text", ["text"] = user },
            new JsonObject { ["type"] = "image_url", ["image_url"] = new JsonObject { ["url"] = "data:image/jpeg;base64," + image } });
        var body = new JsonObject
        {
            ["model"] = model,
            ["stream"] = true,
            ["stream_options"] = new JsonObject { ["include_usage"] = true },
            ["messages"] = new JsonArray(
                new JsonObject { ["role"] = "system", ["content"] = system },
                new JsonObject { ["role"] = "user", ["content"] = content }),
        };
        using var req = new HttpRequestMessage(HttpMethod.Post, OtherBase() + "/chat/completions");
        OtherHeaders(req);
        var text = new StringBuilder();
        string finish = "";
        await DeskHttp.StreamAsync(req, body, o =>
        {
            if (o["error"] is JsonObject e) throw new GuideException(GuideError.Failed, L.T("AI 服务出错：") + DeskHttp.Str(e["message"]));
            if (o["choices"] is JsonArray { Count: > 0 } choices && choices[0] is JsonObject first)
            {
                text.Append(DeskHttp.Str(first["delta"]?["content"]));
                finish = DeskHttp.Str(first["finish_reason"]) is { Length: > 0 } f ? f : finish;
            }
            if (o["usage"] is JsonObject u)
                Used(model, DeskHttp.Int(u["prompt_tokens"]), DeskHttp.Int(u["completion_tokens"]), DeskHttp.Int(u["prompt_tokens_details"]?["cached_tokens"]));
            return true;
        }, Why, ct);
        if (finish == "length") throw new GuideException(GuideError.Failed, L.T("AI 的回答太长，被截断了：把事情分小一点再说。"));
        if (text.Length == 0) throw NoAnswer();
        return text.ToString();
    }

    private static void OtherHeaders(HttpRequestMessage req)
    {
        if (OtherKey.Length > 0) req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", OtherKey);
    }

    private static GuideException NoAnswer() => new(GuideError.Failed, L.T("AI 没有回答，再试一次？"));

    /// 出错时把服务商自己说的原因交出来。Key 不对：算「AI 没接好」，提问框上给「打开设置」
    public static Exception Why(int status, string raw)
    {
        JsonNode? j = null;
        try { j = JsonNode.Parse(raw); } catch (JsonException) { }
        if (j is JsonArray { Count: > 0 } a) j = a[0];   // Gemini 的报错包在数组里
        var o = j as JsonObject;
        var said = DeskHttp.Str((o?["error"] as JsonObject)?["message"]);
        if (said.Length == 0) said = DeskHttp.Str(o?["error"]);
        if (said.Length == 0) said = DeskHttp.Str(o?["message"]);
        var more = said.Length > 0 ? "\n" + said : "";
        return status switch
        {
            401 or 403 => new GuideException(GuideError.NoAI, L.T("API Key 不对，或者没有权限：在「设置」里换一个。") + more),
            429 => new GuideException(GuideError.Failed, L.T("额度用完了，或者问得太快，等一会儿再试。") + more),
            _ => new GuideException(GuideError.Failed, L.F("AI 服务出错（{0}）", status) + more),
        };
    }

    // MARK: 这家有哪些模型

    public static async Task<List<string>> ModelsAsync(AIService s, CancellationToken ct)
    {
        if (s == AIService.ChatGPT) return await ChatGPTClient.ModelsAsync(ct);
        using var req = new HttpRequestMessage(HttpMethod.Get, s == AIService.Claude ? ClaudeUrl + "/v1/models?limit=100" : OtherBase() + "/models");
        if (s == AIService.Claude) ClaudeHeaders(req); else OtherHeaders(req);
        var (status, raw) = await DeskHttp.SendAsync(req, TimeSpan.FromSeconds(20), ct);
        if (status != 200) throw Why(status, raw);
        JsonNode? j = null;
        try { j = JsonNode.Parse(raw); } catch (JsonException) { }
        var ids = (j?["data"] as JsonArray ?? new JsonArray()).OfType<JsonObject>().Select(m => DeskHttp.Str(m["id"])).Where(x => x.Length > 0).ToList();
        if (s == AIService.Other) ids.Sort(StringComparer.OrdinalIgnoreCase);
        return ids;
    }
}

/// 一次请求里网页搜索的次数和引用的网页
internal sealed class WebSearches
{
    public int Count;
    public JsonArray Sources { get; } = new();
    public void Cite(JsonNode? a)
    {
        if (DeskHttp.Str(a?["type"]) != "url_citation" || DeskHttp.Str(a?["url"]) is not { Length: > 0 } url || Sources.Count >= 20) return;
        if (Sources.Any(x => DeskHttp.Str(x?["url"]) == url)) return;
        Sources.Add(new JsonObject { ["url"] = url, ["title"] = DeskHttp.Str(a?["title"]) });
    }
}

// MARK: - 发请求（三家都走这里）

internal static class DeskHttp
{
    // 不跟着跳转走：Key 只发给你选的那个地址
    private static readonly HttpClient Http = new(new SocketsHttpHandler
    {
        AllowAutoRedirect = false,
        PooledConnectionIdleTimeout = TimeSpan.FromSeconds(60),
        PooledConnectionLifetime = TimeSpan.FromMinutes(5),
        ConnectTimeout = TimeSpan.FromSeconds(20),
    })
    {
        Timeout = Timeout.InfiniteTimeSpan,   // 每个请求自己计时
        DefaultRequestVersion = HttpVersion.Version20,
        DefaultVersionPolicy = HttpVersionPolicy.RequestVersionOrLower,
    };

    /// 这么久一个字都没来就算超时（一直有数据就不算）
    public static TimeSpan Idle = TimeSpan.FromSeconds(90);

    public static string Str(JsonNode? n) => n is JsonValue v && v.TryGetValue<string>(out var s) ? s : "";
    public static int Int(JsonNode? n) => n is JsonValue v ? v.TryGetValue<int>(out var i) ? i : v.TryGetValue<double>(out var d) ? (int)d : 0 : 0;

    /// 发出去，一条一条收（SSE）。on 返回 false 就不再收；refused：不是 200 时按状态码和回来的内容（最多 4000 字）说清楚哪里不对
    public static async Task StreamAsync(HttpRequestMessage req, JsonObject body, Func<JsonObject, bool> on, Func<int, string, Exception> refused, CancellationToken ct)
    {
        using var idle = CancellationTokenSource.CreateLinkedTokenSource(ct);
        idle.CancelAfter(Idle);
        req.Headers.Accept.Add(new MediaTypeWithQualityHeaderValue("text/event-stream"));
        req.Content = new StringContent(body.ToJsonString(), Encoding.UTF8, "application/json");
        try
        {
            using var resp = await Http.SendAsync(req, HttpCompletionOption.ResponseHeadersRead, idle.Token);
            await using var stream = await resp.Content.ReadAsStreamAsync(idle.Token);
            using var reader = new StreamReader(stream, Encoding.UTF8);
            if (resp.StatusCode != HttpStatusCode.OK)
            {
                var buf = new char[4000];
                int n = await reader.ReadBlockAsync(buf, idle.Token);
                Log.Write($"AI 接口回应 {(int)resp.StatusCode}");
                throw refused((int)resp.StatusCode, new string(buf, 0, n));
            }
            while (await reader.ReadLineAsync(idle.Token) is { } line)
            {
                idle.CancelAfter(Idle);
                if (!line.StartsWith("data:", StringComparison.Ordinal)) continue;
                var p = line[5..].Trim();
                if (p == "[DONE]") return;
                JsonObject? o;
                try { o = JsonNode.Parse(p) as JsonObject; } catch (JsonException) { continue; }
                if (o != null && !on(o)) return;
            }
        }
        catch (Exception e) when (Network(e, ct) is { } g) { throw g; }
    }

    /// 一次收完的请求（模型列表、登录接口）
    public static async Task<(int Status, string Body)> SendAsync(HttpRequestMessage req, TimeSpan timeout, CancellationToken ct)
    {
        using var limit = CancellationTokenSource.CreateLinkedTokenSource(ct);
        limit.CancelAfter(timeout);
        try
        {
            using var resp = await Http.SendAsync(req, limit.Token);
            return ((int)resp.StatusCode, await resp.Content.ReadAsStringAsync(limit.Token));
        }
        catch (Exception e) when (Network(e, ct) is { } g) { throw g; }
    }

    /// 超时、断网：说人话；你自己停的（ct）和别的错原样往上走
    private static GuideException? Network(Exception e, CancellationToken ct)
    {
        if (e is OperationCanceledException && !ct.IsCancellationRequested) return new GuideException(GuideError.Failed, L.T("AI 太久没回答，再试一次？"));
        if (e is not (HttpRequestException or IOException)) return null;
        Log.Write($"AI 网络错误：{(e as HttpRequestException)?.HttpRequestError.ToString() ?? e.GetType().Name}");
        return new GuideException(GuideError.Failed, L.T("连不上 AI 服务，请检查网络。"));
    }
}

// MARK: - 存在这台电脑上的设置和钥匙

/// %LOCALAPPDATA%\Typefly Desk\ai.json（和输入法的分开）：选了哪家、哪个模型是明文；Key 和登录凭证用 DPAPI 加密，只有这台电脑上的你能解开
internal static class DeskStore
{
    /// 自测用的临时文件夹
    public static string? FolderForTest;
    public static string Folder => FolderForTest ?? (Log.IsTestCopy ? Path.Combine(Log.Folder, "Typefly Desk")
        : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Typefly Desk"));
    public static string FilePath => Path.Combine(Folder, "ai.json");

    private static readonly object Gate = new();
    private static Dictionary<string, string>? values;
    private static readonly Dictionary<string, string> plain = new();   // 解开过的，免得每次都解

    /// 自测用：当成程序刚打开，重新从文件读
    public static void ForgetForTest() { lock (Gate) { values = null; plain.Clear(); } }

    private static Dictionary<string, string> Values()
    {
        if (values != null) return values;
        try { if (File.Exists(FilePath)) values = JsonSerializer.Deserialize<Dictionary<string, string>>(File.ReadAllText(FilePath)); }
        catch (Exception e) { Log.Write($"读取 AI 设置失败：{e.GetType().Name}"); }
        return values ??= new();
    }

    public static string Get(string name) { lock (Gate) return Values().GetValueOrDefault(name, ""); }

    /// 空的就删掉。存不进文件时先在内存里生效，返回 false
    public static bool Set(string name, string value)
    {
        lock (Gate)
        {
            var v = Values();
            if (v.GetValueOrDefault(name, "") == value) return true;
            if (value.Length == 0) v.Remove(name); else v[name] = value;
            try
            {
                Directory.CreateDirectory(Folder);
                var tmp = FilePath + ".tmp";
                File.WriteAllText(tmp, JsonSerializer.Serialize(v));
                File.Move(tmp, FilePath, true);
                return true;
            }
            catch (Exception e) { Log.Write($"保存 AI 设置失败：{e.GetType().Name}"); return false; }
        }
    }

    public static string GetSecret(string name)
    {
        lock (Gate)
        {
            if (plain.TryGetValue(name, out var p)) return p;
            var s = Get(name);
            if (s.Length == 0) return "";
            try { p = Encoding.UTF8.GetString(ProtectedData.Unprotect(Convert.FromBase64String(s), null, DataProtectionScope.CurrentUser)); }
            catch (Exception e) { Log.Write($"解不开存下的 {name}：{e.GetType().Name}"); p = ""; }
            return plain[name] = p;
        }
    }

    public static bool SetSecret(string name, string value)
    {
        lock (Gate)
        {
            if (value.Length == 0) { plain.Remove(name); return Set(name, ""); }
            plain[name] = value;
            string sealedText;
            try { sealedText = Convert.ToBase64String(ProtectedData.Protect(Encoding.UTF8.GetBytes(value), null, DataProtectionScope.CurrentUser)); }
            catch (Exception e)
            {
                // 加不了密就不写文件（绝不存明文），只在这次打开期间有效
                Log.Write($"加密不了 {name}：{e.GetType().Name}");
                Set(name, "");
                return false;
            }
            return Set(name, sealedText);
        }
    }
}
