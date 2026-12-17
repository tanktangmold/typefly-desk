import AppKit
import ScreenCaptureKit

// MARK: - 侧边预览（Mac 先做给你试）
//
// 你拿不准「抽屉屏」好不好用、让先评估要不要做；评估下来做轻的：窗口不挪，只加一个能偷看的小面板。你定的两条：准确不能降，
// 绝不占你的主屏。
// - 「帮我做」里后台做的任务（计划说 background：向导只在自己的浏览器窗口里开网页、读网页、写文件，不碰你的窗口）：
//   屏幕右边贴着一个小把手，写着「向导在做：<任务名>」和进度（第几步 · 已完成约百分之几），向导在做的时候点一闪一闪。
// - 指在把手上停一下，或者点一下：从右边滑出一个小面板，里面是向导自己那个浏览器窗口的实时小图（一秒刷新一两次）。
//   「拉出来看」把那个窗口拿到最前面（你在里面点、打字，照旧先停手，你停手 3 秒再接着做）；
//   「收回去」把你原来的窗口拿回前面（向导的窗口回到你的窗口后面），面板收起来。鼠标离开几秒没碰它，面板自己收起来。
// - 面板不抢键盘、不变前台。向导的窗口一直在原来的地方（你的窗口后面）：向导怎么做和以前一模一样，准确不降。
//   （窗口挪到屏幕外面：Windows 上实测读不全、点不动，2026-12-13，Edge；Mac 不冒这个险）
// - 「画面暂停」看真的小图：浏览器的窗口整个被挡住时，Chrome 有时把网页当成看不见、先不画（这台 Mac 实测，2026-12-13：
//   被别的 App 的窗口挡住、向导新开在你的窗口后面的那个，都这样；被同一个浏览器的老窗口挡住，有时照画）。猜不准，就看小图：
//   连着 3 张一样、窗口又整个被挡着，标「画面暂停」；小图在变，写「实时画面」。读网页的字不看画面，被挡着照样读得全。

/// 把手、面板上写什么
struct PreviewStatus: Equatable {
    /// 你要做的那件事（太长截短）
    var task: String
    /// 「第 3 步 · 已完成约 40%」
    var progress: String
    /// 已完成约百分之几（-1：还不知道）
    var percent: Int
    /// 向导自己的浏览器窗口（还没开：nil）
    var window: TaskWindow?
    /// 向导在做（暂停了是 false：点不闪）
    var working: Bool
}

/// 小图上的窗口现在什么样
enum PreviewLook: Equatable {
    /// 还没有向导自己的窗口（或者关掉了）
    case none
    /// 在最前面
    case front
    /// 在你的窗口后面（还不知道画面在不在动，或者没东西在动）
    case behind
    /// 在你的窗口后面，小图在变：实时画面
    case live
    /// 整个被挡着，小图连着几张一样：浏览器先不画新画面，往下滚才加载的内容也不加载（向导照样在读、在做）
    case paused
}

/// 只在主线上用（和提问框一样）
final class SidePreview {
    private(set) var status: PreviewStatus?
    private var handle: PreviewHandle?
    private var panel: PreviewPanel?
    /// 把手摆在哪块屏幕能用的地方（AppKit 坐标）
    private var area: NSRect = .zero
    private var timer: Timer?
    private var hoverWork: DispatchWorkItem?
    /// 面板开着（收起的动画还在走时已经算收起来了）
    private(set) var isOpen = false
    /// 开、收一次加一：收起动画走完时面板又开了，就不藏
    private var generation = 0
    /// 指上去打开的时间：紧接着的那一下点击不把它关掉
    private var hoverOpenedAt = Date.distantPast
    /// 最后一次碰它（鼠标在把手、面板上）：几秒没碰面板自己收起来
    private var lastTouch = Date.distantPast
    /// 「拉出来看」之前最前面的窗口：「收回去」时拿回前面
    private var pulledFrom: TaskWindow?
    private var shooting = false
    /// 上一张小图缩成的小格子、是哪个窗口的；连着几张一样；这回开着时变过没有
    private var lastSig: [UInt8]?
    private var sigFor: CGWindowID?
    private var sameRun = 0
    private var sawChange = false

    // 测试用
    static var captureForTest: ((TaskWindow) -> CGImage?)?
    static var coveredForTest: ((TaskWindow) -> Bool)?
    static var frontForTest: (() -> TaskWindow?)?
    static var existsForTest: ((CGWindowID) -> Bool)?
    static var raiseForTest: ((TaskWindow) -> Void)?
    static var belowForTest: ((TaskWindow) -> TaskWindow?)?
    static var mouseForTest: (() -> NSPoint)?
    /// 鼠标离开面板、把手多少秒以后面板自己收起来
    static var closeAfter: Double = 4
    /// 小图多久刷新一次（一秒一两次）
    static var refreshEvery: Double = 0.6
    /// 指在把手上停多久才滑出面板（鼠标路过不弹）
    static var hoverDelay: Double = 0.3

    var handleShownForTest: Bool { handle?.isVisible == true }
    var handleFrameForTest: NSRect? { handle?.isVisible == true ? handle?.frame : nil }
    var handleForTest: PreviewHandle? { handle }
    var panelForTest: PreviewPanel? { panel }
    func hoverForTest(_ inside: Bool) { hovered(inside) }
    func clickHandleForTest() { handleClicked() }
    func tickForTest() { tick() }

    private func exists(_ id: CGWindowID) -> Bool { Self.existsForTest?(id) ?? WindowList.exists(id) }
    private func front() -> TaskWindow? { Self.frontForTest?() ?? WindowList.front() }
    private func raise(_ w: TaskWindow) {
        if let f = Self.raiseForTest { f(w); return }
        Task { await AX.run { OwnWindow.giveBack(w) } }
    }

    /// 你要做的那件事：第一行，最多 15 个字（多了加「…」）
    static func taskName(_ goal: String) -> String {
        let line = goal.split(whereSeparator: \.isNewline).first.map { String($0) } ?? goal
        let t = line.trimmingCharacters(in: .whitespaces)
        return t.count > 16 ? String(t.prefix(15)) + "…" : t
    }

    /// 「第 3 步 · 已完成约 40%」（和小条上一样）
    static func progressText(step: Int, percent: Int) -> String {
        let k = max(1, step)
        return percent >= 0 ? String(localized: "第 \(k) 步 · 已完成约 \(percent)%") : String(localized: "第 \(k) 步")
    }

    /// 向导开着的时候每 0.4 秒叫一次：s 是 nil 就什么都不摆
    func update(_ s: PreviewStatus?, on screen: NSScreen) {
        guard let s else { hide(); return }
        let first = handle == nil
        let h = handle ?? PreviewHandle()
        if first {
            handle = h
            h.body.onClick = { [weak self] in self?.handleClicked() }
            h.body.onHover = { [weak self] inside in self?.hovered(inside) }
        }
        let v = screen.visibleFrame
        guard first || s != status || v != area else { return }
        let windowChanged = s.window != status?.window
        status = s
        area = v
        h.set(s)
        h.place(on: v)
        if first {
            h.orderFrontRegardless()
            guideLog.notice("preview: handle shown")
        }
        if isOpen, let p = panel {
            p.set(s)
            p.setFrame(panelFrame(), display: true)
            if windowChanged { refresh() }
        }
    }

    /// 任务做完、结束：把手、面板都收走
    func hide() {
        hoverWork?.cancel()
        hoverWork = nil
        timer?.invalidate()
        timer = nil
        generation += 1
        isOpen = false
        panel?.orderOut(nil)
        panel = nil
        if handle != nil { guideLog.notice("preview: handle hidden") }
        handle?.orderOut(nil)
        handle = nil
        status = nil
        pulledFrom = nil
        shooting = false
    }

    private func hovered(_ inside: Bool) {
        hoverWork?.cancel()
        hoverWork = nil
        guard inside else { return }
        lastTouch = Date()
        guard !isOpen else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.handle != nil, !self.isOpen else { return }
            self.open()
            self.hoverOpenedAt = Date()
        }
        hoverWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.hoverDelay, execute: work)
    }

    private func handleClicked() {
        hoverWork?.cancel()
        hoverWork = nil
        lastTouch = Date()
        // 指上去刚滑出来（1.5 秒内）就点：是想看，不是想关
        if isOpen && Date().timeIntervalSince(hoverOpenedAt) > 1.5 { close() } else if !isOpen { open() }
    }

    /// 滑出面板（不抢键盘、不变前台）
    func open() {
        guard let s = status, let h = handle else { return }
        let p = panel ?? PreviewPanel()
        if panel == nil {
            panel = p
            p.onPull = { [weak self] in self?.pullOut() }
            p.onBack = { [weak self] in self?.putBack() }
        }
        generation += 1
        let wasOpen = isOpen
        isOpen = true
        if !wasOpen {
            lastSig = nil
            sameRun = 0
            sawChange = false
        }
        p.set(s)
        lastTouch = Date()
        let to = panelFrame()
        if !wasOpen {
            // 从屏幕右边滑进来
            if !p.isVisible { p.setFrame(NSRect(x: area.maxX, y: to.minY, width: to.width, height: to.height), display: false) }
            p.orderFrontRegardless()
            h.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.15
                p.animator().setFrame(to, display: true)
            }
            guideLog.notice("preview: opened")
        } else {
            p.setFrame(to, display: true)
        }
        refresh()
        if timer == nil {
            let t = Timer(timeInterval: Self.refreshEvery, repeats: true) { [weak self] _ in self?.tick() }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
    }

    /// 收起面板（把手留着）
    func close() {
        timer?.invalidate()
        timer = nil
        guard isOpen, let p = panel else { return }
        isOpen = false
        generation += 1
        let g = generation
        let away = NSRect(x: area.maxX, y: p.frame.minY, width: p.frame.width, height: p.frame.height)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.12
            p.animator().setFrame(away, display: true)
        }, completionHandler: { [weak self, weak p] in
            guard let self, self.generation == g else { return }
            p?.orderOut(nil)
        })
        guideLog.notice("preview: closed")
    }

    /// 面板摆在把手左边，和把手上下居中（不出能用的地方）
    private func panelFrame() -> NSRect {
        let size = PreviewPanel.size
        let h = handle?.frame ?? NSRect(x: area.maxX, y: area.midY, width: 0, height: 0)
        let y = min(max(area.minY + 8, h.midY - size.height / 2), area.maxY - size.height - 8)
        return NSRect(x: h.minX - 8 - size.width, y: y.rounded(), width: size.width, height: size.height)
    }

    /// 面板开着时每 0.6 秒：小图刷新；鼠标离开几秒就收起来
    private func tick() {
        guard isOpen else { return }
        let m = Self.mouseForTest?() ?? NSEvent.mouseLocation
        if handle?.frame.contains(m) == true || panel?.frame.contains(m) == true { lastTouch = Date() }
        if Date().timeIntervalSince(lastTouch) >= Self.closeAfter {
            close()
            return
        }
        refresh()
    }

    private func refresh() {
        guard isOpen, let p = panel, let s = status else { return }
        guard let w = s.window, exists(w.id) else {
            p.show(nil, look: .none)
            return
        }
        let isFront = front() == w
        if let f = Self.captureForTest {
            let image = f(w)
            p.show(image, look: look(after: image, of: w, front: isFront))
            return
        }
        guard !shooting else { return }
        shooting = true
        Task { @MainActor in
            let image = await Self.thumbnail(of: w)
            self.shooting = false
            guard self.isOpen, self.status?.window == w else { return }
            self.panel?.show(image, look: self.look(after: image, of: w, front: isFront))
        }
    }

    /// 这一张和上一张比：变了是实时画面；连着 3 张一样、窗口又整个被挡着：画面暂停（浏览器先不画了；只是没东西在动也一样标出来）
    private func look(after image: CGImage?, of w: TaskWindow, front isFront: Bool) -> PreviewLook {
        if let image {
            let sig = Self.signature(image)
            if let last = lastSig, sigFor == w.id {
                if Self.differs(last, sig) {
                    sameRun = 0
                    sawChange = true
                } else {
                    sameRun += 1
                }
            } else {
                sameRun = 0
                sawChange = false
            }
            lastSig = sig
            sigFor = w.id
        }
        if isFront { return .front }
        if sameRun >= 2 && (Self.coveredForTest?(w) ?? Self.covered(w.id)) { return .paused }
        return sawChange && sameRun < 2 ? .live : .behind
    }

    /// 整个被别的窗口挡住了（和看一眼时用的那条一样：窗口上 5×5 个点，最上面的都不是它）；只要一份窗口列表
    static func covered(_ id: CGWindowID) -> Bool {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let dock = Int(CGWindowLevelForKey(.dockWindow))
        var frames: [(id: CGWindowID, frame: CGRect)] = []
        for info in list {
            guard let layer = info[kCGWindowLayer as String] as? Int, layer >= 0, layer < dock,
                  let pid = info[kCGWindowOwnerPID as String] as? Int, pid_t(pid) != getpid(),
                  ((info[kCGWindowAlpha as String] as? Double) ?? 1) > 0.1, let n = info[kCGWindowNumber as String] as? Int,
                  let b = info[kCGWindowBounds as String] as? [String: Any], let r = CGRect(dictionaryRepresentation: b as CFDictionary),
                  r.width > 80, r.height > 80 else { continue }
            frames.append((CGWindowID(n), r))
        }
        guard let me = frames.first(where: { $0.id == id })?.frame else { return false }
        for i in 0..<5 {
            for j in 0..<5 {
                let p = CGPoint(x: me.minX + me.width * (CGFloat(i) + 0.5) / 5, y: me.minY + me.height * (CGFloat(j) + 0.5) / 5)
                if frames.first(where: { $0.frame.contains(p) })?.id == id { return false }
            }
        }
        return true
    }

    /// 一张图缩成 64×36 的小格子（比两张图变没变用）
    static func signature(_ image: CGImage) -> [UInt8] {
        let w = 64, h = 36
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        bytes.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return bytes
    }

    /// 有一格差得明显（一个颜色差 16 以上）才算变了：缩放时差一两个数不算
    static func differs(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard a.count == b.count else { return true }
        for i in a.indices where abs(Int(a[i]) - Int(b[i])) > 16 { return true }
        return false
    }

    /// 那一个窗口的小图（单独截这个窗口：挡在前面的窗口不进来；宽 736 像素）
    static func thumbnail(of w: TaskWindow, width: Int = 736) async -> CGImage? {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
              let win = content.windows.first(where: { $0.windowID == w.id }), win.frame.width > 10, win.frame.height > 10 else { return nil }
        let config = SCStreamConfiguration()
        config.width = width
        config.height = max(1, Int(CGFloat(width) * win.frame.height / win.frame.width))
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        return try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: win), configuration: config)
    }

    /// 「拉出来看」：向导的窗口拿到最前面（你在里面点、打字：照旧先停手，你停手 3 秒再接着做）
    func pullOut() {
        guard let w = status?.window, exists(w.id) else { return }
        let f = front()
        if let f, f != w { pulledFrom = f }
        close()
        raise(w)
        guideLog.notice("preview: 拉出来看")
    }

    /// 「收回去」：向导的窗口在最前面时，你原来的窗口拿回前面（向导的窗口回到它后面）；面板收起来
    func putBack() {
        close()
        guard let w = status?.window, front() == w else {
            pulledFrom = nil
            return
        }
        let back = pulledFrom.flatMap { exists($0.id) && $0 != w ? $0 : nil } ?? Self.belowForTest?(w) ?? Self.below(w)
        pulledFrom = nil
        guard let back else { return }
        raise(back)
        guideLog.notice("preview: 收回去")
    }

    /// 紧挨在 w 后面的那个普通窗口（「拉出来看」不是从这里点的：把它拿回前面）
    static func below(_ w: TaskWindow) -> TaskWindow? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenBelowWindow, .excludeDesktopElements], w.id) as? [[String: Any]] else { return nil }
        for info in list {
            guard (info[kCGWindowLayer as String] as? Int) == 0, let pid = info[kCGWindowOwnerPID as String] as? Int, pid_t(pid) != getpid(),
                  ((info[kCGWindowAlpha as String] as? Double) ?? 1) > 0.1, let n = info[kCGWindowNumber as String] as? Int,
                  let b = info[kCGWindowBounds as String] as? [String: Any], let r = CGRect(dictionaryRepresentation: b as CFDictionary),
                  r.width > 80, r.height > 80 else { continue }
            return TaskWindow(id: CGWindowID(n), pid: pid_t(pid))
        }
        return nil
    }
}

// MARK: - 把手：贴着屏幕右边，「向导在做：<任务名>」、进度，点一闪一闪

final class PreviewHandle: NSPanel {
    let body = PreviewHandleView()

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 180, height: PreviewHandleView.height), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        isFloatingPanel = true
        // 和小条、卡片一样在程序坞下面一层
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) - 1)
        becomesKeyOnlyIfNeeded = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        contentView = body
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func set(_ s: PreviewStatus) {
        body.title.stringValue = String(localized: "向导在做：\(s.task)")
        body.progress.stringValue = s.progress
        body.percent = s.percent
        body.pulsing = s.working
    }

    /// 贴着能用的地方的右边，上下居中；宽跟着字（150–250 点）
    func place(on v: NSRect) {
        let need = max(body.title.intrinsicContentSize.width, body.progress.intrinsicContentSize.width)
        let w = min(250, max(150, ceil(need) + 38))
        let h = PreviewHandleView.height
        setFrame(NSRect(x: v.maxX - w, y: (v.midY - h / 2).rounded(), width: w, height: h), display: true)
        body.needsLayout = true
        body.needsDisplay = true
    }

    var titleText: String { body.title.stringValue }
    var progressText: String { body.progress.stringValue }
    var pulsing: Bool { body.pulsing }
}

final class PreviewHandleView: NSView {
    static let height: CGFloat = 44
    var onClick: (() -> Void)?
    var onHover: ((Bool) -> Void)?
    let title = NSTextField(labelWithString: "")
    let progress = NSTextField(labelWithString: "")
    private let dot = NSView()
    private let bar = NSView()
    private var tracking: NSTrackingArea?
    var percent = -1 { didSet { needsLayout = true } }
    var pulsing = false {
        didSet {
            guard pulsing != oldValue else { return }
            dot.layer?.removeAnimation(forKey: "pulse")
            dot.layer?.backgroundColor = (pulsing ? GuideTheme.accent : GuideTheme.secondary).cgColor
            guard pulsing else { return }
            let a = CABasicAnimation(keyPath: "opacity")
            a.fromValue = 1
            a.toValue = 0.25
            a.duration = 0.7
            a.autoreverses = true
            a.repeatCount = .infinity
            dot.layer?.add(a, forKey: "pulse")
        }
    }
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        title.font = .systemFont(ofSize: 12, weight: .medium)
        title.textColor = GuideTheme.text
        title.lineBreakMode = .byTruncatingTail
        progress.font = .systemFont(ofSize: 11)
        progress.textColor = GuideTheme.secondary
        progress.lineBreakMode = .byTruncatingTail
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3.5
        dot.layer?.backgroundColor = GuideTheme.secondary.cgColor
        bar.wantsLayer = true
        bar.layer?.cornerRadius = 1
        bar.layer?.backgroundColor = GuideTheme.accent.cgColor
        for v in [dot, title, progress, bar] { addSubview(v) }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let w = bounds.width
        dot.frame = NSRect(x: 12, y: 11, width: 7, height: 7)
        title.frame = NSRect(x: 26, y: 5, width: w - 32, height: 16)
        progress.frame = NSRect(x: 26, y: 22, width: w - 32, height: 14)
        bar.isHidden = percent < 0
        bar.frame = NSRect(x: 10, y: bounds.height - 5, width: max(2, (w - 20) * CGFloat(min(100, max(0, percent))) / 100), height: 2)
    }

    override func draw(_ dirtyRect: NSRect) {
        // 贴着屏幕边的那一边不圆（右边两个角画到外面去）
        let r: CGFloat = 10
        let bw = GuideTheme.borderWidth
        let rect = NSRect(x: bw / 2, y: bw / 2, width: bounds.width + r, height: bounds.height - bw)
        let path = NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r)
        GuideTheme.card.setFill()
        path.fill()
        GuideTheme.border.setStroke()
        path.lineWidth = bw
        path.stroke()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
    }

    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    // 旁白：一个按钮，读「向导在做：…」和进度
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { title.stringValue }
    override func accessibilityHelp() -> String? { progress.stringValue + "。" + String(localized: "点一下看向导的窗口") }
    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
        bar.layer?.backgroundColor = GuideTheme.accent.cgColor
        dot.layer?.backgroundColor = (pulsing ? GuideTheme.accent : GuideTheme.secondary).cgColor
    }
}

// MARK: - 面板：向导窗口的实时小图、「拉出来看」「收回去」

final class PreviewPanel: NSPanel {
    static let size = NSSize(width: 400, height: 336)
    var onPull: (() -> Void)?
    var onBack: (() -> Void)?
    private let body = ToastBody()
    private let head = NSTextField(labelWithString: "")
    private let progress = NSTextField(labelWithString: "")
    private let image = NSImageView()
    private let placeholder = NSTextField(labelWithString: String(localized: "现在没有向导的窗口可看"))
    private let badge = NSTextField(labelWithString: String(localized: "画面暂停"))
    private let note = NSTextField(labelWithString: "")
    private lazy var pullButton = PillButton(title: String(localized: "拉出来看"), style: .primary, target: self, action: #selector(pullTapped))
    private lazy var backButton = PillButton(title: String(localized: "收回去"), style: .secondary, target: self, action: #selector(backTapped))
    /// 小图换了几次（测试用）
    private(set) var imageVersion = 0
    private(set) var look = PreviewLook.none

    init() {
        super.init(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        isFloatingPanel = true
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) - 1)
        becomesKeyOnlyIfNeeded = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        contentView = body
        body.radius = 12
        head.font = .systemFont(ofSize: 13, weight: .semibold)
        head.textColor = GuideTheme.text
        head.lineBreakMode = .byTruncatingTail
        progress.font = .systemFont(ofSize: 11)
        progress.textColor = GuideTheme.secondary
        progress.lineBreakMode = .byTruncatingTail
        image.imageScaling = .scaleProportionallyUpOrDown
        image.wantsLayer = true
        image.layer?.cornerRadius = 6
        image.layer?.masksToBounds = true
        image.layer?.borderWidth = 1
        image.layer?.borderColor = GuideTheme.border.cgColor
        image.layer?.backgroundColor = GuideTheme.track.cgColor
        image.setAccessibilityLabel(String(localized: "向导的窗口的小图"))
        placeholder.font = .systemFont(ofSize: 12)
        placeholder.textColor = GuideTheme.secondary
        placeholder.alignment = .center
        note.font = .systemFont(ofSize: 11)
        note.textColor = GuideTheme.secondary
        note.lineBreakMode = .byTruncatingTail
        badge.font = .systemFont(ofSize: 11, weight: .semibold)
        badge.textColor = .white
        badge.alignment = .center
        badge.wantsLayer = true
        badge.drawsBackground = true
        badge.backgroundColor = NSColor.black.withAlphaComponent(0.62)
        badge.layer?.cornerRadius = 5
        badge.layer?.masksToBounds = true
        badge.isHidden = true
        for b in [pullButton, backButton] {
            b.height = 28
            b.font = .systemFont(ofSize: 13, weight: .medium)
        }
        // 从左上角量：字 16,12；进度 16,34；小图 16,56（368×207）；说明 16,272；按钮 294 那一行
        head.frame = NSRect(x: 16, y: 12, width: 368, height: 18)
        progress.frame = NSRect(x: 16, y: 34, width: 368, height: 14)
        image.frame = NSRect(x: 16, y: 56, width: 368, height: 207)
        placeholder.frame = NSRect(x: 16, y: 150, width: 368, height: 18)
        badge.frame = NSRect(x: 24, y: 64, width: 68, height: 20)
        note.frame = NSRect(x: 16, y: 272, width: 368, height: 14)
        backButton.frame = NSRect(x: 196, y: 294, width: 84, height: 28)
        pullButton.frame = NSRect(x: 288, y: 294, width: 96, height: 28)
        for v in [head, progress, image, placeholder, badge, note, backButton, pullButton] { body.addSubview(v) }
        setAccessibilityLabel(String(localized: "向导的窗口"))
        show(nil, look: .none)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func set(_ s: PreviewStatus) {
        head.stringValue = String(localized: "向导在做：\(s.task)")
        progress.stringValue = s.progress
        if s.window == nil { show(nil, look: .none) }
    }

    /// 小图（nil：这次没截到，留着上一张）和窗口现在什么样
    func show(_ picture: CGImage?, look: PreviewLook) {
        self.look = look
        if look == .none {
            image.image = nil
        } else if let picture {
            image.image = NSImage(cgImage: picture, size: NSSize(width: picture.width, height: picture.height))
            imageVersion += 1
        }
        placeholder.isHidden = look != .none
        badge.isHidden = look != .paused
        pullButton.isEnabled = look != .none && look != .front
        switch look {
        case .none: note.stringValue = String(localized: "向导开了网页就能在这里看到")
        case .front: note.stringValue = String(localized: "向导的窗口在最前面：点「收回去」放回你的窗口后面")
        case .behind: note.stringValue = String(localized: "向导的窗口在你的窗口后面，没挪过")
        case .live: note.stringValue = String(localized: "实时画面：向导的窗口在你的窗口后面，没挪过")
        case .paused: note.stringValue = String(localized: "被挡着：画面不更新，下面的内容要露出来才加载；向导照样在做")
        }
    }

    var titleText: String { head.stringValue }
    var progressText: String { progress.stringValue }
    var noteText: String { note.stringValue }
    /// 一行放得下（测试用）
    var noteFitsForTest: Bool {
        (note.stringValue as NSString).size(withAttributes: [.font: note.font ?? .systemFont(ofSize: 11)]).width <= note.frame.width
    }
    var placeholderShown: Bool { !placeholder.isHidden }
    var pausedShown: Bool { !badge.isHidden }
    var pullEnabled: Bool { pullButton.isEnabled }
    var hasImage: Bool { image.image != nil }
    var pullOnScreen: NSRect { convertToScreen(pullButton.convert(pullButton.bounds, to: nil)) }
    var backOnScreen: NSRect { convertToScreen(backButton.convert(backButton.bounds, to: nil)) }
    func pressPullForTest() { pullTapped() }
    func pressBackForTest() { backTapped() }

    @objc private func pullTapped() { onPull?() }
    @objc private func backTapped() { onBack?() }
}
