import AppKit
import AVFoundation
import CoreGraphics
import ScreenCaptureKit

// MARK: - 第一次用：一步一步打开权限
//
// 第一次打开（和用的时候缺了权限）时，提问框换成一张一步一步的卡片：最上面「1/3 · 屏幕录制」和三个小点，
// 一句「为什么要它」（向导自己说），一句「现在点哪里」。前一步没好，后一步不出来（点不到）。
// 每秒在后台看一眼：开好了打个 ✓，自己走到下一步，不用点「再检查一次」。屏幕录制要真的截一张很小的图、截得到才算。
// 屏幕录制、辅助功能：点「打开设置」，打开系统设置那一页，在设置窗口旁边浮一条提示（PermissionStrip）：
// 上面有向导的图标，按住拖进列表就加进去了；已经在列表里、只是开关没开，就说「把我右边的开关打开」，把开关圈出来。
// 开关你自己拨，向导不替你拨（系统要你按指纹、输密码也是你自己来）。
// 屏幕录制拨好以后，正在跑的向导要重新打开才看得到屏幕：另开一个向导进程问一下系统，开了就说一声、2 秒后自己重新打开，
// 回来接着走（记在 UserDefaults 里，15 分钟内有效）；系统弹出的「退出并重新打开」点了也一样。
// 重开过一次还是看不到，就不再自己重开（不会一直重开），卡片上留着「退出并重新打开」，并说怎么办。
// 顺序：屏幕录制（看得到才能帮你）→ 辅助功能 → 麦克风（不想用语音可以跳过）。屏幕录制先开好，后面两步就能在系统设置里认出向导那一行、圈出开关。
// Mac 上听写用的是本机的听写模型（DictationTranscriber）：只要「麦克风」，不要「语音识别」权限，所以没有那一步。

final class SetupGuide {
    enum Item: Int, CaseIterable {
        case screen, accessibility, microphone

        var title: String {
            switch self {
            case .screen: return String(localized: "屏幕录制")
            case .accessibility: return String(localized: "辅助功能")
            case .microphone: return String(localized: "麦克风")
            }
        }

        /// 为什么要它（向导自己说）
        var why: String {
            switch self {
            case .screen: return String(localized: "有了它，我才看得到屏幕上有什么。只在要看下一步时截一张，不保存。")
            case .accessibility: return String(localized: "有了它，我才能替你点按钮、填框、改设置。你在别的 App 里按 Esc，我马上停。")
            case .microphone: return String(localized: "有了它，你直接说就行，不用打字。不想用语音可以跳过。")
            }
        }

        /// 系统设置里那一页（隐私与安全性 › …）
        var page: String { String(localized: "隐私与安全性 › \(listName)") }

        /// 那一页的列表叫什么
        var listName: String {
            switch self {
            case .screen: return String(localized: "录屏与系统录音")
            case .accessibility: return String(localized: "辅助功能")
            case .microphone: return String(localized: "麦克风")
            }
        }

        var settingsURL: URL {
            let anchor: String
            switch self {
            case .screen: anchor = "Privacy_ScreenCapture"
            case .accessibility: anchor = "Privacy_Accessibility"
            case .microphone: anchor = "Privacy_Microphone"
            }
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")!
        }

        var granted: Bool {
            if let fake = SetupGuide.fakeState?[self] { return fake }
            if SetupGuide.pretendMissing.contains(self) { return false }
            switch self {
            case .screen: return CGPreflightScreenCaptureAccess()
            case .accessibility: return AXIsProcessTrusted()
            case .microphone: return AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
            }
        }
    }

    /// 一步走到哪儿了
    enum Phase: Equatable {
        /// 还没点「打开设置」「允许使用麦克风」
        case start
        /// 系统设置那一页开着，等你拨开关
        case waiting
        /// 麦克风：系统弹窗在问你
        case asking
        /// 麦克风：以前没允许（要去系统设置里打开）
        case denied
        /// 屏幕录制：在试着截一张
        case checking
        /// 屏幕录制：系统里开了，向导要重新打开才看得到
        case relaunch
        /// 屏幕录制：重新打开过了还是看不到
        case stuck
    }

    // MARK: 开发用

    /// --setup-test：当成这几项没打开（真的权限不动、不弹系统的提示）
    static var pretendMissing: Set<Item> = []
    /// --mode-test：每项开没开都是假的（这时也不真的打开系统设置、不真的问麦克风）
    static var fakeState: [Item: Bool]?
    /// --mode-test：麦克风以前没允许过（假的）
    static var fakeMicDenied = false
    /// --mode-test：试截一张截不截得到（nil：真的截）
    static var fakeShotWorks: Bool?
    /// --mode-test：另开的向导进程看到的屏幕录制开没开（nil：真的问）
    static var fakeSystemScreen: Bool?
    /// --mode-test：要重新打开向导时不真的重开，只调这个
    static var relaunchHook: (() -> Void)?
    /// 不存「摆过了」「接着走」（测试）
    static var testing = false
    /// --setup-test：只用辅助功能找开关，不截系统设置的窗口来认字
    static var axOnly = false
    private static var testStore: [String: Any] = [:]

    static var allGranted: Bool { Item.allCases.allSatisfy(\.granted) }

    /// 第一次打开时走过了（都打开了、或者你点了「先不管」）：以后打开不再摆，用的时候缺了才摆
    static var seen: Bool {
        get { UserDefaults.standard.bool(forKey: "setupSeen") }
        set { if !testing { UserDefaults.standard.set(newValue, forKey: "setupSeen") } }
    }

    /// 系统设置的列表里向导叫什么（中文系统是「Typefly Desk」）
    static var names: [String] {
        var out: [String] = []
        for key in ["CFBundleDisplayName", "CFBundleName"] {
            for dict in [Bundle.main.localizedInfoDictionary, Bundle.main.infoDictionary] {
                if let n = dict?[key] as? String, !n.isEmpty, !out.contains(n) { out.append(n) }
            }
        }
        for n in ["Typefly Desk"] where !out.contains(n) { out.append(n) }
        return out
    }

    static var micStatus: AVAuthorizationStatus {
        if let fake = fakeState?[.microphone] { return fake ? .authorized : (fakeMicDenied ? .denied : .notDetermined) }
        if pretendMissing.contains(.microphone) { return fakeMicDenied ? .denied : .notDetermined }
        return AVCaptureDevice.authorizationStatus(for: .audio)
    }

    /// 真的打开系统设置、真的问麦克风（--mode-test 用假的权限时不打开）
    private static var forReal: Bool { fakeState == nil }

    static var settingsApp: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences").first
    }

    // MARK: 重新打开以后接着走

    private static let resumeKey = "setupResume"

    /// 记下走到哪一步（重新打开以后接着走）：relaunched 是向导自己重开的（重开过一次还看不到就不再自己重开）
    static func saveResume(_ item: Item, relaunched: Bool) {
        let d: [String: Any] = ["step": item.rawValue, "at": Date().timeIntervalSince1970, "relaunched": relaunched]
        if testing { testStore[resumeKey] = d } else { UserDefaults.standard.set(d, forKey: resumeKey) }
    }

    static func clearResume() {
        if testing { testStore[resumeKey] = nil } else { UserDefaults.standard.removeObject(forKey: resumeKey) }
    }

    /// 15 分钟内记下的才算
    static var resume: (item: Item, relaunched: Bool)? {
        let raw = testing ? testStore[resumeKey] : UserDefaults.standard.object(forKey: resumeKey)
        guard let d = raw as? [String: Any], let s = d["step"] as? Int, let item = Item(rawValue: s),
              let at = d["at"] as? Double, Date().timeIntervalSince1970 - at < 15 * 60 else { return nil }
        return (item, d["relaunched"] as? Bool ?? false)
    }

    /// 打开向导时要不要直接接着走（刚重开回来、还有没打开的）
    static var resumePending: Bool { resume != nil && !allGranted }

    /// 退出，1 秒后系统再把向导打开（打开就弹出提问框，接着走）。resume：记下回来接着走屏幕录制这一步；
    /// auto：向导自己重开的（只自己重开一次，回来还看不到就不再自己重开）。你点按钮重开的不算
    static func relaunch(resume: Bool = true, auto: Bool = false) {
        if resume { saveResume(.screen, relaunched: auto || (Self.resume?.relaunched ?? false)) }
        guideLog.notice("setup: relaunching")
        if let hook = relaunchHook { hook(); return }
        guard !testing else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        // 路径里有空格（Typefly Desk.app）：当 $0 传进去
        p.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", Bundle.main.bundlePath]
        try? p.run()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { exit(0) }
    }

    /// 系统里屏幕录制开了没有：正在跑的向导在你拨开关以后还看不出来（要重开才算），另开一个向导进程问一下系统
    static func screenOnInSystem() async -> Bool {
        if let fake = fakeSystemScreen { return fake }
        if pretendMissing.contains(.screen) || fakeState != nil { return false }
        guard let exe = Bundle.main.executableURL else { return false }
        return await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                p.executableURL = exe
                p.arguments = ["--check-screen"]
                p.standardOutput = FileHandle.nullDevice
                p.standardError = FileHandle.nullDevice
                do { try p.run() } catch { cont.resume(returning: false); return }
                let deadline = Date().addingTimeInterval(3)
                while p.isRunning && Date() < deadline { usleep(50_000) }
                if p.isRunning { p.terminate(); cont.resume(returning: false); return }
                cont.resume(returning: p.terminationStatus == 0)
            }
        }
    }

    /// 屏幕录制真的能用了没有：截一张很小的图（64×40，不保存、不给谁看），截得到才算。
    /// 只截向导自己的窗口（提问框）：别的 App 的东西不进这张图
    static func testShot() async -> Bool {
        if let fake = fakeShotWorks { return fake }
        guard CGPreflightScreenCaptureAccess() else { return false }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let own = content.windows.filter { $0.owningApplication?.processID == getpid() && $0.frame.width > 20 }
            guard let display = own.first.flatMap({ w in content.displays.first { $0.frame.intersects(w.frame) } }) ?? content.displays.first
            else { return false }
            let filter = own.isEmpty ? SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
                                     : SCContentFilter(display: display, including: own)
            let config = SCStreamConfiguration()
            config.width = 64
            config.height = 40
            config.showsCursor = false
            _ = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            return true
        } catch {
            return false
        }
    }

    // MARK: 卡片

    /// 收起来了：allSet 是都好了（不是你点了「先不管」）
    var onClose: ((_ allSet: Bool) -> Void)?

    private let panel: GuidePanel
    /// 圈系统设置里那个开关用的（和带路时圈东西的不是同一个：两个可以同时在）
    private lazy var overlay = GuideOverlay()
    /// 系统设置旁边的提示条
    private(set) lazy var strip = PermissionStrip()
    private var timer: Timer?
    private(set) var isShown = false
    private var reason: String?
    /// 现在这一步、走到哪儿了
    private(set) var current: Item?
    private(set) var phase: Phase = .start
    /// 这一次跳过的（麦克风）
    private var skipped: Set<Item> = []
    /// 点了「打开设置」的那一步：系统设置开着那一页时，旁边摆提示条、圈开关
    private(set) var opened: Item?
    /// 屏幕录制：系统说开着，截一张却截不到
    private var screenBroken = false
    private var shooting = false
    private var asking = false
    private var relaunchPending = false
    private var flashing = false
    private var shownKey = ""
    private var ringAt: NSRect?
    private var detecting = false
    private var lastDetect = Date.distantPast
    /// 列表里看到向导没有（提示条按这个写字）
    private var rowMode: PermissionStrip.Mode = .unknown
    /// 测试用：圈在哪、怎么找到的（只有坐标，不截系统设置的图）
    private(set) var lastRing: (rect: NSRect, how: String)?

    init(panel: GuidePanel) { self.panel = panel }

    /// 摆出卡片，从第一个还没好的那一步开始。reason：用的时候缺了权限，说一句为什么（第一次打开是 nil）。
    /// resumed：刚重新打开回来，接着走
    func show(reason: String? = nil, resumed: Bool = false) {
        self.reason = reason
        isShown = true
        skipped = []
        opened = nil
        screenBroken = false
        relaunchPending = false
        flashing = false
        shownKey = ""
        let r = Self.resume
        current = Item.allCases.first { !isDone($0) }
        phase = .start
        if resumed, let r, r.item == .screen {
            if Item.screen.granted {
                // 刚重开回来、屏幕录制能用了：先在这一步截一张看看、打个 ✓，再往下走
                current = .screen
                phase = .checking
            } else if current == .screen {
                // 还没开好：接着等（系统设置可能还开着那一页）
                phase = .waiting
                opened = .screen
            }
        }
        if current == .microphone && Self.micStatus == .denied { phase = .denied }
        if current == nil { allDone(); return }
        render()
        startTimer()
        // 屏幕录制系统说开着：真的截一张看看
        if Item.screen.granted { confirmScreen() }
        tick()
        guideLog.notice("setup: shown at \(self.current?.title ?? "-", privacy: .public)\(resumed ? " (resumed)" : "")")
    }

    /// 收起来（不叫 onClose）：关提问框、换成别的样子时
    func stop() {
        isShown = false
        opened = nil
        flashing = false
        timer?.invalidate()
        timer = nil
        clearRing()
        strip.hide()
    }

    /// 「先不管，开始用」
    func skip() {
        guideLog.notice("setup: skipped")
        Self.seen = true
        Self.clearResume()
        stop()
        onClose?(false)
    }

    /// 卡片上的紫色按钮：打开设置、允许使用麦克风、退出并重新打开
    func primary() {
        guard isShown, !flashing, let item = current else { return }
        switch (item, phase) {
        case (.screen, .relaunch), (.screen, .stuck):
            Self.relaunch()
        case (.microphone, .start):
            askMic()
        case (_, .checking), (_, .asking):
            break
        default:
            openSettings(item)
        }
    }

    /// 卡片上的第二个按钮：麦克风那一步是「不用语音，跳过」；屏幕录制等你拨开关时是「已经开了？退出并重新打开」
    /// （系统那个「退出并重新打开」的提示被关掉了、向导又没看出来时用）
    func secondary() {
        guard isShown, !flashing, let item = current else { return }
        switch item {
        case .microphone:
            guideLog.notice("setup: microphone skipped")
            skipped.insert(.microphone)
            advance()
        case .screen:
            guideLog.notice("setup: relaunch asked")
            Self.relaunch()
        case .accessibility:
            break
        }
    }

    /// 马上再看一眼（以前的「再检查一次」）
    func recheck() { tick() }

    private func isDone(_ item: Item) -> Bool {
        if skipped.contains(item) { return true }
        if item == .screen { return Item.screen.granted && !screenBroken }
        return item.granted
    }

    private func openSettings(_ item: Item) {
        guideLog.notice("setup: open \(item.title, privacy: .public)")
        // 系统要你「退出并重新打开」时，回来接着走这一步
        if item == .screen { Self.saveResume(.screen, relaunched: Self.resume?.relaunched ?? false) }
        if Self.forReal { NSWorkspace.shared.open(item.settingsURL) }
        opened = item
        phase = .waiting
        rowMode = .unknown
        render()
        startTimer()
        // 系统设置开出来、翻到那一页要一会儿
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in self?.updateStrip() }
    }

    private func askMic() {
        phase = .asking
        render()
        guard Self.forReal, !Self.pretendMissing.contains(.microphone), !asking else { return }
        asking = true
        // 还没问过：系统弹「允许用麦克风吗」；以前没允许：马上回来说没允许
        AVCaptureDevice.requestAccess(for: .audio) { [weak self] ok in
            DispatchQueue.main.async {
                guard let self else { return }
                self.asking = false
                guard self.isShown, self.current == .microphone, self.phase == .asking else { return }
                if ok { self.stepDone(.microphone) } else { self.phase = .denied; self.render() }
            }
        }
    }

    private func startTimer() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// 每秒看一眼：开好了就打 ✓、走到下一步；屏幕录制系统里开了就重开；系统设置开着就摆提示条
    private func tick() {
        // 提问框换成了别的样子（你按住 ⌃⌥G 说话、问了别的）：卡片不再摆回来
        if isShown && !flashing && !panel.setupShown { stop(); return }
        guard isShown, !flashing, let item = current else { return }
        switch item {
        case .screen:
            if Item.screen.granted && !screenBroken {
                if phase != .checking { confirmScreen() }
            } else if phase == .waiting || phase == .relaunch || phase == .stuck || Self.settingsApp != nil {
                checkSystemScreen()
            }
        case .accessibility:
            if item.granted { stepDone(item); return }
        case .microphone:
            if item.granted { stepDone(item); return }
            if phase == .start && Self.micStatus == .denied { phase = .denied }
        }
        render()
        updateStrip()
    }

    /// 屏幕录制：真的截一张，截得到就 ✓；截不到（系统说开着）就看要不要重开
    private func confirmScreen() {
        guard !shooting else { return }
        shooting = true
        let wasCurrent = current == .screen
        if wasCurrent { phase = .checking; render() }
        Task { @MainActor [weak self] in
            let ok = await Self.testShot()
            guard let self else { return }
            self.shooting = false
            guard self.isShown else { return }
            if ok {
                self.screenBroken = false
                if self.current == .screen { self.stepDone(.screen) }
                return
            }
            guideLog.notice("setup: test shot failed")
            self.screenBroken = true
            // 别的步骤上发现的：回到屏幕录制这一步
            if self.current != .screen { self.current = .screen; self.opened = nil }
            self.phase = Self.resume?.relaunched == true ? .stuck : .start
            self.render()
            self.checkSystemScreen()
        }
    }

    private var checkingSystem = false

    /// 另开一个向导进程问系统：开了（正在跑的这个还看不到）就说要重开，过 2 秒自己重开（只自己重开一次）
    private func checkSystemScreen() {
        guard !checkingSystem, !relaunchPending else { return }
        checkingSystem = true
        Task { @MainActor [weak self] in
            let on = await Self.screenOnInSystem()
            guard let self else { return }
            self.checkingSystem = false
            guard self.isShown, !self.flashing, self.current == .screen, self.phase != .checking else { return }
            guard on else {
                if self.phase == .relaunch || self.phase == .stuck { self.phase = self.opened == .screen ? .waiting : .start; self.render() }
                return
            }
            self.strip.hide()
            self.clearRing()
            if Self.resume?.relaunched == true {
                // 重开过一次还是看不到：不再自己重开
                if self.phase != .stuck { guideLog.notice("setup: screen on but still not visible after a relaunch") }
                self.phase = .stuck
                self.render()
                return
            }
            self.phase = .relaunch
            self.render()
            self.relaunchPending = true
            guideLog.notice("setup: screen recording is on, relaunching in 2 s")
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self else { return }
                self.relaunchPending = false
                guard self.isShown, self.current == .screen, self.phase == .relaunch else { return }
                Self.relaunch(auto: true)
            }
        }
    }

    /// 这一步好了：打个 ✓（0.9 秒），再走到下一步
    private func stepDone(_ item: Item) {
        guard !flashing else { return }
        guideLog.notice("setup: \(item.title, privacy: .public) is on")
        // 屏幕录制好了：后面几步不用重开，不再记着「回来接着走」
        if item == .screen { Self.clearResume() }
        flashing = true
        opened = nil
        clearRing()
        strip.hide()
        render(flash: item)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
            guard let self else { return }
            self.flashing = false
            guard self.isShown else { return }
            self.advance()
        }
    }

    /// 走到下一个还没好的；都好了就收尾
    private func advance() {
        opened = nil
        rowMode = .unknown
        current = Item.allCases.first { !isDone($0) }
        phase = .start
        guard let item = current else { allDone(); return }
        if item == .microphone && Self.micStatus == .denied { phase = .denied }
        render()
    }

    private func allDone() {
        Self.seen = true
        Self.clearResume()
        opened = nil
        clearRing()
        strip.hide()
        let micSkipped = skipped.contains(.microphone)
        panel.showSetupCard(GuidePanel.SetupCard(
            headline: micSkipped ? String(localized: "可以用了 ✓") : String(localized: "都打开了 ✓"),
            text: micSkipped ? String(localized: "没开麦克风：打字问就行，以后想用语音再打开。") : String(localized: "可以用了。"),
            dots: dots(flash: nil), primary: nil, secondary: nil, pill: String(localized: "都打开了 ✓"), done: true, skipAll: false))
        guideLog.notice("setup: all done")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            // 这 1.2 秒里提问框换成了别的样子（你开始问了）：不再把它换回提问的样子
            guard let self, self.isShown, self.panel.setupShown else { return }
            self.stop()
            self.onClose?(true)
        }
    }

    private func dots(flash: Item?) -> [GuidePanel.SetupDot] {
        Item.allCases.map { x in
            if skipped.contains(x) { return .skipped }
            if x == flash { return .done }
            if x == current { return .current }
            return isDone(x) ? .done : .later
        }
    }

    private var settingsFront: Bool {
        guard let app = Self.settingsApp else { return false }
        return NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
    }

    /// 摆卡片（和上次一样就不动）
    private func render(flash: Item? = nil) {
        guard isShown, let item = flash ?? current else { return }
        let n = Item.allCases.count
        let i = item.rawValue + 1
        let name = Self.names.first ?? "Typefly Desk"
        var action: String
        var primary: String?
        var enabled = true
        var secondary: String?
        if flash != nil {
            action = String(localized: "好了 ✓")
        } else {
            switch (item, phase) {
            case (.microphone, .start):
                action = String(localized: "点「允许使用麦克风」，系统会弹出一个小窗口，点里面的「允许」。")
                primary = String(localized: "允许使用麦克风")
            case (.microphone, .asking):
                action = String(localized: "系统弹出了一个小窗口：点里面的「允许」。")
                primary = String(localized: "等你点「允许」…")
                enabled = false
            case (.microphone, .denied):
                action = String(localized: "之前没有允许。点「打开设置」，在「麦克风」列表里打开「\(name)」的开关。")
                primary = String(localized: "打开设置")
            case (_, .checking):
                action = String(localized: "正在试着看一下屏幕…")
                primary = String(localized: "正在检查…")
                enabled = false
            case (_, .relaunch):
                action = String(localized: "系统设置里打开了 ✓ 我要重新打开一下才看得到屏幕：2 秒后自己重开，回来接着走。")
                primary = String(localized: "退出并重新打开")
            case (_, .stuck):
                action = String(localized: "系统设置里开着，我还是看不到屏幕。点「退出并重新打开」再试一次；还不行，就在列表里选中我、点「−」删掉，再把我的图标拖进去。")
                primary = String(localized: "退出并重新打开")
            case (_, .waiting):
                action = item == .microphone
                    ? String(localized: "在「麦克风」列表里打开「\(name)」的开关。")
                    : String(localized: "在「\(item.listName)」列表里打开「\(name)」的开关；列表里没有我，就把设置窗口旁边的图标拖进去。")
                if settingsFront {
                    primary = String(localized: "等你打开开关…")
                    enabled = false
                } else {
                    primary = String(localized: "打开设置")
                }
            default:
                action = String(localized: "点「打开设置」，再照着设置窗口旁边的提示做。")
                primary = String(localized: "打开设置")
            }
            if item == .microphone { secondary = String(localized: "不用语音，跳过") }
            if item == .screen && phase == .waiting { secondary = String(localized: "已经开了？退出并重新打开") }
        }
        var text = item.why + "\n" + action
        if let reason, flash == nil { text = reason + "\n" + text }
        let card = GuidePanel.SetupCard(headline: String(localized: "\(i)/\(n) · \(item.title)") + (flash != nil ? " ✓" : ""),
                                        text: text, dots: dots(flash: flash), primary: primary, primaryEnabled: enabled,
                                        secondary: secondary, pill: String(localized: "先打开权限 \(i)/\(n)"), done: flash != nil,
                                        skipAll: flash == nil)
        let key = "\(card)"
        guard key != shownKey || !panel.setupShown else { return }
        shownKey = key
        panel.showSetupCard(card)
    }

    // MARK: 系统设置旁边的提示条、圈开关

    private func updateStrip() {
        guard isShown, !flashing, let item = current, opened == item, phase == .waiting, !isDone(item),
              let app = Self.settingsApp, settingsFront,
              let wid = WindowList.top(of: app.processIdentifier), let wf = WindowList.frame(wid) else {
            strip.hide()
            clearRing()
            return
        }
        let drag = item != .microphone
        strip.show(beside: wf, mode: rowMode, list: item.listName, drag: drag)
        // 在后台看一眼列表里有没有向导（不要每秒都看：读系统设置的控件、认字要一会儿）
        guard !detecting, Date().timeIntervalSince(lastDetect) > 1.2 else { return }
        detecting = true
        lastDetect = Date()
        let pid = app.processIdentifier, names = Self.names
        Task { @MainActor [weak self] in
            let found = await Self.findRow(pid: pid, names: names)
            guard let self else { return }
            self.detecting = false
            guard self.isShown, !self.flashing, self.current == item, self.phase == .waiting, self.settingsFront else { return }
            switch found {
            case .switchAt(let r):
                self.rowMode = .switchOn
                self.draw(r, label: String(localized: "拨开这个开关"), how: "switch")
            case .rowAt(let r):
                self.rowMode = .switchOn
                self.draw(r, label: String(localized: "拨开这一行右边的开关"), how: "row (text)")
            case .absent:
                self.rowMode = .drag
                self.clearRing()
            case .unknown:
                self.rowMode = .unknown
                self.clearRing()
            }
            if let wf = WindowList.top(of: pid).flatMap(WindowList.frame) {
                self.strip.show(beside: wf, mode: self.rowMode, list: item.listName, drag: drag)
            }
        }
    }

    private func draw(_ r: NSRect, label: String, how: String) {
        lastRing = (r, how)
        guard ringAt != r else { return }
        ringAt = r
        guideLog.notice("setup: ring (\(how, privacy: .public))")
        let on = NSScreen.screens.first { $0.frame.intersects(r) } ?? NSScreen.main ?? NSScreen.screens[0]
        overlay.point(at: r, label: label, number: 0, done: false, on: on.frame)
        panel.avoid(r)
    }

    private func clearRing() {
        guard ringAt != nil || overlay.isVisible else { return }
        ringAt = nil
        overlay.hide()
        panel.avoid(nil)
    }

    /// 系统设置那一页的列表里：向导那一行的开关、那一行，没有，还是看不出来
    enum RowFound { case switchAt(NSRect), rowAt(NSRect), absent, unknown }

    static func findRow(pid: pid_t, names: [String]) async -> RowFound {
        if AXIsProcessTrusted() {
            let r = await AX.run { findSwitch(pid: pid, names: names) }
            if let s = r.switchRect { return .switchAt(s) }
            if r.read { return r.nameSeen ? .unknown : .absent }
        }
        if !axOnly, CGPreflightScreenCaptureAccess() {
            if let row = await findRowByText(pid: pid, names: names) { return .rowAt(row) }
            return .absent
        }
        return .unknown
    }

    /// 读那个 App 最前面的窗口：写着 names 之一的那段字，和它同一行、在它右边的开关（AppKit 全局坐标）。
    /// 开关自己的名字就是向导的名字时直接用它。read：读到窗口了没有；nameSeen：看到向导的名字没有
    static func findSwitch(pid: pid_t, names: [String]) -> (switchRect: NSRect?, nameSeen: Bool, read: Bool) {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1.5)
        guard let w = AX.element(app, kAXFocusedWindowAttribute) ?? AX.elements(app, kAXWindowsAttribute).first,
              let wf = AX.frame(w) else { return (nil, false, false) }
        var texts: [CGRect] = []
        var toggles: [(CGRect, String)] = []
        var queue: [(AXUIElement, Int)] = [(w, 0)]
        var seen = 0
        let deadline = Date().addingTimeInterval(2.5)
        while !queue.isEmpty && seen < 5000 && Date() < deadline {
            let (x, depth) = queue.removeFirst()
            seen += 1
            let r = AX.role(x)
            if AX.isToggle(r, AX.subrole(x)), let f = AX.frame(x), f.width > 4 {
                toggles.append((f, AX.name(x)))
                continue
            }
            if r == kAXStaticTextRole, let f = AX.frame(x), f.width > 4 {
                let v = AX.string(x, kAXValueAttribute) ?? AX.string(x, kAXDescriptionAttribute) ?? ""
                if names.contains(where: { AX.likeness(v, $0) == 3 }) { texts.append(f) }
            }
            if depth < 40 { queue += AX.children(x).map { ($0, depth + 1) } }
        }
        func appKit(_ r: CGRect) -> NSRect { NSRect(x: r.minX, y: WindowList.mainHeight - r.maxY, width: r.width, height: r.height) }
        // 在窗口里看得见的才算（列表长、那一行滚出去了就不算找到）
        func visible(_ r: CGRect) -> Bool { wf.insetBy(dx: -2, dy: -2).contains(CGPoint(x: r.midX, y: r.midY)) }
        let nameSeen = texts.contains(where: visible) || toggles.contains { t in visible(t.0) && names.contains { AX.likeness(t.1, $0) >= 2 } }
        if let named = toggles.first(where: { t in visible(t.0) && names.contains { AX.likeness(t.1, $0) >= 2 } }) {
            return (appKit(named.0), true, true)
        }
        for text in texts where visible(text) {
            let row = toggles.map(\.0).filter { abs($0.midY - text.midY) < max(16, text.height) && $0.minX > text.maxX && visible($0) }
            if let sw = row.min(by: { $0.minX < $1.minX }) { return (appKit(sw), true, true) }
        }
        return (nil, nameSeen, true)
    }

    /// 没有辅助功能、只有录屏：截那个 App 最前面的窗口，在本机认字（不保存、不上传），找到向导的名字，圈住那一行（开关在最右边）
    static func findRowByText(pid: pid_t, names: [String]) async -> NSRect? {
        guard let wid = WindowList.top(of: pid), let wf = WindowList.frame(wid),
              let shot = try? await ScreenShot.capture(window: wid, forAI: false) else { return nil }
        let texts = await TextFinder.find(in: shot.image, upscale: shot.scale < 1.5)
        guard let hit = texts.first(where: { t in names.contains { AX.likeness(t.text, $0) >= 2 } }) else { return nil }
        let sf = shot.screenFrame
        let t = NSRect(x: sf.minX + hit.box.minX * sf.width, y: sf.minY + hit.box.minY * sf.height,
                       width: hit.box.width * sf.width, height: hit.box.height * sf.height)
        let left = max(wf.minX + 4, t.minX - 36)
        return NSRect(x: left, y: t.midY - 16, width: max(60, wf.maxX - 16 - left), height: 32)
    }
}
