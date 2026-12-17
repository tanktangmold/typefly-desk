using System.Diagnostics;
using System.Net;
using System.Net.Http.Headers;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace TypeflyGuide;

// 用 ChatGPT 订阅（Plus / Pro）的额度：OpenAI 官方「Sign in with ChatGPT」的套餐额度（plan usage）流程。
// 文档：https://developers.openai.com/siwc/token-sharing-open-source
// 登录凭证、client ID、host ID 加密存在 DeskStore；日志里不记 token、code 和你说的话。

internal static class ChatGPTErrors
{
    public static GuideException NotConnected() => new(GuideError.NoAI, L.T("还没连接 ChatGPT：在「设置」里连接。"));
    public static GuideException Reconnect() => new(GuideError.NoAI, L.T("ChatGPT 连接已失效：在「设置」里重新连接。"));
    public static GuideException NotGranted() => new(GuideError.NoAI, L.T("登录时没有允许使用 ChatGPT 订阅额度：在「设置」里重新连接并允许。"));
    public static GuideException NotEligible() => new(GuideError.NoAI, L.T("这个 ChatGPT 账号不能把订阅额度用在其他 App 里（需要 Plus 或 Pro）。"));
    public static GuideException UsageLimit() => Failed(L.T("订阅额度暂时用完了，可在 chatgpt.com/settings/usage 查看。"));
    public static GuideException Unavailable() => Failed(L.T("暂时不可用，请稍后再试。"));
    public static GuideException Failed(string message) => new(GuideError.Failed, L.F("ChatGPT：{0}", message));
}

/// 一次登录得到的凭证
internal sealed class ChatGPTTokens
{
    public string ClientId { get; set; } = "";
    public string AccessToken { get; set; } = "";
    public string RefreshToken { get; set; } = "";
    public DateTimeOffset ExpiresAt { get; set; }
    public string Email { get; set; } = "";
}

internal static class ChatGPTAuth
{
    private const string AuthorizeUrl = "https://auth.openai.com/api/accounts/authorize";
    private const string TokenUrl = "https://auth.openai.com/api/accounts/oauth/token";
    private const string DiscoveryUrl = "https://auth.openai.com/.well-known/openid-configuration";
    public const string Resource = "https://api.openai.com/v1";
    private const string UsageScope = "chatgpt.tokens.use.direct";
    private const string Scope = "openid profile email offline_access resource.invoke " + UsageScope;
    private const string AppName = "Typefly Desk";
    private const string FirstTimeClient = "dynamic_agent_client";   // 第一次登录用它，之后用发下来的 oaiapp_…

    public static bool IsConnected => Load() != null;
    public static string Email => Load()?.Email ?? "";

    private static ChatGPTTokens? Load()
    {
        var s = DeskStore.GetSecret("chatgpt.tokens");
        if (s.Length == 0) return null;
        try { return JsonSerializer.Deserialize<ChatGPTTokens>(s); } catch (JsonException) { return null; }
    }

    private static void Save(ChatGPTTokens? t) => DeskStore.SetSecret("chatgpt.tokens", t == null ? "" : JsonSerializer.Serialize(t));
    public static void Forget() => Save(null);

    /// 本设备的 host ID：第一次登录前生成，之后一直用同一个
    private static string HostId()
    {
        var id = DeskStore.GetSecret("chatgpt.host");
        if (id.Length > 0) return id;
        id = "urn:uuid:" + Guid.NewGuid().ToString("D");
        DeskStore.SetSecret("chatgpt.host", id);
        return id;
    }

    // MARK: 登录：在这台电脑上开一个只收一次的回调地址，用默认浏览器打开登录页

    /// 走完一次登录。ct 取消时抛 OperationCanceledException，别的失败抛 GuideException
    public static async Task ConnectAsync(Action<string> status, CancellationToken ct)
    {
        var listener = new TcpListener(IPAddress.Loopback, 0);
        try
        {
            listener.Start();
            var (url, pending) = MakeAuthorization($"http://127.0.0.1:{((IPEndPoint)listener.LocalEndpoint).Port}/auth/callback");
            status(L.T("已在浏览器打开 ChatGPT 登录页，登录并允许以后回到这里…"));
            try { Process.Start(new ProcessStartInfo(url) { UseShellExecute = true }); }
            catch (Exception e)
            {
                Log.Write($"打开 ChatGPT 登录页失败：{e.GetType().Name}");
                throw ChatGPTErrors.Failed(L.T("打不开浏览器，请检查 Windows 的默认浏览器设置。"));
            }
            var callback = await WaitForCallbackAsync(listener, pending.State, ct);
            status(L.T("正在完成连接…"));
            await FinishAsync(callback, pending, ct);
        }
        catch (SocketException e)
        {
            Log.Write($"ChatGPT 登录回调端口打不开：{e.SocketErrorCode}");
            throw ChatGPTErrors.Failed(L.T("本机回调地址打不开，请重试。"));
        }
        finally { listener.Stop(); }
    }

    internal sealed record Pending(string ClientId, string Verifier, string State, string Nonce, string RedirectUri);

    /// 登录第一步：拼授权网址（PKCE）
    internal static (string Url, Pending Pending) MakeAuthorization(string redirectUri)
    {
        var issued = DeskStore.GetSecret("chatgpt.client");
        var pending = new Pending(issued.Length > 0 ? issued : FirstTimeClient, Random(32), Random(16), Random(16), redirectUri);
        var items = new List<(string, string)>
        {
            ("client_id", pending.ClientId),
            ("ext_agent_host_id", HostId()),
            ("response_type", "code"),
            ("redirect_uri", redirectUri),
            ("scope", Scope),
            ("resource", Resource),
            ("state", pending.State),
            ("nonce", pending.Nonce),
            ("code_challenge", Base64Url(SHA256.HashData(Encoding.UTF8.GetBytes(pending.Verifier)))),
            ("code_challenge_method", "S256"),
        };
        if (issued.Length == 0) items.Add(("agent_name_hint", AppName));
        return (AuthorizeUrl + "?" + FormEncode(items), pending);
    }

    /// 登录第二步：用回调里的 code 换凭证
    private static async Task FinishAsync(Dictionary<string, string> q, Pending pending, CancellationToken ct)
    {
        if (q.TryGetValue("error", out var err))
        {
            Log.Write("ChatGPT 登录没有完成");
            throw err == "access_denied" ? ChatGPTErrors.NotGranted() : ChatGPTErrors.Failed(q.GetValueOrDefault("error_description", err));
        }
        var code = q.GetValueOrDefault("code", "");
        if (code.Length == 0) throw ChatGPTErrors.Failed(L.T("登录回调里没有 code，请重试。"));

        // 第一次登录：回调带回发给这个 App 的 client ID；以后登录可能不带，带了就必须一致
        var returned = q.GetValueOrDefault("client_id", "");
        var clientId = pending.ClientId;
        if (clientId == FirstTimeClient)
        {
            if (returned.Length == 0 || returned == FirstTimeClient) throw ChatGPTErrors.Failed(L.T("注册没有完成（没收到 client ID），请重试。"));
            clientId = returned;
        }
        else if (returned.Length > 0 && returned != clientId) throw ChatGPTErrors.Failed(L.T("登录回调的 client ID 不一致，请重试。"));

        JsonObject json;
        try
        {
            json = await PostFormAsync(TokenUrl, new()
            {
                ("grant_type", "authorization_code"), ("client_id", clientId), ("code", code),
                ("code_verifier", pending.Verifier), ("redirect_uri", pending.RedirectUri), ("resource", Resource),
            }, ct);
        }
        catch (OAuthException e) { throw ChatGPTErrors.Failed(e.Description.Length > 0 ? e.Description : e.Code); }

        string access = DeskHttp.Str(json["access_token"]), refresh = DeskHttp.Str(json["refresh_token"]);
        if (access.Length == 0 || refresh.Length == 0) throw ChatGPTErrors.Failed(L.T("登录没有拿到凭证，请重试。"));
        // 必须真的授予了「使用 ChatGPT 订阅额度」
        if (!DeskHttp.Str(json["scope"]).Split(' ').Contains(UsageScope)) throw ChatGPTErrors.NotGranted();

        // ID token 直接从 OpenAI 的 token 接口通过 HTTPS 拿到；核对 nonce、aud、过期时间
        var email = "";
        if (Claims(DeskHttp.Str(json["id_token"])) is { } claims)
        {
            bool mine = claims["aud"] is JsonArray a ? a.Any(x => DeskHttp.Str(x) == clientId) : DeskHttp.Str(claims["aud"]) == clientId;
            bool fresh = claims["exp"] is not JsonValue v || !v.TryGetValue<double>(out var exp) || exp > DateTimeOffset.UtcNow.ToUnixTimeSeconds();
            if (DeskHttp.Str(claims["nonce"]) != pending.Nonce || !mine || !fresh) throw ChatGPTErrors.Failed(L.T("登录校验失败，请重试。"));
            email = DeskHttp.Str(claims["email"]);
        }
        DeskStore.SetSecret("chatgpt.client", clientId);
        Save(new ChatGPTTokens { ClientId = clientId, AccessToken = access, RefreshToken = refresh, ExpiresAt = Expiry(json), Email = email });
        Log.Write("ChatGPT 已连接");
    }

    private static DateTimeOffset Expiry(JsonObject json) =>
        DateTimeOffset.UtcNow.AddSeconds(DeskHttp.Int(json["expires_in"]) is > 0 and var n ? n : 3600);

    // MARK: 本机回调：只监听 127.0.0.1，只收 state 对得上的那一次 GET /auth/callback

    internal static async Task<Dictionary<string, string>> WaitForCallbackAsync(TcpListener listener, string state, CancellationToken ct)
    {
        var done = new TaskCompletionSource<Dictionary<string, string>>(TaskCreationOptions.RunContinuationsAsynchronously);
        using var stop = CancellationTokenSource.CreateLinkedTokenSource(ct);
        using var reg = ct.Register(() => done.TrySetCanceled(ct));
        _ = Task.Run(async () =>
        {
            while (!stop.IsCancellationRequested)
            {
                TcpClient client;
                try { client = await listener.AcceptTcpClientAsync(stop.Token); }
                catch { break; }   // 已停止或已取消
                _ = Task.Run(() => AnswerBrowserAsync(client, state, done));
            }
        }, CancellationToken.None);
        try { return await done.Task; }
        finally { stop.Cancel(); }
    }

    private static async Task AnswerBrowserAsync(TcpClient client, string state, TaskCompletionSource<Dictionary<string, string>> done)
    {
        using (client)
        {
            try
            {
                using var limit = new CancellationTokenSource(TimeSpan.FromSeconds(15));   // 浏览器预连接可能一直不发请求
                var stream = client.GetStream();
                var buf = new byte[65_536];
                int n = 0;
                while (n < buf.Length && !Encoding.ASCII.GetString(buf, 0, n).Contains("\r\n\r\n"))
                {
                    int got = await stream.ReadAsync(buf.AsMemory(n), limit.Token);
                    if (got <= 0) break;
                    n += got;
                }
                var line = Encoding.ASCII.GetString(buf, 0, n).Split("\r\n")[0].Split(' ');
                var target = line.Length > 1 ? line[1] : "";
                int qi = target.IndexOf('?');
                var q = qi >= 0 ? ParseQuery(target[(qi + 1)..]) : new();
                bool ours = line[0] == "GET" && qi >= 0 && target[..qi] == "/auth/callback" && q.GetValueOrDefault("state", "") == state;
                var msg = q.ContainsKey("code") ? L.T("登录好了，可以关掉这个页面，回到 Typefly Desk 的设置窗口。") : L.T("没有完成连接，请回到 Typefly Desk 的设置窗口重试。");
                var body = !ours ? "" : "<!doctype html><html><head><meta charset=\"utf-8\"><title>Typefly Desk</title></head>" +
                    "<body style=\"font-family:'Segoe UI',system-ui,sans-serif;text-align:center;padding:60px 24px;color:#333\">" +
                    $"<p style=\"font-size:18px\">{WebUtility.HtmlEncode(msg)}</p></body></html>";
                var bytes = Encoding.UTF8.GetBytes(body);
                var head = $"HTTP/1.1 {(ours ? "200 OK" : "404 Not Found")}\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: {bytes.Length}\r\nConnection: close\r\n\r\n";
                await stream.WriteAsync(Encoding.ASCII.GetBytes(head), limit.Token);
                await stream.WriteAsync(bytes, limit.Token);
                if (ours) done.TrySetResult(q);
            }
            catch { /* 单个连接出错不影响继续等回调 */ }
        }
    }

    private static Dictionary<string, string> ParseQuery(string query)
    {
        var q = new Dictionary<string, string>();
        foreach (var pair in query.Split('&', StringSplitOptions.RemoveEmptyEntries))
        {
            int eq = pair.IndexOf('=');
            static string Decode(string s) => Uri.UnescapeDataString(s.Replace('+', ' '));
            q.TryAdd(Decode(eq >= 0 ? pair[..eq] : pair), eq >= 0 ? Decode(pair[(eq + 1)..]) : "");   // 同名取第一个
        }
        return q;
    }

    // MARK: 断开：撤销 refresh token，清掉本地凭证（client ID 和 host ID 保留，下次登录复用）

    public static async Task DisconnectAsync()
    {
        var t = Load();
        Forget();
        Log.Write("ChatGPT 已断开");
        if (t == null) return;
        try
        {
            using var req = new HttpRequestMessage(HttpMethod.Get, DiscoveryUrl);
            var (_, raw) = await DeskHttp.SendAsync(req, TimeSpan.FromSeconds(30), CancellationToken.None);
            if (DeskHttp.Str(JsonNode.Parse(raw)?["revocation_endpoint"]) is { Length: > 0 } url)
                await PostFormAsync(url, new() { ("token", t.RefreshToken), ("token_type_hint", "refresh_token"), ("client_id", t.ClientId) }, CancellationToken.None);
        }
        catch (Exception e) { Log.Write($"撤销 ChatGPT 凭证失败：{e.GetType().Name}"); }   // 你还可以在 ChatGPT 的设置里断开
    }

    // MARK: 自动刷新：access token 一小时过期，提前两分钟换新的；同时只刷新一次

    private static readonly object RefreshGate = new();
    private static Task<ChatGPTTokens>? refreshing;

    internal static async Task<string> AccessTokenAsync(bool forceRefresh, CancellationToken ct)
    {
        var t = Load() ?? throw ChatGPTErrors.NotConnected();
        if (!forceRefresh && t.ExpiresAt - DateTimeOffset.UtcNow > TimeSpan.FromSeconds(120)) return t.AccessToken;
        Task<ChatGPTTokens> task;
        lock (RefreshGate)
            task = refreshing ??= Task.Run(async () =>
            {
                try { return await RefreshAsync(t); }
                finally { lock (RefreshGate) refreshing = null; }
            });
        return (await task.WaitAsync(ct)).AccessToken;
    }

    private static async Task<ChatGPTTokens> RefreshAsync(ChatGPTTokens t)
    {
        JsonObject json;
        try
        {
            json = await PostFormAsync(TokenUrl, new()
            {
                ("grant_type", "refresh_token"), ("client_id", t.ClientId), ("refresh_token", t.RefreshToken), ("resource", Resource),
            }, CancellationToken.None);
        }
        catch (OAuthException e)
        {
            Log.Write($"ChatGPT 刷新凭证失败：{e.Code}");
            // 服务器一时出错、太忙：凭证还是好的，别让你重新登录
            if (e.Status == 429 || e.Status >= 500) throw ChatGPTErrors.Unavailable();
            Forget();   // invalid_grant、refresh_token_expired 等：凭证作废
            throw ChatGPTErrors.Reconnect();
        }
        var access = DeskHttp.Str(json["access_token"]);
        if (access.Length == 0) throw ChatGPTErrors.Unavailable();
        var next = DeskHttp.Str(json["refresh_token"]);   // 每次刷新都会换新的 refresh token
        var n = new ChatGPTTokens { ClientId = t.ClientId, AccessToken = access, RefreshToken = next.Length > 0 ? next : t.RefreshToken, ExpiresAt = Expiry(json), Email = t.Email };
        if (Load() != null) Save(n);   // 刷新的时候你点了「断开」：不再存回去
        return n;
    }

    // MARK: 工具

    /// OAuth 接口返回的错误（error / error_description）
    private sealed class OAuthException(int status, string code, string description) : Exception(code)
    {
        public int Status { get; } = status;
        public string Code { get; } = code;
        public string Description { get; } = description;
    }

    private static string Random(int bytes) => Base64Url(RandomNumberGenerator.GetBytes(bytes));
    private static string Base64Url(byte[] d) => Convert.ToBase64String(d).Replace('+', '-').Replace('/', '_').TrimEnd('=');

    private static JsonObject? Claims(string jwt)
    {
        var parts = jwt.Split('.');
        if (parts.Length < 2) return null;
        var s = parts[1].Replace('-', '+').Replace('_', '/');
        try { return JsonNode.Parse(Convert.FromBase64String(s.PadRight((s.Length + 3) / 4 * 4, '='))) as JsonObject; }
        catch (Exception e) when (e is FormatException or JsonException) { return null; }
    }

    private static string FormEncode(IEnumerable<(string Name, string Value)> fields) =>
        string.Join("&", fields.Select(f => $"{f.Name}={Uri.EscapeDataString(f.Value)}"));

    private static async Task<JsonObject> PostFormAsync(string url, List<(string, string)> fields, CancellationToken ct)
    {
        using var req = new HttpRequestMessage(HttpMethod.Post, url)
        {
            Content = new StringContent(FormEncode(fields), Encoding.UTF8, new MediaTypeHeaderValue("application/x-www-form-urlencoded")),
        };
        var (status, raw) = await DeskHttp.SendAsync(req, TimeSpan.FromSeconds(30), ct);
        JsonObject? json = null;
        try { json = JsonNode.Parse(raw) as JsonObject; } catch (JsonException) { }
        if (status is < 200 or >= 300)
            throw new OAuthException(status, DeskHttp.Str(json?["error"]) is { Length: > 0 } c ? c : $"HTTP {status}", DeskHttp.Str(json?["error_description"]));
        return json ?? new JsonObject();
    }
}

/// POST https://api.openai.com/v1/responses（这个流程只支持 Responses API，必须 store=false、stream=true）
internal static class ChatGPTClient
{
    private enum Again { Unauthorized, Retry }
    private sealed class TryAgain(Again kind) : Exception { public Again Kind { get; } = kind; }

    /// image：base64 的 JPEG（没有就是空）；web：不是 null 就让服务器可以上网搜，搜了几次、引用的网页记在里面
    public static async Task<string> CompleteAsync(string model, string instructions, string input, string image, WebSearches? web, CancellationToken ct)
    {
        bool refreshed = false;
        for (int attempt = 0; attempt < 3; attempt++)
        {
            var token = await ChatGPTAuth.AccessTokenAsync(refreshed, ct);
            try { return await StreamAsync(model, instructions, input, image, web, token, ct); }
            catch (TryAgain t) when (t.Kind == Again.Unauthorized)
            {
                if (refreshed) { ChatGPTAuth.Forget(); throw ChatGPTErrors.Reconnect(); }
                refreshed = true;   // access token 可能刚被撤销或过期：强制刷新一次再试
            }
            catch (TryAgain) { if (attempt < 2) await Task.Delay(TimeSpan.FromSeconds(attempt + 1), ct); }
        }
        throw ChatGPTErrors.Unavailable();
    }

    /// 同一份说明用同一个缓存键，服务器才会复用算过的前缀。只是说明的指纹，不含你说的话
    private static string CacheKey(string instructions) =>
        "typefly-desk-" + Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(instructions)))[..16].ToLowerInvariant();

    internal static string? UrlForTest;   // 测试：问这台电脑上的假服务器

    internal static async Task<string> StreamAsync(string model, string instructions, string input, string image, WebSearches? web, string token, CancellationToken ct)
    {
        var content = new JsonArray(new JsonObject { ["type"] = "input_text", ["text"] = input });
        // high：看得清界面上的小字
        if (image.Length > 0) content.Add(new JsonObject { ["type"] = "input_image", ["image_url"] = "data:image/jpeg;base64," + image, ["detail"] = "high" });
        var body = new JsonObject
        {
            ["model"] = model,
            ["instructions"] = instructions,
            ["input"] = new JsonArray(new JsonObject { ["role"] = "user", ["content"] = content }),
            ["store"] = false,
            ["stream"] = true,
            ["prompt_cache_key"] = CacheKey(instructions),
        };
        if (web != null) body["tools"] = new JsonArray(new JsonObject { ["type"] = "web_search" });
        using var req = new HttpRequestMessage(HttpMethod.Post, (UrlForTest ?? ChatGPTAuth.Resource) + "/responses");
        req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", token);
        var text = new StringBuilder();
        bool completed = false;
        await DeskHttp.StreamAsync(req, body, o =>
        {
            switch (DeskHttp.Str(o["type"]))
            {
                case "response.output_text.delta":
                    text.Append(DeskHttp.Str(o["delta"]));
                    break;
                case "response.output_item.done" when web != null && o["item"] is JsonObject item:
                    if (DeskHttp.Str(item["type"]) == "web_search_call") web.Count++;
                    foreach (var part in (item["content"] as JsonArray ?? new()).OfType<JsonObject>())
                        foreach (var a in part["annotations"] as JsonArray ?? new()) web.Cite(a);
                    break;
                case "response.output_text.annotation.added":
                    web?.Cite(o["annotation"]);
                    break;
                case "response.completed":
                    completed = true;
                    var r = o["response"] as JsonObject;
                    if (text.Length == 0) text.Append(OutputText(r));
                    if (r?["usage"] is JsonObject u)
                        Log.Write($"AI 用量：ChatGPT {model}，输入 {DeskHttp.Int(u["input_tokens"])}（缓存 {DeskHttp.Int(u["input_tokens_details"]?["cached_tokens"])}），输出 {DeskHttp.Int(u["output_tokens"])}");
                    return false;
                case "response.incomplete":
                    throw ChatGPTErrors.Failed(L.T("回答太长，被截断了：把事情分小一点再说。"));
                case "response.failed":
                    throw Classify(0, o["response"]?["error"], "");
                case "error":
                    throw Classify(0, o["error"] ?? o, "");
            }
            return true;
        }, (status, raw) =>
        {
            JsonObject? j = null;
            try { j = JsonNode.Parse(raw) as JsonObject; } catch (JsonException) { }
            return Classify(status, j?["error"], DeskHttp.Str(j?["detail"]));
        }, ct);
        if (!completed) throw ChatGPTErrors.Failed(L.T("回复中断了，请再试一次。"));
        if (text.Length == 0) throw ChatGPTErrors.Failed(L.T("没有返回内容，再试一次？"));
        return text.ToString();
    }

    /// 从完整的 response 里取文字（没收到 delta 时用）
    private static string OutputText(JsonObject? response) =>
        string.Concat((response?["output"] as JsonArray ?? new()).OfType<JsonObject>()
            .SelectMany(item => (item["content"] as JsonArray ?? new()).OfType<JsonObject>())
            .Where(c => DeskHttp.Str(c["type"]) == "output_text").Select(c => DeskHttp.Str(c["text"])));

    /// 按文档里的错误码分类：哪些要重试、哪些要重新登录、哪些直接告诉你
    internal static Exception Classify(int status, JsonNode? error, string detail)
    {
        var code = DeskHttp.Str((error as JsonObject)?["code"]);
        var message = DeskHttp.Str((error as JsonObject)?["message"]);
        if (message.Length == 0) message = detail.Length > 0 ? detail : $"HTTP {status}";
        if (code.Length > 0) Log.Write($"ChatGPT 错误码：{code}");
        return code switch
        {
            "subscription_sharing_user_not_eligible" => ChatGPTErrors.NotEligible(),
            "subscription_sharing_usage_limit_exceeded" => ChatGPTErrors.UsageLimit(),
            "chatpass_v2_scope_not_authorized" or "chatpass_v2_invalid_authorization_context" => ChatGPTErrors.NotGranted(),
            "subscription_sharing_invalid_user" => new TryAgain(Again.Unauthorized),
            "subscription_sharing_usage_unavailable" or "subscription_sharing_user_unavailable" or
            "server_is_overloaded" or "server_error" or "slow_down" => new TryAgain(Again.Retry),
            _ => status switch
            {
                401 => new TryAgain(Again.Unauthorized),
                429 => ChatGPTErrors.UsageLimit(),
                500 or 502 or 503 or 504 => new TryAgain(Again.Retry),
                _ => ChatGPTErrors.Failed(code.Length == 0 ? message : $"{code}：{message}"),
            },
        };
    }

    // MARK: 模型列表：只列 visibility 为 list 的（全被过滤掉时列全部）

    public static async Task<List<string>> ModelsAsync(CancellationToken ct)
    {
        using var req = new HttpRequestMessage(HttpMethod.Get, ChatGPTAuth.Resource + "/models");
        req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", await ChatGPTAuth.AccessTokenAsync(false, ct));
        var (status, raw) = await DeskHttp.SendAsync(req, TimeSpan.FromSeconds(60), ct);
        if (status != 200) throw ChatGPTErrors.Failed(L.F("拿不到模型列表（HTTP {0}）", status));
        return ParseModels(raw);
    }

    internal static List<string> ParseModels(string raw)
    {
        JsonNode? json = null;
        try { json = JsonNode.Parse(raw); } catch (JsonException) { }
        // 可能是 {"data":[…]}、{"models":[…]}，也可能直接是数组
        var list = json as JsonArray ?? (json as JsonObject)?.Select(p => p.Value).OfType<JsonArray>().FirstOrDefault(a => a.Any(x => x is JsonObject)) ?? new();
        var all = list.OfType<JsonObject>()
            .Select(m => (Id: new[] { "slug", "id", "model" }.Select(k => DeskHttp.Str(m[k])).FirstOrDefault(x => x.Length > 0) ?? "", Shown: DeskHttp.Str(m["visibility"]) is "" or "list"))
            .Where(m => m.Id.Length > 0).ToList();
        var ids = all.Where(m => m.Shown).Select(m => m.Id).ToList();
        if (ids.Count == 0) ids = all.Select(m => m.Id).ToList();
        return ids.Count > 0 ? ids : throw ChatGPTErrors.Failed(L.T("模型列表格式不认识。"));
    }
}
