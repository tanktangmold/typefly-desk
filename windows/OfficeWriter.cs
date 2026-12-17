using System.Diagnostics;
using System.IO.Compression;
using System.Net;
using System.Text;

namespace TypeflyGuide;

/// 成果文件：PPT（「# 」开头是新一页的标题，下面一行一个要点）和 PDF（先排成网页，再用 Edge 在后台打印成 PDF）
internal static partial class Outputs
{
    private const string NsP = "xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\" xmlns:p=\"http://schemas.openxmlformats.org/presentationml/2006/main\"";
    private const string Head = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>";
    private const string GroupProps = "<p:nvGrpSpPr><p:cNvPr id=\"1\" name=\"\"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr><a:xfrm><a:off x=\"0\" y=\"0\"/><a:ext cx=\"0\" cy=\"0\"/><a:chOff x=\"0\" y=\"0\"/><a:chExt cx=\"0\" cy=\"0\"/></a:xfrm></p:grpSpPr>";
    public const int BulletsPerSlide = 8;

    /// 一页：标题 + 要点
    public sealed record Slide(string Title, List<string> Bullets);

    /// 文字分成一页一页：「# 标题」开新的一页；「- 」「• 」开头的去掉符号；一页最多 8 条，多了接着下一页（标题加「（续）」）
    public static List<Slide> SlidesFrom(IEnumerable<string> lines, string fallbackTitle)
    {
        var slides = new List<Slide>();
        Slide? cur = null;
        foreach (var raw in lines)
        {
            var line = raw.Replace('\t', ' ').Trim();
            if (line.Length == 0) continue;
            if (line.StartsWith("# ") || line == "#")
            {
                cur = new Slide(line.TrimStart('#').Trim(), new List<string>());
                slides.Add(cur);
                continue;
            }
            if (line.StartsWith("## ")) line = line[3..].Trim();
            else if (line.StartsWith("- ") || line.StartsWith("* ") || line.StartsWith("• ") || line.StartsWith("・")) line = line.TrimStart('-', '*', '•', '・').Trim();
            if (cur == null) { cur = new Slide(fallbackTitle, new List<string>()); slides.Add(cur); }
            if (cur.Bullets.Count >= BulletsPerSlide)
            {
                var title = cur.Title.EndsWith(L.T("（续）")) ? cur.Title : cur.Title + L.T("（续）");
                cur = new Slide(title, new List<string>());
                slides.Add(cur);
            }
            cur.Bullets.Add(line);
        }
        if (slides.Count == 0) slides.Add(new Slide(fallbackTitle, new List<string>()));
        return slides;
    }

    public static void WritePptx(string path, List<string> lines)
    {
        var slides = SlidesFrom(lines, Path.GetFileNameWithoutExtension(path));
        using var fs = File.Create(path);
        using var zip = new ZipArchive(fs, ZipArchiveMode.Create);
        var types = new StringBuilder(Head + "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\">" +
            "<Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/>" +
            "<Override PartName=\"/ppt/presentation.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.presentationml.presentation.main+xml\"/>" +
            "<Override PartName=\"/ppt/slideMasters/slideMaster1.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.presentationml.slideMaster+xml\"/>" +
            "<Override PartName=\"/ppt/slideLayouts/slideLayout1.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.presentationml.slideLayout+xml\"/>" +
            "<Override PartName=\"/ppt/theme/theme1.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.theme+xml\"/>");
        for (int i = 1; i <= slides.Count; i++)
            types.Append($"<Override PartName=\"/ppt/slides/slide{i}.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.presentationml.slide+xml\"/>");
        types.Append("</Types>");
        Entry(zip, "[Content_Types].xml", types.ToString());
        Entry(zip, "_rels/.rels", Head + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"ppt/presentation.xml\"/></Relationships>");

        var pres = new StringBuilder(Head + $"<p:presentation {NsP}><p:sldMasterIdLst><p:sldMasterId id=\"2147483648\" r:id=\"rId1\"/></p:sldMasterIdLst><p:sldIdLst>");
        var presRels = new StringBuilder(Head + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">" +
            "<Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideMaster\" Target=\"slideMasters/slideMaster1.xml\"/>" +
            "<Relationship Id=\"rId2\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/theme\" Target=\"theme/theme1.xml\"/>");
        for (int i = 1; i <= slides.Count; i++)
        {
            pres.Append($"<p:sldId id=\"{255 + i}\" r:id=\"rId{i + 2}\"/>");
            presRels.Append($"<Relationship Id=\"rId{i + 2}\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide\" Target=\"slides/slide{i}.xml\"/>");
        }
        pres.Append("</p:sldIdLst><p:sldSz cx=\"12192000\" cy=\"6858000\"/><p:notesSz cx=\"6858000\" cy=\"9144000\"/></p:presentation>");
        presRels.Append("</Relationships>");
        Entry(zip, "ppt/presentation.xml", pres.ToString());
        Entry(zip, "ppt/_rels/presentation.xml.rels", presRels.ToString());

        Entry(zip, "ppt/slideMasters/slideMaster1.xml", Head + $"<p:sldMaster {NsP}><p:cSld><p:spTree>{GroupProps}</p:spTree></p:cSld>" +
            "<p:clrMap bg1=\"lt1\" tx1=\"dk1\" bg2=\"lt2\" tx2=\"dk2\" accent1=\"accent1\" accent2=\"accent2\" accent3=\"accent3\" accent4=\"accent4\" accent5=\"accent5\" accent6=\"accent6\" hlink=\"hlink\" folHlink=\"folHlink\"/>" +
            "<p:sldLayoutIdLst><p:sldLayoutId id=\"2147483649\" r:id=\"rId1\"/></p:sldLayoutIdLst></p:sldMaster>");
        Entry(zip, "ppt/slideMasters/_rels/slideMaster1.xml.rels", Head + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">" +
            "<Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideLayout\" Target=\"../slideLayouts/slideLayout1.xml\"/>" +
            "<Relationship Id=\"rId2\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/theme\" Target=\"../theme/theme1.xml\"/></Relationships>");
        Entry(zip, "ppt/slideLayouts/slideLayout1.xml", Head + $"<p:sldLayout {NsP} type=\"blank\" preserve=\"1\"><p:cSld name=\"Blank\"><p:spTree>{GroupProps}</p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sldLayout>");
        Entry(zip, "ppt/slideLayouts/_rels/slideLayout1.xml.rels", Head + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">" +
            "<Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideMaster\" Target=\"../slideMasters/slideMaster1.xml\"/></Relationships>");
        Entry(zip, "ppt/theme/theme1.xml", Theme());

        for (int i = 0; i < slides.Count; i++)
        {
            Entry(zip, $"ppt/slides/slide{i + 1}.xml", SlideXml(slides[i], i == 0));
            Entry(zip, $"ppt/slides/_rels/slide{i + 1}.xml.rels", Head + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">" +
                "<Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideLayout\" Target=\"../slideLayouts/slideLayout1.xml\"/></Relationships>");
        }
    }

    private static string SlideXml(Slide s, bool first)
    {
        var sb = new StringBuilder(Head + $"<p:sld {NsP}><p:cSld><p:spTree>{GroupProps}");
        // 标题：第一页大一点、放中间；别的页在上面
        long ty = first && s.Bullets.Count == 0 ? 2400000 : 420000;
        int tsz = first ? 4000 : 3200;
        sb.Append("<p:sp><p:nvSpPr><p:cNvPr id=\"2\" name=\"Title\"/><p:cNvSpPr txBox=\"1\"/><p:nvPr/></p:nvSpPr>")
          .Append($"<p:spPr><a:xfrm><a:off x=\"609600\" y=\"{ty}\"/><a:ext cx=\"10972800\" cy=\"1000000\"/></a:xfrm><a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom></p:spPr>")
          .Append("<p:txBody><a:bodyPr wrap=\"square\" anchor=\"b\"><a:normAutofit/></a:bodyPr><a:lstStyle/><a:p>")
          .Append($"<a:r><a:rPr lang=\"zh-CN\" sz=\"{tsz}\" b=\"1\"><a:solidFill><a:schemeClr val=\"tx2\"/></a:solidFill></a:rPr><a:t>{X(s.Title)}</a:t></a:r></a:p></p:txBody></p:sp>");
        if (s.Bullets.Count > 0)
        {
            sb.Append("<p:sp><p:nvSpPr><p:cNvPr id=\"3\" name=\"Content\"/><p:cNvSpPr txBox=\"1\"/><p:nvPr/></p:nvSpPr>")
              .Append($"<p:spPr><a:xfrm><a:off x=\"609600\" y=\"{ty + 1150000}\"/><a:ext cx=\"10972800\" cy=\"4900000\"/></a:xfrm><a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom></p:spPr>")
              .Append("<p:txBody><a:bodyPr wrap=\"square\" anchor=\"t\"><a:normAutofit/></a:bodyPr><a:lstStyle/>");
            int sz = s.Bullets.Sum(b => b.Length) > 360 ? 1600 : 2000;
            foreach (var b in s.Bullets)
                sb.Append("<a:p><a:pPr marL=\"342900\" indent=\"-342900\"><a:spcBef><a:spcPts val=\"600\"/></a:spcBef><a:buClr><a:schemeClr val=\"accent1\"/></a:buClr><a:buFont typeface=\"Arial\"/><a:buChar char=\"•\"/></a:pPr>")
                  .Append($"<a:r><a:rPr lang=\"zh-CN\" sz=\"{sz}\"><a:solidFill><a:schemeClr val=\"tx1\"/></a:solidFill></a:rPr><a:t>{X(b)}</a:t></a:r></a:p>");
            sb.Append("</p:txBody></p:sp>");
        }
        sb.Append("</p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sld>");
        return sb.ToString();
    }

    private static string Theme()
    {
        static string Accent(string name, string rgb) => $"<a:{name}><a:srgbClr val=\"{rgb}\"/></a:{name}>";
        string three(string x) => x + x + x;
        return Head + "<a:theme xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" name=\"Typefly\"><a:themeElements>" +
            "<a:clrScheme name=\"Typefly\"><a:dk1><a:sysClr val=\"windowText\" lastClr=\"000000\"/></a:dk1><a:lt1><a:sysClr val=\"window\" lastClr=\"FFFFFF\"/></a:lt1>" +
            Accent("dk2", "1F2937") + Accent("lt2", "F3F4F6") + Accent("accent1", "2563EB") + Accent("accent2", "0EA5E9") + Accent("accent3", "10B981") +
            Accent("accent4", "F59E0B") + Accent("accent5", "EF4444") + Accent("accent6", "8B5CF6") + Accent("hlink", "2563EB") + Accent("folHlink", "7C3AED") + "</a:clrScheme>" +
            "<a:fontScheme name=\"Typefly\"><a:majorFont><a:latin typeface=\"Segoe UI\"/><a:ea typeface=\"\"/><a:cs typeface=\"\"/></a:majorFont>" +
            "<a:minorFont><a:latin typeface=\"Segoe UI\"/><a:ea typeface=\"\"/><a:cs typeface=\"\"/></a:minorFont></a:fontScheme>" +
            "<a:fmtScheme name=\"Typefly\"><a:fillStyleLst>" + three("<a:solidFill><a:schemeClr val=\"phClr\"/></a:solidFill>") + "</a:fillStyleLst>" +
            "<a:lnStyleLst>" + three("<a:ln w=\"6350\"><a:solidFill><a:schemeClr val=\"phClr\"/></a:solidFill></a:ln>") + "</a:lnStyleLst>" +
            "<a:effectStyleLst>" + three("<a:effectStyle><a:effectLst/></a:effectStyle>") + "</a:effectStyleLst>" +
            "<a:bgFillStyleLst>" + three("<a:solidFill><a:schemeClr val=\"phClr\"/></a:solidFill>") + "</a:bgFillStyleLst></a:fmtScheme>" +
            "</a:themeElements></a:theme>";
    }

    // MARK: 网页和 PDF

    /// 不是网页的文字排成一页简洁的网页：「# 」大标题、「## 」小标题、「- 」列表、带 Tab 的连续几行是表格（第一行是表头）
    public static string TextToHtml(List<string> lines, string title)
    {
        var sb = new StringBuilder("<!doctype html><html><head><meta charset=\"utf-8\"><title>" + WebUtility.HtmlEncode(title) + "</title><style>" +
            "body{font-family:'Segoe UI','Microsoft YaHei UI','Yu Gothic UI',sans-serif;color:#1f2937;max-width:860px;margin:32px auto;padding:0 24px;line-height:1.6;font-size:15px}" +
            "h1{font-size:26px;margin:0 0 16px}h2{font-size:20px;margin:28px 0 10px;border-bottom:1px solid #e5e7eb;padding-bottom:4px}h3{font-size:16px;margin:20px 0 8px}" +
            "table{border-collapse:collapse;width:100%;margin:12px 0;font-size:14px}th,td{border:1px solid #d1d5db;padding:6px 8px;text-align:left;vertical-align:top}" +
            "th{background:#f3f4f6}ul{padding-left:22px}p{margin:8px 0}@media print{body{margin:0}}</style></head><body>");
        bool h1Done = false;
        int i = 0;
        while (i < lines.Count)
        {
            var line = lines[i].TrimEnd();
            if (line.Contains('\t'))
            {
                sb.Append("<table>");
                bool headRow = true;
                while (i < lines.Count && lines[i].Contains('\t'))
                {
                    var tag = headRow ? "th" : "td";
                    sb.Append("<tr>").Append(string.Concat(lines[i].TrimEnd().Split('\t').Select(c => $"<{tag}>{WebUtility.HtmlEncode(c.Trim())}</{tag}>"))).Append("</tr>");
                    headRow = false;
                    i++;
                }
                sb.Append("</table>");
                continue;
            }
            var t = line.Trim();
            if (t.StartsWith("- ") || t.StartsWith("* ") || t.StartsWith("• "))
            {
                sb.Append("<ul>");
                while (i < lines.Count && lines[i].Trim() is var u && (u.StartsWith("- ") || u.StartsWith("* ") || u.StartsWith("• ")))
                {
                    sb.Append("<li>").Append(WebUtility.HtmlEncode(u[2..].Trim())).Append("</li>");
                    i++;
                }
                sb.Append("</ul>");
                continue;
            }
            if (t.StartsWith("### ")) sb.Append("<h3>").Append(WebUtility.HtmlEncode(t[4..])).Append("</h3>");
            else if (t.StartsWith("## ")) sb.Append("<h2>").Append(WebUtility.HtmlEncode(t[3..])).Append("</h2>");
            else if (t.StartsWith("# ")) { sb.Append(h1Done ? "<h2>" : "<h1>").Append(WebUtility.HtmlEncode(t[2..])).Append(h1Done ? "</h2>" : "</h1>"); h1Done = true; }
            else if (t.Length > 0) sb.Append("<p>").Append(WebUtility.HtmlEncode(t)).Append("</p>");
            i++;
        }
        sb.Append("</body></html>");
        return sb.ToString();
    }

    /// Edge（没有就用 Chrome）在后台把网页打印成 PDF：不开窗口、用自己的临时资料夹，不碰你的浏览器
    public static void WritePdf(string path, string html)
    {
        var browser = PdfBrowser() ?? throw new InvalidOperationException("no Edge or Chrome");
        var tmp = Path.Combine(Path.GetTempPath(), "TypeflyPdf", Guid.NewGuid().ToString("N")[..8]);
        Directory.CreateDirectory(tmp);
        try
        {
            var page = Path.Combine(tmp, "page.html");
            File.WriteAllText(page, html, new UTF8Encoding(false));
            var psi = new ProcessStartInfo(browser) { UseShellExecute = false, CreateNoWindow = true };
            foreach (var a in new[] { "--headless=new", "--disable-gpu", "--no-first-run", "--no-default-browser-check", "--disable-extensions",
                                      "--user-data-dir=" + Path.Combine(tmp, "profile"), "--no-pdf-header-footer", "--print-to-pdf=" + path, new Uri(page).AbsoluteUri })
                psi.ArgumentList.Add(a);
            using var p = Process.Start(psi) ?? throw new InvalidOperationException("browser did not start");
            if (!p.WaitForExit(45000)) { try { p.Kill(true); } catch { } }
            if (!File.Exists(path) || new FileInfo(path).Length < 100) throw new IOException("pdf not written");
        }
        finally
        {
            try { Directory.Delete(tmp, true); } catch { }
        }
    }

    public static string? PdfBrowser()
    {
        var pf86 = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFilesX86);
        var pf = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
        var local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        foreach (var c in new[]
                 {
                     Path.Combine(pf86, @"Microsoft\Edge\Application\msedge.exe"), Path.Combine(pf, @"Microsoft\Edge\Application\msedge.exe"),
                     Path.Combine(pf, @"Google\Chrome\Application\chrome.exe"), Path.Combine(pf86, @"Google\Chrome\Application\chrome.exe"),
                     Path.Combine(local, @"Google\Chrome\Application\chrome.exe"),
                 })
            if (File.Exists(c)) return c;
        return null;
    }
}
