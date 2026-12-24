using System.Drawing;
using System.Text.RegularExpressions;
namespace TypeflyGuide;

internal static class TaskPolicy
{
    internal static bool Font(string q) => q.Length <= 96 &&
        Regex.IsMatch(q, @"字体|字型|字号|几号字|字體|字號|\bfont\b|フォント", RegexOptions.IgnoreCase) &&
        Regex.IsMatch(q, @"查|看|什么|哪|多少|几号|识别|读取|确认|告诉|what|which|check|identify|何|[?？]|^(字体|字号|font( size)?)$", RegexOptions.IgnoreCase) &&
        !Regex.IsMatch(q, @"改|更换|调整|放大|缩小|生成|推荐|下载|安装|复制|保存|导出|写|翻译|颜色|统一|设置|设为|加粗|然后|接着|所有|全部|搜索|不要|别查|怎么|如何|文件|字体库|电脑|系统|标题|正文|第|[“「""]|change|set |replace|install|how |download|all |変更",RegexOptions.IgnoreCase);

    internal static bool Simple(string q) => q.Length <= 48 &&
        Regex.IsMatch(q, @"^(小飞[，, ]*)?(请|帮我|请帮我)?(查看|查一下|看看|告诉我|查询|读取)?(当前|这[张个份页]|这个窗口的|这张图片的|这个文件的|文档的)?(文件大小|分辨率|页码|版本号|版本|图片尺寸|行距|字数|页数|缩放比例)(是?多少|是什么|是几|一下)?[。？?！! ]*$");

    internal static bool Model(string q) => q.Length <= 500 &&
        Regex.IsMatch(q,@"建模|建一个.{0,6}模型|搭建|3d\s*design|model a |モデリング",RegexOptions.IgnoreCase) &&
        !Regex.IsMatch(q,@"不要建模|别建模|如何|怎么|上传|删除|支付|分享|发送|发布|导出|下载|付款|不要拖|禁止拖|how to|delete|share|publish|upload|pay\b",RegexOptions.IgnoreCase);
    internal static bool ReadOnly(string q) => Regex.IsMatch(q,@"^(请|帮我|请帮我)?(查看|查询|查一下|读取|看看|核对|统计|找出|识别|告诉我|check |read |find )",RegexOptions.IgnoreCase)
        && !Regex.IsMatch(q,@"删|改|上传|发送|支付|购买|保存|安装|下载|发布|提交|发给|输入|写入|导出|复制|转账|密码|buy|post|send|pay|save|write|delete|submit|upload|password",RegexOptions.IgnoreCase);
    internal static bool Near(Rectangle before, Rectangle now) {
        int limit=Math.Clamp(Math.Min(before.Width,before.Height)/5,2,10);
        return before.Width>0 && before.Height>0 && now.Width>0 && now.Height>0 &&
            Math.Abs(now.Left-before.Left)<=limit && Math.Abs(now.Top-before.Top)<=limit &&
            Math.Abs(now.Right-before.Right)<=limit && Math.Abs(now.Bottom-before.Bottom)<=limit;
    }
}

// Keep at most two executable entries, including the first action already dispatched.
// A new pair can be promoted only on a fresh observation in the same window.
internal sealed class Staged<T>
{
    readonly Queue<T> ready=new(), pending=new();
    internal int Count=>ready.Count+pending.Count;
    internal int Ready=>ready.Count;
    internal void Clear(){ready.Clear(); pending.Clear();}
    internal void Load(IEnumerable<T> rest){
        Clear();
        foreach(var item in rest.Take(5)) { if(ready.Count==0) ready.Enqueue(item); else pending.Enqueue(item); }
    }
    internal T Next(){
        if(ready.Count==0) while(ready.Count<2 && pending.TryDequeue(out var item)) ready.Enqueue(item);
        return ready.Dequeue();
    }
}

internal record Literal(string Kind,string Value,string Destination="")
{
    internal static Literal? Parse(string input){
        if(input.Length>160)return null;
        var q=Regex.Replace(input.Trim().TrimEnd('。'),@"^请?(帮我)?","").ToLowerInvariant();
        string? settings=q switch{
            "打开键盘设置" or "open keyboard settings"=>"typing",
            "打开显示器设置" or "打开显示设置" or "open display settings"=>"display",
            "打开鼠标设置" or "open mouse settings"=>"mousetouchpad",
            "打开声效设置" or "打开声音设置" or "open sound settings"=>"sound",
            "打开触控板设置" or "open touchpad settings"=>"devices-touchpad",
            _=>null};
        if(settings!=null)return new("settings","ms-settings:"+settings);
        var m=Regex.Match(q,@"^计算 *(-?[0-9]{1,15}(?:\.[0-9]{1,6})?) *([+×÷*/-]) *(-?[0-9]{1,15}(?:\.[0-9]{1,6})?)$");
        if(m.Success){
            var culture=System.Globalization.CultureInfo.InvariantCulture;
            var a=decimal.Parse(m.Groups[1].Value,culture);var b=decimal.Parse(m.Groups[3].Value,culture);
            try {
                var v=m.Groups[2].Value switch{"+"=>a+b,"-"=>a-b,"*" or "×"=>a*b,_=>a/b};
                return new("math",v.ToString("G29",culture));
            } catch(ArithmeticException){return null;}
        }
        var action=q switch {
            "复制" or "复制选中文字" or "复制选中的文字"=>"C",
            "剪切" or "剪切选中文字" or "剪切选中的文字"=>"X",
            "粘贴" or "粘贴到当前输入框"=>"V",
            "全选"=>"A", _=>null};
        if(action!=null)return new("edit",action);
        if(q is "裁剪选区" or "裁剪选中区域" or "裁剪图片选区")return new("toolbar","crop");
        if(q is "打开分享菜单" or "分享选中文字" or "分享选中内容")return new("toolbar","share");
        if(q is "向下滚动" or "向下滚动一页" or "滚轮向下" or "滚轮往下拉")return new("wheel","down");
        if(q is "向上滚动" or "向上滚动一页" or "滚轮向上")return new("wheel","up");
        m=Regex.Match(input.Trim().TrimEnd('。'),@"^请?(?:帮我)?(点击|单击|选中|单选|双击打开|双击|右键点击|右键|拖动)「([^「」\r\n]{1,64})」(?:到「([^「」\r\n]{1,64})」)?$");
        if(m.Success && (m.Groups[1].Value=="拖动")==m.Groups[3].Success)
            return new(m.Groups[1].Value,m.Groups[2].Value,m.Groups[3].Value);
        return null;
    }
}

internal record DeckRequest(Uri Url,int Count)
{
    public static DeckRequest? Parse(string s){
        if(s.Length>300)return null;
        var m=Regex.Match(s.Trim(),@"^(?:请)?(?:帮我)?(?:把)?(?:浏览|阅读|打开)\s*(?:\[(https://[a-z0-9.-]+/[a-z0-9._/-]+)\]\(\1\)|(https://[a-z0-9.-]+/[a-z0-9._/-]+))\s*[,，]?(?:并且|并|然后)?(?:整理|制作|总结|做)成\s*([3-8])\s*页(?:面)?(?:的)?\s*(?:powerpoint|pptx?|keynote)\s*(?:报告|演示文稿|演示)?(?:总结)?[。.]?$",RegexOptions.IgnoreCase);
        if(!m.Success)return null;
        var raw=m.Groups[1].Success?m.Groups[1].Value:m.Groups[2].Value;
        if(raw.Contains("..") || !Uri.TryCreate(raw,UriKind.Absolute,out var u) || u.IsLoopback ||
            u.HostNameType!=UriHostNameType.Dns || !u.Host.Contains('.') || !char.IsLetter(u.Host[^1]) ||
            Regex.IsMatch(u.Host,@"\.(local|internal|localhost|lan|home)$"))return null;
        return new(u,int.Parse(m.Groups[3].Value));
    }
    internal bool Matches(string address){
        if(!address.Contains("://"))address="https://"+address;
        return Uri.TryCreate(address,UriKind.Absolute,out var u) && u.Scheme=="https" && u.UserInfo=="" &&
            u.IsDefaultPort && u.Host==Url.Host && u.AbsolutePath.TrimEnd('/')==Url.AbsolutePath.TrimEnd('/') && u.Query=="";
    }
}
