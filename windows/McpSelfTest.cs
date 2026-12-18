using System.Diagnostics;
using System.Security.AccessControl;
using System.Security.Principal;
using System.Text;
using System.Text.Json.Nodes;

namespace TypeflyGuide;

/// 自测：TypeflyGuide.exe --mcp-selftest <目录>（和 Mac 的 MCPSelfTest 一样）。
/// 随机端口、随机令牌，不写真的 mcp.json、不碰正在跑的那个 Desk。结果写到 <目录>\mcptest.txt（PASS / FAIL / SKIP，最后 ALL PASSED）
internal static class McpSelfTest
{
    public static int Run(string[] args)
    {
        var dir = args.Length > 1 ? args[1] : Path.Combine(Path.GetTempPath(), "typefly-mcptest");
        Directory.CreateDirectory(dir);
        var lines = new List<string>();
        int fails = 0;
        try { fails = Task.Run(() => RunAsync(dir, lines)).GetAwaiter().GetResult(); }
        catch (Exception e) { lines.Add("FAIL crashed: " + e); fails++; }
        lines.Add(fails == 0 ? "ALL PASSED" : $"{fails} FAILED");
        File.WriteAllLines(Path.Combine(dir, "mcptest.txt"), lines, new UTF8Encoding(true));
        return fails == 0 ? 0 : 1;
    }

    private static async Task<int> RunAsync(string dir, List<string> o)
    {
        int fails = 0;
        void C(string name, bool ok) { o.Add((ok ? "PASS " : "FAIL ") + name); if (!ok) fails++; }
        void Skip(string name) => o.Add("SKIP " + name);
        void Note(string text) => o.Add("NOTE " + text);

        var total = Stopwatch.StartNew();
        Mcp.Start(test: true);
        try
        {
            C("listening on a local port", Mcp.Port != 0);
            using var http = new HttpClient(new HttpClientHandler { UseProxy = false }) { Timeout = TimeSpan.FromSeconds(180) };
            async Task<(int Code, JsonNode? Json)> Post(string body, string? token = null, string? origin = null, string method = "POST", string path = "/mcp")
            {
                var url = $"http://127.0.0.1:{Mcp.Port}{path}";
                using var r = new HttpRequestMessage(new HttpMethod(method), url);
                if (method == "POST") r.Content = new StringContent(body, Encoding.UTF8, "application/json");
                var t = token ?? Mcp.Token;
                if (t.Length > 0) r.Headers.TryAddWithoutValidation("Authorization", "Bearer " + t);
                if (origin != null) r.Headers.TryAddWithoutValidation("Origin", origin);
                try
                {
                    using var resp = await http.SendAsync(r);
                    var text = await resp.Content.ReadAsStringAsync();
                    JsonNode? j = null;
                    try { if (text.Length > 0) j = JsonNode.Parse(text); } catch { }
                    return ((int)resp.StatusCode, j);
                }
                catch (Exception e) { Note($"request failed: {e.Message}"); return (0, null); }
            }

            const string init = """{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}""";
            C("no token: refused (401)", (await Post(init, token: "")).Code == 401);
            C("wrong token: refused (401)", (await Post(init, token: "wrong")).Code == 401);
            C("from a web page (Origin): refused (403)", (await Post(init, origin: "https://example.com")).Code == 403);
            C("other path: 404", (await Post(init, path: "/other")).Code == 404);
            C("GET: 405 (no server push)", (await Post("", method: "GET")).Code == 405);
            var (code, ini) = await Post(init);
            var info = ini?["result"]?["serverInfo"];
            C("initialize: name typefly-desk", code == 200 && info?["name"]?.GetValue<string>() == "typefly-desk");
            C($"initialize: version {Program.Version}, instructions", info?["version"]?.GetValue<string>() == Program.Version &&
                (ini?["result"]?["instructions"]?.GetValue<string>() ?? "").Contains("read_window"));
            C("notification: no reply (202)", (await Post("""{"jsonrpc":"2.0","method":"notifications/initialized"}""")).Code == 202);
            C("bad JSON: 400 parse error", (await Post("{nope")) is var bad && bad.Code == 400 && bad.Json?["error"]?["code"]?.GetValue<int>() == -32700);

            var tools = (await Post("""{"jsonrpc":"2.0","id":2,"method":"tools/list"}""")).Json?["result"]?["tools"] as JsonArray ?? new JsonArray();
            var names = tools.Select(t => t?["name"]?.GetValue<string>() ?? "").ToList();
            var want = new[] { "list_windows", "read_window", "click", "set_text", "choose", "toggle", "press_key", "type_text", "scroll", "open", "menu", "screenshot" };
            C("tools/list: exactly the 12 tools", names.Count == 12 && names.ToHashSet().SetEquals(want));
            C("every tool has an object inputSchema", tools.All(t => t?["inputSchema"]?["type"]?.GetValue<string>() == "object"));
            var err = (await Post("""{"jsonrpc":"2.0","id":3,"method":"nope"}""")).Json?["error"];
            C("unknown method: -32601", err?["code"]?.GetValue<int>() == -32601);
            var batch = await Post("""[{"jsonrpc":"2.0","id":4,"method":"ping"},{"jsonrpc":"2.0","method":"notifications/x"}]""");
            C("batch: ping answered, notification not", batch.Code == 200 && batch.Json is JsonArray arr && arr.Count == 1 && arr[0]?["id"]?.GetValue<int>() == 4);
            C("resources/list, prompts/list: empty",
                (await Post("""{"jsonrpc":"2.0","id":5,"method":"resources/list"}""")).Json?["result"]?["resources"] is JsonArray { Count: 0 } &&
                (await Post("""{"jsonrpc":"2.0","id":6,"method":"prompts/list"}""")).Json?["result"]?["prompts"] is JsonArray { Count: 0 });

            async Task<(string Text, bool Error)> Tool(string name, string arguments)
            {
                var r = (await Post($$$"""{"jsonrpc":"2.0","id":9,"method":"tools/call","params":{"name":"{{{name}}}","arguments":{{{arguments}}}}}""")).Json?["result"];
                return (r?["content"]?[0]?["text"]?.GetValue<string>() ?? "", r?["isError"]?.GetValue<bool>() ?? true);
            }

            var sw = Stopwatch.StartNew();
            var (lw, lwErr) = await Tool("list_windows", "{}");
            Note($"list_windows took {sw.ElapsedMilliseconds} ms");
            C("list_windows answers", !lwErr && (lw.Contains("window_id") || lw == "No app windows are open."));
            var first = lw.Split('\n').FirstOrDefault(l => l.StartsWith("window_id ", StringComparison.Ordinal));
            if (first != null && long.TryParse(first["window_id ".Length..first.IndexOf(':')], out var id))
            {
                Note($"windows seen: {lw.Split('\n').Length}");
                sw.Restart();
                var (rw, rwErr) = await Tool("read_window", $$"""{"window_id":{{id}}}""");
                long ms = sw.ElapsedMilliseconds;
                C($"read_window reads a list ({ms} ms, under 1.5 s)", !rwErr && rw.StartsWith($"window_id {id}") && ms < 1500);
                sw.Restart();
                var (_, rw2Err) = await Tool("read_window", $$"""{"window_id":{{id}},"controls_only":true}""");
                Note($"read_window controls_only took {sw.ElapsedMilliseconds} ms (error={rw2Err})");
                C("unread / unknown control id: error", (await Tool("click", $$"""{"window_id":{{id}},"id":99999}""")).Error);
                var h = new IntPtr(id);
                var proc = McpTools.ProcessNames(McpTools.AppPid(h)).Proc;
                C($"app found by process name ({proc})", proc.Length > 0 && McpTools.AppWindow(proc) != IntPtr.Zero);
            }
            else Skip("read_window timing, unknown control id, real app lookup: no app windows in this session (SSH sessions have no desktop)");
            // 测试窗口（runmcp.ps1 先开一个「Typefly MCP Fixture」WinForms 窗口，在 SSH 自己的桌面上，你看不到）：真的点、填、选、开关、菜单
            if (McpTools.AppWindow("Typefly MCP Fixture") is var fx && fx != IntPtr.Zero)
            {
                long fid = (long)fx;
                sw.Restart();
                var (list, listErr) = await Tool("read_window", """{"app":"Typefly MCP Fixture"}""");
                long rms = sw.ElapsedMilliseconds;
                C($"fixture: read_window by app name ({rms} ms, under 1.5 s)", !listErr && list.StartsWith($"window_id {fid}") && rms < 1500);
                int? Find(string text, string kind)
                {
                    foreach (var l in list.Split('\n'))
                    {
                        int colon = l.IndexOf(':');
                        if (colon > 0 && int.TryParse(l[..colon], out var n) && l.Contains(kind + " \"" + text + "\"")) return n;
                    }
                    return null;
                }
                async Task<(string Text, bool Error)> On(string tool, int? cid, string extra = "")
                {
                    var r = await Tool(tool, $$$"""{"window_id":{{{fid}}},"id":{{{cid ?? -1}}}{{{extra}}}}""");
                    if (!r.Error || r.Text.Contains("window_id")) list = r.Text[(r.Text.IndexOf("window_id", StringComparison.Ordinal) is var wi && wi >= 0 ? wi : 0)..];
                    return r;
                }
                var hello = Find("Say hello", "button");
                C("fixture: list has the button, the boxes, the switch, the drop-down", hello != null && Find("Name box", "text box") != null &&
                    Find("Keep me posted", "checkbox") != null && Find("Color", "drop-down") != null);
                var r1 = await On("click", hello);
                if (!r1.Text.Contains("clicked hello"))
                {
                    await Task.Delay(1500);
                    var again = (await Tool("read_window", $$"""{"window_id":{{fid}}}""")).Text;
                    Note("label after click (1.5 s later): " + string.Join(" / ", again.Split('\n').Where(l => l.Contains(" text \"")).Take(4)));
                    r1 = (r1.Text + again, r1.Error);
                }
                C("fixture: click a button (the label changes)", !r1.Error && r1.Text.Contains("clicked hello"));
                Note("click said: " + r1.Text.Split('\n')[0]);
                var r2 = await On("set_text", Find("Name box", "text box"), ",\"text\":\"Hello 世界\"");
                C("fixture: set_text fills the box", !r2.Error && r2.Text.Contains("value: Hello 世界"));
                Note("set_text said: " + r2.Text.Split('\n')[0]);
                var r8 = await On("press_key", Find("Name box", "text box"), ",\"key\":\"end\"");
                C("fixture: press_key end (window in the background)", !r8.Error);
                Note("press_key said: " + r8.Text.Split('\n')[0]);
                var r3 = await On("type_text", Find("Name box", "text box"), ",\"text\":\" again\"");
                C("fixture: type_text keeps what is there", !r3.Error && r3.Text.Contains("Hello 世界 again"));
                Note("type_text said: " + r3.Text.Split('\n')[0]);
                var r4 = await On("toggle", Find("Keep me posted", "checkbox"));
                Note("toggle said: " + r4.Text.Split('\n')[0]);
                C("fixture: toggle turns the checkbox on", !r4.Error && list.Split('\n').Any(l => l.Contains("\"Keep me posted\"") && l.Contains(" on")));
                var r5 = await On("choose", Find("Color", "drop-down"), ",\"option\":\"Green\"");
                C("fixture: choose an option in the drop-down", !r5.Error && list.Split('\n').Any(l => l.Contains("\"Color\"") && l.Contains("Green")));
                Note("choose said: " + r5.Text.Split('\n')[0]);
                var r6 = await On("click", Find("Delete all", "button"));
                C("fixture: a Delete button is refused", r6.Error && r6.Text.Contains("Refused") && !list.Contains("DELETED"));
                var pw = Find("Secret box", "text box");
                var r7 = await On("set_text", pw, ",\"text\":\"x\"");
                Note("password said: " + r7.Text.Split('\n')[0]);
                C("fixture: a password box is refused", pw != null && r7.Error && r7.Text.Contains("password"));

                var r9 = await On("scroll", Find("Rows", "list item") ?? Find("Row 1", "list item"), ",\"direction\":\"down\"");
                Note("scroll said: " + r9.Text.Split('\n')[0]);
                C("fixture: scroll the list", !r9.Error);
                var m1 = await Tool("menu", """{"app":"Typefly MCP Fixture"}""");
                C("fixture: menu lists the top menus", !m1.Error && m1.Text.Contains("File"));
                var m2 = await Tool("menu", """{"app":"Typefly MCP Fixture","path":["File"]}""");
                C("fixture: menu lists one menu", !m2.Error && m2.Text.Contains("Say hi"));
                Note("menu File: " + m2.Text.Replace("\n", " | "));
                var m3 = await Tool("menu", """{"app":"Typefly MCP Fixture","path":["File","Say hi"]}""");
                Note("menu File › Say hi: " + m3.Text);
                await Task.Delay(300);
                var after = (await Tool("read_window", $$"""{"window_id":{{fid}}}""")).Text;
                C("fixture: menu chooses an item", !m3.Error && after.Contains("hi from menu"));
                var m4 = await Tool("menu", """{"app":"Typefly MCP Fixture","path":["File","Delete everything"]}""");
                C("fixture: a Delete menu item is refused", m4.Error && m4.Text.Contains("Refused"));
                var stale = await Tool("click", $$"""{"window_id":{{fid}},"id":99999}""");
                C("fixture: unknown control number: error", stale.Error && stale.Text.Contains("No control"));
                var shot = (await Post($$$$"""{"jsonrpc":"2.0","id":11,"method":"tools/call","params":{"name":"screenshot","arguments":{"window_id":{{{{fid}}}}}}}""")).Json?["result"];
                Note("screenshot: " + (shot?["content"]?[0]?["text"]?.GetValue<string>() ?? "?"));
                C("fixture: screenshot returns a JPEG", shot?["isError"]?.GetValue<bool>() == false && shot?["content"]?[1]?["mimeType"]?.GetValue<string>() == "image/jpeg");
            }
            else Skip("fixture actions: no \"Typefly MCP Fixture\" window (run runmcp.ps1 to open one)");
            sw.Restart();
            var apps = await McpTools.StartApps();
            Note($"start menu apps found: {apps.Count} in {sw.ElapsedMilliseconds} ms" + (apps.Count > 0 ? $" (e.g. {string.Join(", ", apps.Take(3).Select(x => x.Name))})" : ""));
            C("click without id: error", (await Tool("click", "{}")).Error);
            C("window that does not exist: error", (await Tool("read_window", """{"window_id":1}""")).Error);
            C("app that does not exist: error", (await Tool("read_window", """{"app":"NoSuchAppXYZ"}""")).Error);
            C("unknown tool: error", (await Tool("nope", "{}")).Error);
            C("press_key with bad key: error", (await Tool("press_key", """{"window_id":1,"key":"shift+delete"}""")).Error);

            // 按键：任意组合能按，Shift+Delete 不按
            bool Ok(string k) => McpKeys.Parse(k) != null;
            C("any shortcut parses (ctrl+b, ctrl+alt+a, f5, alt+f4, win+e, cmd+s, ctrl+shift+n, enter, delete, ctrl+=)",
                new[] { "ctrl+b", "ctrl+alt+a", "f5", "alt+f4", "win+e", "cmd+s", "ctrl+shift+n", "enter", "delete", "ctrl+=", "Ctrl + Shift + Tab", "f24" }.All(Ok));
            C("shift+delete refused (also ctrl+shift+delete, shift+del)", !Ok("shift+delete") && !Ok("ctrl+shift+delete") && !Ok("Shift+Del"));
            C("unknown keys refused (hyper+x, f25, empty)", !Ok("hyper+x") && !Ok("f25") && !Ok(""));
            C("ctrl+s is ctrl + S", McpKeys.Parse("cmd+s") is { Vk: 'S' } k1 && k1.Mods.SequenceEqual(new[] { 0x11 }));
            C("the guide's own key rule is unchanged (ctrl+b not pressed by the guide)", KeyPress.Parse("Ctrl+B") == null);

            // App 的名字：进程名、exe 说明、标题里的 App 名，不分大小写
            var notepad = new List<string> { "notepad", "notepad", McpTools.TitleApp("无标题 - 记事本") };
            C("title app part: 无标题 - 记事本 → 记事本", McpTools.TitleApp("无标题 - 记事本") == "记事本");
            C("Edge title (zero-width space) → microsoft edge", McpTools.TitleApp("Google - Microsoft​ Edge").ToLowerInvariant() == "microsoft edge");
            C("Notepad / 记事本 / notepad.exe / NOTEPAD match exactly",
                McpTools.Matches("Notepad", notepad) == 2 && McpTools.Matches("记事本", notepad) == 2 &&
                McpTools.Matches("notepad.exe", notepad) == 2 && McpTools.Matches("NOTEPAD", notepad) == 2);
            C("part of a name matches loosely, others not", McpTools.Matches("note", notepad) == 1 && McpTools.Matches("NoSuchAppXYZ", notepad) == 0);
            var own = McpTools.ProcessNames((uint)Environment.ProcessId);
            C($"own exe: process TypeflyGuide, description \"{own.Desc}\"", own.Proc.Equals("TypeflyGuide", StringComparison.OrdinalIgnoreCase) && own.Desc == "Typefly Desk");

            // mcp.json：只有当前用户读得到
            var infoPath = Path.Combine(dir, "relay-mcp.json");
            Mcp.WriteInfo(infoPath);
            var acl = new FileInfo(infoPath).GetAccessControl();
            var rules = acl.GetAccessRules(true, true, typeof(SecurityIdentifier)).Cast<FileSystemAccessRule>().ToList();
            var me = WindowsIdentity.GetCurrent().User!;
            C("mcp.json: inheritance removed, only the current user", acl.AreAccessRulesProtected && rules.Count == 1 &&
                rules[0].IdentityReference.Equals(me) && rules[0].AccessControlType == AccessControlType.Allow);
            var j = JsonNode.Parse(File.ReadAllText(infoPath));
            C("mcp.json: url, port, token, pid", j?["url"]?.GetValue<string>() == Mcp.Url && j?["port"]?.GetValue<int>() == Mcp.Port &&
                j?["token"]?.GetValue<string>() == Mcp.Token && j?["pid"]?.GetValue<int>() == Environment.ProcessId);

            // 转接：TypeflyGuide.exe --mcp，管道进、管道出
            if (Log.IsTestCopy)
            {
                sw.Restart();
                var input = string.Join("\n", init, """{"jsonrpc":"2.0","method":"notifications/initialized"}""",
                    """{"jsonrpc":"2.0","id":2,"method":"tools/list"}""", """{"jsonrpc":"2.0","id":"abc","method":"ping"}""") + "\n";
                var outLines = Relay(infoPath, input);
                Note($"relay round (4 lines in) took {sw.ElapsedMilliseconds} ms");
                C("relay: 3 replies for 3 requests, none for the notification", outLines.Count == 3);
                C("relay: initialize reply", outLines.Count > 0 && outLines[0].Contains("\"typefly-desk\""));
                C("relay: tools/list reply has 12 tools", outLines.Count > 1 && (JsonNode.Parse(outLines[1])?["result"]?["tools"] as JsonArray)?.Count == 12);
                C("relay: string id kept", outLines.Count > 2 && JsonNode.Parse(outLines[2])?["id"]?.GetValue<string>() == "abc");
                sw.Restart();
                var none = Relay(Path.Combine(dir, "missing-mcp.json"), """{"jsonrpc":"2.0","id":7,"method":"ping"}""" + "\n");
                Note($"relay with Desk not running took {sw.ElapsedMilliseconds} ms");
                C("relay: Desk not answering → error telling the user what to turn on",
                    none.Count == 1 && none[0].Contains("Connect other AI") && JsonNode.Parse(none[0])?["id"]?.GetValue<int>() == 7);
            }
            else Skip("relay pipe test: only in a test copy (under \\TypeflyTest\\)");
            try { File.Delete(infoPath); } catch { }
        }
        finally { Mcp.Stop(); }
        Note($"whole self-test took {total.ElapsedMilliseconds} ms");
        return fails;
    }

    /// 起一个 `TypeflyGuide.exe --mcp`，把几行喂给它，读回它写的每一行
    private static List<string> Relay(string infoPath, string input)
    {
        var psi = new ProcessStartInfo(Environment.ProcessPath!, "--mcp")
        {
            UseShellExecute = false, RedirectStandardInput = true, RedirectStandardOutput = true, CreateNoWindow = true,
            StandardOutputEncoding = new UTF8Encoding(false),
        };
        psi.Environment["TYPEFLY_MCP_INFO"] = infoPath;
        using var p = Process.Start(psi)!;
        var stdin = new StreamWriter(p.StandardInput.BaseStream, new UTF8Encoding(false));
        stdin.Write(input);
        stdin.Close();
        var outText = p.StandardOutput.ReadToEnd();
        if (!p.WaitForExit(30000)) { try { p.Kill(); } catch { } }
        return outText.Split('\n', StringSplitOptions.RemoveEmptyEntries).Select(l => l.Trim()).Where(l => l.Length > 0).ToList();
    }
}
