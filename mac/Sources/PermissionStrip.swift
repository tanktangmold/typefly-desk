import AppKit

// MARK: - 系统设置旁边的提示条
//
// 打开权限时（屏幕录制、辅助功能），系统设置那一页旁边浮一条提示：左边是向导自己的图标，按住拖进系统设置的列表，
// 就把向导加进去了（拖出去的是 Typefly Desk.app 这个文件）；右边两行字说现在怎么做。
// 已经在列表里、只是开关没开：说「把我右边的开关打开」，开关另外圈出来。
// 它不抢前台（不是前台窗口也拖得动），系统设置不在最前面时藏起来，设置窗口挪了它跟着挪。

final class PermissionStrip: NSPanel {
    /// 摆在设置窗口的哪一边
    enum Side: Equatable { case right, left, below, inside }
    /// 要你做什么：拖进列表、把开关打开、看不出来在不在列表里（两样都说）
    enum Mode: Equatable { case drag, switchOn, unknown }

    static let size = NSSize(width: 340, height: 84)

    private let icon = DragIconView()
    private let titleLabel = NSTextField(wrappingLabelWithString: "")
    private let subLabel = NSTextField(wrappingLabelWithString: "")
    private(set) var side: Side = .right
    private(set) var mode: Mode = .unknown
    /// 测试用：上面写着什么
    var text: String { titleLabel.stringValue + " / " + subLabel.stringValue }

    init() {
        super.init(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .floating
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        // 和提问框一样的深色底（不透明）：浮在系统设置的白底旁边也看得清
        let bg = NSView(frame: NSRect(origin: .zero, size: Self.size))
        bg.appearance = NSAppearance(named: .darkAqua)
        bg.wantsLayer = true
        bg.layer?.backgroundColor = NSColor(white: 0.07, alpha: 0.97).cgColor
        bg.layer?.cornerRadius = 14
        bg.layer?.masksToBounds = true
        bg.layer?.borderWidth = 1.5
        bg.layer?.borderColor = guidePurple.cgColor
        contentView = bg

        titleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        titleLabel.textColor = .white
        subLabel.font = .systemFont(ofSize: 12)
        subLabel.textColor = NSColor.white.withAlphaComponent(0.75)
        for l in [titleLabel, subLabel] {
            l.preferredMaxLayoutWidth = Self.size.width - 48 - 12 * 3
            l.isSelectable = false
        }
        let texts = NSStackView(views: [titleLabel, subLabel])
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = 3
        let row = NSStackView(views: [icon, texts])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 12
        row.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
        row.translatesAutoresizingMaskIntoConstraints = false
        bg.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: bg.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: bg.trailingAnchor),
            row.topAnchor.constraint(equalTo: bg.topAnchor),
            row.bottomAnchor.constraint(equalTo: bg.bottomAnchor),
            icon.widthAnchor.constraint(equalToConstant: 48),
            icon.heightAnchor.constraint(equalToConstant: 48),
        ])
        setAccessibilityRole(.group)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// 摆在设置窗口 w 旁边（AppKit 全局坐标）：右边放得下就放右边，不然左边，再不然下面，都不行就放进窗口里的右下角
    static func place(size: NSSize, beside w: NSRect, screen: NSRect) -> (origin: NSPoint, side: Side) {
        let gap: CGFloat = 12
        let y = min(max(w.midY - size.height / 2, screen.minY + 8), screen.maxY - size.height - 8)
        if w.maxX + gap + size.width <= screen.maxX - 8 { return (NSPoint(x: w.maxX + gap, y: y), .right) }
        if w.minX - gap - size.width >= screen.minX + 8 { return (NSPoint(x: w.minX - gap - size.width, y: y), .left) }
        let x = min(max(w.midX - size.width / 2, screen.minX + 8), screen.maxX - size.width - 8)
        if w.minY - gap - size.height >= screen.minY + 8 { return (NSPoint(x: x, y: w.minY - gap - size.height), .below) }
        return (NSPoint(x: w.maxX - size.width - 16, y: w.minY + 16), .inside)
    }

    /// 上面的两行字。list：系统设置那一页的列表叫什么；drag：这一页能不能把图标拖进去（麦克风那一页不能）
    static func texts(mode: Mode, side: Side, list: String, drag: Bool) -> (title: String, sub: String) {
        let toward: String
        switch side {
        case .right: toward = String(localized: "左边")
        case .left: toward = String(localized: "右边")
        case .below: toward = String(localized: "上面")
        case .inside: toward = ""
        }
        switch mode {
        case .switchOn:
            return (String(localized: "我在列表里了：把我右边的开关打开"),
                    String(localized: "开关已经圈出来了。系统要指纹或密码时，你自己来。"))
        case .drag where drag:
            return (String(localized: "按住我的图标，拖进\(toward)「\(list)」列表"),
                    String(localized: "放进去以后，看一眼我右边的开关开着没有。"))
        case .drag, .unknown:
            return (String(localized: "在\(toward)「\(list)」列表里找到我，打开右边的开关"),
                    drag ? String(localized: "列表里没有我？按住这个图标拖进去。") : String(localized: "系统要指纹或密码时，你自己来。"))
        }
    }

    /// 摆出来（或者跟着设置窗口挪、换字）
    func show(beside w: NSRect, mode: Mode, list: String, drag: Bool) {
        let screen = NSScreen.screens.first { $0.frame.intersects(w) }?.visibleFrame ?? NSScreen.main?.visibleFrame ?? w
        let (origin, side) = Self.place(size: Self.size, beside: w, screen: screen)
        self.side = side
        self.mode = mode
        let t = Self.texts(mode: mode, side: side, list: list, drag: drag)
        titleLabel.stringValue = t.title
        subLabel.stringValue = t.sub
        subLabel.isHidden = t.sub.isEmpty
        icon.dragEnabled = drag
        icon.toolTip = drag ? String(localized: "按住拖进系统设置的列表") : nil
        setAccessibilityLabel(t.title)
        let f = NSRect(origin: origin, size: Self.size)
        if frame != f { setFrame(f, display: true) }
        if !isVisible { orderFrontRegardless() }
    }

    func hide() {
        if isVisible { orderOut(nil) }
    }
}

/// 向导的图标：按住拖出去，拖的是 Typefly Desk.app 这个文件（放进系统设置的权限列表，就把向导加进去了）
final class DragIconView: NSView, NSDraggingSource {
    var fileURL: URL = Bundle.main.bundleURL
    var image: NSImage = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
    var dragEnabled = true { didSet { window?.invalidateCursorRects(for: self) } }

    override var intrinsicContentSize: NSSize { NSSize(width: 48, height: 48) }
    override func draw(_ dirtyRect: NSRect) { image.draw(in: bounds) }
    // 提示条不是前台窗口：第一下按住就能拖
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { if dragEnabled { addCursorRect(bounds, cursor: .openHand) } }
    override func mouseDown(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) {
        guard dragEnabled else { return }
        guideLog.notice("setup: icon dragged")
        beginDraggingSession(with: [draggingItem()], event: event, source: self)
    }

    /// 拖出去的那一个（测试也看这个）：Typefly Desk.app 的文件地址
    func draggingItem() -> NSDraggingItem {
        let item = NSDraggingItem(pasteboardWriter: fileURL as NSURL)
        // 大小是 0 的话 AppKit 会抛异常（还没摆好的时候）：用图标本来的大小
        let frame = bounds.width >= 1 && bounds.height >= 1 ? bounds : NSRect(origin: .zero, size: intrinsicContentSize)
        item.setDraggingFrame(frame, contents: image)
        return item
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy, .link, .generic] : []
    }
}
