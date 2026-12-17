import AppKit
import ApplicationServices
import Carbon.HIToolbox

// MARK: - 看我做（和 Windows 0.6.3 的 Watch.cs、UiaWatch.cs 一样）：你自己做一遍，向导记下每一步
// （点了哪个控件、在哪个框里填了什么、下拉框选了哪项、勾没勾、按了回车）。
// 只记控件和最后填好的值，不记你按的每个键；密码框、验证码、卡号只记「这一步轮到你」，不记内容。
// 听你的点击、按键用系统的全局监听（NSEvent）：向导已经有的「辅助功能」权限就够，不用再开「输入监控」。
// 向导自己送的点击、按键带着记号（AutoClick.marker），不算你的

/// 记下来的一步（你自己做的）
final class WatchAction {
    var kind = ""          // Open, Type, Change, Key
    var say = "", targetKind = "", targetName = "", text = "", choose = ""
    var relX = -1.0, relY = -1.0
    /// 密码、验证码、卡号、发送、付款：每次轮到你，不记你打的字
    var manual = false
    var at = Date()

    init(kind: String, say: String, targetKind: String = "", targetName: String = "", text: String = "", choose: String = "",
         manual: Bool = false, at: Date = Date()) {
        self.kind = kind
        self.say = say
        self.targetKind = targetKind
        self.targetName = targetName
        self.text = text
        self.choose = choose
        self.manual = manual
        self.at = at
    }

    /// 「指给我看」「一起做」存成做法时，你自己做的这一步（和 Windows 的 Merge 一样：轮到你的是 Sensitive，不留字）
    var recipeStep: RecipeStep {
        var s = RecipeStep()
        s.kind = manual ? "Sensitive" : kind
        s.say = say
        s.targetKind = targetKind
        s.targetName = targetName
        s.field = kind == "Type" || kind == "Change" ? targetName : ""
        s.text = manual ? "" : text
        s.choose = choose
        s.relX = relX
        s.relY = relY
        return s
    }
}

/// 看我做：你点到的、正在打字的那个控件（种类和名字跟读屏幕时的一样，做法回放时才对得上）
struct Touched {
    let kind: String
    let role: String
    let name: String
    /// 屏幕上的位置（CG：主屏左上角原点）
    let frame: CGRect
    let value: String
    let password: Bool
    /// 勾选框的状态：on / off；不是勾选框（或读不出来）是 ""
    let toggle: String
    /// 它在的窗口、窗口的位置（CG）、标题
    let window: TaskWindow?
    let windowFrame: CGRect?
    let windowTitle: String
    /// 辅助功能里的那一项（测试里是假的）
    let element: AnyObject
    /// 点在下拉框打开的列表里的一项（列表盖在下拉框上）：算到下拉框身上，这里是那一项的字
    var viaItem = ""

    var isEdit: Bool { WatchAX.editKinds.contains(kind) }
    var isCombo: Bool { kind == "pop-up menu" }
    var isToggle: Bool { WatchAX.toggleKinds.contains(kind) }
    /// 下拉列表里的一项、菜单项
    var isListPick: Bool { kind == "menu item" }

    func same(_ o: Touched) -> Bool { CFEqual(element, o.element) }
}

/// 看我做从哪里读控件：平时是辅助功能（WatchAX），自测里是假的
protocol WatchSource: AnyObject {
    /// 点在 p（CG）上的那个控件；空白处、向导自己的窗口：nil
    @MainActor func at(_ p: CGPoint) async -> Touched?
    /// 现在有键盘焦点的控件；same：就是 current 那一个
    @MainActor func focused(current: AnyObject?) async -> (now: Touched?, same: Bool)
    /// 这个控件现在的值、勾选状态（没了：nil）
    @MainActor func now(_ t: Touched) async -> (value: String, toggle: String)?
    /// 输入法正在拼字（框里有还没确认的字）
    @MainActor func composing() async -> Bool
}

// MARK: 用辅助功能读

enum WatchAX {
    /// 测试用：向导自己的窗口也算（自测窗口在向导自己里）
    static var allowOwnForTest = false
    /// 自己一条线：不挤着向导自己读屏幕用的那条
    private static let queue = DispatchQueue(label: "com.tank.Typefly.Guide.watch", qos: .userInitiated)

    static func run<T>(_ work: @escaping () -> T) async -> T {
        await withCheckedContinuation { (c: CheckedContinuation<T, Never>) in queue.async { c.resume(returning: work()) } }
    }

    /// 能打字的框（文字框、数字框、日期框、能打字的下拉框）
    static let editKinds: Set<String> = ["text box", "text area", "search field", "password box", "number box", "date field", "time field", "combo box"]
    static let toggleKinds: Set<String> = ["checkbox", "switch", "toggle button"]

    static func at(_ p: CGPoint) -> Touched? {
        let sys = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(sys, 1)
        var el: AXUIElement?
        guard AXUIElementCopyElementAtPosition(sys, Float(p.x), Float(p.y), &el) == .success, let e = el else { return nil }
        return touch(e)
    }

    static func focused(current: AnyObject?) -> (now: Touched?, same: Bool) {
        let sys = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(sys, 1)
        guard let e = AX.element(sys, kAXFocusedUIElementAttribute) else { return (nil, false) }
        if let c = current, CFEqual(c, e) { return (nil, true) }
        return (touch(e), false)
    }

    static func now(_ t: Touched) -> (value: String, toggle: String)? {
        let e = t.element as! AXUIElement
        guard !AX.role(e).isEmpty else { return nil }
        return (valueOf(e, kind: t.kind), toggleOf(e, kind: t.kind))
    }

    /// 输入法正在拼字：有焦点的框里有没确认的字。AppKit 的框给「AXTextInputMarkedRange」（拼着的那几个字，实测），
    /// 网页（WebKit）给「AXTextInputMarkedTextMarkerRange」（拼着时才有）；别的 App 不给就当没在拼
    static func composing() -> Bool {
        let sys = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(sys, 0.5)
        guard let e = AX.element(sys, kAXFocusedUIElementAttribute) else { return false }
        if let v = AX.attr(e, "AXTextInputMarkedRange"), CFGetTypeID(v) == AXValueGetTypeID() {
            var r = CFRange()
            return AXValueGetValue(v as! AXValue, .cfRange, &r) && r.length > 0
        }
        return AX.attr(e, "AXTextInputMarkedTextMarkerRange") != nil
    }

    /// 从点到的那一层往外找（最多 5 层）能点、能改的控件；先碰到窗口、列表、表格、网页这种大块的：点在空白处
    static func touch(_ start: AXUIElement) -> Touched? {
        var cur: AXUIElement? = start
        var found: (el: AXUIElement, kind: String, role: String)?
        for _ in 0..<6 {
            guard let x = cur else { break }
            let r = AX.role(x)
            if r.isEmpty { break }
            let needWeb = r == kAXRowRole || r == kAXCellRole || r == kAXIncrementorRole
            if let k = AX.itemKind(role: r, subrole: AX.subrole(x), web: needWeb && inWeb(x), actions: { AX.actions(x) }) {
                found = (x, k, r)
                break
            }
            if AX.stopRoles.contains(r) { return nil }
            cur = AX.parent(x)
        }
        guard var (el, kind, role) = found else { return nil }
        // 点在能打字的下拉框右边的小箭头上：算点了下拉框
        if kind == "button", let par = AX.parent(el), AX.role(par) == kAXComboBoxRole {
            el = par
            kind = "combo box"
            role = kAXComboBoxRole
        }
        // 下拉框打开的列表里的一项（菜单盖在下拉框上：按下去打开它的那一下，辅助功能看到的常常已经是列表里的这一项）：算到下拉框身上
        var via = ""
        if kind == "menu item", let menu = AX.parent(el), AX.role(menu) == kAXMenuRole, let owner = AX.parent(menu),
           AX.role(owner) == kAXPopUpButtonRole {
            via = AX.itemName(el, kind: kind)
            el = owner
            kind = "pop-up menu"
            role = kAXPopUpButtonRole
        }
        guard let pid = AX.pid(el), allowOwnForTest || pid != getpid() else { return nil }
        guard let frame = AX.frame(el), frame.width >= 1, frame.height >= 1 else { return nil }
        let winEl = AX.element(el, kAXWindowAttribute)
        let window = winEl.flatMap(AX.windowID).map { TaskWindow(id: $0, pid: pid) }
        let wf = winEl.flatMap(AX.frame)
        let title = winEl.flatMap { AX.string($0, kAXTitleAttribute) } ?? ""
        // 网页里自己做的按钮：太大的一块（半个窗口）是整个区域，不算（和读屏幕时一样）
        if kind == "item", let wf, frame.width * frame.height > wf.width * wf.height / 4 { return nil }
        var name = AX.itemName(el, kind: kind)
        // 框自己没有名字：用读屏幕时给它配的说明字（旁边的字），回放时才对得上
        if name.isEmpty, ScreenItem.inputKinds.contains(kind), let window { name = nearLabel(frame, in: window) }
        let pw = kind == "password box"
        let value = pw ? "" : valueOf(el, kind: kind)
        // 下拉框的名字里不要带着现在选的那一项（有的 App 把选中的字放在标题里）：选了别的以后还是同一个名字
        if kind == "pop-up menu", !value.isEmpty, name != value, name.hasPrefix(value + " ") { name = String(name.dropFirst(value.count + 1)) }
        var t = Touched(kind: kind, role: role, name: name, frame: frame, value: value, password: pw,
                        toggle: toggleOf(el, kind: kind), window: window, windowFrame: wf, windowTitle: title, element: el)
        t.viaItem = via
        return t
    }

    /// 在网页里（往外找得到网页那一层）
    private static func inWeb(_ e: AXUIElement) -> Bool {
        var cur = AX.parent(e)
        for _ in 0..<40 {
            guard let x = cur else { return false }
            if AX.role(x) == "AXWebArea" { return true }
            cur = AX.parent(x)
        }
        return false
    }

    private static func nearLabel(_ f: CGRect, in w: TaskWindow) -> String {
        let items = AX.readItems(in: w)
        guard let it = items.first(where: { $0.isInput && abs($0.frame.midX - f.midX) < 3 && abs($0.frame.midY - f.midY) < 3 }) else { return "" }
        return it.name.isEmpty ? it.label : it.name
    }

    /// 框里、下拉框里现在的值（密码框不读）
    static func valueOf(_ e: AXUIElement, kind: String) -> String {
        if kind == "password box" { return "" }
        var v = AX.value(e)
        if v.isEmpty, kind == "pop-up menu" { v = AX.string(e, kAXTitleAttribute) ?? "" }
        return v.replacingOccurrences(of: "\r", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func toggleOf(_ e: AXUIElement, kind: String) -> String {
        guard toggleKinds.contains(kind), let v = AX.number(e, kAXValueAttribute) else { return "" }
        return v == 1 ? "on" : v == 0 ? "off" : ""
    }
}

/// 平时用的：辅助功能
final class AXWatchSource: WatchSource {
    @MainActor func at(_ p: CGPoint) async -> Touched? { await WatchAX.run { WatchAX.at(p) } }
    @MainActor func focused(current: AnyObject?) async -> (now: Touched?, same: Bool) { await WatchAX.run { WatchAX.focused(current: current) } }
    @MainActor func now(_ t: Touched) async -> (value: String, toggle: String)? { await WatchAX.run { WatchAX.now(t) } }
    @MainActor func composing() async -> Bool { await WatchAX.run { WatchAX.composing() } }
}

// MARK: - 记

/// 看我做：你自己做一遍，向导记下每一步。也在「指给我看」「一起做」里悄悄记着（你点的和向导指的不一样时，存成做法按你做的存）
final class WatchRecorder {
    private(set) var actions: [WatchAction] = []
    var changed: (() -> Void)?
    /// 第一个碰到的窗口：哪个 App、窗口标题（做法从这里开始）
    private(set) var firstWindow: TaskWindow?
    var app = "", window = "", bundleID = "", startURL = ""
    private(set) var running = false

    private let source: WatchSource
    /// 测试用：不装系统的监听（测试里直接喂点击、按键）
    private let listen: Bool
    private var mouseMonitor: Any?, keyMonitor: Any?
    private var poll: Timer?
    private var chain: Task<Void, Never>?
    private var polling = false

    // 正在填的框：开始时的值、现在的值、什么时候开始的
    private var field: Touched?
    private var fieldStart = "", fieldNow = ""
    /// fieldAt：真的开始填这个框的时间（密码框读不到字，只能看之后有没有按键）
    private var fieldSince: TimeInterval = 0, fieldAt: TimeInterval = 0
    // 正在选的下拉框
    private var combo: Touched?
    private var comboStart = ""
    private var comboSince: TimeInterval = 0, comboClicked: TimeInterval = 0
    /// 你最后一次按键、按鼠标的时间（只记时间，不记哪个键）
    private var lastKey: TimeInterval = 0, lastClick: TimeInterval = 0
    /// 输入法在拼字：这时的回车是确认拼好的字（按键的序号：晚到的旧结果不算）
    private var composingNow = false
    private var keySeq = 0, composeSeq = 0
    /// 上次回车（点一下、换个框）以后打过字：输入法可能在拼，这一下回车可能是在确认拼好的字
    private var typedSinceCommit = false

    /// 测试用：现在几点（秒，开机算起）、按键的时间（密码框里系统不让听键，只看「多久没按键」）
    static var clockForTest: (() -> TimeInterval)?
    static var keyTimeForTest: (() -> TimeInterval)?
    static var now: TimeInterval { clockForTest?() ?? ProcessInfo.processInfo.systemUptime }

    init(source: WatchSource = AXWatchSource(), listen: Bool = true) {
        self.source = source
        self.listen = listen
    }

    func start() {
        guard !running else { return }
        running = true
        if listen {
            mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] e in
                guard !AutoClick.isOurs(e), let self else { return }
                self.lastClick = Self.now
                guard e.type == .leftMouseDown, let p = e.cgEvent?.location else { return }
                self.clicked(at: p)
            }
            keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown]) { [weak self] e in
                guard !AutoClick.isOurs(e) else { return }
                self?.keyDown(Int(e.keyCode), command: e.modifierFlags.contains(.command))
            }
            let t = Timer(timeInterval: 0.35, repeats: true) { [weak self] _ in self?.pollTick() }
            RunLoop.main.add(t, forMode: .common)
            poll = t
        }
        guideLog.notice("watch: recording")
    }

    /// 停下：把还没记的（正在填的框、刚选的下拉框）记上
    @MainActor func stop() async {
        if running {
            running = false
            poll?.invalidate()
            poll = nil
            for m in [mouseMonitor, keyMonitor] { if let m { NSEvent.removeMonitor(m) } }
            mouseMonitor = nil
            keyMonitor = nil
            enqueue { [weak self] in
                guard let self else { return }
                await self.refresh()
                self.flushField()
                self.flushCombo()
            }
            guideLog.notice("watch: stopped (\(self.actions.count) steps)")
        }
        await chain?.value
    }

    /// 一件一件按顺序做（点击、按键、看焦点）：和 Windows 一样排成一串（都在主线程上）
    private func enqueue(_ f: @escaping @MainActor () async -> Void) {
        let prev = chain
        chain = Task { @MainActor in
            await prev?.value
            await f()
        }
    }

    // MARK: 听到的

    func clicked(at p: CGPoint) {
        guard running else { return }
        lastClick = Self.now
        // 点一下：输入法拼着的字也确认了
        composingNow = false
        composeSeq = keySeq
        typedSinceCommit = false
        // 点到的是什么马上看（下拉列表、菜单松开手就关了），记的时候再按顺序来
        let source = self.source
        let look = Task { @MainActor in await source.at(p) }
        enqueue { [weak self] in
            guard let t = await look.value else { return }
            await self?.clickedNow(t)
        }
    }

    func keyDown(_ code: Int, command: Bool = false) {
        guard running else { return }
        lastKey = Self.now
        keySeq += 1
        if code == kVK_Return || code == kVK_ANSI_KeypadEnter {
            // 输入法在拼字时按的回车：是确认拼好的字，不是「按回车」（Windows 0.6.3 没看这个）
            let wasComposing = composingNow
            composingNow = false
            composeSeq = keySeq
            let typed = typedSinceCommit
            typedSinceCommit = false
            if wasComposing { guideLog.notice("watch: Return confirmed the input method's text"); return }
            // 按回车这一下之前框里的字（打字时一直在读）、输入法开没开（日文、中文输入法）、是哪种语言的。
            // 韩文输入法按回车：拼着的字确认了，回车也照样发给 App，是真的回车
            let before = fieldNow, ime = Self.inputMethodOn(), lang = Self.inputMethodLanguage()
            let chinese = lang.hasPrefix("zh") || lang.hasPrefix("yue"), korean = lang.hasPrefix("ko")
            enqueue { [weak self] in await self?.enter(ime: ime && typed && !korean, chinese: chinese, before: before) }
            return
        }
        if command { return }
        // 打了字（不是方向键、删除、Tab 这些）：输入法可能在拼；Tab、Esc：拼的字确认了或者不要了；空格不算（日文输入法里是变换，还在拼）
        if [kVK_Tab, kVK_Escape].contains(code) {
            typedSinceCommit = false
        } else if !Self.notTyping.contains(code) {
            typedSinceCommit = true
        }
        // 打了一个字：看看输入法是不是在拼（结果按按键的顺序用，晚到的旧结果不算）；顺便读一下框里现在的字
        let seq = keySeq
        Task { @MainActor [weak self] in
            guard let self else { return }
            let c = await self.source.composing()
            if seq > self.composeSeq { self.composeSeq = seq; self.composingNow = c }
            if let f = self.field, let v = await self.source.now(f), let cur = self.field, cur.same(f) { self.fieldNow = v.value }
        }
    }

    /// 测试用：当输入法开着（nil = 看系统现在的输入源）
    static var inputMethodOnForTest: Bool?
    /// 测试用：当输入法是这种语言（"ja"、"zh-Hans"；nil = 看系统现在的输入源）
    static var inputMethodLanguageForTest: String?

    /// 不是在打字的键：方向键、删除、翻页、功能键、空格（空格在日文输入法里是变换，还在拼；在中文输入法里是上屏，看回车前的字就知道）
    static let notTyping: Set<Int> = [kVK_Delete, kVK_ForwardDelete, kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow, kVK_Home, kVK_End,
                                      kVK_PageUp, kVK_PageDown, kVK_Space, kVK_Help, kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7,
                                      kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20]

    /// 现在用的是输入法（日文、中文……），不是英文键盘（日文输入法的「英字」也不算）：只能在主线程上问
    static func inputMethodOn() -> Bool {
        if let t = inputMethodOnForTest { return t }
        guard let src = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let p = TISGetInputSourceProperty(src, kTISPropertyInputSourceType) else { return false }
        let type = Unmanaged<CFString>.fromOpaque(p).takeUnretainedValue() as String
        if let i = TISGetInputSourceProperty(src, kTISPropertyInputSourceID),
           (Unmanaged<CFString>.fromOpaque(i).takeUnretainedValue() as String).hasSuffix(".Roman") { return false }
        return type != (kTISTypeKeyboardLayout as String)
    }

    /// 现在的输入法是哪种语言（"ja"、"zh-Hans"……；不知道是 ""）：只能在主线程上问
    static func inputMethodLanguage() -> String {
        if let t = inputMethodLanguageForTest { return t }
        guard let src = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let p = TISGetInputSourceProperty(src, kTISPropertyInputSourceLanguages) else { return "" }
        return (Unmanaged<CFArray>.fromOpaque(p).takeUnretainedValue() as? [String])?.first ?? ""
    }

    /// 回车以后框里的字只是输入法拼好的样子（这一下回车是在确认拼的字，不是「按回车」）：和回车前一样，
    /// 或者末尾还在拼的字母（罗马字、拼音）变成了字（「にほn」→「にほん」、「nihao」→「你好」）。
    /// 中文输入法拼好的词按空格、数字就上屏了：回车前末尾没有还在拼的字母，这一下回车就是真的回车
    static func onlySettled(_ before: String, _ after: String, chinese: Bool) -> Bool {
        let tail = before.reversed().prefix { $0.isASCII && $0.isLetter }.count
        if chinese && tail == 0 { return false }
        if after == before { return true }
        guard tail > 0, !after.isEmpty else { return false }
        // 前面一样的字以后：回车前是还在拼的（末尾是字母），回车后是拼成的字（没有字母、数字，不比拼的长）。
        // 「にほn」→「にほん」，开着即时变换的「にほn」→「日本」，拼音「nihao」→「你好」
        let same = zip(before, after).prefix { $0 == $1 }.count
        let was = before.dropFirst(same), now = after.dropFirst(same)
        return !now.isEmpty && now.count <= was.count + 1 && now.allSatisfy { !$0.isASCII }
    }

    private func pollTick() {
        guard running, !polling else { return }
        polling = true
        enqueue { [weak self] in await self?.pollNow() }
    }

    /// 测试用：看一眼焦点（平时每 0.35 秒一次）
    @MainActor func pollForTest() async {
        polling = true
        enqueue { [weak self] in await self?.pollNow() }
        await chain?.value
    }

    /// 测试用：等排着的都做完
    @MainActor func settleForTest() async { await chain?.value }

    /// ime：输入法开着、上次回车（点一下、换个框）以后打过字（输入法可能在拼）
    @MainActor private func enter(ime: Bool, chinese: Bool, before: String) async {
        // 在多行的框里按回车是换行：算在填的字里，不另记一步
        if field?.kind == "text area" { return }
        await refresh()
        // 回车把框清空了（像聊天框）：按回车之前的字才是你填的；以后从空的框算起（清空不另记一步「填「」」）
        let cleared = field.map { fieldNow.isEmpty && !before.isEmpty && !$0.password } ?? false
        if cleared { fieldNow = before }
        flushField()
        if cleared {
            fieldStart = ""
            fieldNow = ""
        }
        flushCombo()
        // 输入法在拼、回车以后还是这个框、字只是拼好了（没变，或者末尾的罗马字、拼音变成了字）：是在确认输入法拼的字
        // （原生的框不告诉别人在拼），不是「按回车」。这种回车照着做时反而可能把表单提交了，所以不记
        if ime, !cleared, let f = field {
            try? await Task.sleep(nanoseconds: 500_000_000)
            let (_, same) = await source.focused(current: f.element)
            if same, let now = await source.now(f), Self.onlySettled(before, now.value, chinese: chinese) {
                guideLog.notice("watch: Return only settled the input method's text (taken as confirming it)")
                return
            }
        }
        add(WatchAction(kind: "Key", say: String(localized: "按回车"), text: "Enter"), nil)
    }

    /// 框里、下拉框里现在的值
    @MainActor private func refresh() async {
        if let f = field, let v = await source.now(f) { fieldNow = v.value }
        if let c = combo, let v = await source.now(c), v.value != comboStart, userSince(comboSince) { recordCombo(v.value) }
    }

    private func userSince(_ since: TimeInterval) -> Bool { lastClick >= since || lastKey >= since }

    /// 你最后一次按键（系统的「多久没按键」也算：在密码框里打字时系统不让别的 App 听键）
    private var lastKeyAny: TimeInterval {
        let idle = Self.keyTimeForTest?() ?? CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
        return max(lastKey, Self.now - idle)
    }

    @MainActor private func pollNow() async {
        defer { polling = false }
        guard running else { return }
        await refresh()
        let (now, same) = await source.focused(current: field?.element ?? combo?.element)
        guard let now, !same else { return }
        if now.isEdit {
            flushField()
            startField(now)
        } else if now.isCombo {
            flushField()
            field = nil
            if !(combo.map { $0.same(now) } ?? false) { startCombo(now) }
        }
    }

    private func startField(_ t: Touched) {
        typedSinceCommit = false
        field = t
        fieldStart = t.value
        fieldNow = t.value
        fieldAt = Self.now
        fieldSince = fieldAt - 1.2   // 焦点晚一点才看到：之前一点点按的键也算
        remember(t)
    }

    private func startCombo(_ t: Touched) {
        flushCombo()
        combo = t
        comboStart = t.value
        comboSince = Self.now - 1.2
        remember(t)
    }

    @MainActor private func clickedNow(_ t: Touched) async {
        if t.isEdit {
            if field.map({ $0.frame != t.frame || $0.name != t.name }) ?? true {
                await refresh()
                flushField()
                startField(t)
            }
            return
        }
        if t.isCombo {
            // 在这个下拉框打开的列表里选了一项：等它的值变了一起记
            if !t.viaItem.isEmpty, let c = combo, c.same(t) { return }
            await refresh()
            flushField()
            field = nil
            startCombo(t)
            comboClicked = Self.now
            return
        }
        // 点了别的：先把填好的框记上（先填后点）
        await refresh()
        flushField()
        field = nil
        // 下拉列表里点的那一项：等下拉框的值变了一起记（刚点开下拉框的这一会儿）
        if t.isListPick && combo != nil && Self.now - comboClicked < 15 { return }
        // 点了别的控件：下拉框选好了。之后它的值再变是 App 自己变的（比如保存以后复原），不是你选的，不再记
        flushCombo()
        if t.isToggle {
            try? await Task.sleep(nanoseconds: 250_000_000)
            var state = await source.now(t)?.toggle ?? ""
            if state.isEmpty && !t.toggle.isEmpty { state = t.toggle == "on" ? "off" : "on" }
            // 读不出是开是关：只记「点一下」（照着做时让 AI 看着做，不闭着眼点）
            guideLog.notice("watch: toggle \(t.toggle.isEmpty ? "?" : t.toggle, privacy: .public) → \(state.isEmpty ? "?" : state, privacy: .public)")
            let say = state == "on" ? String(localized: "勾上「\(t.name)」") : state == "off" ? String(localized: "取消勾选「\(t.name)」")
                : String(localized: "点「\(t.name)」")
            add(WatchAction(kind: "Change", say: say, targetKind: t.kind, targetName: t.name, choose: state), t)
            return
        }
        guard !t.name.isEmpty else { return }   // 没名字的东西记了也对不上
        // 发送、付款、删除、登录这类（和回放时一样的规则）：每次轮到你
        let risky = GuideStep.actsOnClick(t.kind, t.name) && GuideStep.isRisky(t.name) || TaskRecord.mask(t.name, "x") == "•••"
        add(WatchAction(kind: "Open", say: risky ? String(localized: "点「\(t.name)」（每次轮到你）") : String(localized: "点「\(t.name)」"),
                        targetKind: t.kind, targetName: t.name, manual: risky), t)
    }

    private func flushField() {
        guard let f = field else { return }
        // 密码框读不出字：点进去以后按过键就算填了（只记「轮到你」）
        if f.password ? lastKeyAny <= fieldAt : (fieldNow == fieldStart || !userSince(fieldSince)) { return }
        fieldAt = Self.now
        let label = f.name.isEmpty ? String(localized: "输入框") : f.name
        // 能打字的下拉框：从列表里点了一项（记成了「点」）、框里的字就是它：只留「填」
        if f.kind == "combo box", let prev = actions.last, prev.kind == "Open", prev.targetName == fieldNow, Date().timeIntervalSince(prev.at) < 8 {
            actions.removeLast()
        }
        let secret = f.password || GuideStep.isSecret(f.name) || TaskRecord.mask(f.name, "x") == "•••" || TaskRecord.mask(f.name, fieldNow) == "•••"
        // 同一个框接着改：改掉上一条，不另记一步
        if let last = actions.last, last.kind == "Type", last.targetName == f.name, last.targetKind == f.kind, !last.manual, !secret {
            last.text = fieldNow
            last.say = String(localized: "在「\(label)」里填「\(Self.short(fieldNow))」")
            fieldStart = fieldNow
            changed?()
            return
        }
        add(WatchAction(kind: "Type", say: secret ? String(localized: "在「\(label)」里输入（每次轮到你，不记内容）")
                                                : String(localized: "在「\(label)」里填「\(Self.short(fieldNow))」"),
                        targetKind: f.kind, targetName: f.name, text: secret ? "" : fieldNow, manual: secret), f)
        fieldStart = fieldNow
    }

    private func flushCombo() { combo = nil }

    private func recordCombo(_ value: String) {
        guard let c = combo else { return }
        comboStart = value
        let label = c.name.isEmpty ? String(localized: "下拉框") : c.name
        // 下拉列表里点的那一项已经记成「点」了：去掉
        if let prev = actions.last, prev.kind == "Open", prev.targetName == value, Date().timeIntervalSince(prev.at) < 8 { actions.removeLast() }
        if let last = actions.last, last.kind == "Change", last.targetName == c.name, last.targetKind == c.kind {
            last.choose = value
            last.say = String(localized: "在「\(label)」里选「\(value)」")
            changed?()
            return
        }
        add(WatchAction(kind: "Change", say: String(localized: "在「\(label)」里选「\(value)」"), targetKind: c.kind, targetName: c.name, choose: value), c)
    }

    private func add(_ a: WatchAction, _ t: Touched?) {
        if let t {
            remember(t)
            if let wf = t.windowFrame, wf.width > 0, wf.height > 0 {
                a.relX = min(1, max(0, (t.frame.midX - wf.minX) / wf.width))
                a.relY = min(1, max(0, (t.frame.midY - wf.minY) / wf.height))
            }
        }
        actions.append(a)
        guideLog.notice("watch: step \(self.actions.count) \(a.kind, privacy: .public)\(a.manual ? " (yours)" : "", privacy: .public)")
        changed?()
    }

    private func remember(_ t: Touched) {
        guard firstWindow == nil, let w = t.window else { return }
        firstWindow = w
        let running = NSRunningApplication(processIdentifier: w.pid)
        app = running?.localizedName ?? ""
        bundleID = running?.bundleIdentifier ?? ""
        let title = t.windowTitle.isEmpty ? WindowList.title(w.id) : t.windowTitle
        window = title.count > 80 ? String(title.prefix(80)) + "…" : title
    }

    private static func short(_ s: String) -> String { s.count > 40 ? String(s.prefix(40)) + "…" : s }
}

// MARK: - 存成做法：哪些值每次会变（日期、月份），怎么变（和 Windows 的 WatchRecipe 一样）

enum WatchRecipe {
    struct Guess: Equatable {
        let rule: String, format: String, kind: String
    }

    private static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .current
        return c
    }

    private static func groups(_ pattern: String, _ s: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (0..<m.numberOfRanges).map { i in Range(m.range(at: i), in: s).map { String(s[$0]) } ?? "" }
    }

    /// 一个值像日期、月份、年份时：猜它下次怎么变（规则、格式）；不像：nil。
    /// 只认半角数字（[0-9]）：正则的 \d 也认全角的「２０２６」，Int() 读不出来就崩了；全角的值按「每次一样」
    static func guess(_ value: String, now: Date) -> Guess? {
        let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if let g = groups(#"^([0-9]{4})([-/.])([0-9]{1,2})\2([0-9]{1,2})$"#, v) {
            return date(Int(g[1])!, Int(g[3])!, Int(g[4])!, "yyyy\(g[2])\(g[3].count == 2 ? "MM" : "M")\(g[2])\(g[4].count == 2 ? "dd" : "d")", now)
        }
        if let g = groups(#"^([0-9]{4})年([0-9]{1,2})月([0-9]{1,2})日$"#, v) {
            return date(Int(g[1])!, Int(g[2])!, Int(g[3])!, "yyyy年\(g[2].hasPrefix("0") ? "MM" : "M")月\(g[3].hasPrefix("0") ? "dd" : "d")日", now)
        }
        if let g = groups(#"^([0-9]{4})年([0-9]{1,2})月$"#, v) {
            return month(Int(g[1])!, Int(g[2])!, "yyyy年\(g[2].hasPrefix("0") ? "MM" : "M")月", now)
        }
        if let g = groups(#"^([0-9]{4})([-/])([0-9]{1,2})$"#, v) {
            return month(Int(g[1])!, Int(g[3])!, "yyyy\(g[2])\(g[3].count == 2 ? "MM" : "M")", now)
        }
        let c = calendar
        if let g = groups(#"^([0-9]{1,2})月$"#, v) {
            let mo = Int(g[1])!
            guard (1...12).contains(mo) else { return nil }
            let thisMonth = c.component(.month, from: now)
            let lastMonth = RecipeRules.date("last_month", now: now).map { c.component(.month, from: $0) } ?? 0
            return Guess(rule: mo == thisMonth ? "this_month" : mo == lastMonth ? "last_month" : "fixed", format: "M月", kind: "month")
        }
        if let g = groups(#"^([0-9]{4})年?$"#, v), let y = Int(g[1]), (2000...2100).contains(y) {
            let thisYear = c.component(.year, from: now)
            return Guess(rule: y == thisYear ? "this_year" : y == thisYear - 1 ? "last_year" : "fixed", format: v.hasSuffix("年") ? "yyyy年" : "yyyy",
                         kind: "year")
        }
        return nil
    }

    private static func date(_ y: Int, _ mo: Int, _ d: Int, _ format: String, _ now: Date) -> Guess? {
        let c = calendar
        guard (1...12).contains(mo), d >= 1, let first = c.date(from: DateComponents(year: min(max(y, 1), 9999), month: mo, day: 1)),
              let days = c.range(of: .day, in: .month, for: first), d <= days.count,
              let x = c.date(from: DateComponents(year: y, month: mo, day: d)) else { return nil }
        let order = ["today", "yesterday", "this_month_start", "last_month_start", "last_month_end", "last_week_start", "last_week_end"]
        let rule = order.first { RecipeRules.date($0, now: now) == x } ?? "fixed"
        return Guess(rule: rule, format: format, kind: "date")
    }

    private static func month(_ y: Int, _ mo: Int, _ format: String, _ now: Date) -> Guess? {
        guard (1...12).contains(mo), let x = calendar.date(from: DateComponents(year: y, month: mo, day: 1)) else { return nil }
        let rule = RecipeRules.date("this_month", now: now) == x ? "this_month" : RecipeRules.date("last_month", now: now) == x ? "last_month" : "fixed"
        return Guess(rule: rule, format: format, kind: "month")
    }

    /// 这一种值可以选的变法
    static func rulesFor(_ kind: String) -> [String] {
        switch kind {
        case "date": return ["fixed", "ask", "today", "yesterday", "this_month_start", "last_month_start", "last_month_end", "last_week_start", "last_week_end"]
        case "month": return ["fixed", "ask", "this_month", "last_month"]
        case "year": return ["fixed", "ask", "this_year", "last_year"]
        default: return ["fixed", "ask"]
        }
    }

    /// 要问你「下次变不变」的值：填的字、下拉框选的项、点的日期链接（去重；密码那步没有值）
    struct Candidate: Equatable {
        let value: String, place: String, kind: String, rule: String, format: String
    }

    static func candidates(_ actions: [WatchAction], now: Date) -> [Candidate] {
        var list: [Candidate] = []
        for a in actions where !a.manual {
            let value: String, place: String
            switch a.kind {
            case "Type": (value, place) = (a.text, a.targetName)
            case "Change" where !WatchAX.toggleKinds.contains(a.targetKind) && a.targetKind != "CheckBox": (value, place) = (a.choose, a.targetName)
            case "Open": (value, place) = (a.targetName, "")
            default: (value, place) = ("", "")
            }
            if value.isEmpty || value.count > 60 || list.contains(where: { $0.value == value }) { continue }
            let g = guess(value, now: now)
            if a.kind == "Open" && g == nil { continue }   // 点的按钮、链接：只有日期样子的才问
            list.append(Candidate(value: value, place: place, kind: g?.kind ?? "text", rule: g?.rule ?? "fixed", format: g?.format ?? ""))
        }
        return list
    }

    /// 用记下的步骤做成做法。rules：每个值下次怎么变（没给的不变）
    static func build(name: String, actions: [WatchAction], rules: [String: String], now: Date, app: String = "", window: String = "",
                      startURL: String = "", bundleID: String = "") -> GuideRecipe {
        let r = GuideRecipe()
        r.name = name
        r.app = app
        r.window = window
        r.startURL = startURL
        r.bundleID = bundleID
        r.created = GuideFolders.stamp(now, "yyyy-MM-dd HH:mm")
        var names = Set<String>()
        var swap: [(value: String, token: String)] = []
        for c in candidates(actions, now: now) {
            let rule = rules[c.value] ?? "fixed"
            if rule == "fixed" { continue }
            let pn = paramName(c, taken: names)
            names.insert(pn)
            r.params.append(RecipeParam(name: pn, rule: rule, format: c.format, example: c.value, value: c.value))
            swap.append((c.value, "{" + pn + "}"))
        }
        let longest = swap.enumerated().sorted { $0.element.value.count != $1.element.value.count ? $0.element.value.count > $1.element.value.count : $0.offset < $1.offset }
            .map(\.element)
        func sub(_ s: String) -> String {
            if let hit = swap.first(where: { $0.value == s }) { return hit.token }
            var out = s
            for (v, token) in longest where v.count >= 2 { out = out.replacingOccurrences(of: v, with: token) }
            return out
        }
        for a in actions {
            var st = RecipeStep()
            st.kind = a.kind
            st.say = sub(a.say)
            st.targetKind = a.targetKind
            st.targetName = a.kind == "Type" ? a.targetName : sub(a.targetName)
            st.text = sub(a.text)
            st.choose = sub(a.choose)
            st.field = a.kind == "Type" || a.kind == "Change" ? a.targetName : ""
            st.relX = a.relX
            st.relY = a.relY
            st.manual = a.manual
            r.steps.append(st)
        }
        let says = r.steps.prefix(12).map(\.say).joined(separator: String(localized: "；"))
        r.goal = String(localized: "\(name)：照着记下的步骤做（\(says.count > 400 ? String(says.prefix(400)) + "…" : says)）")
        return r
    }

    private static func paramName(_ c: Candidate, taken: Set<String>) -> String {
        var base: String
        switch c.kind {
        case "month": base = String(localized: "月份")
        case "year": base = String(localized: "年份")
        case "date": base = String(localized: "日期")
        default: base = ""
        }
        let place = c.place.replacingOccurrences(of: #"[{}\s]+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        if (1...12).contains(place.count) { base = !base.isEmpty && !place.contains(base) ? place + base : place }
        if base.isEmpty { base = String(localized: "值") }
        var n = base
        var i = 2
        while taken.contains(n) { n = base + String(i); i += 1 }
        return n
    }
}

// MARK: - 测试用：假的控件（不碰辅助功能、不听系统的点击、按键）

final class FakeWatchSource: WatchSource {
    struct Control {
        var kind: String, name: String, value = "", toggle = ""
        var frame: CGRect
        let element = NSObject()
    }
    private(set) var controls: [Control] = []
    var focusedName: String?
    var composingNow = false
    var window: TaskWindow?
    var windowTitle = ""

    func add(_ kind: String, _ name: String, value: String = "", toggle: String = "") {
        controls.append(Control(kind: kind, name: name, value: value, toggle: toggle,
                                frame: CGRect(x: 40 + CGFloat(controls.count) * 100, y: 300, width: 80, height: 24)))
    }
    func set(_ name: String, value: String? = nil, toggle: String? = nil) {
        guard let i = controls.firstIndex(where: { $0.name == name }) else { return }
        if let value { controls[i].value = value }
        if let toggle { controls[i].toggle = toggle }
    }
    func point(_ name: String) -> CGPoint {
        guard let c = controls.first(where: { $0.name == name }) else { return CGPoint(x: -1, y: -1) }
        return CGPoint(x: c.frame.midX, y: c.frame.midY)
    }
    private func touched(_ c: Control) -> Touched {
        let pw = c.kind == "password box"
        return Touched(kind: c.kind, role: "", name: c.name, frame: c.frame, value: pw ? "" : c.value, password: pw, toggle: c.toggle,
                       window: window, windowFrame: CGRect(x: 0, y: 200, width: 1000, height: 400), windowTitle: windowTitle, element: c.element)
    }
    @MainActor func at(_ p: CGPoint) async -> Touched? { controls.first { $0.frame.contains(p) }.map(touched) }
    @MainActor func focused(current: AnyObject?) async -> (now: Touched?, same: Bool) {
        guard let n = focusedName, let c = controls.first(where: { $0.name == n }) else { return (nil, false) }
        if let cur = current, cur === c.element { return (nil, true) }
        return (touched(c), false)
    }
    /// 密码框的字也给（看记录器自己不存）
    @MainActor func now(_ t: Touched) async -> (value: String, toggle: String)? {
        guard let c = controls.first(where: { $0.element === t.element }) else { return nil }
        return (c.value, c.toggle)
    }
    @MainActor func composing() async -> Bool { composingNow }
}
