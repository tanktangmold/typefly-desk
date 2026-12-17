using System.Diagnostics;
using System.Text;
using System.Text.RegularExpressions;

namespace TypeflyGuide;

/// 「运行命令」这一步：AI 给一条 PowerShell 命令（打开程序、文件夹、设置页，或者查屏幕上看不到的信息），
/// 提问框里给你看完整的命令，你点「运行」才在后台跑（不开窗口），跑出来的字交给 AI 看下一步。
/// 会删东西、改东西、装软件、要管理员权限、上网下载或往外发的命令，向导不运行（AI 被告知不许给这种命令，这里再拦一道）
internal static class Commands
{
    public const int MaxLength = 1000;
    public static readonly TimeSpan Timeout = TimeSpan.FromSeconds(30);

    private static Regex R(string pattern) => new(pattern, RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

    // 前面不是字母、数字、减号、点：整个命令名才算（Get-ChildItem 里的 Item、foo.del 不算）
    private const string B = @"(?<![\w\-.])";
    private const string E = @"(?![\w\-])";

    private static readonly (Regex Pattern, string Why)[] Rules =
    {
        (R(B + @"(remove-\w+|ri|rm|rmdir|rd|del|erase|clear-content|clear-item|clear-recyclebin|clear-disk|format-volume|format|diskpart|initialize-disk|cipher|vssadmin)" + E), "删除或抹掉东西"),
        (R(B + @"(move-item|mi|move|mv|rename-item|ren|rename|copy-item|cpi|copy|cp|xcopy|robocopy|set-content|add-content|out-file|new-item|ni|mkdir|md|expand-archive|compress-archive|tee-object|tee|export-\w+|start-transcript)" + E), "改动或写入文件"),
        (R(@"(?<!2)>"), "写入文件"),
        (R(B + @"(install-\w+|uninstall-\w+|update-\w+|winget|choco|scoop|msiexec|add-appxpackage|dism|pip|pip3|npm|npx|yarn|pnpm)" + E), "安装、卸载或更新软件"),
        (R(B + @"(set-\w+|enable-\w+|disable-\w+|reset-\w+|register-\w+|unregister-\w+|new-itemproperty|reg|regedit|bcdedit|sc|schtasks|powercfg|setx|wmic|cmdkey|takeown|icacls|attrib|net|netsh(?!\s+(wlan|interface)\s+show))" + E), "改系统设置、注册表、账户或权限"),
        (R(B + @"(runas|sudo|gsudo)" + E + @"|-verb\s+runas|-credential" + E), "要管理员权限"),
        (R(B + @"(invoke-webrequest|iwr|invoke-restmethod|irm|curl|wget|start-bitstransfer|bitsadmin|certutil|send-mailmessage|ftp|tftp|scp|ssh|sftp)" + E +
           @"|net\.webclient|downloadstring|downloadfile|uploadstring|uploadfile|httpclient|system\.net\.sockets"), "上网下载或往外发东西"),
        (R(B + @"(invoke-expression|iex|invoke-command|icm|invoke-item|ii|invoke-cimmethod|invoke-wmimethod|start-job|add-type|powershell|pwsh|cmd|wscript|cscript|mshta|rundll32|regsvr32|bash|wsl|python|python3|node|java)" + E +
           @"|-encodedcommand|-enc\b|frombase64string|\[scriptblock\]" +
           // 脚本、安装包、下载来的程序；& 'x.exe'、. 'x.ps1' 这样直接运行文件
           @"|\.(ps1|psm1|bat|cmd|vbs|vbe|js|jse|wsf|wsh|hta|msi|msix|appx|scr|lnk|reg)\b|\\(downloads|temp|tmp|desktop)\\[^'""]*\.exe" +
           @"|&\s*['""$]|(^|[;|(]\s*)\.\s+['""$\\]"), "运行别的程序或脚本"),
        (R(B + @"(stop-\w+|spps|kill|taskkill|restart-\w+|suspend-\w+|shutdown|logoff)" + E), "关掉程序、服务或电脑"),
        (R(B + @"(get-clipboard|set-clipboard|gcb|clip|get-credential|convertfrom-securestring|vaultcmd)" + E + @"|login data|cookies|\.kdbx"), "读剪贴板或密码"),
    };

    /// 向导不运行这条命令的原因（给你看的话）；能运行时是 null
    public static string? Blocked(string command)
    {
        var c = command.Trim();
        if (c.Length == 0) return "什么也不做";
        if (c.Length > MaxLength) return "太长，看不过来";
        // 只是把错误扔掉（2>$null、2>&1）不算写文件
        var plain = Regex.Replace(c, @"2>\s*(\$null|&1)", " ");
        foreach (var (pattern, why) in Rules)
            if (pattern.IsMatch(plain)) return why;
        return null;
    }

    internal readonly record struct Result(int Exit, string Output, bool TimedOut);

    /// 在后台跑（不开窗口），最多 timeout；到时间还没完就停掉 PowerShell 自己（它打开的程序不关）
    public static async Task<Result> RunAsync(string command, TimeSpan timeout, CancellationToken ct)
    {
        var script = "$ProgressPreference='SilentlyContinue'; [Console]::OutputEncoding=[Text.Encoding]::UTF8; " + command;
        var exe = Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe");
        var psi = new ProcessStartInfo(exe,
            "-NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand " + Convert.ToBase64String(Encoding.Unicode.GetBytes(script)))
        {
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            RedirectStandardInput = true,
            StandardOutputEncoding = Encoding.UTF8,
            StandardErrorEncoding = Encoding.UTF8,
            WorkingDirectory = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile),
        };
        using var p = Process.Start(psi) ?? throw new InvalidOperationException("PowerShell 没有启动");
        p.StandardInput.Close();
        var output = new StringBuilder();
        // 一块块读：它打开的程序可能一直占着输出管道，不能等管道关
        var readOut = Pump(p.StandardOutput, output, "");
        var readErr = Pump(p.StandardError, output, "! ");
        using var limit = CancellationTokenSource.CreateLinkedTokenSource(ct);
        limit.CancelAfter(timeout);
        bool timedOut = false;
        try { await p.WaitForExitAsync(limit.Token); }
        catch (OperationCanceledException)
        {
            try { p.Kill(entireProcessTree: false); } catch { }
            if (ct.IsCancellationRequested) throw;
            timedOut = true;
        }
        await Task.WhenAny(Task.WhenAll(readOut, readErr), Task.Delay(400, CancellationToken.None));
        string text;
        lock (output) text = output.ToString().Trim();
        return new Result(timedOut ? -1 : SafeExit(p), text, timedOut);
    }

    private static int SafeExit(Process p)
    {
        try { return p.ExitCode; } catch { return -1; }
    }

    private static async Task Pump(StreamReader reader, StringBuilder into, string prefix)
    {
        var buf = new char[4096];
        try
        {
            int n;
            while ((n = await reader.ReadAsync(buf, 0, buf.Length)) > 0)
                lock (into)
                {
                    if (into.Length > 20000) continue;
                    if (prefix.Length > 0) into.Append(prefix);
                    into.Append(buf, 0, n);
                }
        }
        catch (Exception x) when (x is IOException or ObjectDisposedException) { }
    }

    /// 帮我做 的输出：太长就截掉
    public static string Cap(string text, int max = 3000) =>
        text.Length <= max ? text : text[..max] + $"\n…(another {text.Length - max} characters cut)";
}
