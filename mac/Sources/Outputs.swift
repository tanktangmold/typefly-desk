import AppKit

// MARK: - 成果：这一次做出来的文件（规格 §3，和 Windows 版一样）
// 「帮我做」开始时记下「下载」里原来有什么；做完把新下载好的文件（还在下的 .crdownload / .download / .part 这类不算）
// 抄进这一次的成果文件夹，用技能的 file_name 起名（原来的留在「下载」里）。
// AI 写文件的一步（save_file）也只写进这个文件夹：xlsx / docx / pptx / pdf / csv / md / txt / html（别的写成 .txt），从不覆盖：同名的加「 (2)」。
// pptx、pdf 在 OfficeWriter.swift（0.9.14 起，和 Windows 0.7 一样）。改你放进来的文件也一样：改过的版本写成「原名（修改）.xlsx」放进这里，原文件不动。
// html 是 AI 照着别人的网页写的：去掉脚本这类东西再写（OfficeFiles.safeHTML，和 Windows 0.6.6 的 SafeHtml 一样，开头先放内容安全策略）。
// 有做法：做法文件夹 › 成果 › <时间 参数>；没有：文稿 › Typefly 成果 › <时间> <目标的头 16 个字>（和 Windows 一样）

final class GuideOutputs {
    let folder: URL
    /// 文件名（参数已经填好）；空的用下载的原名
    let namePattern: String
    let started: Date
    /// 「下载」里原来就有的：名字 → 改动时间
    private var before: [String: Date] = [:]
    private(set) var watching = false
    /// 这一次放进成果文件夹的文件
    private(set) var files: [URL] = []
    // 专门的 Keynote 按钮只接受这次由 save_file 成功新建的演示文稿。下载来的 PPTX、换掉的文件或符号链接都不是它。
    private struct PresentationIdentity: Equatable {
        let device: UInt64
        let inode: UInt64

        init?(_ url: URL) {
            guard url.isFileURL, url.pathExtension.lowercased() == "pptx",
                  let a = try? FileManager.default.attributesOfItem(atPath: url.path),
                  a[.type] as? FileAttributeType == .typeRegular,
                  let device = a[.systemNumber] as? NSNumber, let inode = a[.systemFileNumber] as? NSNumber else { return nil }
            self.device = device.uint64Value
            self.inode = inode.uint64Value
        }
    }
    private var generatedPresentations: [URL: PresentationIdentity] = [:]

    func canOpenInKeynote(_ url: URL) -> Bool {
        guard let saved = generatedPresentations[url.standardizedFileURL], let current = PresentationIdentity(url) else { return false }
        return current == saved
    }

    static let types = ["xlsx", "docx", "pptx", "pdf", "csv", "md", "txt", "html"]
    static let partial: Set<String> = ["crdownload", "download", "part", "partial", "tmp", "opdownload"]

    init(folder: URL, namePattern: String, started: Date = Date()) {
        self.folder = folder
        self.namePattern = namePattern
        self.started = started
    }

    /// 没有做法时的成果文件夹：文稿 › Typefly 成果 › 2026-12-12 1750 下载乐天的账单
    static func plainFolder(goal: String, at: Date) -> URL {
        GuideFolders.outputs.appendingPathComponent(GuideFolders.stamp(at) + " " + GuideFolders.safeName(String(goal.prefix(16))))
    }

    // MARK: 下载

    /// 记下「下载」里现在有什么（开始做的时候）
    func watchDownloads() {
        watching = true
        before = Self.listing(GuideFolders.downloads)
        guideLog.notice("outputs: watching Downloads (\(self.before.count) files there)")
    }

    private static func listing(_ dir: URL) -> [String: Date] {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        var out: [String: Date] = [:]
        for u in urls { out[u.lastPathComponent] = (try? u.resourceValues(forKeys: Set(keys)))?.contentModificationDate ?? .distantPast }
        return out
    }

    /// 开始以后新出现的（或者改过的）；partial：还在下载的
    private func fresh() -> (done: [URL], partial: [URL]) {
        let now = Self.listing(GuideFolders.downloads)
        var done: [URL] = [], partial: [URL] = []
        for (name, date) in now {
            if let old = before[name], date <= old { continue }
            let u = GuideFolders.downloads.appendingPathComponent(name)
            if Self.partial.contains(u.pathExtension.lowercased()) { partial.append(u); continue }
            // Office 的临时文件（~$）、空文件不算（和 Windows 一样）
            if name.hasPrefix("~$") { continue }
            var dir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: u.path, isDirectory: &dir), !dir.boolValue,
                  (((try? FileManager.default.attributesOfItem(atPath: u.path))?[.size] as? NSNumber)?.intValue ?? 0) > 0 else { continue }
            done.append(u)
        }
        return (done.sorted { $0.lastPathComponent < $1.lastPathComponent }, partial)
    }

    /// 做完了：新下载好的文件抄进成果文件夹（还在下载的等一会儿，最多 wait 秒）
    func collectDownloads(wait: Double = 15) async -> [URL] {
        guard watching else { return [] }
        let t0 = Date()
        var got = fresh()
        while !got.partial.isEmpty && Date().timeIntervalSince(t0) < wait {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            got = fresh()
        }
        guard !got.done.isEmpty else { return [] }
        var copied: [URL] = []
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for (i, src) in got.done.enumerated() {
                // 和 Windows 一样：用技能起名（好几个加 _1 _2），没有就用原来的名字；同名的加「 (2)」
                let ext = src.pathExtension
                let stem = namePattern.isEmpty ? src.deletingPathExtension().lastPathComponent
                                               : GuideFolders.safeName(namePattern) + (got.done.count > 1 ? "_\(i + 1)" : "")
                let dest = GuideFolders.freePath(folder, ext.isEmpty ? stem : stem + "." + ext)
                try FileManager.default.copyItem(at: src, to: dest)
                copied.append(dest)
            }
        } catch {
            guideLog.error("outputs: could not copy a download (\((error as NSError).code))")
        }
        files += copied
        guideLog.notice("outputs: copied \(copied.count) downloaded files\(got.partial.isEmpty ? "" : ", \(got.partial.count) still downloading", privacy: .public)")
        return copied
    }

    // MARK: 写文件（save_file）

    /// 只写进成果文件夹，只要名字（不要路径），从不覆盖：同名的加「 (2)」。和 Windows 一样：
    /// 不是 xlsx、docx、pptx、pdf、csv、md、txt、html 的写成 .txt（「run.sh」→「run.sh.txt」）；md 一行一行，txt 加 BOM（记事本认得出 UTF-8）；
    /// html 原样写（不按行收拾），先去掉脚本这类东西；不是网页的字先排成网页。pdf 同样排成网页再分页打成 PDF（要在主线程）
    @discardableResult
    /// into：你点名的文件夹（向导已经查过是你给的）；nil 写进成果文件夹
    func save(name raw: String, content: String, into: URL? = nil) throws -> URL {
        let folder = into ?? self.folder
        var name = (raw.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).lastPathComponent
        var ext = (name as NSString).pathExtension.lowercased()
        if !Self.types.contains(ext) {
            ext = "txt"
            name = (name.isEmpty ? String(localized: "成果") : name) + ".txt"
        }
        name = GuideFolders.safeName((name as NSString).deletingPathExtension) + "." + ext
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = GuideFolders.freePath(folder, name)
        let rows = OfficeFiles.lines(content)
        let data: Data
        switch ext {
        case "xlsx": data = OfficeFiles.xlsx(OfficeFiles.rows(content))
        case "docx": data = OfficeFiles.docx(rows)
        case "csv": data = OfficeFiles.csv(OfficeFiles.rows(content))
        case "txt": data = Data([0xEF, 0xBB, 0xBF]) + Data((rows.joined(separator: "\n") + "\n").utf8)
        case "html", "pdf":
            let page = OfficeFiles.looksHTML(content) ? content : OfficeFiles.textToHTML(rows, title: (url.lastPathComponent as NSString).deletingPathExtension)
            data = ext == "pdf" ? try OfficeFiles.pdf(html: page) : Data(OfficeFiles.safeHTML(page).utf8)
        case "pptx": data = OfficeFiles.pptx(rows, title: (url.lastPathComponent as NSString).deletingPathExtension)
        default: data = Data((rows.joined(separator: "\n") + "\n").utf8)
        }
        try data.write(to: url, options: .withoutOverwriting)
        files.append(url)
        if let id = PresentationIdentity(url) { generatedPresentations[url.standardizedFileURL] = id }
        guideLog.notice("outputs: wrote a .\(ext, privacy: .public) file (\(data.count) bytes)")
        return url
    }

    /// 结果卡片上的那几行
    func listText() -> String? {
        guard !files.isEmpty else { return nil }
        // 写进你点名的文件夹的：名字后面写在哪个文件夹
        return String(localized: "成果（\(files.count) 个文件，在「\(folder.lastPathComponent)」文件夹里）：") + "\n"
            + files.map { u in
                let dir = u.deletingLastPathComponent()
                return "• " + u.lastPathComponent + (dir.standardizedFileURL.path == folder.standardizedFileURL.path ? "" : String(localized: "（在「\(dir.lastPathComponent)」）"))
            }.joined(separator: "\n")
    }
}

// MARK: - 最简单的 xlsx、docx、csv（不用别的库：zip 里放几段 XML）

enum OfficeFiles {
    /// AI 写的网页（和 Windows 0.6.6 的 SafeHtml 一样）：内容来自别人的网页，只当文字和样式用。去掉脚本、内嵌框、插件、表单、<base>、
    /// 自动跳转（meta http-equiv）、事件属性（onclick=…）、javascript: / vbscript: / data:text/html 链接，再加一条内容安全策略：
    /// 打开时什么都不加载、不运行（样式只认写在页面里的，图片只认 https 和 data:）。
    /// 和 Windows 不一样的一处：编码和内容安全策略放在整页最前面（<head> 之前就有东西的页面，Windows 插在 <head> 里的那条会被浏览器挪进
    /// <body>，在 body 里的内容安全策略不算数，前面那段 <svg/onload=…> 就能运行）；原来的 <html>、<head> 浏览器照样合进来，样式照旧
    static func safeHTML(_ html: String) -> String {
        func replace(_ s: String, _ pattern: String, _ template: String) -> String {
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return s }
            return re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: template)
        }
        var h = html
        for tag in ["script", "iframe", "object", "embed", "frame", "frameset", "applet", "form", "base", "noscript"] {
            h = replace(h, "<\(tag)\\b.*?</\(tag)\\s*>", "")
            h = replace(h, "<\(tag)\\b[^>]*>", "")
        }
        h = replace(h, "<meta\\b[^>]*http-equiv[^>]*>", "")
        h = replace(h, "\\son\\w+\\s*=\\s*(\"[^\"]*\"|'[^']*'|[^\\s>]+)", "")
        h = replace(h, "(href|src|action|formaction|xlink:href)\\s*=\\s*([\"']?)\\s*(javascript|vbscript|data:text/html)[^\"'>\\s]*\\2", "$1=\"#\"")
        // 最前面的 <!doctype …> 去掉（重新放在最前面），后面原样跟着
        h = replace(h, "^\\s*<!doctype[^>]*>", "")
        let charset = "<meta charset=\"utf-8\">"
        let csp = "<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; style-src 'unsafe-inline'; img-src https: data:; font-src data:\">"
        return "<!doctype html><html><head>" + charset + csp + "</head>" + h
    }

    /// 一行一行；最后的空行不要
    static func lines(_ text: String) -> [String] {
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
        return lines
    }

    /// 一行一行，格子用 Tab 隔开
    static func rows(_ text: String) -> [[String]] { lines(text).map { $0.components(separatedBy: "\t") } }

    static func esc(_ s: String) -> String {
        var out = ""
        for u in s.unicodeScalars {
            switch u {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            default:
                // XML 里不能有的控制字符不要（Tab、换行留着）
                if u.value < 0x20 && u != "\t" && u != "\n" { continue }
                out.unicodeScalars.append(u)
            }
        }
        return out
    }

    /// 0 → A，25 → Z，26 → AA
    static func column(_ i: Int) -> String {
        var n = i + 1, s = ""
        while n > 0 {
            let r = (n - 1) % 26
            s = String(UnicodeScalar(65 + r)!) + s
            n = (n - 1) / 26
        }
        return s
    }

    /// 纯数字（不以 0 开头的编号）存成数字，别的都是文字（007、带逗号的、像公式的「=…」都是字）：和 Windows 的 WriteXlsx 一样，15 个字以内
    private static let number = try! NSRegularExpression(pattern: #"^-?(0|[1-9]\d*)(\.\d+)?$"#)
    static func isNumber(_ s: String) -> Bool {
        s.utf16.count < 16 && number.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    private static let head = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"

    static func xlsx(_ rows: [[String]]) -> Data {
        var sheet = head + "<worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><sheetData>"
        for (r, row) in rows.enumerated() {
            sheet += "<row r=\"\(r + 1)\">"
            for (c, raw) in row.enumerated() {
                let cell = raw.trimmingCharacters(in: .whitespaces)
                guard !cell.isEmpty else { continue }
                let ref = column(c) + "\(r + 1)"
                if isNumber(cell) {
                    sheet += "<c r=\"\(ref)\"><v>\(cell)</v></c>"
                } else {
                    sheet += "<c r=\"\(ref)\" t=\"inlineStr\"><is><t xml:space=\"preserve\">\(esc(cell))</t></is></c>"
                }
            }
            sheet += "</row>"
        }
        sheet += "</sheetData></worksheet>"
        let types = head + """
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">\
        <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>\
        <Default Extension="xml" ContentType="application/xml"/>\
        <Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>\
        <Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>\
        </Types>
        """
        let rels = head + """
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\
        <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>\
        </Relationships>
        """
        let book = head + """
        <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" \
        xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">\
        <sheets><sheet name="Sheet1" sheetId="1" r:id="rId1"/></sheets></workbook>
        """
        let bookRels = head + """
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\
        <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>\
        </Relationships>
        """
        return MiniZip.archive([("[Content_Types].xml", Data(types.utf8)), ("_rels/.rels", Data(rels.utf8)),
                                ("xl/workbook.xml", Data(book.utf8)), ("xl/_rels/workbook.xml.rels", Data(bookRels.utf8)),
                                ("xl/worksheets/sheet1.xml", Data(sheet.utf8))])
    }

    /// 一段一行；「# 」「## 」开头的是标题（加粗、大一点），「- 」开头的是一条（•）
    static func docx(_ paragraphs: [String]) -> Data {
        var body = ""
        for p in paragraphs {
            var text = p, props = ""
            if p.hasPrefix("## ") { text = String(p.dropFirst(3)); props = "<w:rPr><w:b/><w:sz w:val=\"26\"/></w:rPr>" }
            else if p.hasPrefix("# ") { text = String(p.dropFirst(2)); props = "<w:rPr><w:b/><w:sz w:val=\"32\"/></w:rPr>" }
            else if p.hasPrefix("- ") || p.hasPrefix("* ") { text = "• " + p.dropFirst(2) }
            body += text.isEmpty ? "<w:p/>" : "<w:p><w:r>\(props)<w:t xml:space=\"preserve\">\(esc(text))</w:t></w:r></w:p>"
        }
        let doc = head + "<w:document xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\"><w:body>\(body)</w:body></w:document>"
        let types = head + """
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">\
        <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>\
        <Default Extension="xml" ContentType="application/xml"/>\
        <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>\
        </Types>
        """
        let rels = head + """
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\
        <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>\
        </Relationships>
        """
        return MiniZip.archive([("[Content_Types].xml", Data(types.utf8)), ("_rels/.rels", Data(rels.utf8)), ("word/document.xml", Data(doc.utf8))])
    }

    /// Excel 打开不乱码：UTF-8 加 BOM；有逗号、引号、换行的格子加引号
    static func csv(_ rows: [[String]]) -> Data {
        let text = rows.map { row in
            row.map { cell -> String in
                cell.contains(",") || cell.contains("\"") || cell.contains("\n")
                    ? "\"" + cell.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : cell
            }.joined(separator: ",")
        }.joined(separator: "\r\n") + "\r\n"
        return Data([0xEF, 0xBB, 0xBF]) + Data(text.utf8)
    }
}

/// 不压缩的 zip（xlsx、docx 就是 zip）：每个文件一个头、一份目录
enum MiniZip {
    private static let table: [UInt32] = (0..<256).map { i in
        var c = UInt32(i)
        for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func crc32(_ d: Data) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for b in d { c = table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFF_FFFF
    }

    static func archive(_ files: [(String, Data)], date: Date = Date()) -> Data {
        func le16(_ v: Int) -> Data { Data([UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)]) }
        func le32(_ v: UInt32) -> Data { Data([UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)]) }
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let dosTime = ((c.hour ?? 0) << 11) | ((c.minute ?? 0) << 5) | ((c.second ?? 0) / 2)
        let dosDate = ((max(1980, c.year ?? 1980) - 1980) << 9) | ((c.month ?? 1) << 5) | (c.day ?? 1)
        var out = Data(), central = Data()
        for (name, data) in files {
            let n = Data(name.utf8)
            let crc = crc32(data), size = UInt32(data.count), offset = UInt32(out.count)
            // 本地文件头：版本 2.0、名字是 UTF-8、不压缩
            out += le32(0x0403_4B50) + le16(20) + le16(0x0800) + le16(0) + le16(dosTime) + le16(dosDate)
            out += le32(crc) + le32(size) + le32(size) + le16(n.count) + le16(0) + n + data
            central += le32(0x0201_4B50) + le16(20) + le16(20) + le16(0x0800) + le16(0) + le16(dosTime) + le16(dosDate)
            central += le32(crc) + le32(size) + le32(size) + le16(n.count) + le16(0) + le16(0) + le16(0) + le16(0)
            central += le32(0) + le32(offset) + n
        }
        let start = UInt32(out.count)
        out += central
        out += le32(0x0605_4B50) + le16(0) + le16(0) + le16(files.count) + le16(files.count) + le32(UInt32(central.count)) + le32(start) + le16(0)
        return out
    }
}
