import AppKit
import ScreenCaptureKit
import Vision

// MARK: - 截图：只截任务窗口（向导自己的窗口也不拍）
//
// 规矩：向导只看任务窗口。你的别的窗口（别的 App 的，同一个 App 的别的普通窗口，比如你正在用的浏览器窗口）
// 一点都不进截图，不认字、不发给 AI。
// - 在后台（任务窗口不在最前面）：只截任务窗口它自己（被挡着也截得到它自己的样子）。
// - 在前面：截整块屏幕那么大，但只画任务窗口、它那个 App 的菜单和弹出来的东西、它上面的对话框和表单，
//   加上系统的菜单栏（含菜单栏上的图标）、程序坞、控制中心这类系统界面；别的窗口那一块是黑的。
// （0.9.11 以前：后台截图把同一个 App 盖在任务窗口上面的窗口一起截了，向导在你的浏览器里开的窗口被你的窗口挡着时，
//  截到的是你的窗口；在前面截的是整块屏幕。2026-12-13 改）

/// 截图时屏幕上的一个窗口（只要规则用得上的几样）
struct ShotWindow: Equatable {
    var id: CGWindowID
    var pid: pid_t
    /// 0 是普通窗口那一层；菜单 101、菜单栏 24、菜单栏上的图标 25、程序坞 20
    var layer: Int
    /// 全局坐标，左上角原点
    var frame: CGRect
    var bundle: String?
    /// 是普通的 App（程序坞里有图标的那种）
    var regularApp: Bool
}

enum ScreenShot {
    /// 开发用（--live-test、--scroll-test、--ax-test）：只截这一个窗口，不截整块屏幕；坐标照样是全局坐标
    static var onlyWindow: CGWindowID?

    /// forAI：要不要顺便做一张发给 AI 的小图（滚动前后比一比时不用）
    /// 开发用（--mode-test）：不截屏，每次都给这张做好的图
    static var fake: GuideShot?

    /// 在前面时截的图：整块屏幕那么大，只画任务窗口和跟它连着的东西（见上面的规矩）。
    /// task 是任务窗口；nil：用最前面的那个窗口
    static func capture(_ screen: NSScreen, task: TaskWindow?, forAI: Bool = true) async throws -> GuideShot {
        if let fake { return fake }
        if let wid = onlyWindow, !SystemBar.inTest { return try await capture(window: wid, forAI: forAI) }
        let content = try await shareable()
        let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
        guard let display = content.displays.first(where: { $0.displayID == id }) ?? content.displays.first else { throw GuideError.noDisplay }
        // 提问框、圈、光标旁的小圆点都不进截图；你的别的窗口也不进
        var regular: [pid_t: Bool] = [:]
        let wins = content.windows.map { w -> ShotWindow in
            let pid = w.owningApplication?.processID ?? 0
            if regular[pid] == nil { regular[pid] = NSRunningApplication(processIdentifier: pid)?.activationPolicy == .regular }
            return ShotWindow(id: w.windowID, pid: pid, layer: w.windowLayer, frame: w.frame, bundle: w.owningApplication?.bundleIdentifier,
                              regularApp: regular[pid] ?? false)
        }
        let anchor = task ?? WindowList.front()
        let keep = keptInFront(wins, task: anchor, frontPid: NSWorkspace.shared.frontmostApplication?.processIdentifier, me: getpid())
        let filter = SCContentFilter(display: display, including: content.windows.filter { keep.contains($0.windowID) })
        let config = SCStreamConfiguration()
        let scale = screen.backingScaleFactor
        config.width = Int(screen.frame.width * scale)
        config.height = Int(screen.frame.height * scale)
        config.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        let (jpeg, size) = forAI ? try jpegForAI(image, maxSide: 1600) : (Data(), .zero)
        return GuideShot(image: image, screenFrame: screen.frame, aiImage: jpeg, aiSize: size, scale: scale)
    }

    /// 只截一个窗口（向导在后台做时的任务窗口）：只有它自己。挡在它前面的窗口，连同一个 App 的（你在用的浏览器窗口）都不进来；
    /// 它被挡住、在后面也照样截得到它自己的样子
    static func capture(window wid: CGWindowID, forAI: Bool = true) async throws -> GuideShot {
        if let fake { return fake }
        let content = try await shareable()
        guard let window = content.windows.first(where: { $0.windowID == wid }) else { throw GuideError.capture }
        let f = window.frame   // 全局坐标，左上角原点
        let c = CGPoint(x: f.midX, y: f.midY)
        guard let display = content.displays.first(where: { $0.frame.contains(c) })
                ?? content.displays.max(by: { $0.frame.intersection(f).width * $0.frame.intersection(f).height
                                              < $1.frame.intersection(f).width * $1.frame.intersection(f).height })
        else { throw GuideError.noDisplay }
        let filter = SCContentFilter(display: display, including: content.windows.filter { Self.keptAlone($0.windowID, task: wid) })
        let scale = CGFloat(filter.pointPixelScale)
        let area = f.intersection(display.frame)
        guard area.width > 8, area.height > 8 else { throw GuideError.capture }
        let config = SCStreamConfiguration()
        config.sourceRect = CGRect(x: area.minX - display.frame.minX, y: area.minY - display.frame.minY, width: area.width, height: area.height)
        config.width = Int(area.width * scale)
        config.height = Int(area.height * scale)
        config.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        let (jpeg, size) = forAI ? try jpegForAI(image, maxSide: 1600) : (Data(), .zero)
        let frame = NSRect(x: area.minX, y: WindowList.mainHeight - area.maxY, width: area.width, height: area.height)
        return GuideShot(image: image, screenFrame: frame, aiImage: jpeg, aiSize: size, scale: scale)
    }

    /// 后台截图留下的窗口：只有任务窗口它自己
    static func keptAlone(_ id: CGWindowID, task: CGWindowID) -> Bool { id == task }

    /// 在前面截图时留下哪些窗口（task：任务窗口；没有就是最前面的那个 App 的东西加系统界面）
    static func keptInFront(_ wins: [ShotWindow], task: TaskWindow?, frontPid: pid_t?, me: pid_t) -> Set<CGWindowID> {
        let mainMenu = Int(CGWindowLevelForKey(.mainMenuWindow)), status = Int(CGWindowLevelForKey(.statusWindow))
        let app = task?.pid ?? frontPid
        let anchor = task.flatMap { t in wins.first { $0.id == t.id } }
        // 在任务窗口范围里（它上面的对话框、表单；系统替它开的存储、打开面板）
        func inside(_ w: ShotWindow) -> Bool { anchor.map { $0.frame.insetBy(dx: -8, dy: -8).contains(w.frame) } ?? false }
        let system = { (w: ShotWindow) in !w.regularApp && (w.bundle?.hasPrefix("com.apple.") ?? false) }
        var keep = Set<CGWindowID>()
        for w in wins where w.pid != me {
            if w.id == anchor?.id { keep.insert(w.id); continue }
            if let app, w.pid == app {
                // 它那个 App：菜单、弹出来的东西、提示（不在普通那一层）；对话框、表单（在任务窗口范围里）。
                // 同一个 App 的别的普通窗口（你的别的浏览器窗口）不要
                if w.layer != 0 || inside(w) { keep.insert(w.id) }
                continue
            }
            // 通知（里面是别的 App 的消息预览）不要
            if w.bundle == "com.apple.notificationcenterui" { continue }
            // 菜单栏、菜单栏上的图标（Wi-Fi、电池、输入法……）、程序坞（桌面图片那一层不要）
            if w.layer == mainMenu || w.layer == status || (w.bundle == "com.apple.dock" && w.layer >= 0) { keep.insert(w.id); continue }
            // 系统自己的界面（控制中心、聚焦搜索、系统的提示框）：不是普通的 App、在普通那一层上面
            if system(w) && w.layer > 0 { keep.insert(w.id); continue }
            // 系统替这个 App 开的面板（存储、打开、快速查看），在任务窗口范围里
            if system(w) && w.layer == 0 && inside(w) { keep.insert(w.id); continue }
        }
        return keep
    }

    private static func shareable() async throws -> SCShareableContent {
        guard CGPreflightScreenCaptureAccess() else {
            _ = CGRequestScreenCaptureAccess()
            throw GuideError.needsScreenPermission
        }
        do {
            return try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw GuideError.needsScreenPermission
        }
    }

    /// 发给 AI 的图：最长边不超过 maxSide，JPEG
    static func modelSize(_ image: CGImage, maxSide: CGFloat) -> CGSize {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let s = min(1, maxSide / max(w, h))
        return CGSize(width: (w * s).rounded(), height: (h * s).rounded())
    }
    static func jpegForAI(_ image: CGImage, maxSide: CGFloat) throws -> (Data, CGSize) {
        let size=modelSize(image,maxSide:maxSide)
        guard let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw GuideError.capture }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(origin: .zero, size: size))
        guard let small = ctx.makeImage(),
              let data = NSBitmapImageRep(cgImage: small).representation(using: .jpeg, properties: [.compressionFactor: 0.8])
        else { throw GuideError.capture }
        return (data, size)
    }
}

// MARK: - 认出屏幕上的字（Vision，在这台 Mac 上完成，不联网）

enum TextFinder {
    /// upscale：1 倍屏（比如 1080p 显示器）上的界面字只有 12～16 像素高，放大两倍再认，左边栏的字才认得全
    static func find(in image: CGImage, upscale: Bool) async -> [FoundText] {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let source = upscale ? (scaled(image, by: 2) ?? image) : image
                let req = VNRecognizeTextRequest()
                req.recognitionLevel = .accurate
                req.usesLanguageCorrection = false
                req.recognitionLanguages = languages()
                try? VNImageRequestHandler(cgImage: source, options: [:]).perform([req])
                var found: [(String, CGRect)] = []
                for o in req.results ?? [] {
                    // 中文的分数很粗（0.3、0.5、1.0），0.3 的多数也是对的；只有符号的不要
                    guard let c = o.topCandidates(1).first, c.confidence >= 0.3 else { continue }
                    let t = c.string.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard t.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }) else { continue }
                    found.append((t, o.boundingBox))
                }
                // 从上到下、从左到右，再编号
                found.sort { a, b in abs(a.1.midY - b.1.midY) > 0.006 ? a.1.midY > b.1.midY : a.1.minX < b.1.minX }
                cont.resume(returning: found.prefix(350).enumerated().map { FoundText(id: $0.offset, text: $0.element.0, box: $0.element.1) })
            }
        }
    }

    private static func scaled(_ image: CGImage, by k: Int) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: image.width * k, height: image.height * k, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width * k, height: image.height * k))
        return ctx.makeImage()
    }

    /// 第一次认中文要先载入模型（这台 Mac 上第一次用时等了半分钟）：打开提问框时先在后台认一张小图
    static func warmUp() {
        DispatchQueue.global(qos: .utility).async {
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 360, pixelsHigh: 80, bitsPerSample: 8, samplesPerPixel: 4,
                                             hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                  let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = ctx
            NSColor.white.setFill()
            NSRect(x: 0, y: 0, width: 360, height: 80).fill()
            ("通用 设置 Settings" as NSString).draw(at: NSPoint(x: 12, y: 24), withAttributes: [.font: NSFont.systemFont(ofSize: 28)])
            NSGraphicsContext.restoreGraphicsState()
            guard let cg = rep.cgImage else { return }
            let req = VNRecognizeTextRequest()
            req.recognitionLevel = .accurate
            req.recognitionLanguages = languages()
            try? VNImageRequestHandler(cgImage: cg, options: [:]).perform([req])
        }
    }

    /// 按系统界面语言认字（中文界面认中文 + 英文）
    static func languages() -> [String] {
        let pref = (Locale.preferredLanguages.first ?? "en").lowercased()
        if pref.hasPrefix("zh-hant") || pref.hasPrefix("zh-tw") || pref.hasPrefix("zh-hk") { return ["zh-Hant", "en-US"] }
        if pref.hasPrefix("zh") { return ["zh-Hans", "en-US"] }
        if pref.hasPrefix("ja") { return ["ja-JP", "en-US"] }
        if pref.hasPrefix("ko") { return ["ko-KR", "en-US"] }
        return ["en-US"]
    }
}
