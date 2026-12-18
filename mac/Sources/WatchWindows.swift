import AppKit

// MARK: - 看我做的横条（和 Windows 0.6.3 的 WatchBar 一样）：屏幕最上面「● 正在记：第 n 步  ■ 停止  取消」。
// 不抢你的键盘焦点，一直在最上面，可以拖开

final class WatchBar: NSPanel {
    var onStop: (() -> Void)?
    var onCancel: (() -> Void)?
    private let status = NSTextField(labelWithString: "")
    private let last = NSTextField(labelWithString: "")
    private(set) lazy var stopButton = BarButton(String(localized: "■ 停止"), fill: NSColor(srgbRed: 200 / 255, green: 55 / 255, blue: 55 / 255, alpha: 1)) {
        [weak self] in self?.onStop?()
    }
    private(set) lazy var cancelButton = BarButton(String(localized: "取消"), fill: NSColor(srgbRed: 56 / 255, green: 56 / 255, blue: 62 / 255, alpha: 1)) {
        [weak self] in self?.onCancel?()
    }

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 520, height: 50), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .statusBar
        hidesOnDeactivate = false
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        appearance = NSAppearance(named: .darkAqua)
        title = String(localized: "看我做")

        let bg = NSView()
        bg.wantsLayer = true
        bg.layer?.backgroundColor = NSColor(srgbRed: 32 / 255, green: 32 / 255, blue: 36 / 255, alpha: 0.97).cgColor
        bg.layer?.cornerRadius = 12
        bg.layer?.borderWidth = 1
        bg.layer?.borderColor = NSColor(white: 1, alpha: 0.12).cgColor
        contentView = bg

        status.font = .systemFont(ofSize: 13, weight: .semibold)
        status.textColor = NSColor(srgbRed: 1, green: 95 / 255, blue: 95 / 255, alpha: 1)
        status.stringValue = String(localized: "● 正在记：第 \(0) 步")
        last.font = .systemFont(ofSize: 11)
        last.textColor = NSColor(srgbRed: 200 / 255, green: 200 / 255, blue: 205 / 255, alpha: 1)
        last.lineBreakMode = .byTruncatingTail
        last.maximumNumberOfLines = 1
        last.stringValue = String(localized: "你自己做一遍；做完点「停止」。密码、验证码不会记下来。")
        last.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let texts = NSStackView(views: [status, last])
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = 1
        texts.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [texts, stopButton, cancelButton])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.edgeInsets = NSEdgeInsets(top: 0, left: 14, bottom: 0, right: 9)
        row.setHuggingPriority(.defaultLow, for: .horizontal)
        row.translatesAutoresizingMaskIntoConstraints = false
        bg.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: bg.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: bg.trailingAnchor),
            row.topAnchor.constraint(equalTo: bg.topAnchor),
            row.bottomAnchor.constraint(equalTo: bg.bottomAnchor),
            stopButton.widthAnchor.constraint(equalToConstant: 80),
            cancelButton.widthAnchor.constraint(equalToConstant: 68),
            stopButton.heightAnchor.constraint(equalToConstant: 32),
            cancelButton.heightAnchor.constraint(equalToConstant: 32),
        ])
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// 摆在有菜单栏的那块屏幕最上面、正中（菜单栏下面 6 点）
    func present() {
        if let vf = (NSScreen.screens.first ?? NSScreen.main)?.visibleFrame {
            setFrameOrigin(NSPoint(x: (vf.midX - frame.width / 2).rounded(), y: vf.maxY - frame.height - 6))
        }
        orderFrontRegardless()
    }

    func show(steps: Int, say: String) {
        status.stringValue = String(localized: "● 正在记：第 \(steps) 步")
        if !say.isEmpty { last.stringValue = String(localized: "刚记下：\(say)") }
    }

    var statusForTest: String { status.stringValue }
    var lastForTest: String { last.stringValue }
}

/// 横条上的按钮：自己画底色；点第一下就算（横条不抢焦点，不用先点一下窗口）
final class BarButton: NSButton {
    var run: (() -> Void)?

    init(_ title: String, fill: NSColor, _ run: @escaping () -> Void) {
        self.run = run
        super.init(frame: .zero)
        isBordered = false
        wantsLayer = true
        layer?.backgroundColor = fill.cgColor
        layer?.cornerRadius = 7
        layer?.borderWidth = 1
        layer?.borderColor = NSColor(srgbRed: 90 / 255, green: 90 / 255, blue: 96 / 255, alpha: 1).cgColor
        attributedTitle = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium),
                                                                        .foregroundColor: NSColor.white])
        target = self
        action = #selector(fire)
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityLabel(title)
    }

    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    @objc private func fire() { run?() }
}

// MARK: - 看我做停下以后（和 Windows 的 WatchReview 一样）：看一眼记下的步骤（可以删、改说法），哪些值下次会变，起个名字存成技能。
// 存的时候不问 AI

final class WatchReview: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private var actions: [WatchAction]
    private let now: Date
    private let app: String, windowTitle: String, startURL: String, bundleID: String
    /// 存好了的做法（nil：没存）
    private(set) var saved: GuideRecipe?
    /// 窗口关了（存了：做法；不存：nil）
    var onDone: ((GuideRecipe?) -> Void)?
    /// 测试用：不弹出来问（「不存这些步骤？」直接算不存；该说的话记在 problemForTest）
    var quietForTest = false
    private(set) var problemForTest = ""

    private var decided = false, doneCalled = false
    private let header = NSTextField(wrappingLabelWithString: "")
    private let table = NSTableView()
    private let valuesList = NSStackView()
    private let nameField = NSTextField()
    private var pickers: [String: (pop: NSPopUpButton, rules: [String])] = [:]
    private lazy var deleteButton = BlockButton(String(localized: "删掉这步")) { [weak self] in self?.deleteSelected() }
    private lazy var renameButton = BlockButton(String(localized: "改说法…")) { [weak self] in self?.renameSelected() }
    private lazy var saveButton = BlockButton(String(localized: "存成技能"), primary: true) { [weak self] in self?.save() }
    private lazy var discardButton = BlockButton(String(localized: "不存")) { [weak self] in self?.discardTapped() }

    init(actions: [WatchAction], now: Date, suggestedName: String, app: String = "", window: String = "", startURL: String = "",
         bundleID: String = "") {
        self.actions = actions
        self.now = now
        self.app = app
        self.windowTitle = window
        self.startURL = startURL
        self.bundleID = bundleID
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 660, height: 600), styleMask: [.titled, .closable, .resizable, .miniaturizable],
                         backing: .buffered, defer: false)
        w.title = String(localized: "看我做 · 存成技能")
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 560, height: 520)
        w.level = .floating
        super.init(window: w)
        w.delegate = self
        makeLayout(suggestedName)
        fill()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func makeLayout(_ suggestedName: String) {
        guard let content = window?.contentView else { return }
        header.font = .systemFont(ofSize: 13.5, weight: .semibold)

        let n = NSTableColumn(identifier: .init("n"))
        n.title = "#"
        n.width = 34
        n.minWidth = 28
        n.maxWidth = 60
        let say = NSTableColumn(identifier: .init("say"))
        say.title = String(localized: "做什么")
        say.resizingMask = .autoresizingMask
        table.addTableColumn(n)
        table.addTableColumn(say)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = false
        table.rowHeight = 22
        table.style = .fullWidth
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(doubleClicked)
        table.setAccessibilityLabel(String(localized: "记下的步骤"))
        let tableScroll = NSScrollView()
        tableScroll.documentView = table
        tableScroll.hasVerticalScroller = true
        tableScroll.autohidesScrollers = true
        tableScroll.borderType = .bezelBorder

        let stepButtons = NSStackView(views: [deleteButton, renameButton])
        stepButtons.spacing = 8

        let valuesTitle = NSTextField(wrappingLabelWithString: String(localized: "下次再做时，这些值变不变？（比如上个月的账单：选「上个月」，12 月跑就是 11 月）"))
        valuesTitle.font = .systemFont(ofSize: 13)
        valuesList.orientation = .vertical
        valuesList.alignment = .leading
        valuesList.spacing = 6
        valuesList.edgeInsets = NSEdgeInsets(top: 6, left: 8, bottom: 6, right: 8)
        valuesList.translatesAutoresizingMaskIntoConstraints = false
        let doc = FlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(valuesList)
        let valuesScroll = NSScrollView()
        valuesScroll.documentView = doc
        valuesScroll.hasVerticalScroller = true
        valuesScroll.autohidesScrollers = true
        valuesScroll.borderType = .bezelBorder
        valuesScroll.drawsBackground = false

        let nameLabel = NSTextField(labelWithString: String(localized: "名字："))
        nameField.stringValue = suggestedName
        nameField.font = .systemFont(ofSize: 13.5)
        nameField.setAccessibilityLabel(String(localized: "技能的名字"))
        let nameRow = NSStackView(views: [nameLabel, nameField])
        nameRow.spacing = 6
        nameRow.alignment = .firstBaseline

        saveButton.keyEquivalent = "\r"
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let bottom = NSStackView(views: [spacer, saveButton, discardButton])
        bottom.spacing = 8

        let stack = NSStackView(views: [header, tableScroll, stepButtons, valuesTitle, valuesScroll, nameRow, bottom])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.distribution = .fill
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        stack.setCustomSpacing(14, after: stepButtons)
        stack.setCustomSpacing(14, after: valuesScroll)
        stack.translatesAutoresizingMaskIntoConstraints = false
        for v in [header, stepButtons, valuesTitle, nameRow, bottom] as [NSView] {
            v.setContentHuggingPriority(.defaultHigh, for: .vertical)
            v.setContentCompressionResistancePriority(.required, for: .vertical)
        }
        for v in [tableScroll, valuesScroll] { v.setContentHuggingPriority(.init(200), for: .vertical) }
        content.addSubview(stack)
        let ratio = tableScroll.heightAnchor.constraint(equalTo: valuesScroll.heightAnchor, multiplier: 1.6)
        ratio.priority = .defaultLow
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            header.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32),
            valuesTitle.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32),
            tableScroll.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32),
            valuesScroll.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32),
            bottom.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32),
            tableScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 150),
            valuesScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 90),
            ratio,
            nameField.widthAnchor.constraint(equalToConstant: 300),
            doc.widthAnchor.constraint(equalTo: valuesScroll.contentView.widthAnchor),
            valuesList.topAnchor.constraint(equalTo: doc.topAnchor),
            valuesList.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            valuesList.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
            valuesList.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
        ])
    }

    /// 步骤、会变的值摆上去（已经选好的变法留着）
    private func fill() {
        header.stringValue = String(localized: "记下了 \(actions.count) 步。看一眼，不对的删掉；灰色的那几步每次轮到你自己做。")
        let selected = table.selectedRow
        table.reloadData()
        if selected >= 0, !actions.isEmpty { table.selectRowIndexes([min(selected, actions.count - 1)], byExtendingSelection: false) }
        let chosen = pickers.mapValues { rule(of: $0) }
        for v in valuesList.arrangedSubviews { valuesList.removeArrangedSubview(v); v.removeFromSuperview() }
        pickers = [:]
        let cands = WatchRecipe.candidates(actions, now: now)
        if cands.isEmpty {
            let none = NSTextField(wrappingLabelWithString: String(localized: "（没有日期、月份这类会变的值；填的字都按这次的来。）"))
            none.textColor = .secondaryLabelColor
            none.preferredMaxLayoutWidth = 560
            valuesList.addArrangedSubview(none)
        }
        for c in cands {
            let place = c.place.count > 16 ? String(c.place.prefix(16)) + "…" : c.place
            let shown = c.value.count > 24 ? String(c.value.prefix(24)) + "…" : c.value
            let label = NSTextField(wrappingLabelWithString: String(localized: "「\(shown)」\(place.isEmpty ? "" : String(localized: "（在「\(place)」）"))"))
            label.preferredMaxLayoutWidth = 340
            let pop = NSPopUpButton(frame: .zero, pullsDown: false)
            let rules = WatchRecipe.rulesFor(c.kind)
            pop.addItems(withTitles: rules.map { RecipeRules.describe($0) + ($0 == c.rule && $0 != "fixed" ? String(localized: "（猜的）") : "") })
            pop.selectItem(at: max(0, rules.firstIndex(of: chosen[c.value] ?? c.rule) ?? 0))
            pop.setAccessibilityLabel(String(localized: "「\(shown)」下次怎么变"))
            pop.widthAnchor.constraint(equalToConstant: 200).isActive = true
            let row = NSStackView(views: [label, pop])
            row.spacing = 12
            row.alignment = .centerY
            label.widthAnchor.constraint(equalToConstant: 340).isActive = true
            valuesList.addArrangedSubview(row)
            pickers[c.value] = (pop, rules)
        }
    }

    private func rule(of p: (pop: NSPopUpButton, rules: [String])) -> String {
        let i = p.pop.indexOfSelectedItem
        return i >= 0 && i < p.rules.count ? p.rules[i] : "fixed"
    }

    func rules() -> [String: String] { pickers.mapValues { rule(of: $0) } }

    func build(_ name: String) -> GuideRecipe {
        WatchRecipe.build(name: name, actions: actions, rules: rules(), now: now, app: app, window: windowTitle, startURL: startURL, bundleID: bundleID)
    }

    // MARK: 摆出来、关掉

    func show() {
        guard let w = window else { return }
        w.center()
        if quietForTest { w.orderFrontRegardless(); return }
        NSApp.activate()
        showWindow(nil)
        w.makeKeyAndOrderFront(nil)
        w.makeFirstResponder(nameField)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if decided || actions.isEmpty || quietForTest { return true }
        discardTapped()
        return false
    }

    func windowWillClose(_ notification: Notification) {
        guard !doneCalled else { return }
        doneCalled = true
        if saved == nil { guideLog.notice("watch: not saved") }
        onDone?(saved)
    }

    // MARK: 按钮

    private func deleteSelected() {
        let i = table.selectedRow
        guard i >= 0, i < actions.count else { return }
        actions.remove(at: i)
        fill()
    }

    @objc private func doubleClicked() { if table.clickedRow >= 0 { renameSelected() } }

    private func renameSelected() {
        let i = table.selectedRow
        guard i >= 0, i < actions.count, let w = window else { return }
        let a = NSAlert()
        a.messageText = String(localized: "这一步怎么说：")
        a.addButton(withTitle: String(localized: "好"))
        a.addButton(withTitle: String(localized: "取消"))
        let f = NSTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 24))
        f.stringValue = actions[i].say
        a.accessoryView = f
        a.window.initialFirstResponder = f
        a.beginSheetModal(for: w) { [weak self] resp in
            guard resp == .alertFirstButtonReturn, let self, i < self.actions.count else { return }
            let s = f.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !s.isEmpty { self.actions[i].say = s; self.fill() }
        }
    }

    private func discardTapped() {
        guard let w = window, !quietForTest else { decided = true; close(); return }
        let a = NSAlert()
        a.messageText = String(localized: "不存这些步骤？")
        a.addButton(withTitle: String(localized: "不存"))
        a.addButton(withTitle: String(localized: "取消"))
        a.beginSheetModal(for: w) { [weak self] resp in
            guard resp == .alertFirstButtonReturn, let self else { return }
            self.decided = true
            self.close()
        }
    }

    private func tell(_ text: String) {
        problemForTest = text
        guard let w = window, !quietForTest else { return }
        let a = NSAlert()
        a.messageText = text
        a.addButton(withTitle: String(localized: "好"))
        a.beginSheetModal(for: w)
    }

    private func save() {
        let n = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if n.isEmpty { tell(String(localized: "起个名字吧，比如「下载上个月的账单」。")); return }
        if actions.isEmpty { tell(String(localized: "没有步骤了。")); return }
        let r = build(GuideRecipe.uniqueName(n))
        do {
            try r.save()
        } catch {
            tell(String(localized: "没存成：\(error.localizedDescription)"))
            return
        }
        saved = r
        guideLog.notice("watch: saved as a recipe (\(r.steps.count) steps, \(r.steps.filter(\.manual).count) yours, \(r.params.count) params)")
        decided = true
        close()
    }

    // MARK: 表格

    func numberOfRows(in tableView: NSTableView) -> Int { actions.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = tableColumn?.identifier ?? .init("say")
        let cell: NSTableCellView
        if let c = tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView {
            cell = c
        } else {
            cell = NSTableCellView()
            cell.identifier = id
            let t = NSTextField(labelWithString: "")
            t.lineBreakMode = .byTruncatingTail
            t.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(t)
            cell.textField = t
            NSLayoutConstraint.activate([
                t.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 3),
                t.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -3),
                t.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
        }
        guard row < actions.count else { return cell }
        let a = actions[row]
        cell.textField?.stringValue = id.rawValue == "n" ? "\(row + 1)" : a.say
        cell.textField?.textColor = a.manual ? .secondaryLabelColor : .labelColor
        cell.toolTip = id.rawValue == "n" ? nil : a.say
        return cell
    }

    // MARK: 测试用

    var stepsForTest: [String] { actions.map(\.say) }
    var headerForTest: String { header.stringValue }
    var nameForTest: String { nameField.stringValue }
    var valueRowsForTest: [String] { Array(pickers.keys).sorted() }
    func setRuleForTest(_ value: String, _ rule: String) {
        if let p = pickers[value], let i = p.rules.firstIndex(of: rule) { p.pop.selectItem(at: i) }
    }
    func ruleForTest(_ value: String) -> String { pickers[value].map { rule(of: $0) } ?? "" }
    func saveForTest(_ name: String) {
        nameField.stringValue = name
        save()
    }
    func selectForTest(_ row: Int) { table.selectRowIndexes([row], byExtendingSelection: false) }
    func deleteForTest() { deleteSelected() }
    var saveButtonForTest: NSButton { saveButton }
    var discardButtonForTest: NSButton { discardButton }
    var deleteButtonForTest: NSButton { deleteButton }
    /// 某一行在屏幕上的位置（真的点它用）
    func rowRectForTest(_ row: Int) -> NSRect? {
        guard row < actions.count, let w = window else { return nil }
        return w.convertToScreen(table.convert(table.rect(ofRow: row), to: nil))
    }
}
