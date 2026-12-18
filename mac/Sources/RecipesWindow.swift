import AppKit

// MARK: - 「我的技能」窗口（规格 §4，和 Windows 版一样）：存着的做法（运行 / 定时任务… / 打开文件夹 / 改名 / 删除），
// 提醒和定时（新提醒 / 删除）。「定时任务…」「新提醒」是一个选的框（多久一次、几号 / 周几 / 哪天、几点），不问 AI；
// 下面一个框用一句话加（「每月 3 号早上 9 点跑」「每周五下午 5 点提醒我交周报」）：一次小小的 AI 把这句话变成一个定时，
// 先给你看，点「保存」才存。入口：提问框还没提问时的「我的技能」

/// 点了就跑一段代码的按钮
final class BlockButton: NSButton {
    var run: (() -> Void)?
    convenience init(_ title: String, primary: Bool = false, _ run: @escaping () -> Void) {
        self.init(title: title, target: nil, action: nil)
        self.run = run
        target = self
        action = #selector(fire)
        bezelStyle = .rounded
        controlSize = .regular
        if primary { keyEquivalent = "" ; bezelColor = .controlAccentColor }
    }
    @objc private func fire() { run?() }
}

final class RecipesWindow: NSWindowController, NSWindowDelegate, NSTextFieldDelegate {
    static let shared = RecipesWindow()
    /// 点了「运行」
    var onRun: ((GuideRecipe) -> Void)?

    private let list = NSStackView()
    private let sentence = NSTextField()
    private lazy var addButton = BlockButton(String(localized: "加上")) { [weak self] in self?.addTapped() }
    private let status = NSTextField(wrappingLabelWithString: "")
    private lazy var saveButton = BlockButton(String(localized: "保存"), primary: true) { [weak self] in self?.saveTapped() }
    private lazy var dropButton = BlockButton(String(localized: "不要")) { [weak self] in self?.dropTapped() }
    private lazy var confirmRow = NSStackView(views: [saveButton, dropButton])
    private var pending: ScheduleItem?
    private var parsing: Task<Void, Never>?
    /// 正摆着的「定时任务…」「新提醒」框
    private var picker: SchedulePicker?
    private var pickerAlert: NSAlert?
    /// 测试用：每一行上的按钮（「做法名/按钮上的字」）
    private var rowButtons: [String: BlockButton] = [:]

    private init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 600), styleMask: [.titled, .closable, .resizable, .miniaturizable],
                         backing: .buffered, defer: false)
        w.title = String(localized: "我的技能")
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 520, height: 420)
        super.init(window: w)
        w.delegate = self
        build()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func build() {
        guard let content = window?.contentView else { return }
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 10
        list.edgeInsets = NSEdgeInsets(top: 14, left: 18, bottom: 14, right: 18)
        let doc = FlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        list.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(list)
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.documentView = doc
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let line = NSBox()
        line.boxType = .separator
        line.translatesAutoresizingMaskIntoConstraints = false
        let addLabel = NSTextField(labelWithString: String(localized: "用一句话加提醒或定时任务："))
        addLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        sentence.placeholderString = String(localized: "比如：每周五下午 5 点提醒我交周报；每月 3 号早上 9 点跑「下载账单」")
        sentence.font = .systemFont(ofSize: 14)
        sentence.delegate = self
        sentence.setAccessibilityLabel(String(localized: "用一句话加提醒或定时任务"))
        let addRow = NSStackView(views: [sentence, addButton])
        addRow.spacing = 8
        status.font = .systemFont(ofSize: 12.5)
        status.textColor = .secondaryLabelColor
        status.isHidden = true
        confirmRow.spacing = 8
        confirmRow.isHidden = true
        let bottom = NSStackView(views: [addLabel, addRow, status, confirmRow])
        bottom.orientation = .vertical
        bottom.alignment = .leading
        bottom.spacing = 8
        bottom.edgeInsets = NSEdgeInsets(top: 12, left: 18, bottom: 16, right: 18)
        bottom.translatesAutoresizingMaskIntoConstraints = false
        for v in [scroll, line, bottom] { content.addSubview(v) }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: content.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            line.topAnchor.constraint(equalTo: scroll.bottomAnchor),
            line.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            bottom.topAnchor.constraint(equalTo: line.bottomAnchor),
            bottom.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            bottom.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            bottom.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            addRow.widthAnchor.constraint(equalTo: bottom.widthAnchor, constant: -36),
            status.widthAnchor.constraint(equalTo: bottom.widthAnchor, constant: -36),
            doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            list.topAnchor.constraint(equalTo: doc.topAnchor),
            list.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
            list.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
        ])
    }

    /// 摆出来（变成前台，好让你在框里打字）
    func show() {
        refresh()
        guard let w = window else { return }
        if !w.isVisible { w.center() }
        if Self.quietForTest { w.orderFrontRegardless(); return }
        NSApp.activate()
        showWindow(nil)
        w.makeKeyAndOrderFront(nil)
    }

    func hide() { window?.orderOut(nil) }
    /// 测试用：摆出来但不变成前台（不抢你正在用的窗口）
    static var quietForTest = false

    // MARK: 列表

    private func label(_ s: String, size: CGFloat = 13, bold: Bool = false, gray: Bool = false) -> NSTextField {
        let l = NSTextField(wrappingLabelWithString: s)
        l.font = bold ? .systemFont(ofSize: size, weight: .semibold) : .systemFont(ofSize: size)
        if gray { l.textColor = .secondaryLabelColor }
        l.preferredMaxLayoutWidth = 560
        l.isSelectable = false
        return l
    }

    private func row(_ views: [NSView]) -> NSStackView {
        let r = NSStackView(views: views)
        r.spacing = 6
        r.alignment = .centerY
        return r
    }

    /// 重新摆一遍（做法、定时变了）
    func refresh() {
        for v in list.arrangedSubviews { list.removeArrangedSubview(v); v.removeFromSuperview() }
        rowButtons = [:]
        let recipes = GuideRecipe.all()
        GuideSchedule.shared.load()
        let schedule = GuideSchedule.shared.items
        list.addArrangedSubview(label(String(localized: "技能"), size: 15, bold: true))
        if recipes.isEmpty {
            list.addArrangedSubview(label(String(localized: "还没有技能。做完一件事（帮我做、一起做），结果上点「存成技能」，就会出现在这里；下次照着做，日期这类会自己换。"),
                                          gray: true))
        }
        for r in recipes {
            let box = NSStackView()
            box.orientation = .vertical
            box.alignment = .leading
            box.spacing = 4
            box.addArrangedSubview(label(r.name, size: 13.5, bold: true))
            var sub: [String] = []
            sub.append(r.lastRun.map { String(localized: "上次：\($0)") } ?? String(localized: "还没跑过"))
            let mine = schedule.filter { $0.recipe == r.name }
            if !mine.isEmpty { sub.append(String(localized: "定时任务：") + mine.map(\.whenText).joined(separator: String(localized: "，"))) }
            box.addArrangedSubview(label(sub.joined(separator: " · "), size: 12, gray: true))
            let ps = r.params.filter { $0.rule != "fixed" }
            if !ps.isEmpty {
                box.addArrangedSubview(label(String(localized: "参数：") + ps.map { "\($0.name) = \(RecipeRules.describe($0.rule))" }
                    .joined(separator: String(localized: "，")), size: 12, gray: true))
            }
            var buttons: [NSView] = []
            let actions: [(String, Bool, () -> Void)] = [
                (String(localized: "运行"), true, { [weak self] in self?.runTapped(r) }),
                (String(localized: "定时任务…"), false, { [weak self] in self?.scheduleTapped(r) }),
                (String(localized: "打开文件夹"), false, {
                    if FileManager.default.fileExists(atPath: r.folder.path) { NSWorkspace.shared.open(r.folder) }
                }),
                (String(localized: "改名"), false, { [weak self] in self?.renameTapped(r) }),
                (String(localized: "删除"), false, { [weak self] in self?.deleteTapped(r) }),
            ]
            for (title, primary, run) in actions {
                let b = BlockButton(title, primary: primary, run)
                rowButtons[r.name + "/" + title] = b
                buttons.append(b)
            }
            box.addArrangedSubview(row(buttons))
            list.addArrangedSubview(box)
        }
        let newButton = BlockButton(String(localized: "新提醒")) { [weak self] in self?.newReminderTapped() }
        rowButtons["/新提醒"] = newButton
        let head = row([label(String(localized: "提醒和定时任务"), size: 15, bold: true), newButton])
        list.setCustomSpacing(18, after: list.arrangedSubviews.last ?? head)
        list.addArrangedSubview(head)
        if schedule.isEmpty {
            list.addArrangedSubview(label(String(localized: "还没有提醒、定时任务。在下面用一句话加一个，或者在技能上点「定时任务…」。"), gray: true))
        }
        for it in schedule {
            var text = (it.isReminder ? "⏰ " : "▶ ") + it.describe
            if let n = it.next, !it.paused { text += String(localized: "（下一次：\(GuideFolders.stamp(n, "M-d HH:mm"))）") }
            var views: [NSView] = [label(text, size: 12.5)]
            if it.paused {
                let b = BlockButton(String(localized: "恢复定时任务")) { [weak self] in GuideSchedule.shared.setPaused(it.id, false); self?.refresh() }
                rowButtons[it.id + "/恢复定时任务"] = b
                views.append(b)
            }
            let del = BlockButton(String(localized: "删除")) { [weak self] in GuideSchedule.shared.remove(it.id); self?.refresh() }
            rowButtons[it.id + "/删除"] = del
            views.append(del)
            list.addArrangedSubview(row(views))
        }
    }

    // MARK: 做法上的按钮

    private func runTapped(_ r: GuideRecipe) {
        guideLog.notice("my recipes: run")
        window?.orderOut(nil)
        onRun?(r)
    }

    private func scheduleTapped(_ r: GuideRecipe) { askSchedule(SchedulePicker(recipe: r.name)) }

    private func newReminderTapped() { askSchedule(SchedulePicker(recipe: nil)) }

    /// 「定时任务…」「新提醒」：选多久一次、几号 / 周几 / 哪天、几点（和 Windows 一样，不问 AI）。不对（没写提醒什么、时间过了）就再摆一次
    private func askSchedule(_ form: SchedulePicker, problem: String? = nil) {
        guard let w = window else { return }
        pending = nil
        confirmRow.isHidden = true
        let a = NSAlert()
        a.messageText = form.recipe.map { String(localized: "定时跑「\($0)」") } ?? String(localized: "新提醒")
        if let problem { a.informativeText = problem }
        a.addButton(withTitle: String(localized: "好"))
        a.addButton(withTitle: String(localized: "取消"))
        a.accessoryView = form
        a.layout()
        picker = form
        pickerAlert = a
        a.window.initialFirstResponder = form.firstField
        a.beginSheetModal(for: w) { [weak self] resp in
            guard let self else { return }
            self.picker = nil
            self.pickerAlert = nil
            guard resp == .alertFirstButtonReturn else { return }
            do {
                let it = try form.item(now: GuideSchedule.now)
                GuideSchedule.shared.add(it)
                self.setStatus(String(localized: "加好了：") + it.describe)
                self.refresh()
                guideLog.notice("my recipes: schedule picked (\(it.repeatKind, privacy: .public))")
            } catch {
                // 和 Windows 一样：说哪里不对，框再摆出来（选的都还在）
                DispatchQueue.main.async { self.askSchedule(form, problem: error.localizedDescription) }
            }
        }
    }

    private func renameTapped(_ r: GuideRecipe) {
        guard let w = window else { return }
        let a = NSAlert()
        a.messageText = String(localized: "给「\(r.name)」改个名字")
        a.addButton(withTitle: String(localized: "改名"))
        a.addButton(withTitle: String(localized: "取消"))
        let f = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        f.stringValue = r.name
        a.accessoryView = f
        a.window.initialFirstResponder = f
        a.beginSheetModal(for: w) { [weak self] resp in
            guard resp == .alertFirstButtonReturn else { return }
            let n = f.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !n.isEmpty && n != r.name && !r.rename(to: n) { self?.setStatus(String(localized: "改名没成，再试一次？")) }
            self?.refresh()
        }
    }

    private func deleteTapped(_ r: GuideRecipe) {
        guard let w = window else { return }
        let a = NSAlert()
        a.messageText = String(localized: "把「\(r.name)」放进废纸篓？")
        a.informativeText = String(localized: "整个文件夹（技能、说明、运行记录、成果）都放进废纸篓，可以从废纸篓拿回来。它的定时任务会删掉。")
        a.addButton(withTitle: String(localized: "放进废纸篓"))
        a.addButton(withTitle: String(localized: "取消"))
        a.beginSheetModal(for: w) { [weak self] resp in
            guard resp == .alertFirstButtonReturn else { return }
            do { try r.trash() } catch { self?.setStatus(String(localized: "没删掉：\(error.localizedDescription)")) }
            self?.refresh()
        }
    }

    // MARK: 一句话 → 定时

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        guard control === sentence, sel == #selector(NSResponder.insertNewline(_:)) else { return false }
        // 输入法在拼字时的回车是选字，不是「加上」
        if textView.hasMarkedText() { return false }
        addTapped()
        return true
    }

    private func setStatus(_ s: String) {
        status.stringValue = s
        status.isHidden = s.isEmpty
    }

    private func addTapped() {
        let text = sentence.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { window?.makeFirstResponder(sentence); return }
        parsing?.cancel()
        pending = nil
        confirmRow.isHidden = true
        setStatus(String(localized: "在看这句话…"))
        addButton.isEnabled = false
        let names = GuideRecipe.all().map(\.name)
        parsing = Task { @MainActor [weak self] in
            do {
                let it = try await ScheduleMaker.make(sentence: text, recipes: names)
                guard let self, !Task.isCancelled else { return }
                self.addButton.isEnabled = true
                self.pending = it
                var s = String(localized: "要加的：") + it.describe
                if let n = it.next { s += String(localized: "（下一次：\(GuideFolders.stamp(n, "yyyy-MM-dd HH:mm"))）") }
                self.setStatus(s)
                self.confirmRow.isHidden = false
                guideLog.notice("my recipes: a sentence became a schedule item (\(it.repeatKind, privacy: .public))")
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.addButton.isEnabled = true
                self.setStatus((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
        }
    }

    private func saveTapped() {
        guard let it = pending else { return }
        GuideSchedule.shared.add(it)
        pending = nil
        confirmRow.isHidden = true
        sentence.stringValue = ""
        setStatus(String(localized: "加好了：") + it.describe)
        refresh()
    }

    private func dropTapped() {
        pending = nil
        confirmRow.isHidden = true
        setStatus("")
        window?.makeFirstResponder(sentence)
    }

    // MARK: 测试用

    var textForTest: String {
        func texts(_ v: NSView) -> [String] {
            if let l = v as? NSTextField, !(l.isEditable) { return [l.stringValue] }
            if let b = v as? NSButton { return ["[\(b.title)]"] }
            return v.subviews.flatMap(texts)
        }
        return list.arrangedSubviews.flatMap(texts).joined(separator: " ")
    }
    var statusForTest: String { status.isHidden ? "" : status.stringValue }
    var confirmShownForTest: Bool { !confirmRow.isHidden }
    func pressForTest(_ key: String) { rowButtons[key]?.performClick(nil) }
    func setSentenceForTest(_ s: String) { sentence.stringValue = s }
    func pressAddForTest() { addTapped() }
    func pressSaveForTest() { saveButton.performClick(nil) }
    var isShownForTest: Bool { window?.isVisible ?? false }
    /// 「定时任务…」「新提醒」框：摆着的那个；按「好」/「取消」
    var pickerForTest: SchedulePicker? { picker }
    var pickerProblemForTest: String { pickerAlert?.informativeText ?? "" }
    func endPickerForTest(ok: Bool) {
        guard let a = pickerAlert, let w = window else { return }
        w.endSheet(a.window, returnCode: ok ? .alertFirstButtonReturn : .alertSecondButtonReturn)
    }
    /// 真的点一下（按下、松开排进 App 的事件队列，和系统送来的点击走同一条路；光标不动）：做法那一行的按钮、「新提醒」、框上的「好」「取消」
    func clickForTest(_ key: String) -> Bool { rowButtons[key].map(Self.click) ?? false }
    func clickPickerForTest(ok: Bool) -> Bool {
        guard let a = pickerAlert, a.buttons.count >= 2 else { return false }
        return Self.click(a.buttons[ok ? 0 : 1])
    }
    private static func click(_ v: NSView) -> Bool {
        guard let w = v.window, w.isVisible, !v.isHiddenOrHasHiddenAncestor else { return false }
        let r = w.convertToScreen(v.convert(v.bounds, to: nil))
        return GuidePanel.postClick(NSPoint(x: r.midX, y: r.midY), in: w)
    }
}

// MARK: 「定时任务…」「新提醒」框里的东西（和 Windows 的 ScheduleDialog 一样：多久一次 每月 / 每周 / 每天 / 只一次，
// 每月几号（31 = 月底）/ 周几 / 哪天，几点；新提醒多一个「提醒什么」）

final class SchedulePicker: NSStackView {
    let recipe: String?
    let titleField = NSTextField()
    let repeatPopup = NSPopUpButton()
    let dayPopup = NSPopUpButton()
    private let dayLabel = NSTextField(labelWithString: String(localized: "号（31 = 月底）"))
    let weekdayPopup = NSPopUpButton()
    let datePicker = NSDatePicker()
    let timePicker = NSDatePicker()

    init(recipe: String?) {
        self.recipe = recipe
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 10
        func label(_ s: String) -> NSTextField {
            let l = NSTextField(labelWithString: s)
            l.alignment = .right
            l.widthAnchor.constraint(equalToConstant: 76).isActive = true
            return l
        }
        func line(_ views: [NSView]) -> NSStackView {
            let r = NSStackView(views: views)
            r.spacing = 8
            r.alignment = .centerY
            return r
        }
        if recipe == nil {
            titleField.placeholderString = String(localized: "比如：交周报")
            titleField.widthAnchor.constraint(equalToConstant: 250).isActive = true
            titleField.setAccessibilityLabel(String(localized: "提醒什么"))
            addArrangedSubview(line([label(String(localized: "提醒什么：")), titleField]))
        }
        repeatPopup.addItems(withTitles: [String(localized: "每月"), String(localized: "每周"), String(localized: "每天"), String(localized: "只一次")])
        repeatPopup.target = self
        repeatPopup.action = #selector(sync)
        repeatPopup.setAccessibilityLabel(String(localized: "多久一次"))
        dayPopup.addItems(withTitles: (1...31).map { "\($0)" })
        dayPopup.setAccessibilityLabel(String(localized: "每月几号"))
        weekdayPopup.addItems(withTitles: ScheduleItem.weekdayNames.map { String(localized: "周\($0)") })
        weekdayPopup.setAccessibilityLabel(String(localized: "周几"))
        let today = Calendar.current.startOfDay(for: GuideSchedule.now)
        datePicker.datePickerElements = .yearMonthDay
        datePicker.datePickerStyle = .textFieldAndStepper
        datePicker.minDate = today
        datePicker.dateValue = today
        datePicker.setAccessibilityLabel(String(localized: "哪一天"))
        timePicker.datePickerElements = .hourMinute
        timePicker.datePickerStyle = .textFieldAndStepper
        timePicker.dateValue = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: today) ?? today
        timePicker.setAccessibilityLabel(String(localized: "几点"))
        addArrangedSubview(line([label(String(localized: "多久一次：")), repeatPopup, dayPopup, dayLabel, weekdayPopup, datePicker]))
        addArrangedSubview(line([label(String(localized: "几点：")), timePicker]))
        sync()
        frame = NSRect(x: 0, y: 0, width: 420, height: fittingSize.height)
    }

    required init?(coder: NSCoder) { fatalError() }

    var firstField: NSView { recipe == nil ? titleField : repeatPopup }

    @objc private func sync() {
        let i = repeatPopup.indexOfSelectedItem
        dayPopup.isHidden = i != 0
        dayLabel.isHidden = i != 0
        weekdayPopup.isHidden = i != 1
        datePicker.isHidden = i != 3
    }

    /// 选好的 → 一个定时（没写提醒什么、时间已经过了：throw，说哪里不对）
    func item(now: Date) throws -> ScheduleItem {
        let c = Calendar.current
        return try ScheduleItem.picked(recipe: recipe, title: titleField.stringValue, repeatIndex: repeatPopup.indexOfSelectedItem,
                                       day: dayPopup.indexOfSelectedItem + 1, weekday: weekdayPopup.indexOfSelectedItem + 1, date: datePicker.dateValue,
                                       hour: c.component(.hour, from: timePicker.dateValue), minute: c.component(.minute, from: timePicker.dateValue), now: now)
    }

    /// 测试用：选好（repeatIndex 0 每月、1 每周、2 每天、3 只一次）
    func setForTest(title: String = "", repeatIndex: Int, day: Int = 1, weekday: Int = 1, date: Date? = nil, hour: Int, minute: Int) {
        titleField.stringValue = title
        repeatPopup.selectItem(at: repeatIndex)
        sync()
        dayPopup.selectItem(at: day - 1)
        weekdayPopup.selectItem(at: weekday - 1)
        if let date { datePicker.dateValue = date }
        let base = Calendar.current.startOfDay(for: GuideSchedule.now)
        timePicker.dateValue = Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: base) ?? base
    }
}
