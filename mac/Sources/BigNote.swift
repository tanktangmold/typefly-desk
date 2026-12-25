import AppKit

// MARK: - 做完了，桌面上弹出来的大字
//
// 小飞做完一件事、或者停下来要你动手的时候，屏幕上弹出一块透明底的大字：要做的事、结果、还要你做什么。
// 离得远、正在看别的窗口也看得见；后面的桌面透得过来。不抢前台、不进截图（截图只拍任务窗口）。
// 点一下：打开那件事（任务的窗口和提问框）去处理；点 ×、按 Esc、开始下一件事就收起。
// 还要你做什么的，一直留到你处理；已经做完、不用你管的，你看了十几秒它自己淡出（你不在电脑前时不收）。

@MainActor final class BigNote {
    static let shared = BigNote()

    /// goal：要做的事；title：最大的那几个字（做完了 / 停下来了）；result：结果；todo：还要你做什么（没有就空着）
    struct Words: Equatable {
        var goal = "", title = "", result = "", todo = ""
        var goalLabel = "", resultLabel = "", todoLabel = "", hint = ""
    }

    static var on: Bool {
        get { onForTest ?? (UserDefaults.standard.object(forKey: "bigNote") as? Bool ?? true) }
        set { UserDefaults.standard.set(newValue, forKey: "bigNote"); if !newValue { shared.hide() } }
    }
    static var onForTest: Bool?
    /// 测试用：不真的摆出来，只记下写了什么
    static var invisibleForTest = false
    private(set) var words: Words?
    /// 点了大字：去处理那件事
    var onOpen: (() -> Void)?
    private var panel: NSPanel?
    private var timer: Timer?
    private var seen = 0
    static let seconds = 15

    func show(_ w: Words, on screen: NSScreen, avoiding: [NSRect]) {
        guard Self.on else { return }
        hide()
        words = w
        guard !Self.invisibleForTest, !GuidePanel.invisibleForTest else { return }
        let view = BigNoteView(w, width: Self.width(on: screen))
        view.onClick = { [weak self] in self?.open() }
        view.onClose = { [weak self] in self?.hide() }
        let size = view.fittingSize
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        // 在普通窗口上面，在小飞自己的提问框、圈和指针下面
        p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) - 2)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.becomesKeyOnlyIfNeeded = true
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.contentView = view
        p.setFrame(Self.place(size, in: screen.visibleFrame, avoiding: avoiding), display: true)
        p.setAccessibilityLabel([w.title, w.result, w.todo].filter { !$0.isEmpty }.joined(separator: " "))
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        p.alphaValue = still ? 1 : 0
        p.orderFrontRegardless()
        if !still { NSAnimationContext.runAnimationGroup { $0.duration = 0.18; p.animator().alphaValue = 1 } }
        panel = p
        seen = 0
        guard w.todo.isEmpty else { return }   // 要你动手的不自己收
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
    }

    func open() {
        hide()
        onOpen?()
    }

    func hide() {
        words = nil
        timer?.invalidate()
        timer = nil
        guard let p = panel else { return }
        panel = nil
        p.orderOut(nil)
    }

    /// 你在动鼠标、键盘才算看到了；人不在就一直留着。鼠标停在上面时不收
    private func tick() {
        guard let p = panel else { return }
        if p.frame.contains(NSEvent.mouseLocation) { return }
        let idle = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: ~0)!)
        if idle < 4 { seen += 1 }
        guard seen >= Self.seconds else { return }
        timer?.invalidate()
        timer = nil
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.4; p.animator().alphaValue = 0 }, completionHandler: { [weak self] in
            MainActor.assumeIsolated { if self?.panel === p { self?.hide() } }
        })
    }

    static func width(on screen: NSScreen) -> CGFloat { min(max(screen.visibleFrame.width * 0.56, 520), 960) }

    /// 靠下正中间；挡着圈出来的东西、提问框时换个地方：中间、上面。都挡着就挑挡得最少的
    static func place(_ size: NSSize, in v: NSRect, avoiding: [NSRect]) -> NSRect {
        let x = round(v.midX - size.width / 2)
        let spots = [v.minY + 48, v.midY - size.height / 2, v.maxY - size.height - 32].map {
            NSRect(x: x, y: round(max(v.minY, min($0, v.maxY - size.height))), width: size.width, height: size.height)
        }
        func covered(_ r: NSRect) -> CGFloat {
            avoiding.reduce(0) { let i = $1.insetBy(dx: -12, dy: -12).intersection(r); return $0 + (i.isNull ? 0 : i.width * i.height) }
        }
        return spots.enumerated().min { (covered($0.element), $0.offset) < (covered($1.element), $1.offset) }!.element
    }
}

/// 透明底（后面的桌面透得过来，压暗一点，白字在什么桌面上都看得清）：上面小字写要做的事，最大的字写做完没有，下面写结果和还要你做什么
final class BigNoteView: NSView {
    var onClick: (() -> Void)?
    var onClose: (() -> Void)?
    private let stack = NSStackView()
    private let glass = NSVisualEffectView(), shade = NSView(), close = NSButton()
    static let radius: CGFloat = 24
    /// 压多暗：纯白的窗口在后面时，小字也还有 4.5:1 以上的对比（--bignote-test 量的）
    static let dark: CGFloat = 0.4

    init(_ w: BigNote.Words, width: CGFloat) {
        super.init(frame: .zero)
        appearance = NSAppearance(named: .darkAqua)
        glass.material = .hudWindow
        glass.blendingMode = .behindWindow
        glass.state = .active
        let r = Self.radius
        let mask = NSImage(size: NSSize(width: r * 2 + 1, height: r * 2 + 1), flipped: false) { NSBezierPath(roundedRect: $0, xRadius: r, yRadius: r).fill(); return true }
        mask.capInsets = NSEdgeInsets(top: r, left: r, bottom: r, right: r)
        mask.resizingMode = .stretch
        glass.maskImage = mask
        shade.wantsLayer = true
        shade.layer?.backgroundColor = NSColor.black.withAlphaComponent(Self.dark).cgColor
        shade.layer?.cornerRadius = r
        shade.layer?.borderWidth = 1
        shade.layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor   // 桌面也是黑的时候看得出边
        for v in [glass, shade] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
            NSLayoutConstraint.activate([v.leadingAnchor.constraint(equalTo: leadingAnchor), v.trailingAnchor.constraint(equalTo: trailingAnchor),
                                         v.topAnchor.constraint(equalTo: topAnchor), v.bottomAnchor.constraint(equalTo: bottomAnchor)])
        }
        let pad: CGFloat = 36, inner = width - pad * 2
        func text(_ s: String, _ size: CGFloat, _ weight: NSFont.Weight, lines: Int, dim: Bool = false) -> NSTextField {
            let t = NSTextField(wrappingLabelWithString: s)
            t.font = .systemFont(ofSize: size, weight: weight)
            t.textColor = dim ? NSColor.white.withAlphaComponent(0.85) : .white
            t.maximumNumberOfLines = lines
            t.cell?.truncatesLastVisibleLine = true
            t.isSelectable = false
            t.preferredMaxLayoutWidth = inner
            t.setContentCompressionResistancePriority(.required, for: .vertical)
            t.widthAnchor.constraint(equalToConstant: inner).isActive = true
            return t
        }
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        func add(_ views: [NSView], after gap: CGFloat) {
            if let last = stack.arrangedSubviews.last { stack.setCustomSpacing(gap, after: last) }
            views.forEach(stack.addArrangedSubview)
        }
        if !w.goal.isEmpty { add([text(w.goalLabel, 15, .medium, lines: 1, dim: true), text(w.goal, 24, .medium, lines: 2)], after: 0) }
        add([text(w.title, 52, .heavy, lines: 2)], after: 18)
        if !w.result.isEmpty { add([text(w.resultLabel, 15, .medium, lines: 1, dim: true), text(w.result, 30, .semibold, lines: 4)], after: 14) }
        if !w.todo.isEmpty { add([text(w.todoLabel, 15, .medium, lines: 1, dim: true), text(w.todo, 30, .semibold, lines: 4)], after: 18) }
        add([text(w.hint, 14, .regular, lines: 1, dim: true)], after: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 30), stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -26),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad), stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -pad),
        ])
        close.isBordered = false
        close.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: String(localized: "关闭"))?.withSymbolConfiguration(.init(pointSize: 15, weight: .semibold))
        close.contentTintColor = NSColor.white.withAlphaComponent(0.85)
        close.target = self
        close.action = #selector(closeTapped)
        close.translatesAutoresizingMaskIntoConstraints = false
        addSubview(close)
        NSLayoutConstraint.activate([
            close.topAnchor.constraint(equalTo: topAnchor, constant: 10), close.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            close.widthAnchor.constraint(equalToConstant: 28), close.heightAnchor.constraint(equalToConstant: 28),
        ])
        layoutSubtreeIfNeeded()
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func closeTapped() { onClose?() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard frame.contains(point) else { return nil }
        let p = superview.map { convert(point, from: $0) } ?? point
        return close.frame.insetBy(dx: -8, dy: -8).contains(p) ? close : self
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() } }
    override func mouseDown(with event: NSEvent) {}
    override func accessibilityPerformPress() -> Bool { onClick?(); return true }
}
