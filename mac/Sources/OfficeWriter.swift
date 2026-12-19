import AppKit

// MARK: - 成果文件：PPT 和 PDF（和 Windows 0.7 的 OfficeWriter 一样）
// PPT：「# 」开头是新一页的标题，下面一行一个要点（一页最多 8 条，多了接着下一页，标题加「（续）」）。
// PDF：先排成网页（不是网页的字按「# 」标题、「- 」列表、带 Tab 的几行是表格排好），再用系统的排版分页（A4，不会把一行字切成两半）打成 PDF。
// 排 PDF 时不联网：网上的图片、样式表、字体都去掉

extension OfficeFiles {
    static let bulletsPerSlide = 8

    /// 一页：标题 + 要点
    struct Slide: Equatable {
        var title: String
        var bullets: [String]
    }

    /// 文字分成一页一页：「# 标题」开新的一页；「- 」「• 」开头的去掉符号；一页最多 8 条，多了接着下一页（标题加「（续）」）
    static func slides(from lines: [String], fallbackTitle: String) -> [Slide] {
        var slides: [Slide] = []
        let more = String(localized: "（续）")
        for raw in lines {
            var line = raw.replacingOccurrences(of: "\t", with: " ").trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix("# ") || line == "#" {
                slides.append(Slide(title: line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces), bullets: []))
                continue
            }
            if line.hasPrefix("## ") { line = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces) }
            else if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ") || line.hasPrefix("・") {
                line = line.drop { "-*•・".contains($0) }.trimmingCharacters(in: .whitespaces)
            }
            if slides.isEmpty { slides.append(Slide(title: fallbackTitle, bullets: [])) }
            if slides[slides.count - 1].bullets.count >= bulletsPerSlide {
                let t = slides[slides.count - 1].title
                slides.append(Slide(title: t.hasSuffix(more) ? t : t + more, bullets: []))
            }
            slides[slides.count - 1].bullets.append(line)
        }
        if slides.isEmpty { slides.append(Slide(title: fallbackTitle, bullets: [])) }
        return slides
    }

    private static let nsP = "xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\" xmlns:p=\"http://schemas.openxmlformats.org/presentationml/2006/main\""
    private static let xmlHead = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>"
    private static let groupProps = "<p:nvGrpSpPr><p:cNvPr id=\"1\" name=\"\"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr><a:xfrm><a:off x=\"0\" y=\"0\"/><a:ext cx=\"0\" cy=\"0\"/><a:chOff x=\"0\" y=\"0\"/><a:chExt cx=\"0\" cy=\"0\"/></a:xfrm></p:grpSpPr>"
    private static let relsNS = "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
    private static let relType = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/"

    /// 16:9 的 PPT：封面、两条短要点并排、其余保留单栏。文字是可编辑的 DrawingML，而不是截屏。
    static func pptx(_ lines: [String], title: String) -> Data {
        let slides = slides(from: lines, fallbackTitle: title)
        var types = xmlHead + "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\">"
            + "<Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/>"
            + "<Override PartName=\"/ppt/presentation.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.presentationml.presentation.main+xml\"/>"
            + "<Override PartName=\"/ppt/slideMasters/slideMaster1.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.presentationml.slideMaster+xml\"/>"
            + "<Override PartName=\"/ppt/slideLayouts/slideLayout1.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.presentationml.slideLayout+xml\"/>"
            + "<Override PartName=\"/ppt/theme/theme1.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.theme+xml\"/>"
        for i in 1...slides.count {
            types += "<Override PartName=\"/ppt/slides/slide\(i).xml\" ContentType=\"application/vnd.openxmlformats-officedocument.presentationml.slide+xml\"/>"
        }
        types += "</Types>"
        var files: [(String, Data)] = [("[Content_Types].xml", Data(types.utf8))]
        func add(_ name: String, _ xml: String) { files.append((name, Data(xml.utf8))) }
        add("_rels/.rels", xmlHead + relsNS + "<Relationship Id=\"rId1\" Type=\"\(relType)officeDocument\" Target=\"ppt/presentation.xml\"/></Relationships>")
        var pres = xmlHead + "<p:presentation \(nsP)><p:sldMasterIdLst><p:sldMasterId id=\"2147483648\" r:id=\"rId1\"/></p:sldMasterIdLst><p:sldIdLst>"
        var presRels = xmlHead + relsNS + "<Relationship Id=\"rId1\" Type=\"\(relType)slideMaster\" Target=\"slideMasters/slideMaster1.xml\"/>"
            + "<Relationship Id=\"rId2\" Type=\"\(relType)theme\" Target=\"theme/theme1.xml\"/>"
        for i in 1...slides.count {
            pres += "<p:sldId id=\"\(255 + i)\" r:id=\"rId\(i + 2)\"/>"
            presRels += "<Relationship Id=\"rId\(i + 2)\" Type=\"\(relType)slide\" Target=\"slides/slide\(i).xml\"/>"
        }
        pres += "</p:sldIdLst><p:sldSz cx=\"12192000\" cy=\"6858000\"/><p:notesSz cx=\"6858000\" cy=\"9144000\"/></p:presentation>"
        presRels += "</Relationships>"
        add("ppt/presentation.xml", pres)
        add("ppt/_rels/presentation.xml.rels", presRels)
        // 白底写明（不写的话有的查看器画成灰的）
        add("ppt/slideMasters/slideMaster1.xml", xmlHead + "<p:sldMaster \(nsP)><p:cSld><p:bg><p:bgPr><a:solidFill><a:srgbClr val=\"FFFFFF\"/></a:solidFill>"
            + "<a:effectLst/></p:bgPr></p:bg><p:spTree>\(groupProps)</p:spTree></p:cSld>"
            + "<p:clrMap bg1=\"lt1\" tx1=\"dk1\" bg2=\"lt2\" tx2=\"dk2\" accent1=\"accent1\" accent2=\"accent2\" accent3=\"accent3\" accent4=\"accent4\" accent5=\"accent5\" accent6=\"accent6\" hlink=\"hlink\" folHlink=\"folHlink\"/>"
            + "<p:sldLayoutIdLst><p:sldLayoutId id=\"2147483649\" r:id=\"rId1\"/></p:sldLayoutIdLst></p:sldMaster>")
        add("ppt/slideMasters/_rels/slideMaster1.xml.rels", xmlHead + relsNS
            + "<Relationship Id=\"rId1\" Type=\"\(relType)slideLayout\" Target=\"../slideLayouts/slideLayout1.xml\"/>"
            + "<Relationship Id=\"rId2\" Type=\"\(relType)theme\" Target=\"../theme/theme1.xml\"/></Relationships>")
        add("ppt/slideLayouts/slideLayout1.xml", xmlHead + "<p:sldLayout \(nsP) type=\"blank\" preserve=\"1\"><p:cSld name=\"Blank\"><p:spTree>\(groupProps)</p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sldLayout>")
        add("ppt/slideLayouts/_rels/slideLayout1.xml.rels", xmlHead + relsNS
            + "<Relationship Id=\"rId1\" Type=\"\(relType)slideMaster\" Target=\"../slideMasters/slideMaster1.xml\"/></Relationships>")
        add("ppt/theme/theme1.xml", theme())
        for (i, s) in slides.enumerated() {
            add("ppt/slides/slide\(i + 1).xml", slideXML(s, first: i == 0))
            add("ppt/slides/_rels/slide\(i + 1).xml.rels", xmlHead + relsNS
                + "<Relationship Id=\"rId1\" Type=\"\(relType)slideLayout\" Target=\"../slideLayouts/slideLayout1.xml\"/></Relationships>")
        }
        return MiniZip.archive(files)
    }

    /// 这段字是哪种语言（PPT 按它挑东亚字体：有假名是日文，有谚文是韩文，有汉字是中文）
    static func lang(_ s: String) -> String {
        var han = false
        for u in s.unicodeScalars {
            switch u.value {
            case 0x3040...0x30FF: return "ja-JP"
            case 0xAC00...0xD7AF, 0x1100...0x11FF: return "ko-KR"
            case 0x4E00...0x9FFF, 0x3400...0x4DBF: han = true
            default: break
            }
        }
        return han ? "zh-CN" : "en-US"
    }

    private static func slideXML(_ s: Slide, first: Bool) -> String {
        let all = s.title + s.bullets.joined()
        let lang = lang(all)
        let cover = first && s.bullets.isEmpty
        let pair = s.bullets.count == 2 && s.bullets.allSatisfy { $0.count <= 80 }
        var x = xmlHead + "<p:sld \(nsP)><p:cSld>"
        if cover {
            x += "<p:bg><p:bgPr><a:solidFill><a:srgbClr val=\"182B40\"/></a:solidFill><a:effectLst/></p:bgPr></p:bg>"
        }
        x += "<p:spTree>\(groupProps)"
        let ty = cover ? 2_100_000 : 420_000
        let th = cover ? 2_500_000 : 1_000_000
        let anchor = cover ? "ctr" : "b"
        let tsz = cover ? 4400 : (first ? 4000 : 3200)
        let titleColor = cover ? "<a:srgbClr val=\"FFFFFF\"/>" : "<a:schemeClr val=\"tx2\"/>"
        x += "<p:sp><p:nvSpPr><p:cNvPr id=\"2\" name=\"Title\"/><p:cNvSpPr txBox=\"1\"/><p:nvPr/></p:nvSpPr>"
            + "<p:spPr><a:xfrm><a:off x=\"609600\" y=\"\(ty)\"/><a:ext cx=\"10972800\" cy=\"\(th)\"/></a:xfrm><a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom></p:spPr>"
            + "<p:txBody><a:bodyPr wrap=\"square\" anchor=\"\(anchor)\"><a:normAutofit/></a:bodyPr><a:lstStyle/><a:p>"
            + "<a:r><a:rPr lang=\"\(lang)\" sz=\"\(tsz)\" b=\"1\"><a:solidFill>\(titleColor)</a:solidFill></a:rPr><a:t>\(esc(s.title))</a:t></a:r></a:p></p:txBody></p:sp>"
        if cover {
            x += "<p:sp><p:nvSpPr><p:cNvPr id=\"3\" name=\"Cover accent\"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr>"
                + "<p:spPr><a:xfrm><a:off x=\"700000\" y=\"1930000\"/><a:ext cx=\"850000\" cy=\"72000\"/></a:xfrm><a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom>"
                + "<a:solidFill><a:srgbClr val=\"84DBC7\"/></a:solidFill><a:ln><a:noFill/></a:ln></p:spPr></p:sp>"
        } else if pair {
            // 独立形状：在 Keynote / PowerPoint 中可分别选中、移动和改字；不重新编排用户的两点。
            for (i, text) in s.bullets.enumerated() {
                let left = 609_600 + i * 5_638_800
                let fill = i == 0 ? "E5F3EE" : "EBEFF7"
                x += "<p:sp><p:nvSpPr><p:cNvPr id=\"\(i + 3)\" name=\"Point \(i + 1)\"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr>"
                    + "<p:spPr><a:xfrm><a:off x=\"\(left)\" y=\"1900000\"/><a:ext cx=\"5334000\" cy=\"3750000\"/></a:xfrm><a:prstGeom prst=\"roundRect\"><a:avLst/></a:prstGeom>"
                    + "<a:solidFill><a:srgbClr val=\"\(fill)\"/></a:solidFill><a:ln><a:noFill/></a:ln></p:spPr>"
                    + "<p:txBody><a:bodyPr wrap=\"square\" anchor=\"ctr\" lIns=\"300000\" rIns=\"300000\"><a:normAutofit/></a:bodyPr><a:lstStyle/><a:p>"
                    + "<a:r><a:rPr lang=\"\(Self.lang(text))\" sz=\"2400\"><a:solidFill><a:srgbClr val=\"20374A\"/></a:solidFill></a:rPr><a:t>\(esc(text))</a:t></a:r></a:p></p:txBody></p:sp>"
            }
        } else if !s.bullets.isEmpty {
            x += "<p:sp><p:nvSpPr><p:cNvPr id=\"3\" name=\"Content\"/><p:cNvSpPr txBox=\"1\"/><p:nvPr/></p:nvSpPr>"
                + "<p:spPr><a:xfrm><a:off x=\"609600\" y=\"\(ty + 1_150_000)\"/><a:ext cx=\"10972800\" cy=\"4900000\"/></a:xfrm><a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom></p:spPr>"
                + "<p:txBody><a:bodyPr wrap=\"square\" anchor=\"t\"><a:normAutofit/></a:bodyPr><a:lstStyle/>"
            let sz = s.bullets.reduce(0) { $0 + $1.count } > 360 ? 1600 : 2000
            for b in s.bullets {
                x += "<a:p><a:pPr marL=\"342900\" indent=\"-342900\"><a:spcBef><a:spcPts val=\"600\"/></a:spcBef><a:buClr><a:schemeClr val=\"accent1\"/></a:buClr><a:buFont typeface=\"Arial\"/><a:buChar char=\"•\"/></a:pPr>"
                    + "<a:r><a:rPr lang=\"\(lang)\" sz=\"\(sz)\"><a:solidFill><a:schemeClr val=\"tx1\"/></a:solidFill></a:rPr><a:t>\(esc(b))</a:t></a:r></a:p>"
            }
            x += "</p:txBody></p:sp>"
        }
        return x + "</p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sld>"
    }

    private static func theme() -> String {
        func accent(_ name: String, _ rgb: String) -> String { "<a:\(name)><a:srgbClr val=\"\(rgb)\"/></a:\(name)>" }
        func three(_ x: String) -> String { x + x + x }
        return xmlHead + "<a:theme xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" name=\"Typefly\"><a:themeElements>"
            + "<a:clrScheme name=\"Typefly\"><a:dk1><a:srgbClr val=\"000000\"/></a:dk1><a:lt1><a:srgbClr val=\"FFFFFF\"/></a:lt1>"
            + accent("dk2", "1F2937") + accent("lt2", "F3F4F6") + accent("accent1", "2563EB") + accent("accent2", "0EA5E9") + accent("accent3", "10B981")
            + accent("accent4", "F59E0B") + accent("accent5", "EF4444") + accent("accent6", "8B5CF6") + accent("hlink", "2563EB") + accent("folHlink", "7C3AED") + "</a:clrScheme>"
            + "<a:fontScheme name=\"Typefly\"><a:majorFont><a:latin typeface=\"Arial\"/><a:ea typeface=\"\"/><a:cs typeface=\"\"/></a:majorFont>"
            + "<a:minorFont><a:latin typeface=\"Arial\"/><a:ea typeface=\"\"/><a:cs typeface=\"\"/></a:minorFont></a:fontScheme>"
            + "<a:fmtScheme name=\"Typefly\"><a:fillStyleLst>" + three("<a:solidFill><a:schemeClr val=\"phClr\"/></a:solidFill>") + "</a:fillStyleLst>"
            + "<a:lnStyleLst>" + three("<a:ln w=\"6350\"><a:solidFill><a:schemeClr val=\"phClr\"/></a:solidFill></a:ln>") + "</a:lnStyleLst>"
            + "<a:effectStyleLst>" + three("<a:effectStyle><a:effectLst/></a:effectStyle>") + "</a:effectStyleLst>"
            + "<a:bgFillStyleLst>" + three("<a:solidFill><a:schemeClr val=\"phClr\"/></a:solidFill>") + "</a:bgFillStyleLst></a:fmtScheme>"
            + "</a:themeElements></a:theme>"
    }

    // MARK: 网页和 PDF

    /// 是不是已经是网页
    static func looksHTML(_ s: String) -> Bool {
        let t = s.drop { $0.isWhitespace }.prefix(10).lowercased()
        return ["<!doctype", "<html", "<head", "<body", "<div", "<table", "<h1", "<style"].contains { t.hasPrefix($0) }
            || t.hasPrefix("<p>") || t.hasPrefix("<p ")
    }

    /// 不是网页的文字排成一页简洁的网页：「# 」大标题、「## 」小标题、「- 」列表、带 Tab 的连续几行是表格（第一行是表头）
    static func textToHTML(_ lines: [String], title: String) -> String {
        func h(_ s: String) -> String { esc(s).replacingOccurrences(of: "'", with: "&#39;") }
        var out = "<!doctype html><html><head><meta charset=\"utf-8\"><title>" + h(title) + "</title><style>"
            + "body{font-family:-apple-system,'PingFang SC','Hiragino Sans','Segoe UI','Microsoft YaHei UI',sans-serif;color:#1f2937;max-width:860px;margin:32px auto;padding:0 24px;line-height:1.6;font-size:15px}"
            + "h1{font-size:26px;margin:0 0 16px}h2{font-size:20px;margin:28px 0 10px;border-bottom:1px solid #e5e7eb;padding-bottom:4px}h3{font-size:16px;margin:20px 0 8px}"
            + "table{border-collapse:collapse;width:100%;margin:12px 0;font-size:14px}th,td{border:1px solid #d1d5db;padding:6px 8px;text-align:left;vertical-align:top}"
            + "th{background:#f3f4f6}ul{padding-left:22px}p{margin:8px 0}@media print{body{margin:0}}</style></head><body>"
        var h1Done = false
        var i = 0
        func isItem(_ t: String) -> Bool { t.hasPrefix("- ") || t.hasPrefix("* ") || t.hasPrefix("• ") }
        while i < lines.count {
            let line = lines[i].replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
            if line.contains("\t") {
                out += "<table>"
                var head = true
                while i < lines.count && lines[i].contains("\t") {
                    let tag = head ? "th" : "td"
                    let cells = lines[i].replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression).components(separatedBy: "\t")
                    out += "<tr>" + cells.map { "<\(tag)>" + h($0.trimmingCharacters(in: .whitespaces)) + "</\(tag)>" }.joined() + "</tr>"
                    head = false
                    i += 1
                }
                out += "</table>"
                continue
            }
            let t = line.trimmingCharacters(in: .whitespaces)
            if isItem(t) {
                out += "<ul>"
                while i < lines.count, case let u = lines[i].trimmingCharacters(in: .whitespaces), isItem(u) {
                    out += "<li>" + h(String(u.dropFirst(2)).trimmingCharacters(in: .whitespaces)) + "</li>"
                    i += 1
                }
                out += "</ul>"
                continue
            }
            if t.hasPrefix("### ") { out += "<h3>" + h(String(t.dropFirst(4))) + "</h3>" }
            else if t.hasPrefix("## ") { out += "<h2>" + h(String(t.dropFirst(3))) + "</h2>" }
            else if t.hasPrefix("# ") {
                out += (h1Done ? "<h2>" : "<h1>") + h(String(t.dropFirst(2))) + (h1Done ? "</h2>" : "</h1>")
                h1Done = true
            } else if !t.isEmpty { out += "<p>" + h(t) + "</p>" }
            i += 1
        }
        return out + "</body></html>"
    }

    /// 排 PDF 用的网页：网上的图片、样式表、字体都去掉（排的时候不联网）；没写字体的用系统字体
    static func offlineHTML(_ html: String) -> String {
        func replace(_ s: String, _ pattern: String, _ template: String) -> String {
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return s }
            return re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: template)
        }
        var h = safeHTML(html)
        h = replace(h, "<link\\b[^>]*>", "")
        h = replace(h, "<img\\b[^>]*\\bsrc\\s*=\\s*[\"']?\\s*(https?:|//)[^>]*>", "")
        h = replace(h, "@import[^;]*;", "")
        h = replace(h, "url\\(\\s*['\"]?\\s*(https?:|//)[^)]*\\)", "none")
        let base = "<style>body{font-family:-apple-system,'PingFang SC','Hiragino Sans',sans-serif;color:#1f2937}</style>"
        if let r = h.range(of: "</head>") { h.insert(contentsOf: base, at: r.lowerBound) }
        return h
    }

    /// 网页 → PDF：A4，上下 42、左右 48 点；按行分页（系统的排版，不会把一行字切成两半）。要在主线程（读网页用的是系统的网页排版）
    static func pdf(html: String) throws -> Data {
        guard let a = NSAttributedString(html: Data(offlineHTML(html).utf8),
                                         options: [.documentType: NSAttributedString.DocumentType.html,
                                                   .characterEncoding: String.Encoding.utf8.rawValue],
                                         documentAttributes: nil)
        else { throw CocoaError(.fileWriteUnknown) }
        // 「打印」到一个临时文件：A4、一页一页分好（pdfOperation 只会出一整页，内容多高页就多高）
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("typefly-pdf-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let info = NSPrintInfo(dictionary: [.jobDisposition: NSPrintInfo.JobDisposition.save, .jobSavingURL: tmp])
        info.paperSize = NSSize(width: 595.28, height: 841.89)
        info.topMargin = 42
        info.bottomMargin = 42
        info.leftMargin = 48
        info.rightMargin = 48
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false
        let width = info.paperSize.width - info.leftMargin - info.rightMargin
        let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 100))
        tv.appearance = NSAppearance(named: .aqua)
        tv.drawsBackground = true
        tv.backgroundColor = .white
        tv.textContainerInset = .zero
        tv.textContainer?.lineFragmentPadding = 0
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.textContainer?.widthTracksTextView = true
        tv.textStorage?.setAttributedString(a)
        if let lm = tv.layoutManager, let tc = tv.textContainer {
            lm.ensureLayout(for: tc)
            tv.setFrameSize(NSSize(width: width, height: max(ceil(lm.usedRect(for: tc).height) + 4, 100)))
        }
        let op = NSPrintOperation(view: tv, printInfo: info)
        op.showsPrintPanel = false
        op.showsProgressPanel = false
        guard op.run(), let out = try? Data(contentsOf: tmp), out.count > 100 else { throw CocoaError(.fileWriteUnknown) }
        return out
    }
}
