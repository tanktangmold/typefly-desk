import AppKit
import Vision
import CoreText
import ImageIO
import UniformTypeIdentifiers

let argv = CommandLine.arguments
let dir = URL(fileURLWithPath: argv[2], isDirectory: true)
func writeJSON(_ value: Any, _ url: URL) throws {
    try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]).write(to: url)
}
if argv[1] == "fixtures" {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let banks = [
        ["下载报表", "付款状态", "订单金额 38,880 円", "确认并返回", "保存设置", "修改配送地址"],
        ["ダウンロード", "配送先を変更", "申請状況を確認", "注文履歴", "設定を保存", "合計 38,880 円"],
        ["Download report", "Change shipping address", "Payment status", "Save settings", "Order history", "Total 38,880 JPY"],
        ["返回 Dashboard", "ダウンロード PDF", "订单 Total 38,880", "保存 Settings", "Open 申請フォーム", "配送状況 Tracking"]
    ]
    let labels = ["zh", "ja", "en", "mixed"]
    var truth: [[String: Any]] = []
    for k in 0..<12 {
        let w = k % 3 == 0 ? 1280 : 1600, h = 960
        let size = [13.0, 18.0, 25.0][k % 3]
        let group = k / 3
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.96, green: 0.97, blue: 0.98, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(CGColor(red: 0.87, green: 0.89, blue: 0.93, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 210, height: h))
        let font = NSFont.systemFont(ofSize: size)
        var targets: [[String: Any]] = []
        for (i, t) in banks[group].enumerated() {
            let x = CGFloat(i < 2 ? 28 + k * 2 : (i % 2 == 0 ? 269 : 745))
            let y = CGFloat(h - 115 - (i / 2) * 220 - (i % 2) * 31)
            let ink = NSColor(srgbRed: 0.12, green: 0.15, blue: 0.21, alpha: 1)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: t, attributes: [.font: font, .foregroundColor: ink]) as CFAttributedString)
            ctx.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(line, ctx)
            var a: CGFloat = 0, d: CGFloat = 0
            let textWidth = CTLineGetTypographicBounds(line, &a, &d, nil)
            targets.append(["text": t, "x": x, "y": Double(h) - Double(y) - Double(a), "w": textWidth, "h": a+d])
        }
        let png = dir.appendingPathComponent(String(format: "case-%02d.png", k))
        let image = ctx.makeImage()!
        let enc = CGImageDestinationCreateWithURL(png as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(enc, image, nil)
        guard CGImageDestinationFinalize(enc) else { fatalError("fixture PNG failed") }
        truth.append(["file": png.lastPathComponent, "locale": labels[group], "font_pt": size, "targets": targets])
        if k == 8 {
            var box = CGRect(x: 0, y: 0, width: w, height: h)
            let pdf = CGContext(dir.appendingPathComponent("image-only.pdf") as CFURL, mediaBox: &box, nil)!
            pdf.beginPDFPage(nil)
            pdf.draw(image, in: box)
            pdf.endPDFPage()
            pdf.closePDF()
        }
    }
    try writeJSON(truth, dir.appendingPathComponent("truth.json"))
} else {
    let mode = argv[1], repetitions = Int(argv[3])!
    let inputs = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        .filter { $0.pathExtension == "png" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    var output: [[String: Any]] = []
    let before = ProcessInfo.processInfo.systemUptime
    for turn in 0..<repetitions {
        for index in 0..<inputs.count {
            let u = inputs[(index + turn) % inputs.count]
            let t = ProcessInfo.processInfo.systemUptime
            let src = CGImageSourceCreateWithURL(u as CFURL, nil)!
            let image = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)!
            let req = VNRecognizeTextRequest()
            req.recognitionLevel = mode == "fast" ? .fast : .accurate
            req.usesLanguageCorrection = false
            let supported = try req.supportedRecognitionLanguages()
            let order = mode == "accurate-ja" ? ["ja-JP", "zh-Hans", "en-US"] : ["zh-Hans", "ja-JP", "en-US"]
            let languages = order.filter { supported.contains($0) }
            if !languages.isEmpty { req.recognitionLanguages = languages }
            try VNImageRequestHandler(cgImage: image).perform([req])
            let lines: [[String: Any]] = (req.results ?? []).compactMap { o in
                guard let best = o.topCandidates(1).first, best.confidence >= 0.3 else { return nil }
                let b = o.boundingBox
                return ["text": best.string, "x": Double(b.minX) * Double(image.width),
                        "y": (1-Double(b.maxY)) * Double(image.height), "w": Double(b.width) * Double(image.width), "h": Double(b.height) * Double(image.height)]
            }
            output.append(["file": u.lastPathComponent, "ms": (ProcessInfo.processInfo.systemUptime-t)*1000,
                           "lines": lines, "languages": req.recognitionLanguages, "revision": req.revision])
        }
    }
    try writeJSON(["engine": "Vision-"+mode, "cold_ms": output.first?["ms"] ?? 0,
                   "wall_ms": (ProcessInfo.processInfo.systemUptime-before)*1000, "samples": output],
                  dir.appendingPathComponent("vision-"+mode+".json"))
}
