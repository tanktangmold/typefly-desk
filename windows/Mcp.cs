using System.Collections.Concurrent;
using System.Diagnostics;
using System.Net;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Security.AccessControl;
using System.Security.Cryptography;
using System.Security.Principal;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Interop.UIAutomationClient;
using Microsoft.Win32;

namespace TypeflyGuide;

// MARK: - 给别的 AI 用（MCP）
//
// 和 Mac 版（MacIME/Guide/Sources/MCPServer.swift）一样：Claude、ChatGPT、Gemini 这类桌面 Agent 接上 Typefly Desk，
// 用它代替「截图 → 猜坐标 → 点」：read_window 用 UI Automation 读出窗口里的按钮、框、开关（带编号的文字单子，不用截图），
// click / set_text / choose / toggle / press_key / scroll 按编号直接对那个控件下命令（不动鼠标，窗口在后面也行），
// 做完顺手把新的单子带回去。画出来的界面读不到时才用 screenshot。
//
// 怎么接：Desk 自己在 127.0.0.1 上开一个 MCP 接口（Streamable HTTP，只回 JSON），要带令牌
// （%APPDATA%\Typefly Desk\mcp.json，只有你自己读得到）。用命令接的（Claude Desktop、Codex…）：配 `TypeflyGuide.exe --mcp`，
// 它只是把一行行 JSON 转给正在跑的 Desk。默认关着：设置 › 接入其他 AI 里打开（HKCU\Software\Typefly\Desk McpOn）。
// 付款、删除、发送这类按钮照样不按（Uia.Risky / GuideStep.IsRisky，和向导自己一样），密码框不填：留给你。

internal static class Mcp
{
    public const string ProtocolVersion = "2025-06-18";
    public const int PreferredPort = 47821;
    private const string RegKey = @"Software\Typefly\Desk";

    private static TcpListener? listener;
    private static CancellationTokenSource? stopping;
    private static bool testMode;
    private static readonly object Gate = new();
    private static bool? testOn;   // 测试用的那一份不写注册表

    public static int Port { get; private set; }
    public static string Token { get; private set; } = "";
    public static string Url => $"http://127.0.0.1:{Port}/mcp";
    public static bool Running => listener != null;
    /// 最近一次有 AI 来用的时间（设置里显示）
    public static DateTime? LastUse { get; internal set; }
    public static int Calls;

    /// 设置 › 接入其他 AI（MCP）：打开就开接口，关上就关
    public static bool On
    {
        get
        {
            if (Log.IsTestCopy) return testOn ?? false;
            try { return (Registry.CurrentUser.OpenSubKey(RegKey)?.GetValue("McpOn") as int? ?? 0) != 0; }
            catch { return false; }
        }
        set
        {
            if (Log.IsTestCopy) testOn = value;
            else
            {
                try { using var k = Registry.CurrentUser.CreateSubKey(RegKey); k.SetValue("McpOn", value ? 1 : 0, RegistryValueKind.DWord); }
                catch (Exception e) { Log.Write($"mcp: 记不下开关 {e.Message}"); }
            }
            if (value) Start(); else Stop();
        }
    }

    public static string Folder
    {
        get
        {
            var root = Log.IsTestCopy ? Log.Folder : Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);
            return Path.Combine(root, "Typefly Desk");
        }
    }
    public static string InfoFile => Path.Combine(Folder, "mcp.json");

    public static void StartIfOn() { if (On) Start(); }

    /// test：自测用，随机端口、随机令牌，不写 mcp.json（不碰正在跑的那个 Desk）
    public static void Start(bool test = false)
    {
        lock (Gate)
        {
            if (listener != null) return;
            testMode = test;
            Token = test ? "test-" + Convert.ToHexString(RandomNumberGenerator.GetBytes(12)).ToLowerInvariant() : (LoadToken() ?? NewToken());
            foreach (var p in test ? new[] { 0 } : new[] { PreferredPort, 0 })
            {
                try
                {
                    var l = new TcpListener(IPAddress.Loopback, p);
                    l.Server.ExclusiveAddressUse = true;
                    l.Start();
                    listener = l;
                    Port = ((IPEndPoint)l.LocalEndpoint).Port;
                    break;
                }
                catch (SocketException e) { Log.Write($"mcp: 端口 {p} 用不了（{e.SocketErrorCode}）"); }
            }
            if (listener == null) { Log.Write("mcp: could not listen"); return; }
            stopping = new CancellationTokenSource();
            var l2 = listener;
            var ct = stopping.Token;
            _ = Task.Run(() => AcceptLoop(l2, ct));
            if (test) return;
            WriteInfo(InfoFile);
            Log.Write($"mcp: listening on 127.0.0.1:{Port}");
        }
    }

    public static void Stop()
    {
        lock (Gate)
        {
            bool was = listener != null && !testMode;
            stopping?.Cancel();
            try { listener?.Stop(); } catch { }
            listener = null;
            Port = 0;
            if (was) try { File.Delete(InfoFile); } catch { }
        }
    }

    /// 换一个令牌（之前配好的都要重新配）
    public static void ResetToken()
    {
        lock (Gate)
        {
            Token = NewToken();
            if (listener != null && !testMode) WriteInfo(InfoFile);
        }
    }

    private static string NewToken()
    {
        var t = Convert.ToHexString(RandomNumberGenerator.GetBytes(24)).ToLowerInvariant();
        if (!Log.IsTestCopy)
            try { using var k = Registry.CurrentUser.CreateSubKey(RegKey); k.SetValue("McpToken", t, RegistryValueKind.String); }
            catch (Exception e) { Log.Write($"mcp: 记不下令牌 {e.Message}"); }
        return t;
    }

    private static string? LoadToken()
    {
        if (Log.IsTestCopy) return null;
        try { return Registry.CurrentUser.OpenSubKey(RegKey)?.GetValue("McpToken") is string { Length: >= 32 } t ? t : null; }
        catch { return null; }
    }

    /// mcp.json：只有你自己读得到（去掉继承的权限，只给当前用户）
    internal static void WriteInfo(string path)
    {
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            var o = new JsonObject { ["pid"] = Environment.ProcessId, ["port"] = Port, ["token"] = Token, ["url"] = Url };
            var bytes = Encoding.UTF8.GetBytes(o.ToJsonString(new JsonSerializerOptions { WriteIndented = true }));
            if (File.Exists(path)) File.Delete(path);
            var sec = new FileSecurity();
            sec.SetAccessRuleProtection(true, false);
            var me = WindowsIdentity.GetCurrent().User!;
            sec.SetOwner(me);
            sec.AddAccessRule(new FileSystemAccessRule(me, FileSystemRights.FullControl, AccessControlType.Allow));
            using var fs = new FileInfo(path).Create(FileMode.CreateNew, FileSystemRights.FullControl, FileShare.None, 4096, FileOptions.None, sec);
            fs.Write(bytes);
        }
        catch (Exception e) { Log.Write($"mcp: 写不了 mcp.json {e.Message}"); }
    }

    // MARK: HTTP（只在本机，最简单的一问一答）

    private static async Task AcceptLoop(TcpListener l, CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            TcpClient c;
            try { c = await l.AcceptTcpClientAsync(ct); }
            catch { break; }
            _ = Task.Run(() => Serve(c));
        }
    }

    private static async Task Serve(TcpClient c)
    {
        using var conn = c;
        try
        {
            c.NoDelay = true;
            var s = c.GetStream();
            using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(15));
            var buf = new MemoryStream();
            var chunk = new byte[16384];
            int headEnd = -1;
            while (headEnd < 0)
            {
                int n = await s.ReadAsync(chunk, timeout.Token);
                if (n <= 0) return;
                buf.Write(chunk, 0, n);
                headEnd = IndexOf(buf.GetBuffer(), (int)buf.Length, "\r\n\r\n"u8);
                if (headEnd < 0 && buf.Length > 65536) return;
            }
            var head = Encoding.UTF8.GetString(buf.GetBuffer(), 0, headEnd);
            var lines = head.Split("\r\n");
            var first = lines[0].Split(' ');
            var headers = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            foreach (var line in lines.Skip(1))
            {
                int i = line.IndexOf(':');
                if (i > 0) headers.TryAdd(line[..i].Trim(), line[(i + 1)..].Trim());
            }
            int need = headers.TryGetValue("content-length", out var cl) && int.TryParse(cl, out var len) ? len : 0;
            if (need < 0 || need > 8 << 20) { await Send(s, 400, ""); return; }
            int bodyStart = headEnd + 4;
            while (buf.Length - bodyStart < need)
            {
                int n = await s.ReadAsync(chunk, timeout.Token);
                if (n <= 0) return;
                buf.Write(chunk, 0, n);
            }
            var body = Encoding.UTF8.GetString(buf.GetBuffer(), bodyStart, need);

            // 网页不许来（浏览器里的网页能往 127.0.0.1 发请求：有 Origin 的一律拒）
            if (headers.ContainsKey("origin")) { await Send(s, 403, ""); return; }
            if (first.Length < 2 || !first[1].StartsWith("/mcp", StringComparison.Ordinal)) { await Send(s, 404, ""); return; }
            if (!headers.TryGetValue("authorization", out var auth) || !SameText(auth, "Bearer " + Token)) { await Send(s, 401, ""); return; }
            if (first[0] == "GET") { await Send(s, 405, ""); return; }   // 不推送消息
            if (first[0] == "DELETE") { await Send(s, 200, ""); return; }
            if (first[0] != "POST") { await Send(s, 405, ""); return; }
            JsonNode? msg;
            try { msg = JsonNode.Parse(body); }
            catch (JsonException) { await Send(s, 400, McpRpc.Error(null, -32700, "parse error").ToJsonString()); return; }
            var reply = await McpRpc.Handle(msg);
            if (reply != null) await Send(s, 200, reply.ToJsonString(McpRpc.JsonOut), "application/json");
            else await Send(s, 202, "");
        }
        catch (Exception e) when (e is IOException or SocketException or OperationCanceledException or ObjectDisposedException) { }
        catch (Exception e) { Log.Write($"mcp: 出错 {e.GetType().Name} {e.Message}"); }
    }

    private static bool SameText(string a, string b) =>
        CryptographicOperations.FixedTimeEquals(Encoding.UTF8.GetBytes(a), Encoding.UTF8.GetBytes(b));

    private static int IndexOf(byte[] data, int length, ReadOnlySpan<byte> what) =>
        data.AsSpan(0, length).IndexOf(what);

    private static async Task Send(NetworkStream s, int code, string body, string type = "text/plain")
    {
        var text = code switch
        {
            200 => "OK", 202 => "Accepted", 400 => "Bad Request", 401 => "Unauthorized", 403 => "Forbidden", 404 => "Not Found",
            405 => "Method Not Allowed", _ => "OK",
        };
        var b = Encoding.UTF8.GetBytes(body);
        var h = $"HTTP/1.1 {code} {text}\r\nContent-Type: {type}; charset=utf-8\r\nContent-Length: {b.Length}\r\nConnection: close\r\n";
        if (code == 200 && type == "application/json") h += "Mcp-Session-Id: typefly-desk\r\n";
        h += "\r\n";
        await s.WriteAsync(Encoding.UTF8.GetBytes(h));
        await s.WriteAsync(b);
        await s.FlushAsync();
    }
}

// MARK: - JSON-RPC

internal static class McpRpc
{
    public static readonly JsonSerializerOptions JsonOut = new() { Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping };

    public static JsonObject Error(JsonNode? id, int code, string message) => new()
    {
        ["jsonrpc"] = "2.0", ["id"] = id?.DeepClone(), ["error"] = new JsonObject { ["code"] = code, ["message"] = message },
    };

    public static JsonObject Result(JsonNode? id, JsonNode r) => new() { ["jsonrpc"] = "2.0", ["id"] = id?.DeepClone(), ["result"] = r };

    /// 一条或者一批；通知（没有 id）不回
    public static async Task<JsonNode?> Handle(JsonNode? msg)
    {
        if (msg is JsonArray batch)
        {
            var output = new JsonArray();
            foreach (var m in batch) if (await One(m) is { } r) output.Add(r);
            return output.Count == 0 ? null : output;
        }
        return await One(msg);
    }

    private static async Task<JsonObject?> One(JsonNode? node)
    {
        if (node is not JsonObject m || m["method"] is not JsonValue mv || !mv.TryGetValue<string>(out var method))
            return Error(null, -32600, "invalid request");
        if (!m.ContainsKey("id")) return null;
        var id = m["id"];
        var p = m["params"] as JsonObject ?? new JsonObject();
        switch (method)
        {
            case "initialize":
                return Result(id, new JsonObject
                {
                    ["protocolVersion"] = p["protocolVersion"] is JsonValue pv && pv.TryGetValue<string>(out var v) ? v : Mcp.ProtocolVersion,
                    ["capabilities"] = new JsonObject { ["tools"] = new JsonObject { ["listChanged"] = false } },
                    ["serverInfo"] = new JsonObject { ["name"] = "typefly-desk", ["title"] = "Typefly Desk", ["version"] = Program.Version },
                    ["instructions"] = McpTools.Instructions,
                });
            case "ping": return Result(id, new JsonObject());
            case "tools/list": return Result(id, new JsonObject { ["tools"] = McpTools.List() });
            case "tools/call":
                var name = p["name"] is JsonValue nv && nv.TryGetValue<string>(out var n) ? n : "";
                var args = p["arguments"] as JsonObject ?? new JsonObject();
                Interlocked.Increment(ref Mcp.Calls);
                Mcp.LastUse = DateTime.Now;
                var sw = Stopwatch.StartNew();
                McpOut output;
                try { output = await McpTools.Call(name, args); }
                catch (Exception e)
                {
                    Log.Write($"mcp: {name} 出错 {e}");
                    output = new McpOut($"Typefly Desk failed: {e.GetType().Name} {e.Message}", true);
                }
                Log.Write($"mcp: {name} {sw.ElapsedMilliseconds}ms {(output.IsError ? "error" : "ok")}");
                return Result(id, output.Json());
            case "resources/list": return Result(id, new JsonObject { ["resources"] = new JsonArray() });
            case "prompts/list": return Result(id, new JsonObject { ["prompts"] = new JsonArray() });
            default: return Error(id, -32601, "method not found: " + method);
        }
    }
}

internal sealed record McpOut(string Text, bool IsError = false, byte[]? Image = null)
{
    public JsonObject Json()
    {
        var content = new JsonArray { new JsonObject { ["type"] = "text", ["text"] = Text } };
        if (Image != null) content.Add(new JsonObject { ["type"] = "image", ["data"] = Convert.ToBase64String(Image), ["mimeType"] = "image/jpeg" });
        return new JsonObject { ["content"] = content, ["isError"] = IsError };
    }
}

// MARK: - 工具

internal static class McpTools
{
    public const string Instructions =
        "Typefly Desk controls Windows apps through UI Automation, without screenshots. " +
        "Call read_window to get a numbered list of the controls in a window (buttons, text boxes, switches, pop-up menus, links, rows, text). " +
        "Then act on a control by its number with click, set_text, choose, toggle or scroll. Every action returns the window's new list, " +
        "so you rarely need to read again. Numbers belong to the latest list of that window. Use screenshot only when the list is empty " +
        "or the window draws its own interface (games, canvases). Payment, delete and send buttons and password fields are left to the user.";

    private const string ToolsJson = """
    [
      {"name":"list_windows","title":"List windows","description":"Open app windows, frontmost first: window_id, app, title.",
       "inputSchema":{"type":"object","properties":{},"required":[]},"annotations":{"readOnlyHint":true}},
      {"name":"read_window","title":"Read a window",
       "description":"Numbered list of what is in a window: kind, name, [x, y, width, height] in screen pixels, state. Fast (no screenshot).",
       "inputSchema":{"type":"object","properties":{"window_id":WIN,"app":{"type":"string","description":"App name, instead of window_id (its top window)."},
         "controls_only":{"type":"boolean","description":"Leave out plain text (default false)."}},"required":[]},"annotations":{"readOnlyHint":true}},
      {"name":"click","title":"Click a control",
       "description":"Press a button, link, tab, menu item, row or cell by its number. Works with the window in the background.",
       "inputSchema":{"type":"object","properties":{"window_id":WIN,"id":ITEM,"read_after":AFTER},"required":["id"]}},
      {"name":"set_text","title":"Fill a text box",
       "description":"Replace the text in a text box, search field or text area. submit=true presses Enter afterwards.",
       "inputSchema":{"type":"object","properties":{"window_id":WIN,"id":ITEM,"text":{"type":"string"},"submit":{"type":"boolean"},"read_after":AFTER},"required":["id","text"]}},
      {"name":"choose","title":"Choose in a pop-up menu",
       "description":"Pick an option in a pop-up menu, combo box or list by the option's text.",
       "inputSchema":{"type":"object","properties":{"window_id":WIN,"id":ITEM,"option":{"type":"string"},"read_after":AFTER},"required":["id","option"]}},
      {"name":"toggle","title":"Flip a switch",
       "description":"Turn a switch, checkbox or radio button on or off (one press).",
       "inputSchema":{"type":"object","properties":{"window_id":WIN,"id":ITEM,"read_after":AFTER},"required":["id"]}},
      {"name":"press_key","title":"Press a key",
       "description":"Send a key or shortcut to the window's app, e.g. enter, escape, tab, ctrl+s, ctrl+shift+n (cmd means ctrl). Optionally focus a control first. Shortcuts with ctrl, alt, shift or win bring the window to the front.",
       "inputSchema":{"type":"object","properties":{"window_id":WIN,"key":{"type":"string"},"id":ITEM,"read_after":AFTER},"required":["key"]}},
      {"name":"type_text","title":"Type text",
       "description":"Type text into the focused field of the window's app (or focus control id first), keeping what is there.",
       "inputSchema":{"type":"object","properties":{"window_id":WIN,"text":{"type":"string"},"id":ITEM,"read_after":AFTER},"required":["text"]}},
      {"name":"scroll","title":"Scroll",
       "description":"Scroll a list or area (the control id, or the middle of the window) one page: up, down, left or right.",
       "inputSchema":{"type":"object","properties":{"window_id":WIN,"id":ITEM,"direction":{"type":"string","enum":["up","down","left","right"]},"read_after":AFTER},"required":["direction"]}},
      {"name":"open","title":"Open an app or link",
       "description":"Open (or bring up) an app by name, or a URL / file path, and return its window's control list.",
       "inputSchema":{"type":"object","properties":{"target":{"type":"string","description":"App name (\"Notepad\"), URL or file path."}},"required":["target"]}},
      {"name":"menu","title":"Use the menu bar",
       "description":"Choose an item in an app's menu bar by path, e.g. [\"File\", \"Save as…\"]. Without path, lists the top menus (or one menu with path of one).",
       "inputSchema":{"type":"object","properties":{"app":{"type":"string","description":"App name; omit for the frontmost app."},
         "path":{"type":"array","items":{"type":"string"}},"list":{"type":"boolean","description":"List the items under path instead of choosing."}},"required":[]}},
      {"name":"screenshot","title":"Screenshot a window",
       "description":"JPEG of one window. Only when read_window shows too little (canvas, game, image).",
       "inputSchema":{"type":"object","properties":{"window_id":WIN},"required":[]},"annotations":{"readOnlyHint":true}}
    ]
    """;

    private const string Win = """{"type":"integer","description":"window_id from list_windows or read_window. Omit for the frontmost window."}""";
    private const string ItemSchema = """{"type":"integer","description":"The control's number in the latest read_window list of that window."}""";
    private const string After = """{"type":"boolean","description":"Return the window's new control list after acting (default true)."}""";

    private static readonly string ToolsText = ToolsJson.Replace("WIN", Win).Replace("ITEM", ItemSchema).Replace("AFTER", After);

    public static JsonArray List() => (JsonArray)JsonNode.Parse(ToolsText)!;

    /// 最近一次读到的单子（每个窗口一张）：按编号动手时用
    private static readonly ConcurrentDictionary<long, List<Item>> Lists = new();
    /// 一次只做一件事（两个 AI 同时来也排队）
    private static readonly SemaphoreSlim Busy = new(1, 1);

    public static async Task<McpOut> Call(string name, JsonObject a)
    {
        await Busy.WaitAsync();
        try
        {
            switch (name)
            {
                case "list_windows": return ListWindows();
                case "read_window":
                    if (Window(a) is not { } w) return NoWindow(a);
                    return new McpOut(await Read(w, Bool(a, "controls_only") ?? false));
                case "click" or "toggle" or "set_text" or "choose" or "press_key" or "type_text" or "scroll":
                    return await Act(name, a);
                case "open": return await Open(Str(a, "target") ?? "");
                case "menu": return await Menu(a);
                case "screenshot":
                    if (Window(a) is not { } sw) return NoWindow(a);
                    return Screenshot(sw);
                default: return new McpOut($"Unknown tool {name}.", true);
            }
        }
        finally { Busy.Release(); }
    }

    // MARK: 参数

    private static string? Str(JsonObject a, string k) => a[k] is JsonValue v && v.TryGetValue<string>(out var s) ? s : null;
    private static bool? Bool(JsonObject a, string k) => a[k] is JsonValue v && v.TryGetValue<bool>(out var b) ? b : null;
    private static long? Int(JsonObject a, string k)
    {
        if (a[k] is not JsonValue v) return null;
        if (v.TryGetValue<long>(out var l)) return l;
        if (v.TryGetValue<double>(out var d) && d == Math.Floor(d)) return (long)d;
        if (v.TryGetValue<string>(out var s) && long.TryParse(s, out var p)) return p;
        return null;
    }

    // MARK: 窗口、App 的名字

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool QueryFullProcessImageName(IntPtr process, int flags, StringBuilder name, ref int size);
    private const int WS_EX_APPWINDOW = 0x40000;

    private static readonly ConcurrentDictionary<uint, (string Proc, string Desc, string Product)> ProcNames = new();

    /// 进程名（notepad）、exe 的说明（FileDescription：Notepad / 记事本）、产品名
    internal static (string Proc, string Desc, string Product) ProcessNames(uint pid)
    {
        if (ProcNames.TryGetValue(pid, out var known)) return known;
        string proc = "", desc = "", product = "";
        var h = Native.OpenProcess(0x1000, false, pid);   // PROCESS_QUERY_LIMITED_INFORMATION
        if (h != IntPtr.Zero)
        {
            try
            {
                var sb = new StringBuilder(1024);
                int size = sb.Capacity;
                if (QueryFullProcessImageName(h, 0, sb, ref size))
                {
                    var path = sb.ToString();
                    proc = Path.GetFileNameWithoutExtension(path);
                    try
                    {
                        var info = FileVersionInfo.GetVersionInfo(path);
                        desc = (info.FileDescription ?? "").Trim();
                        product = (info.ProductName ?? "").Trim();
                    }
                    catch { }
                }
            }
            finally { Native.CloseHandle(h); }
        }
        if (proc.Length == 0) try { using var p = Process.GetProcessById((int)pid); proc = p.ProcessName; } catch { }
        var r = (proc, desc, product);
        if (proc.Length > 0) ProcNames[pid] = r;
        return r;
    }

    /// 商店应用（计算器、设置）的窗口归 ApplicationFrameHost：真正的程序是里面那个 CoreWindow
    internal static uint AppPid(IntPtr h)
    {
        uint pid = Native.ProcessOf(h);
        if (Native.ClassName(h) != "ApplicationFrameWindow") return pid;
        uint inner = 0;
        Native.EnumChildWindows(h, (c, _) =>
        {
            if (Native.ClassName(c) == "Windows.UI.Core.CoreWindow") { inner = Native.ProcessOf(c); return false; }
            return true;
        }, IntPtr.Zero);
        return inner != 0 ? inner : pid;
    }

    private static string NoZeroWidth(string s) => new(s.Where(c => c is not ('​' or '‌' or '‍' or '‎' or '‏' or '﻿')).ToArray());

    /// 标题里 App 的那一段：「无标题 - 记事本」→ 记事本
    internal static string TitleApp(string title)
    {
        var t = NoZeroWidth(title).Trim();
        foreach (var sep in new[] { " - ", " — ", " – " })
        {
            int i = t.LastIndexOf(sep, StringComparison.Ordinal);
            if (i >= 0) return t[(i + sep.Length)..].Trim();
        }
        return t;
    }

    /// 一个窗口的 App 的各种叫法：进程名、exe 说明、产品名、标题里的 App 名（小写）
    internal static List<string> Names(IntPtr h)
    {
        var (proc, desc, product) = ProcessNames(AppPid(h));
        var n = new List<string> { proc, desc, product, TitleApp(Native.WindowText(h)) };
        if (AppPid(h) != Native.ProcessOf(h)) n.Add(Native.WindowText(h));
        return n.Select(x => NoZeroWidth(x).Trim().ToLowerInvariant()).Where(x => x.Length > 0).Distinct().ToList();
    }

    /// 名字对不对得上：2 一样，1 包含，0 不是
    internal static int Matches(string want, IEnumerable<string> names)
    {
        var w = NoZeroWidth(want).Trim().ToLowerInvariant();
        if (w.EndsWith(".exe", StringComparison.Ordinal)) w = w[..^4];
        if (w.Length == 0) return 0;
        var list = names.ToList();
        if (list.Contains(w)) return 2;
        return list.Any(x => x.Contains(w, StringComparison.Ordinal)) ? 1 : 0;
    }

    /// 「Notepad (notepad)」：exe 说明和进程名不一样时两个都写
    internal static string Label(IntPtr h)
    {
        var (proc, desc, _) = ProcessNames(AppPid(h));
        if (desc.Length == 0) return proc.Length > 0 ? proc : "?";
        return string.Equals(desc, proc, StringComparison.OrdinalIgnoreCase) ? desc : $"{desc} ({proc})";
    }

    /// 打开着的程序窗口，最上面的在前（不含向导自己、任务栏、桌面这类系统的东西）
    internal static List<IntPtr> AppWindows()
    {
        uint me = (uint)Environment.ProcessId;
        var list = new List<IntPtr>();
        Native.EnumWindows((h, _) =>
        {
            if (!Native.IsWindowVisible(h) || Native.IsCloaked(h) || Native.ProcessOf(h) == me || Native.IsShellWindow(h)) return true;
            int ex = Native.GetWindowLong(h, -20);
            if ((ex & Native.WS_EX_TOOLWINDOW) != 0 && (ex & WS_EX_APPWINDOW) == 0) return true;
            if (Native.WindowText(h).Trim().Length == 0) return true;
            if (!Native.IsIconic(h))
            {
                var r = Native.VisibleBounds(h);
                if (r.Width < 50 || r.Height < 40) return true;
            }
            list.Add(h);
            return true;
        }, IntPtr.Zero);
        return list;
    }

    private static IntPtr FrontWindow()
    {
        var fg = Native.RootOf(Native.GetForegroundWindow());
        var all = AppWindows();
        if (fg != IntPtr.Zero && all.Contains(fg)) return fg;
        return all.FirstOrDefault(h => !Native.IsIconic(h));
    }

    /// 按名字找正在跑的 App 最上面的窗口：先找一样的，再找包含的
    internal static IntPtr AppWindow(string name)
    {
        var all = AppWindows();
        var scored = all.Select(h => (h, s: Matches(name, Names(h)))).ToList();
        return scored.FirstOrDefault(x => x.s == 2).h is var exact && exact != IntPtr.Zero ? exact
             : scored.FirstOrDefault(x => x.s == 1).h;
    }

    private static string ListWindowsText()
    {
        var ws = AppWindows();
        if (ws.Count == 0) return "";
        uint front = Native.ProcessOf(Native.GetForegroundWindow());
        return string.Join("\n", ws.Take(40).Select(h =>
            $"window_id {(long)h}: {Label(h)} — \"{Native.WindowText(h)}\"" +
            (Native.ProcessOf(h) == front ? " (frontmost app)" : "") + (Native.IsIconic(h) ? " (minimized)" : "")));
    }

    private static McpOut ListWindows()
    {
        var text = ListWindowsText();
        return new McpOut(text.Length == 0 ? "No app windows are open." : text);
    }

    private static bool IsAppWindow(IntPtr h) =>
        h != IntPtr.Zero && Native.IsWindow(h) && Native.ProcessOf(h) != (uint)Environment.ProcessId && (Native.IsWindowVisible(h) || Native.IsIconic(h));

    private static IntPtr? Window(JsonObject a)
    {
        if (a.ContainsKey("window_id"))
        {
            if (Int(a, "window_id") is not { } n) return null;
            var h = new IntPtr(n);
            return IsAppWindow(h) ? h : null;
        }
        if (Str(a, "app") is { Length: > 0 } app)
        {
            var h = AppWindow(app);
            return h == IntPtr.Zero ? null : h;
        }
        var f = FrontWindow();
        return f == IntPtr.Zero ? null : f;
    }

    private static McpOut NoWindow(JsonObject a) =>
        new(a.ContainsKey("window_id") ? "That window is gone. Call list_windows." : "No such window. Call list_windows.", true);

    // MARK: 读

    internal static async Task<string> Read(IntPtr w, bool controlsOnly = false)
    {
        if (Native.IsIconic(w)) { Native.ShowWindow(w, Native.SW_SHOWNOACTIVATE); await Task.Delay(300); }
        var area = Native.VisibleBounds(w);
        foreach (var p in await Uia.PopupBoundsAsync(w)) area = Rectangle.Union(area, p);
        float scale = Native.ScaleAt(new Point(area.X + area.Width / 2, area.Y + area.Height / 2));
        List<Item> items;
        try { items = area.Width < 8 || area.Height < 8 ? new() : await Uia.ReadAsync(area, w, w, scale); }
        catch (Exception e) { Log.Write($"mcp: 读不出 {e.Message}"); items = new(); }
        Lists[(long)w] = items;
        var shown = controlsOnly ? items.Where(i => i.IsControl).ToList() : items;
        var f = Native.VisibleBounds(w);
        var sb = new StringBuilder($"window_id {(long)w}: {Label(w)} — \"{Native.WindowText(w)}\" at [{f.X}, {f.Y}, {f.Width}, {f.Height}]\n");
        if (shown.Count == 0) sb.Append("(Nothing readable. The app may draw its own interface: use screenshot.)");
        sb.Append(string.Join("\n", shown.Select(Line)));
        return sb.ToString();
    }

    private static string Line(Item it)
    {
        static string Q(string s) => "\"" + s.Replace("\"", "'") + "\"";
        var s = $"{it.Id}: {it.Kind} {Q(it.Name)} [{it.Box.X}, {it.Box.Y}, {it.Box.Width}, {it.Box.Height}]";
        if (it.State.Length > 0) s += " " + it.State;
        return s;
    }

    // MARK: 动手

    private static async Task<McpOut> Act(string name, JsonObject a)
    {
        if (Window(a) is not { } w) return NoWindow(a);
        Item? it = null;
        if (Int(a, "id") is { } n)
        {
            if (!Lists.TryGetValue((long)w, out var list))
                return new McpOut($"Read this window first (read_window window_id {(long)w}).", true);
            if (list.FirstOrDefault(i => i.Id == n) is not { } found)
                return new McpOut($"No control {n} in the last list of window {(long)w}. Read it again.", true);
            if (!await Uia.StillThereAsync(found))
                return new McpOut($"Control {n} moved or changed since the last read. New list:\n" + await Read(w), true);
            it = found;
        }
        else if (name is "click" or "toggle" or "set_text" or "choose")
            return new McpOut("Give the control's id.", true);

        bool front = Native.BelongsTo(Native.RootOf(Native.GetForegroundWindow()), w);
        var wb = Native.VisibleBounds(w);
        var p = it != null ? new Point(it.Box.X + it.Box.Width / 2, it.Box.Y + it.Box.Height / 2) : new Point(wb.X + wb.Width / 2, wb.Y + wb.Height / 2);
        string said;
        bool ok = true;
        switch (name)
        {
            case "click" or "toggle":
            {
                var acted = name == "click" ? await Uia.OpenAsync(it?.Element, p, w, canFocus: front) : await Uia.ChangeAsync(it?.Element, p, w);
                // 点到了开关、单选：AI 说了点它，就是要按一下
                if (name == "click" && acted.Did == Did.NoWay && acted.How.Contains("toggle")) acted = await Uia.ChangeAsync(it?.Element, p, w);
                if (!acted.Ok && acted.CanPost && await AutoClick.PostClickAsync(w, acted.At.IsEmpty ? p : acted.At)) acted = new Acted(Did.Done, "posted click");
                ok = acted.Ok;
                said = acted.Did == Did.Refused ? "Refused: this looks like a payment, delete or send control. Ask the user to press it."
                     : $"{DidWord(acted.Did)} ({acted.How})";
                break;
            }
            case "choose":
            {
                var option = Str(a, "option") ?? "";
                if (GuideStep.IsRisky(option))
                    return new McpOut("Refused: this option looks like a payment, delete or send choice. Ask the user to choose it.", true);
                var acted = await Uia.PickAsync(it?.Element, p, w, option);
                ok = acted.Ok;
                said = $"{DidWord(acted.Did)} ({acted.How})";
                if (!ok && await Uia.OptionsAsync(it?.Element) is { Count: > 0 } opts) said += ". Options: " + string.Join(" | ", opts.Take(40));
                break;
            }
            case "set_text" or "type_text":
            {
                var text = Str(a, "text") ?? "";
                object? fieldEl = null;
                if (it != null)
                {
                    var field = await Uia.FieldAsync(it.Element, p, w, canFocus: false);
                    if (field.Did == Did.Refused || GuideStep.IsSecret(it.Name))
                        return new McpOut("That is a password field: leave it to the user.", true);
                    fieldEl = field.Element;
                }
                if (name == "set_text" && fieldEl != null)
                {
                    if (await Uia.SetTextAsync(fieldEl, text))
                    {
                        await Task.Delay(120);
                        var now = await Uia.TextOfAsync(fieldEl) ?? "";
                        said = now == text || Uia.Squash(now) == Uia.Squash(text) ? "set" : $"set (the box now shows \"{Cut(now, 200)}\")";
                    }
                    else
                    {
                        // 框不让直接设字：在前面时全选再打（在后面时不抢焦点）
                        if (Native.BelongsTo(Native.RootOf(Native.GetForegroundWindow()), w))
                        {
                            await Uia.FocusAsync(fieldEl);
                            McpKeys.Send(new McpKey("ctrl+a", 0x41, new[] { 0x11 }, false, null));
                            await Task.Delay(60);
                            McpKeys.TypeForeground(text);
                            await Task.Delay(150);
                            var now = await Uia.TextOfAsync(fieldEl) ?? "";
                            said = Uia.Squash(now) == Uia.Squash(text) ? "typed" : $"typed (the box now shows \"{Cut(now, 200)}\")";
                        }
                        else { said = "could not set the text: the box takes no direct value. Bring the window up (open) and use type_text."; ok = false; }
                    }
                }
                else
                {
                    if (Native.BelongsTo(Native.RootOf(Native.GetForegroundWindow()), w))
                    {
                        if (it != null) await Uia.FocusAsync(fieldEl ?? it.Element!);
                        McpKeys.TypeForeground(text);
                    }
                    else await McpKeys.TypeBackground(w, fieldEl ?? it?.Element, text);   // 在后面：不抢焦点，字送到那个框自己的窗口
                    said = "typed";
                }
                if (ok && Bool(a, "submit") == true) await McpKeys.Press(McpKeys.Parse("enter")!, w, fieldEl ?? it?.Element, p);
                break;
            }
            case "press_key":
            {
                var key = Str(a, "key") ?? "";
                if (McpKeys.Parse(key) is not { } k)
                {
                    said = $"unknown key \"{key}\" (write it like enter, escape, tab, up, f5, ctrl+s, ctrl+shift+n, alt+d; shift+delete is never pressed)";
                    ok = false;
                    break;
                }
                said = await McpKeys.Press(k, w, it?.Element, p);
                ok = said == "pressed";
                break;
            }
            case "scroll":
            {
                var dir = Str(a, "direction") is "up" or "left" or "right" ? Str(a, "direction")! : "down";
                var (acted, _, _) = await Uia.ScrollAsync(it?.Element, p, w, dir);
                if (!acted.Ok) { await AutoClick.PostWheelAsync(w, p, dir); acted = new Acted(Did.Done, "wheel"); }
                ok = acted.Ok;
                said = $"{DidWord(acted.Did)} ({acted.How})";
                break;
            }
            default: said = "?"; break;
        }
        var output = $"{name}: {said}";
        if (Bool(a, "read_after") ?? true)
        {
            await Task.Delay(350);
            // 点开了新窗口（另一个窗口、新文档）：读最上面那个同一 App 的窗口；归它管的对话框、菜单读原来那个时会一起读到
            var top = TopOf(Native.ProcessOf(w));
            var now = top == IntPtr.Zero ? w : top;
            bool exists = Native.IsWindow(w) && Native.IsWindowVisible(w);
            var target = exists && now != w && !Native.BelongsTo(now, w) ? now : (exists ? w : now);
            output += "\n\n" + await Read(target);
        }
        return new McpOut(output, !ok);
    }

    private static string DidWord(Did d) => d switch { Did.Done => "done", Did.NoWay => "no way", Did.Gone => "gone", _ => "refused" };

    private static string Cut(string s, int n) => s.Length > n ? s[..n] : s;

    private static IntPtr TopOf(uint pid) => AppWindows().FirstOrDefault(h => Native.ProcessOf(h) == pid && !Native.IsIconic(h));

    // MARK: 截图

    private static McpOut Screenshot(IntPtr w)
    {
        try
        {
            var area = Native.VisibleBounds(w);
            if (Native.IsIconic(w) || area.Width < 8 || area.Height < 8) return new McpOut("That window is minimized: open it first.", true);
            using var bmp = ScreenShot.Grab(area, w);
            var (jpeg, size) = ScreenShot.JpegForAI(bmp, 1600);
            return new McpOut($"Window {(long)w} ({Label(w)}), {size.Width}×{size.Height} px.", false, jpeg);
        }
        catch (Exception e)
        {
            Log.Write($"mcp: 截不了窗口 {e.Message}");
            return new McpOut("Could not capture the window (the screen may be locked).", true);
        }
    }

    // MARK: 打开

    private static async Task<McpOut> Open(string target)
    {
        var t = target.Trim();
        if (t.Length == 0) return new McpOut("Give an app name, URL or path.", true);
        bool isUrl = t.Contains("://") || System.Text.RegularExpressions.Regex.IsMatch(t, @"^(mailto|ms-settings|tel|ms-[a-z\-]+):", System.Text.RegularExpressions.RegexOptions.IgnoreCase);
        var expanded = Environment.ExpandEnvironmentVariables(t.StartsWith('~') ? Environment.GetFolderPath(Environment.SpecialFolder.UserProfile) + t[1..] : t);
        bool isPath = !isUrl && (Path.IsPathRooted(expanded) || t.StartsWith('~') || t.StartsWith('%')) ;
        IntPtr known = IntPtr.Zero;
        var before = AppWindows().ToHashSet();
        if (isUrl || isPath)
        {
            if (isPath && !File.Exists(expanded) && !Directory.Exists(expanded)) return new McpOut($"No such file or folder: {t}", true);
            try { Process.Start(new ProcessStartInfo(isUrl ? t : expanded) { UseShellExecute = true }); }
            catch (Exception e) { return new McpOut($"Could not open {t}: {e.Message}", true); }
        }
        else if (AppWindow(t) is var h && h != IntPtr.Zero && Matches(t, Names(h)) == 2)
        {
            if (Native.IsIconic(h)) Native.ShowWindow(h, 9);   // SW_RESTORE
            Native.SetForegroundWindow(h);
            known = h;
        }
        else if (!await Launch(t)) return new McpOut($"No app called \"{t}\".", true);

        if (known != IntPtr.Zero) { await Task.Delay(300); return new McpOut(await Read(known)); }
        for (int i = 0; i < 24; i++)
        {
            await Task.Delay(250);
            if (!isUrl && !isPath)
            {
                var w = AppWindow(t);
                if (w != IntPtr.Zero && !Native.IsIconic(w)) { await Task.Delay(300); return new McpOut(await Read(w)); }
            }
            else if (i >= 4)
            {
                var f = FrontWindow();
                if (f != IntPtr.Zero && !before.Contains(f) || i >= 8 && f != IntPtr.Zero)
                {
                    await Task.Delay(400);
                    return new McpOut(await Read(FrontWindow() is var ff && ff != IntPtr.Zero ? ff : f));
                }
            }
        }
        var fw = FrontWindow();
        if (fw != IntPtr.Zero) return new McpOut("Opened. Frontmost window now:\n" + await Read(fw));
        return new McpOut("Opened, but no window showed up yet.");
    }

    /// 开一个没在跑的 App：开始菜单里的名字（记事本、Notepad、计算器），再试 Windows 认得的程序名（notepad、calc）
    private static async Task<bool> Launch(string name)
    {
        var apps = await StartApps();
        var exact = apps.FirstOrDefault(x => Matches(name, new[] { x.Name.ToLowerInvariant() }) == 2);
        if (exact.Id != null && StartApp(exact.Id)) return true;
        if (!name.Contains('\\') && !name.Contains('/'))
        {
            try
            {
                using var p = Process.Start(new ProcessStartInfo(name) { UseShellExecute = true });
                return true;
            }
            catch (Exception e) when (e is System.ComponentModel.Win32Exception or InvalidOperationException) { }
        }
        var part = apps.FirstOrDefault(x => Matches(name, new[] { x.Name.ToLowerInvariant() }) == 1);
        return part.Id != null && StartApp(part.Id);
    }

    private static bool StartApp(string id)
    {
        try
        {
            if (File.Exists(id)) Process.Start(new ProcessStartInfo(id) { UseShellExecute = true });
            else Process.Start(new ProcessStartInfo("explorer.exe", "shell:AppsFolder\\" + id) { UseShellExecute = true });
            return true;
        }
        catch (Exception e) { Log.Write($"mcp: 开不了 App {e.Message}"); return false; }
    }

    private static List<(string Name, string Id)>? startApps;
    private static long startAppsAt;

    /// 开始菜单里的全部 App（shell:AppsFolder，商店应用也在）：名字和启动用的编号。记一分钟
    internal static Task<List<(string Name, string Id)>> StartApps()
    {
        if (startApps != null && Environment.TickCount64 - startAppsAt < 60_000) return Task.FromResult(startApps);
        var tcs = new TaskCompletionSource<List<(string, string)>>();
        var th = new Thread(() =>
        {
            var list = new List<(string, string)>();
            try
            {
                var type = Type.GetTypeFromProgID("Shell.Application");
                dynamic shell = Activator.CreateInstance(type!)!;
                dynamic folder = shell.NameSpace("shell:AppsFolder");
                dynamic items = folder.Items();
                int count = items.Count;
                for (int i = 0; i < count && i < 2000; i++)
                {
                    dynamic item = items.Item(i);
                    string n = item.Name, id = item.Path;
                    if (!string.IsNullOrEmpty(n) && !string.IsNullOrEmpty(id)) list.Add((n, id));
                }
            }
            catch (Exception e) { Log.Write($"mcp: 读不出开始菜单 {e.Message}"); }
            tcs.SetResult(list);
        }) { IsBackground = true };
        th.SetApartmentState(ApartmentState.STA);
        th.Start();
        return tcs.Task.ContinueWith(x => { startApps = x.Result; startAppsAt = Environment.TickCount64; return x.Result; });
    }

    // MARK: 菜单栏

    private static async Task<McpOut> Menu(JsonObject a)
    {
        IntPtr w;
        if (Str(a, "app") is { Length: > 0 } name)
        {
            w = AppWindow(name);
            if (w == IntPtr.Zero) return new McpOut($"{name} is not running.", true);
        }
        else
        {
            w = FrontWindow();
            if (w == IntPtr.Zero) return new McpOut("No app.", true);
        }
        var path = (a["path"] as JsonArray)?.Select(x => x is JsonValue v && v.TryGetValue<string>(out var s) ? s : "").Where(s => s.Length > 0).ToList() ?? new();
        // 没给 path 或者只给了一层：列出来（和说明一致：path 只有一层时列那个菜单）
        bool listOnly = Bool(a, "list") ?? path.Count <= 1;
        var (text, error) = await Uia.MenuAsync(w, path, listOnly);
        return new McpOut(text, error);
    }
}

// MARK: - 按键、打字

/// 一个键加上按着的 Ctrl、Shift、Alt、Win
internal sealed record McpKey(string Name, int Vk, int[] Mods, bool Extended, char? Char);

internal static class McpKeys
{
    private static readonly Dictionary<string, (int Vk, bool Ext, char? Ch)> Named = new(StringComparer.OrdinalIgnoreCase)
    {
        ["enter"] = (0x0D, false, '\r'), ["return"] = (0x0D, false, '\r'), ["tab"] = (0x09, false, '\t'),
        ["escape"] = (0x1B, false, (char)0x1B), ["esc"] = (0x1B, false, (char)0x1B), ["space"] = (0x20, false, ' '),
        ["backspace"] = (0x08, false, '\b'), ["delete"] = (0x2E, true, null), ["del"] = (0x2E, true, null), ["forwarddelete"] = (0x2E, true, null),
        ["insert"] = (0x2D, true, null), ["ins"] = (0x2D, true, null),
        ["up"] = (0x26, true, null), ["down"] = (0x28, true, null), ["left"] = (0x25, true, null), ["right"] = (0x27, true, null),
        ["arrowup"] = (0x26, true, null), ["arrowdown"] = (0x28, true, null), ["arrowleft"] = (0x25, true, null), ["arrowright"] = (0x27, true, null),
        ["home"] = (0x24, true, null), ["end"] = (0x23, true, null), ["pageup"] = (0x21, true, null), ["pagedown"] = (0x22, true, null),
        ["pgup"] = (0x21, true, null), ["pgdn"] = (0x22, true, null), ["menu"] = (0x5D, true, null), ["apps"] = (0x5D, true, null),
        ["capslock"] = (0x14, false, null), ["printscreen"] = (0x2C, true, null), ["pause"] = (0x13, false, null),
        ["plus"] = (0xBB, false, null), ["minus"] = (0xBD, false, null), ["comma"] = (0xBC, false, ','), ["period"] = (0xBE, false, '.'),
    };

    private static readonly Dictionary<string, int> Mods = new(StringComparer.OrdinalIgnoreCase)
    {
        ["ctrl"] = 0x11, ["control"] = 0x11, ["ctl"] = 0x11, ["cmd"] = 0x11, ["command"] = 0x11,
        ["shift"] = 0x10, ["alt"] = 0x12, ["option"] = 0x12, ["opt"] = 0x12,
        ["win"] = 0x5B, ["windows"] = 0x5B, ["meta"] = 0x5B, ["super"] = 0x5B,
    };

    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern short VkKeyScan(char ch);

    /// 任意组合键（ctrl+shift+n、alt+f4、f5、win+e…）。不认识的、Shift+Delete（不进回收站直接删掉）这类：null
    public static McpKey? Parse(string text)
    {
        var raw = text.Trim().ToLowerInvariant().Replace(" ", "");
        if (raw.Length == 0) return null;
        // 「+」自己当键：ctrl++
        var parts = raw.EndsWith("++") ? raw[..^2].Split('+', StringSplitOptions.RemoveEmptyEntries).Append("plus").ToArray()
                                        : raw.Split('+', StringSplitOptions.RemoveEmptyEntries);
        if (parts.Length == 0) return null;
        var mods = new List<int>();
        foreach (var m in parts[..^1])
        {
            if (!Mods.TryGetValue(m, out var vk)) return null;
            if (!mods.Contains(vk)) mods.Add(vk);
        }
        var name = parts[^1];
        int key; bool ext = false; char? ch = null;
        if (Named.TryGetValue(name, out var nk)) (key, ext, ch) = nk;
        else if (name.Length >= 2 && name[0] == 'f' && int.TryParse(name[1..], out var f) && f is >= 1 and <= 24) key = 0x70 + f - 1;
        else if (name.Length == 1 && char.IsAsciiLetterOrDigit(name[0])) { key = char.ToUpperInvariant(name[0]); ch = name[0]; }
        else if (name.Length == 1 && VkKeyScanSafe(name[0]) is { } vks) { key = vks; ch = name[0]; }
        else return null;
        // Shift+Delete：跳过回收站、直接删掉（Ctrl+Shift+Delete 在浏览器里是清除浏览数据）：不按
        if (key == 0x2E && mods.Contains(0x10)) return null;
        var label = string.Join("+", mods.Select(m => m switch { 0x11 => "ctrl", 0x10 => "shift", 0x12 => "alt", _ => "win" }).Append(name));
        return new McpKey(label, key, mods.ToArray(), ext, mods.Count == 0 ? ch : null);
    }

    private static int? VkKeyScanSafe(char c)
    {
        try { short r = VkKeyScan(c); return r == -1 || (r & 0x0600) != 0 ? null : r & 0xFF; }   // 要 Ctrl/Alt 才打得出来的不要
        catch { return null; }
    }

    /// 按一个键：窗口在前面时真的按（先把光标放进那个控件）；在后面时，没有组合键就往窗口里送按键消息，
    /// 有组合键先把窗口叫到前面（叫不到就说按不了）
    public static async Task<string> Press(McpKey k, IntPtr w, object? element, Point p)
    {
        bool Front() => Native.BelongsTo(Native.RootOf(Native.GetForegroundWindow()), w);
        if (!Front() && k.Mods.Length == 0)
        {
            // 在后面：不抢焦点，按键消息送到那个控件自己的窗口（没给控件就送到窗口里有光标的那一块）
            var target = element != null ? await Uia.NativeHandleAsync(element) : IntPtr.Zero;
            if (target == IntPtr.Zero) target = Native.FocusOf(w);
            if (target == IntPtr.Zero) target = Native.DeepChildAt(w, p);
            if (target == IntPtr.Zero) target = w;
            uint scan = Native.MapVirtualKey((uint)k.Vk, 0);
            var down = (IntPtr)(1 | (scan << 16) | (k.Extended ? 1u << 24 : 0));
            var up = (IntPtr)unchecked((int)(1 | (scan << 16) | (k.Extended ? 1u << 24 : 0) | 0xC0000000));
            if (!Native.PostMessage(target, Native.WM_KEYDOWN, (IntPtr)k.Vk, down)) return "could not send the key to that window";
            // Chromium 自己把按键翻成字符：再送 WM_CHAR 就打两遍（和 AutoClick.PostKeyAsync 一样）
            if (k.Char is { } c && !Native.ClassName(target).StartsWith("Chrome_", StringComparison.Ordinal))
                Native.PostMessage(target, 0x0102, (IntPtr)c, down);
            await Task.Delay(40);
            Native.PostMessage(target, 0x0101, (IntPtr)k.Vk, up);
            return "pressed";
        }
        if (Front() && element != null) await Uia.FocusAsync(element);
        if (!Front())
        {
            if (Native.IsIconic(w)) Native.ShowWindow(w, 9);
            Native.SetForegroundWindow(w);
            await Task.Delay(200);
            if (!Front()) return $"could not press {k.Name}: the window is in the background and Windows did not let Typefly Desk bring it to the front. Ask the user to click the window once, or use click on a button that does the same.";
            if (element != null) await Uia.FocusAsync(element);
        }
        Send(k);
        return "pressed";
    }

    private static readonly int InputSize = Marshal.SizeOf<Native.INPUT>();
    private const uint KEYEVENTF_EXTENDEDKEY = 0x1, KEYEVENTF_UNICODE = 0x4;

    private static Native.INPUT KeyInput(int vk, bool up, bool ext) => new()
    {
        type = Native.INPUT_KEYBOARD,
        u = new Native.InputUnion { ki = new Native.KEYBDINPUT { wVk = (ushort)vk, dwFlags = (up ? Native.KEYEVENTF_KEYUP : 0) | (ext ? KEYEVENTF_EXTENDEDKEY : 0), dwExtraInfo = AutoClick.Marker } },
    };

    /// 真的按（SendInput，前台窗口收到）：按下修饰键、按那个键、松开
    public static void Send(McpKey k)
    {
        var list = new List<Native.INPUT>();
        foreach (var m in k.Mods) list.Add(KeyInput(m, false, m == 0x5B));
        list.Add(KeyInput(k.Vk, false, k.Extended));
        list.Add(KeyInput(k.Vk, true, k.Extended));
        foreach (var m in Enumerable.Reverse(k.Mods)) list.Add(KeyInput(m, true, m == 0x5B));
        if (Native.SendInput((uint)list.Count, list.ToArray(), InputSize) == 0) Log.Write($"mcp: 发不出按键 {Marshal.GetLastWin32Error()}");
    }

    /// 往前台窗口打字（Unicode，不管输入法、键盘布局）
    public static void TypeForeground(string text)
    {
        var list = new List<Native.INPUT>();
        foreach (var c in text.Replace("\r\n", "\n"))
        {
            if (c == '\n') { list.Add(KeyInput(0x0D, false, false)); list.Add(KeyInput(0x0D, true, false)); continue; }
            foreach (var up in new[] { false, true })
                list.Add(new Native.INPUT
                {
                    type = Native.INPUT_KEYBOARD,
                    u = new Native.InputUnion { ki = new Native.KEYBDINPUT { wScan = c, dwFlags = KEYEVENTF_UNICODE | (up ? Native.KEYEVENTF_KEYUP : 0), dwExtraInfo = AutoClick.Marker } },
                });
        }
        for (int i = 0; i < list.Count; i += 200)
        {
            var part = list.Skip(i).Take(200).ToArray();
            if (Native.SendInput((uint)part.Length, part, InputSize) == 0) { Log.Write($"mcp: 打不了字 {Marshal.GetLastWin32Error()}"); break; }
        }
    }

    /// 往在后面的窗口打字：送字符消息到有光标的那一块（或者那个控件自己的窗口）
    public static async Task TypeBackground(IntPtr w, object? element, string text)
    {
        var target = element != null ? await Uia.NativeHandleAsync(element) : IntPtr.Zero;
        if (target == IntPtr.Zero) target = Native.FocusOf(w);
        if (target == IntPtr.Zero) target = w;
        foreach (var c in text.Replace("\r\n", "\n"))
        {
            Native.PostMessage(target, 0x0102, (IntPtr)(c == '\n' ? '\r' : c), IntPtr.Zero);   // WM_CHAR
            await Task.Delay(2);
        }
    }
}

// MARK: - UI Automation：MCP 要的几样（还在不在、密码框、下拉框的选项、控件自己的窗口、菜单栏）

internal static partial class Uia
{
    private const int MenuItemType = 50011;

    /// 读完以后那一项还在、名字没变、没挪地方
    public static Task<bool> StillThereAsync(Item it) => it.Element is not IUIAutomationElement e ? Task.FromResult(it.Element != null) : Run(a =>
    {
        try
        {
            var b = Box(e);
            if (b.Width <= 0 || b.Height <= 0) { Log.Write($"mcp: 控件 {it.Id} 没有大小了"); return false; }
            if (it.Name.Length > 0 && Clean(e.CurrentName) != it.Name && !(it.Kind is "text box" or "drop-down")) { Log.Write($"mcp: 控件 {it.Id} 改了名字"); return false; }
            // 读的时候位置是截在读的那块地方里的（只露出一部分的控件）：只要现在的位置还包住原来那块的正中就算没挪
            var c = new Point(it.Box.X + it.Box.Width / 2, it.Box.Y + it.Box.Height / 2);
            if (!Rectangle.Inflate(b, 4, 4).Contains(c)) { Log.Write($"mcp: 控件 {it.Id} 挪了 {it.Box} → {b}"); return false; }
            return true;
        }
        catch (Exception x) when (Fails(x)) { Log.Write($"mcp: 控件 {it.Id} 不在了 {Hr(x)}"); return false; }
    });

    /// 这个窗口弹出来的（菜单、下拉列表、对话框）的位置：读的时候一起读
    public static Task<List<Rectangle>> PopupBoundsAsync(IntPtr window) => Task.Run(() =>
        PopupsOf(window, (uint)Environment.ProcessId, SystemInformation.VirtualScreen).Select(Native.VisibleBounds).ToList());

    public static Task<IntPtr> NativeHandleAsync(object element) => element is not IUIAutomationElement e ? Task.FromResult(IntPtr.Zero) : Run(a =>
    {
        try
        {
            var walker = a.ControlViewWalker;
            IUIAutomationElement? el = e;
            for (int i = 0; i < 6 && el != null; i++)
            {
                var h = (IntPtr)el.CurrentNativeWindowHandle;
                if (h != IntPtr.Zero) return h;
                el = walker.GetParentElement(el);
            }
        }
        catch (Exception x) when (Fails(x)) { }
        return IntPtr.Zero;
    });

    /// 下拉框、列表里看得到的选项（选不到时告诉 AI 有哪些）
    public static Task<List<string>> OptionsAsync(object? element) => element is not IUIAutomationElement e ? Task.FromResult(new List<string>()) : Run(a =>
    {
        var list = new List<string>();
        try
        {
            var root = UpTo(a, e, ComboBox) ?? e;
            var all = root.FindAll(TreeScope.TreeScope_Descendants, a.CreateOrCondition(a.CreatePropertyCondition(30003, ListItem), a.CreatePropertyCondition(30003, MenuItemType)));
            for (int i = 0; i < all.Length && list.Count < 60; i++)
                if (Clean(all.GetElement(i).CurrentName) is { Length: > 0 } n && !list.Contains(n)) list.Add(n);
            var h = (IntPtr)root.CurrentNativeWindowHandle;
            if (list.Count == 0 && h != IntPtr.Zero && Native.ClassName(h).Contains("ComboBox", StringComparison.OrdinalIgnoreCase))
            {
                long count = Native.Send(h, 0x0146, 0, IntPtr.Zero);   // CB_GETCOUNT
                for (int i = 0; i < count && i < 60; i++)
                {
                    long len = Native.Send(h, 0x0149, i, IntPtr.Zero);
                    if (len > 0 && len < 1024) list.Add(Clean(Native.SendText(h, 0x0148, i, (int)len)));
                }
            }
        }
        catch (Exception x) when (Fails(x)) { }
        return list;
    });

    private static string MenuNorm(string? s)
    {
        var t = (s ?? "").Split('\t')[0];
        t = System.Text.RegularExpressions.Regex.Replace(t, @"\(&?[A-Za-z0-9]\)\s*$", "");
        return t.Replace("&", "").Replace("…", "").Replace("...", "").Trim().ToLowerInvariant();
    }

    /// 窗口的菜单栏（文件、编辑…）：按路径一层层展开，最后一项按下去；list 时只列出那一层。
    /// 老式（Win32）菜单要展开才读得到下一层：展开的菜单在屏幕上会出来一下，列完就收起来
    public static Task<(string Text, bool Error)> MenuAsync(IntPtr window, List<string> path, bool listOnly) => Run(a =>
    {
        var opened = new List<IUIAutomationElement>();
        void CloseAll()
        {
            for (int i = opened.Count - 1; i >= 0; i--)
                try
                {
                    if (opened[i].GetCurrentPattern(ExpandP) is IUIAutomationExpandCollapsePattern ex &&
                        ex.CurrentExpandCollapseState == ExpandCollapseState.ExpandCollapseState_Expanded) ex.Collapse();
                }
                catch (Exception x) when (Fails(x)) { }
        }
        try
        {
            var root = a.ElementFromHandle(window);
            var bars = root.FindAll(TreeScope.TreeScope_Descendants, a.CreatePropertyCondition(30003, MenuBar));
            IUIAutomationElement? bar = null;
            for (int i = 0; i < bars.Length; i++)
            {
                var b = bars.GetElement(i);
                string id = "";
                try { id = b.CurrentAutomationId ?? ""; } catch (Exception x) when (Fails(x)) { }
                if (id == "SystemMenuBar") continue;
                bar = b;
                break;
            }
            if (bar == null) return ("That app has no menu bar here (it may use a ribbon or toolbar: use read_window and click).", true);
            var level = Kids(a, bar);
            var walked = new List<string>();
            for (int i = 0; i < path.Count; i++)
            {
                var want = MenuNorm(path[i]);
                var hit = level.FirstOrDefault(e => MenuNorm(e.CurrentName) == want) ?? level.FirstOrDefault(e => MenuNorm(e.CurrentName).StartsWith(want, StringComparison.Ordinal));
                if (hit == null || want.Length == 0)
                {
                    var there = string.Join(" | ", level.Select(e => Clean(e.CurrentName)).Where(n => n.Length > 0));
                    CloseAll();
                    return ($"No \"{path[i]}\". There: {there}", true);
                }
                walked.Add(Clean(hit.CurrentName));
                if (i == path.Count - 1 && !listOnly)
                {
                    if (hit.CurrentIsEnabled == 0) { CloseAll(); return ($"\"{path[i]}\" is greyed out.", true); }
                    if (Risky(MenuItem, hit.CurrentName)) { CloseAll(); return ($"Refused: \"{path[i]}\" looks like delete, pay or send. Ask the user.", true); }
                    var how = InvokeMenu(hit);
                    if (how == null) { CloseAll(); return ("could not press it", true); }
                    return ($"chose {string.Join(" › ", walked)}", false);
                }
                if (hit.GetCurrentPattern(ExpandP) is IUIAutomationExpandCollapsePattern ex)
                {
                    try { ex.Expand(); opened.Add(hit); }
                    catch (Exception x) when (Fails(x)) { }
                    Thread.Sleep(350);
                }
                level = SubItems(a, hit, window, level);
                if (level.Count == 0 && i < path.Count - 1) { CloseAll(); return ($"\"{path[i]}\" has no items.", true); }
            }
            var names = level.Select(e =>
            {
                var t = Clean(e.CurrentName);
                if (t.Length == 0) return "";
                return e.CurrentIsEnabled == 0 ? t + " (greyed)" : t;
            }).Where(t => t.Length > 0).ToList();
            CloseAll();
            return (string.Join("\n", names), false);
        }
        catch (Exception x) when (Fails(x)) { CloseAll(); return ("Could not use the menu bar: " + Hr(x), true); }
    });

    private static string? InvokeMenu(IUIAutomationElement e)
    {
        try
        {
            if (e.GetCurrentPattern(InvokeP) is IUIAutomationInvokePattern inv) { inv.Invoke(); return "invoke"; }
            if (e.GetCurrentPattern(ToggleP) is IUIAutomationTogglePattern tg) { tg.Toggle(); return "toggle"; }
            if (e.GetCurrentPattern(LegacyP) is IUIAutomationLegacyIAccessiblePattern acc) { acc.DoDefaultAction(); return "default action"; }
        }
        catch (COMException x) when (x.HResult == Timeout) { return "slow"; }
        catch (Exception x) when (Fails(x)) { }
        return null;
    }

    /// 菜单栏、一个菜单下面的菜单项（只要这一层）
    private static List<IUIAutomationElement> Kids(IUIAutomation a, IUIAutomationElement parent)
    {
        var list = new List<IUIAutomationElement>();
        try
        {
            var kids = parent.FindAll(TreeScope.TreeScope_Children, a.ControlViewCondition);
            for (int i = 0; i < kids.Length; i++)
            {
                var k = kids.GetElement(i);
                int t = k.CurrentControlType;
                if (t == MenuItemType) list.Add(k);
                else if (t is Menu or Group or Pane) list.AddRange(Kids(a, k));
            }
        }
        catch (Exception x) when (Fails(x)) { }
        return list;
    }

    /// 展开以后的下一层：在菜单项里面（新式），或者在同一个程序弹出来的菜单窗口里（老式 #32768、XAML 弹出层）
    private static List<IUIAutomationElement> SubItems(IUIAutomation a, IUIAutomationElement item, IntPtr window, List<IUIAutomationElement> above)
    {
        var inside = Kids(a, item);
        if (inside.Count > 0) return inside;
        uint pid = Native.ProcessOf(window);
        var popups = new List<IntPtr>();
        Native.EnumWindows((h, _) =>
        {
            if (h != window && Native.IsWindowVisible(h) && Native.ProcessOf(h) == pid)
            {
                var cls = Native.ClassName(h);
                int style = Native.GetWindowLong(h, -16);
                if (cls == "#32768" || (style & Native.WS_POPUP) != 0 && (style & Native.WS_CAPTION) != Native.WS_CAPTION) popups.Add(h);
            }
            return true;
        }, IntPtr.Zero);
        foreach (var h in popups)
        {
            try
            {
                var r = a.ElementFromHandle(h);
                var items = r.CurrentControlType == MenuItemType ? new List<IUIAutomationElement>() : Kids(a, r);
                if (items.Count == 0)
                {
                    var all = r.FindAll(TreeScope.TreeScope_Descendants, a.CreatePropertyCondition(30003, MenuItemType));
                    for (int i = 0; i < all.Length; i++) items.Add(all.GetElement(i));
                }
                items = items.Where(x => !above.Any(y => a.CompareElements(x, y) != 0)).ToList();
                if (items.Count > 0) return items;
            }
            catch (Exception x) when (Fails(x)) { }
        }
        return new List<IUIAutomationElement>();
    }
}

// MARK: - `TypeflyGuide.exe --mcp`：stdin/stdout ↔ 正在跑的 Typefly Desk

internal static class McpRelay
{
    [DllImport("kernel32.dll")] private static extern IntPtr GetStdHandle(int which);
    [DllImport("kernel32.dll")] private static extern bool AttachConsole(int pid);

    private static readonly HttpClient Http = new(new HttpClientHandler { UseProxy = false }) { Timeout = TimeSpan.FromSeconds(120) };

    /// 测试用的那一份可以指定 mcp.json（自测里起的测试接口），找不到时不去叫 Desk
    private static string? TestInfo => Log.IsTestCopy ? Environment.GetEnvironmentVariable("TYPEFLY_MCP_INFO") : null;

    public static int Run()
    {
        // WinExe：被 Claude Desktop、Codex 用管道启动时句柄是继承来的；从命令行直接敲时借父进程的控制台
        if (GetStdHandle(-10) is var hin && (hin == IntPtr.Zero || hin == new IntPtr(-1))) AttachConsole(-1);
        var utf8 = new UTF8Encoding(false);
        using var input = new StreamReader(Console.OpenStandardInput(), utf8);
        using var output = new StreamWriter(Console.OpenStandardOutput(), utf8) { AutoFlush = true, NewLine = "\n" };
        string? line;
        while ((line = input.ReadLine()) != null)
        {
            var t = line.Trim();
            if (t.Length == 0) continue;
            JsonNode? id = null;
            bool hasId = false;
            try { if (JsonNode.Parse(t) is JsonObject o && o.ContainsKey("id")) { hasId = true; id = o["id"]?.DeepClone(); } }
            catch (JsonException) { }
            if (Forward(t, hasId, id) is { } reply) output.WriteLine(reply);
        }
        return 0;
    }

    private static (string Url, string Token)? Info()
    {
        try
        {
            var path = TestInfo ?? Mcp.InfoFile;
            if (!File.Exists(path)) return null;
            if (JsonNode.Parse(File.ReadAllText(path)) is not JsonObject o) return null;
            var url = o["url"]?.GetValue<string>();
            var token = o["token"]?.GetValue<string>();
            int pid = o["pid"]?.GetValue<int>() ?? 0;
            if (url == null || token == null || pid <= 0) return null;
            using var p = Process.GetProcessById(pid);
            if (p.HasExited || !p.ProcessName.Equals("TypeflyGuide", StringComparison.OrdinalIgnoreCase)) return null;
            return (url, token);
        }
        catch { return null; }
    }

    /// Desk 没在跑：叫它起来（在后台），等它把接口开好
    private static (string Url, string Token)? EnsureRunning()
    {
        if (Info() is { } i) return i;
        if (TestInfo != null)
        {
            Thread.Sleep(500);
            return Info();
        }
        try
        {
            // 用 ShellExecute 开：不把这边的 stdin/stdout 管道传给 Desk（不然 Desk 一直拿着它们）
            Process.Start(new ProcessStartInfo(Environment.ProcessPath!, "--background") { UseShellExecute = true });
        }
        catch (Exception e) { Log.Write($"mcp: 叫不起 Desk {e.Message}"); }
        for (int k = 0; k < 40; k++)
        {
            Thread.Sleep(250);
            if (Info() is { } got) return got;
        }
        return null;
    }

    private static string? ErrorLine(bool hasId, JsonNode? id, string msg) =>
        hasId ? McpRpc.Error(id, -32000, msg).ToJsonString(McpRpc.JsonOut) : null;

    private static string? Forward(string body, bool hasId, JsonNode? id)
    {
        if (EnsureRunning() is not { } info)
            return ErrorLine(hasId, id, "Typefly Desk is not answering. Open Typefly Desk and turn on Settings › Connect other AI (MCP).");
        try
        {
            using var req = new HttpRequestMessage(HttpMethod.Post, info.Url) { Content = new StringContent(body, Encoding.UTF8, "application/json") };
            req.Headers.TryAddWithoutValidation("Accept", "application/json, text/event-stream");
            req.Headers.TryAddWithoutValidation("Authorization", "Bearer " + info.Token);
            using var resp = Http.Send(req);
            int code = (int)resp.StatusCode;
            if (code == 202) return null;
            if (code == 200)
            {
                using var r = new StreamReader(resp.Content.ReadAsStream(), Encoding.UTF8);
                return r.ReadToEnd().Replace("\r", " ").Replace("\n", " ");
            }
            return ErrorLine(hasId, id, $"Typefly Desk answered {code}.");
        }
        catch (Exception e) { return ErrorLine(hasId, id, "Typefly Desk: " + e.Message); }
    }
}
