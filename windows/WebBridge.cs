using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Nodes;

namespace TypeflyGuide;

/// 试验（12-17 前）：向导和浏览器扩展（BrowserExtension/，Mac 和 Windows 共用）之间的本机通道。
/// 只在 127.0.0.1 上等扩展连进来（WebSocket），只认我们自己那个扩展（Origin 是固定的扩展编号），不连外面任何服务器。
/// 网页内容只在内存里交给 AI，不写日志、不保存：日志里只记命令名、条数和用时
internal static class WebBridge
{
    public static int Port = 47831;   // 测试用另一个端口（47832），不和你装着的向导抢
    public const string ExtensionId = "gpcbpjmnalnlalpgpkmokdfadceimaml";
    private const string Origin = "chrome-extension://" + ExtensionId;

    private static TcpListener? listener;
    private static Conn? conn;
    private static int nextId;
    private static int connects;
    public static string Version { get; private set; } = "";
    public static bool Connected => conn is { Alive: true };
    public static bool Started => listener != null;

    /// 开始等扩展连进来（端口被占了就不开：试验功能，不影响别的）
    public static void Start()
    {
        if (listener != null) return;
        try
        {
            var l = new TcpListener(IPAddress.Loopback, Port);
            l.Start();
            listener = l;
            _ = Task.Run(AcceptLoop);
            Log.Write($"网页扩展：在本机等扩展连进来（{Port}）");
        }
        catch (Exception e) { Log.Write($"网页扩展：开不了本机通道 {e.GetType().Name}"); }
    }

    /// 等扩展连上（最多 ms 毫秒）
    public static async Task<bool> WaitConnectedAsync(int ms)
    {
        var end = Environment.TickCount64 + ms;
        while (!Connected && Environment.TickCount64 < end) await Task.Delay(150);
        return Connected;
    }

    private static async Task AcceptLoop()
    {
        while (listener != null)
        {
            TcpClient client;
            try { client = await listener.AcceptTcpClientAsync(); }
            catch { return; }
            _ = Task.Run(async () =>
            {
                try
                {
                    var c = await Conn.HandshakeAsync(client);
                    if (c == null) { client.Dispose(); return; }
                    conn?.Close();
                    conn = c;
                    Log.Write($"网页扩展：连上了（第 {++connects} 次）");
                    await c.ReadLoopAsync(hello => { Version = hello["version"]?.GetValue<string>() ?? ""; Log.Write($"网页扩展：版本 {Version}"); });
                }
                catch (Exception e) { Log.Write($"网页扩展：连接出错 {e.GetType().Name}"); }
                finally { client.Dispose(); }
            });
        }
    }

    /// 发一条命令给扩展，等它回话。没连上、超时、出错都返回 null（日志里只写命令名和用时）
    public static async Task<JsonNode?> CallAsync(string cmd, JsonObject args, int timeoutMs = 15000)
    {
        var c = conn;
        if (c is not { Alive: true }) return null;
        int id = Interlocked.Increment(ref nextId);
        var msg = new JsonObject { ["id"] = id, ["cmd"] = cmd, ["args"] = args };
        var t0 = Environment.TickCount64;
        var reply = await c.RequestAsync(id, msg.ToJsonString(), timeoutMs);
        if (reply == null)
        {
            Log.Write($"网页扩展：{cmd} 没回话（{Environment.TickCount64 - t0} ms）");
            // 连着却不回话：问它一声，2.5 秒还不应就断开，让扩展重新连进来（它每 1.5 秒试一次，睡着了 30 秒内醒）
            if (c.Alive && !await c.PingAsync(2500)) { Log.Write("网页扩展：不应声，断开等它重连"); c.Close(); }
            return null;
        }
        if (reply["ok"]?.GetValue<bool>() != true)
        {
            Log.Write($"网页扩展：{cmd} 出错");
            return null;
        }
        return reply["result"];
    }

    private sealed class Conn
    {
        private readonly TcpClient client;
        private readonly NetworkStream stream;
        private readonly SemaphoreSlim writeLock = new(1, 1);
        private readonly Dictionary<int, TaskCompletionSource<JsonObject?>> waiting = new();
        private volatile bool alive = true;
        private System.Threading.Timer? pinger;
        private long lastPong;

        /// 问一声（ping），等它回 pong
        public async Task<bool> PingAsync(int ms)
        {
            var asked = Environment.TickCount64;
            if (!await SendAsync(new JsonObject { ["ping"] = asked }.ToJsonString())) return false;
            while (Environment.TickCount64 - asked < ms)
            {
                if (lastPong >= asked) return true;
                await Task.Delay(100);
            }
            return false;
        }
        public bool Alive => alive;

        private Conn(TcpClient c) { client = c; stream = c.GetStream(); }

        public static async Task<Conn?> HandshakeAsync(TcpClient c)
        {
            var s = c.GetStream();
            var buf = new byte[8192];
            int len = 0;
            using var cts = new CancellationTokenSource(5000);
            while (len < buf.Length)
            {
                int n = await s.ReadAsync(buf.AsMemory(len), cts.Token);
                if (n == 0) return null;
                len += n;
                if (Encoding.ASCII.GetString(buf, 0, len).Contains("\r\n\r\n")) break;
            }
            var req = Encoding.ASCII.GetString(buf, 0, len);
            var lines = req.Split("\r\n");
            if (!lines[0].StartsWith("GET /typefly-guide ", StringComparison.Ordinal)) return null;
            var headers = lines.Skip(1).Where(l => l.Contains(':'))
                .ToDictionary(l => l[..l.IndexOf(':')].Trim().ToLowerInvariant(), l => l[(l.IndexOf(':') + 1)..].Trim());
            // 只认我们自己的扩展：网页、别的扩展连不进来
            if (!headers.TryGetValue("origin", out var origin) || origin != Origin) { Log.Write("网页扩展：不是我们的扩展，不接"); return null; }
            if (!headers.TryGetValue("sec-websocket-key", out var key)) return null;
            var accept = Convert.ToBase64String(SHA1.HashData(Encoding.ASCII.GetBytes(key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11")));
            var resp = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: " + accept + "\r\n\r\n";
            await s.WriteAsync(Encoding.ASCII.GetBytes(resp));
            var conn = new Conn(c);
            // 扩展在后台会睡着：20 秒说一句话，让它一直醒着
            conn.pinger = new System.Threading.Timer(_ => _ = conn.SendAsync(new JsonObject { ["ping"] = Environment.TickCount64 }.ToJsonString()), null, 20000, 20000);
            return conn;
        }

        public async Task ReadLoopAsync(Action<JsonObject> hello)
        {
            try
            {
                while (alive)
                {
                    var text = await ReadFrameAsync();
                    if (text == null) break;
                    JsonObject? m;
                    try { m = JsonNode.Parse(text) as JsonObject; } catch { continue; }
                    if (m == null) continue;
                    if (m["hello"] != null) { hello(m); continue; }
                    if (m["pong"] != null) { lastPong = Environment.TickCount64; continue; }
                    if (m["id"]?.GetValue<int>() is int id)
                    {
                        TaskCompletionSource<JsonObject?>? tcs;
                        lock (waiting) { waiting.Remove(id, out tcs); }
                        tcs?.TrySetResult(m);
                    }
                }
            }
            finally { Close(); }
        }

        public async Task<JsonObject?> RequestAsync(int id, string text, int timeoutMs)
        {
            var tcs = new TaskCompletionSource<JsonObject?>(TaskCreationOptions.RunContinuationsAsynchronously);
            lock (waiting) waiting[id] = tcs;
            if (!await SendAsync(text)) { lock (waiting) waiting.Remove(id); return null; }
            var done = await Task.WhenAny(tcs.Task, Task.Delay(timeoutMs));
            if (done != tcs.Task) { lock (waiting) waiting.Remove(id); return null; }
            return tcs.Task.Result;
        }

        public async Task<bool> SendAsync(string text)
        {
            if (!alive) return false;
            var data = Encoding.UTF8.GetBytes(text);
            var head = new List<byte> { 0x81 };
            if (data.Length < 126) head.Add((byte)data.Length);
            else if (data.Length < 65536) { head.Add(126); head.Add((byte)(data.Length >> 8)); head.Add((byte)data.Length); }
            else { head.Add(127); for (int i = 7; i >= 0; i--) head.Add((byte)((long)data.Length >> (8 * i))); }
            await writeLock.WaitAsync();
            try
            {
                await stream.WriteAsync(head.ToArray());
                await stream.WriteAsync(data);
                return true;
            }
            catch { Close(); return false; }
            finally { writeLock.Release(); }
        }

        private async Task<byte[]?> ReadExactAsync(int n)
        {
            var b = new byte[n];
            int got = 0;
            while (got < n)
            {
                int r = await stream.ReadAsync(b.AsMemory(got));
                if (r == 0) return null;
                got += r;
            }
            return b;
        }

        /// 读一条完整的文字消息（扩展发来的都带掩码；分片的拼起来）
        private async Task<string?> ReadFrameAsync()
        {
            var all = new List<byte>();
            while (true)
            {
                var h = await ReadExactAsync(2);
                if (h == null) return null;
                bool fin = (h[0] & 0x80) != 0;
                int op = h[0] & 0x0F;
                long len = h[1] & 0x7F;
                if (len == 126) { var e = await ReadExactAsync(2); if (e == null) return null; len = (e[0] << 8) | e[1]; }
                else if (len == 127) { var e = await ReadExactAsync(8); if (e == null) return null; len = 0; foreach (var x in e) len = (len << 8) | x; }
                if (len > 64 * 1024 * 1024) return null;
                byte[] mask = (h[1] & 0x80) != 0 ? (await ReadExactAsync(4) ?? Array.Empty<byte>()) : new byte[4];
                var data = len > 0 ? await ReadExactAsync((int)len) : Array.Empty<byte>();
                if (data == null || mask.Length < 4) return null;
                for (int i = 0; i < data.Length; i++) data[i] ^= mask[i % 4];
                if (op == 8) return null;
                if (op == 9) { await SendControl(0x8A, data); continue; }   // ping → pong
                if (op == 10) continue;
                all.AddRange(data);
                if (fin) return Encoding.UTF8.GetString(all.ToArray());
            }
        }

        private async Task SendControl(byte op, byte[] data)
        {
            await writeLock.WaitAsync();
            try { await stream.WriteAsync(new[] { op, (byte)data.Length }); await stream.WriteAsync(data); }
            catch { }
            finally { writeLock.Release(); }
        }

        public void Close()
        {
            if (!alive) return;
            alive = false;
            pinger?.Dispose();
            lock (waiting) { foreach (var t in waiting.Values) t.TrySetResult(null); waiting.Clear(); }
            try { client.Close(); } catch { }
            Log.Write("网页扩展：断开了");
        }
    }
}
