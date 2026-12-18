import AppKit
let s = ["A","あ","中","한","Б","ع","ก","अ","Ω","文","ア","ل","Ж","가","ñ","ह","ไ","字","é","ψ"]
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let p = NSMutableParagraphStyle(); p.alignment = .center
var i = 0
for r in 0..<6 { for c in 0..<6 {
  if (1...4).contains(r) && (1...4).contains(c) { continue }
  if (r == 4 && c == 0) || (r == 5 && c == 1) { continue }   // 水波下面空着
  let x = 62 + CGFloat(c) * 150, y = 1024 - 62 - 150 - CGFloat(r) * 150 + 22
  (s[i % s.count] as NSString).draw(in: NSRect(x: x, y: y, width: 150, height: 120), withAttributes: [.font: NSFont.systemFont(ofSize: 80, weight: .semibold), .foregroundColor: NSColor.white, .paragraphStyle: p]); i += 1
}}
NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
