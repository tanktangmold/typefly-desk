using Interop.UIAutomationClient;

namespace TypeflyGuide;

/// 「读整页」：网页（或别的程序的文档）的全部文字，看不见的部分也算，不用一屏一屏地滚、不用截图。
/// 只读；读的是向导正在帮的那个窗口
internal static partial class Uia
{
    public static Task<string> PageTextAsync(IntPtr window, int max) => Run(a =>
    {
        try
        {
            var root = a.ElementFromHandle(window);
            // 网页：最大的那个文档（浏览器里是网页本身）的全部文字
            var docs = root.FindAll(TreeScope.TreeScope_Descendants, a.CreatePropertyCondition(30003, 50030));
            string best = "";
            for (int i = 0; i < Math.Min(docs.Length, 8); i++)
            {
                try
                {
                    if (docs.GetElement(i).GetCurrentPattern(TextP) is IUIAutomationTextPattern t &&
                        t.DocumentRange.GetText(max) is { } s && s.Length > best.Length) best = s;
                }
                catch (Exception e) when (Fails(e)) { }
            }
            if (best.Trim().Length >= 40) return best;
            // 没有文档文字（普通程序）：把所有字、名字按顺序连起来
            var all = root.FindAll(TreeScope.TreeScope_Descendants, a.ControlViewCondition);
            var sb = new System.Text.StringBuilder();
            for (int i = 0; i < all.Length && sb.Length < max; i++)
            {
                try
                {
                    var e = all.GetElement(i);
                    var name = e.CurrentName;
                    if (!string.IsNullOrWhiteSpace(name)) sb.Append(name.Trim()).Append('\n');
                }
                catch (Exception e) when (Fails(e)) { }
            }
            return sb.ToString();
        }
        catch (Exception e) when (Fails(e)) { return ""; }
    });

    /// 读来的文字收拾一下：去掉空行、重复的行、只有一两个字的菜单，最多 max 个字
    /// keepRepeats：网页的整页字（表格、名单）——同样的字在不同行出现是不同的数据（同名的人、同样的状态），只去掉紧挨着重复的那一行
    public static string Tidy(string text, int max, bool keepRepeats = false)
    {
        var seen = new HashSet<string>();
        string prev = "";
        var sb = new System.Text.StringBuilder();
        foreach (var raw in text.Replace("\r", "").Split('\n'))
        {
            var line = System.Text.RegularExpressions.Regex.Replace(raw, @"\s+", " ").Trim();
            if (keepRepeats ? line.Length == 0 || line == prev : line.Length < 2 || !seen.Add(line)) continue;
            prev = line;
            if (sb.Length + line.Length + 1 > max) { sb.Append('…'); break; }
            sb.Append(line).Append('\n');
        }
        return sb.ToString().TrimEnd();
    }
}
