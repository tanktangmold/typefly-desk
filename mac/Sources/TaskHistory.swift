import AppKit

// MARK: - 「历史记录」（0.9.18）：向导做成的每个任务一条记录（你让它做了什么、什么时候、在哪个 App、做了哪几步、改了什么），
// 在一个窗口里看、搜、删，不用去文件夹里一个个打开文件。只存做成的：取消、结束、停下、关掉的、自己检查说「可能没做完」的不存
// （TaskRecord.keeps）。记录只在这台 Mac 上（guide-tasks/年-月.jsonl），密码、验证码、卡号不记。入口：提问框还没提问时的「历史记录」

/// 一条做成的任务（从 guide-tasks 里读出来的一行）
struct TaskHistoryEntry {
    let file: URL
    let line: String
    let time: Date?
    let goal: String
    let mode: String
    let app: String
    let steps: [String]
    let changes: [String]
    let seconds: Double
    let score: Int
    let reason: String
    /// 你给它起的名字（空：没起）。说这个名字，小飞就照「要做的事」再做一遍
    var name = ""
    /// 列表里大字写的：有名字写名字，没有写要做的事
    var title: String { name.isEmpty ? goal : name }

    var modeName: String {
        switch mode {
        case "Point": return String(localized: "指给我看")
        case "Together": return String(localized: "一起做")
        case "Goal": return String(localized: "帮我做")
        default: return mode
        }
    }

    /// 「12月14日 20:31 · 帮我做 · Safari · 6 步 · 用了 1 分 20 秒」
    var summary: String {
        var parts: [String] = []
        if let time {
            let f = DateFormatter()
            f.locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")
            f.setLocalizedDateFormatFromTemplate(Calendar.current.isDate(time, equalTo: Date(), toGranularity: .year) ? "MMMd HH:mm" : "yyyyMMMd HH:mm")
            parts.append(f.string(from: time))
        }
        if !modeName.isEmpty { parts.append(modeName) }
        if !app.isEmpty { parts.append(app) }
        if !steps.isEmpty { parts.append(String(localized: "\(steps.count) 步")) }
        let s = Int(seconds.rounded())
        if s > 0 { parts.append(s >= 60 ? String(localized: "用了 \(s / 60) 分 \(s % 60) 秒") : String(localized: "用了 \(s) 秒")) }
        return parts.joined(separator: " · ")
    }
}

enum TaskHistory {
    static var folder: URL { TaskRecord.folder }

    private static func files() -> [URL] {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { $0.hasSuffix(".jsonl") }.sorted().map { folder.appendingPathComponent($0) }
    }

    /// 做成的任务，最近的在前面（以前存下的没做成的那几行不算）
    static func load() -> [TaskHistoryEntry] {
        let parse = DateFormatter()
        parse.locale = Locale(identifier: "en_US_POSIX")
        parse.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        var out: [TaskHistoryEntry] = []
        for file in files() {
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            for line in text.components(separatedBy: "\n") where !line.isEmpty {
                guard let data = line.data(using: .utf8),
                      let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                let end = o["end"] as? String ?? ""
                let score = o["score"] as? Int ?? -1
                guard TaskRecord.keeps(end: end, score: score) else { continue }
                let goal = (o["goal"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !goal.isEmpty else { continue }
                let steps = (o["steps"] as? [[String: Any]] ?? []).compactMap { ($0["say"] as? String).flatMap { $0.isEmpty ? nil : $0 } }
                out.append(TaskHistoryEntry(file: file, line: line, time: (o["time"] as? String).flatMap { parse.date(from: $0) }, goal: goal,
                                            mode: o["mode"] as? String ?? "", app: o["app"] as? String ?? "", steps: steps,
                                            changes: o["changes"] as? [String] ?? [], seconds: (o["seconds"] as? NSNumber)?.doubleValue ?? 0,
                                            score: score, reason: o["reason"] as? String ?? "",
                                            name: (o["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)))
            }
        }
        return out.sorted { ($0.time ?? .distantPast) > ($1.time ?? .distantPast) }
    }

    /// 删掉一条（文件里那一行）；文件空了就整个删掉
    @discardableResult
    static func delete(_ e: TaskHistoryEntry) -> Bool {
        guard let text = try? String(contentsOf: e.file, encoding: .utf8) else { return false }
        var lines = text.components(separatedBy: "\n").filter { !$0.isEmpty }
        guard let i = lines.firstIndex(of: e.line) else { return false }
        lines.remove(at: i)
        do {
            if lines.isEmpty { try FileManager.default.removeItem(at: e.file) }
            else { try GuideData.write(Data((lines.joined(separator: "\n") + "\n").utf8), to: e.file) }
            guideLog.notice("task history: deleted one (\(lines.count) left in that month)")
            return true
        } catch {
            guideLog.error("task history: could not delete (\((error as NSError).code))")
            return false
        }
    }

    /// 编辑一条：名字（叫它时说的，可以空）和要做的事（原来的留在 goalBefore 里）。改成了返回 true
    @discardableResult
    static func edit(_ e: TaskHistoryEntry, name: String, goal: String) -> Bool {
        let g = goal.trimmingCharacters(in: .whitespacesAndNewlines), n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !g.isEmpty, let text = try? String(contentsOf: e.file, encoding: .utf8) else { return false }
        var lines = text.components(separatedBy: "\n").filter { !$0.isEmpty }
        guard let i = lines.firstIndex(of: e.line), var o = try? JSONSerialization.jsonObject(with: Data(e.line.utf8)) as? [String: Any] else { return false }
        if o["goalBefore"] == nil && g != e.goal { o["goalBefore"] = o["goal"] }
        o["goal"] = g
        if n.isEmpty { o.removeValue(forKey: "name") } else { o["name"] = n }
        guard let d = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .withoutEscapingSlashes]) else { return false }
        lines[i] = String(decoding: d, as: UTF8.self)
        do {
            try GuideData.write(Data((lines.joined(separator: "\n") + "\n").utf8), to: e.file)
            guideLog.notice("task history: edited one")
            return true
        } catch { return false }
    }

    /// 全部删掉（连以前存下的没做成的那几行）
    static func deleteAll() {
        var n = 0
        for f in files() where (try? FileManager.default.removeItem(at: f)) != nil { n += 1 }
        FailureLog.deleteAll()
        guideLog.notice("task history: deleted all (\(n) files)")
    }
}

final class TaskHistoryWindow: NSWindowController, NSWindowDelegate, NSSearchFieldDelegate {
    static let shared = TaskHistoryWindow()
    /// 测试用：不弹「真的删吗」、不抢前台
    static var quietForTest = false

    private let list = NSStackView()
    private let search = NSSearchField()
    private lazy var deleteAllButton = BlockButton(String(localized: "全部删除")) { [weak self] in self?.deleteAllTapped() }
    private let countLabel = NSTextField(labelWithString: "")
    private var entries: [TaskHistoryEntry] = []
    /// 展开了步骤的那几条（文件 + 那一行）
    private var expanded: Set<String> = []

    private init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 620), styleMask: [.titled, .closable, .resizable, .miniaturizable],
                         backing: .buffered, defer: false)
        w.title = String(localized: "历史记录")
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 480, height: 360)
        super.init(window: w)
        w.delegate = self
        build()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func build() {
        guard let content = window?.contentView else { return }
        search.placeholderString = String(localized: "搜：做了什么、哪个 App")
        search.delegate = self
        search.sendsSearchStringImmediately = true
        search.setAccessibilityLabel(String(localized: "搜索历史记录"))
        countLabel.font = .systemFont(ofSize: 12)
        countLabel.textColor = .secondaryLabelColor
        let top = NSStackView(views: [search, countLabel, deleteAllButton])
        top.spacing = 10
        top.edgeInsets = NSEdgeInsets(top: 12, left: 18, bottom: 10, right: 18)
        top.translatesAutoresizingMaskIntoConstraints = false

        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 14
        list.edgeInsets = NSEdgeInsets(top: 10, left: 18, bottom: 16, right: 18)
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
        let note = NSTextField(wrappingLabelWithString: String(localized: "向导做成一件事，就自动记在这里；没做成的不列出来，只另外记下步骤和卡在哪里，方便查问题。都只存在这台 Mac 上，密码、验证码、卡号不记；点「全部删除」一起删。"))
        note.font = .systemFont(ofSize: 11.5)
        note.textColor = .secondaryLabelColor
        note.translatesAutoresizingMaskIntoConstraints = false
        for v in [top, line, scroll, note] { content.addSubview(v) }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: content.topAnchor),
            top.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            top.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            search.widthAnchor.constraint(greaterThanOrEqualToConstant: 240),
            line.topAnchor.constraint(equalTo: top.bottomAnchor),
            line.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: line.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            note.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 8),
            note.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 18),
            note.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -18),
            note.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
            doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            list.topAnchor.constraint(equalTo: doc.topAnchor),
            list.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
            list.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
        ])
    }

    func show() {
        guideLog.notice("task history: opened")
        entries = TaskHistory.load()
        refresh()
        guard let w = window else { return }
        if !w.isVisible { w.center() }
        if Self.quietForTest { w.orderFrontRegardless(); return }
        NSApp.activate()
        showWindow(nil)
        w.makeKeyAndOrderFront(nil)
    }

    func hide() { window?.orderOut(nil) }

    func controlTextDidChange(_ obj: Notification) { refresh() }

    private func label(_ s: String, size: CGFloat = 13, bold: Bool = false, gray: Bool = false) -> NSTextField {
        let l = NSTextField(wrappingLabelWithString: s)
        l.font = bold ? .systemFont(ofSize: size, weight: .semibold) : .systemFont(ofSize: size)
        if gray { l.textColor = .secondaryLabelColor }
        l.preferredMaxLayoutWidth = 580
        l.isSelectable = true
        return l
    }

    private func key(_ e: TaskHistoryEntry) -> String { e.file.lastPathComponent + "\n" + e.line }

    private var shown: [TaskHistoryEntry] {
        let q = search.stringValue.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return entries }
        return entries.filter { e in
            ([e.name, e.goal, e.app, e.modeName] + e.changes + e.steps).contains { $0.lowercased().contains(q) }
        }
    }

    private func refresh() {
        for v in list.arrangedSubviews { list.removeArrangedSubview(v); v.removeFromSuperview() }
        let items = shown
        countLabel.stringValue = entries.isEmpty ? "" : String(localized: "共 \(entries.count) 条")
        deleteAllButton.isEnabled = !entries.isEmpty || FailureLog.any
        if entries.isEmpty {
            list.addArrangedSubview(label(String(localized: "还没有做成的任务。向导帮你做成一件事（指给我看、一起做、帮我做）以后，会自动记在这里。"), gray: true))
            return
        }
        if items.isEmpty { list.addArrangedSubview(label(String(localized: "没有搜到。"), gray: true)) }
        for e in items {
            let box = NSStackView()
            box.orientation = .vertical
            box.alignment = .leading
            box.spacing = 4
            box.addArrangedSubview(label(e.title, size: 14, bold: true))
            if !e.name.isEmpty {
                box.addArrangedSubview(label(String(localized: "说「\(e.name)」就再做一遍：") + e.goal, size: 12, gray: true))
            }
            box.addArrangedSubview(label(e.summary, size: 12, gray: true))
            if !e.changes.isEmpty {
                let lines = e.changes.prefix(6).map { "• " + $0 }.joined(separator: "\n") + (e.changes.count > 6 ? "\n…" : "")
                box.addArrangedSubview(label(String(localized: "改了：") + "\n" + lines, size: 12.5))
            }
            if !e.reason.isEmpty { box.addArrangedSubview(label(String(localized: "自己检查：") + e.reason, size: 12, gray: true)) }
            let open = expanded.contains(key(e))
            if open, !e.steps.isEmpty {
                box.addArrangedSubview(label(e.steps.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n"), size: 12.5))
            }
            var buttons: [NSView] = []
            if !e.steps.isEmpty {
                buttons.append(BlockButton(open ? String(localized: "收起步骤") : String(localized: "看步骤")) { [weak self] in
                    guard let self else { return }
                    if open { self.expanded.remove(self.key(e)) } else { self.expanded.insert(self.key(e)) }
                    self.refresh()
                })
            }
            buttons.append(BlockButton(String(localized: "编辑…")) { [weak self] in self?.editTapped(e) })
            buttons.append(BlockButton(String(localized: "删除")) { [weak self] in self?.deleteTapped(e) })
            let row = NSStackView(views: buttons)
            row.spacing = 6
            box.addArrangedSubview(row)
            list.addArrangedSubview(box)
            let sep = NSBox()
            sep.boxType = .separator
            list.addArrangedSubview(sep)
            sep.widthAnchor.constraint(equalTo: list.widthAnchor, constant: -36).isActive = true
        }
    }

    private func confirm(_ text: String, _ button: String) -> Bool {
        if Self.quietForTest { return true }
        let a = NSAlert()
        a.messageText = text
        a.informativeText = String(localized: "删了就找不回来了。")
        a.addButton(withTitle: button)
        a.addButton(withTitle: String(localized: "取消"))
        return a.runModal() == .alertFirstButtonReturn
    }

    private func editTapped(_ e: TaskHistoryEntry) {
        guard let w = window else { return }
        let a = NSAlert()
        a.messageText = String(localized: "编辑这条记录")
        a.informativeText = String(localized: "起个名字，以后说这个名字，小飞就照「要做的事」再做一遍。")
        a.addButton(withTitle: String(localized: "存好"))
        a.addButton(withTitle: String(localized: "取消"))
        let nameField = NSTextField(), goalField = NSTextField()
        nameField.stringValue = e.name
        nameField.placeholderString = String(localized: "比如：查东京机票")
        goalField.stringValue = e.goal
        goalField.usesSingleLineMode = false
        goalField.cell?.wraps = true
        let grid = NSGridView(views: [[NSTextField(labelWithString: String(localized: "名称")), nameField],
                                      [NSTextField(labelWithString: String(localized: "要做的事")), goalField]])
        grid.rowSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.frame = NSRect(x: 0, y: 0, width: 360, height: 92)
        nameField.widthAnchor.constraint(equalToConstant: 290).isActive = true
        goalField.widthAnchor.constraint(equalToConstant: 290).isActive = true
        goalField.heightAnchor.constraint(equalToConstant: 56).isActive = true
        a.accessoryView = grid
        a.window.initialFirstResponder = nameField
        a.beginSheetModal(for: w) { [weak self] resp in
            guard resp == .alertFirstButtonReturn, let self else { return }
            TaskHistory.edit(e, name: nameField.stringValue, goal: goalField.stringValue)
            self.entries = TaskHistory.load()
            self.refresh()
        }
    }

    private func deleteTapped(_ e: TaskHistoryEntry) {
        guard confirm(String(localized: "删掉这条记录？"), String(localized: "删除")) else { return }
        TaskHistory.delete(e)
        entries = TaskHistory.load()
        refresh()
    }

    private func deleteAllTapped() {
        guard !entries.isEmpty || FailureLog.any, confirm(String(localized: "删掉全部 \(entries.count) 条记录？"), String(localized: "全部删除")) else { return }
        TaskHistory.deleteAll()
        entries = TaskHistory.load()
        refresh()
    }

    // MARK: 测试用

    var isShownForTest: Bool { window?.isVisible ?? false }
    /// 窗口上的字（标题、每一条）
    var textForTest: String {
        func walk(_ v: NSView) -> [String] {
            var out: [String] = []
            if let t = v as? NSTextField, !t.stringValue.isEmpty { out.append(t.stringValue) }
            if let b = v as? NSButton, !(v is NSTextField), !b.title.isEmpty { out.append("[" + b.title + "]") }
            for s in v.subviews { out += walk(s) }
            return out
        }
        return walk(list).joined(separator: "\n")
    }
    func setSearchForTest(_ s: String) { search.stringValue = s; refresh() }
    func deleteFirstForTest() { if let e = shown.first { deleteTapped(e) } }
    func deleteAllForTest() { deleteAllTapped() }
    func toggleFirstStepsForTest() {
        guard let e = shown.first else { return }
        if expanded.contains(key(e)) { expanded.remove(key(e)) } else { expanded.insert(key(e)) }
        refresh()
    }
}
