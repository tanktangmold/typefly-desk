import AppKit
import AVFoundation
import CoreImage.CIFilterBuiltins
import ServiceManagement
import SwiftUI

// MARK: - 菜单栏图标和设置窗口（Typefly Desk 自己的，不靠输入法）

/// 菜单栏上的小飞：叫它、设置、退出
@MainActor final class DeskMenu: NSObject, NSMenuDelegate {
    static let shared = DeskMenu()
    private var item: NSStatusItem?

    func install() {
        guard item == nil else { return }
        let i = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let image = NSImage(systemSymbolName: "paperplane.fill", accessibilityDescription: "Typefly Desk")
        image?.isTemplate = true
        i.button?.image = image
        i.button?.toolTip = "Typefly Desk"
        let m = NSMenu()
        m.delegate = self
        i.menu = m
        item = i
        NotificationCenter.default.addObserver(self, selector: #selector(liveBadge), name: WindowFrames.changed, object: WindowFrames.shared)
        NotificationCenter.default.addObserver(self, selector:#selector(liveBadge),name:TaskMovie.changed,object:nil)
        liveBadge()
        for n in [NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(suspendCapture), name: n, object: nil)
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ t: String, _ sel: Selector, on: Bool = false, key: String = "") {
            let it = NSMenuItem(title: t, action: sel, keyEquivalent: key)
            it.target = self
            it.state = on ? .on : .off
            menu.addItem(it)
        }
        add(String(localized: "叫小飞来（双击 Control）"), #selector(ask))
        add(String(localized: "说「呼叫小飞」就来"), #selector(wake), on: WakeWord.on)
        add(TaskMovie.shared.active ? "停止录屏并保存" : "录制当前任务窗口…",#selector(movie))
        let live = WindowFrames.shared.active
        add(live ? String(localized: "停止本机实时读屏") : String(localized: "本机实时读屏…"), #selector(toggleLive), on: live)
        if live { add(String(localized: "读取当前窗口文字"), #selector(readLive)) }
        menu.addItem(.separator())
        add("独立浏览窗口…", #selector(openModeling))
        add(String(localized: "历史记录…"), #selector(history))
        if DeskModel.shared.stepsLeft > 0 { add(String(localized: "开始使用…"), #selector(gettingStarted)) }
        add(String(localized: "设置…"), #selector(settings), key: ",")
        menu.addItem(.separator())
        add(String(localized: "iPhone 上的 Typefly AI 输入法…"), #selector(keyboard))
        menu.addItem(.separator())
        add(String(localized: "退出 Typefly Desk"), #selector(quit), key: "q")
    }
    @objc private func movie() {ScreenGuide.shared.movieCommand(TaskMovie.shared.active ? .stop : .start)}
    @objc private func suspendCapture() { WindowFrames.shared.stop();TaskMovie.shared.stop() }
    @objc private func liveBadge() {
        if TaskMovie.shared.active {
            let m=TaskMovie.shared
            item?.length=NSStatusItem.variableLength
            item?.button?.imagePosition = .imageLeading
            item?.button?.title=" "+m.status
            if !m.recording {
                item?.button?.image=NSImage(systemSymbolName:"hourglass",accessibilityDescription:m.status)
                item?.button?.contentTintColor = .systemOrange
                item?.button?.toolTip="窗口录屏 · "+m.status
                return
            }
            let image=NSImage(systemSymbolName:"record.circle.fill",accessibilityDescription:"正在录屏，点菜单停止")
            image?.isTemplate=true
            item?.button?.image=image
            item?.button?.contentTintColor = .systemRed
            item?.button?.toolTip="正在录制任务窗口，点菜单停止并保存"
            return
        }
        item?.length=NSStatusItem.squareLength
        item?.button?.title=""
        item?.button?.imagePosition = .imageOnly
        item?.button?.contentTintColor=nil
        let active = WindowFrames.shared.active
        let label = active ? String(localized: "正在本机观察任务窗口，点击可停止") : "Typefly Desk"
        let image = NSImage(systemSymbolName: active ? "eye.circle.fill" : "paperplane.fill", accessibilityDescription: label)
        image?.isTemplate = true; item?.button?.image = image; item?.button?.toolTip = label
    }
    @objc private func toggleLive() { ScreenGuide.shared.toggleWindowObservation() }
    @objc private func readLive() { ScreenGuide.shared.readWindowObservation() }
    private var openingBrowser=false
    @objc private func openModeling() {
        guard !openingBrowser else {return}
        openingBrowser=true
        Task { @MainActor in
            defer {self.openingBrowser=false}
            await self.showBrowser()
        }
    }
    private func presentBrowserAlert(_ alert:NSAlert) -> NSApplication.ModalResponse {
        NSApp.activate(ignoringOtherApps:true)
        alert.window.level=NSWindow.Level(rawValue:Int(CGWindowLevelForKey(.mainMenuWindow))+3)
        alert.window.collectionBehavior=[.moveToActiveSpace,.fullScreenAuxiliary]
        alert.window.center()
        return alert.runModal()
    }
    private func showBrowser() async {
        let workspace = CADWorkspace.shared
        if !workspace.running {
            let info=NSAlert()
            info.messageText="打开独立浏览窗口？"
            info.informativeText="新窗口会打开空白页，请在地址栏输入网址。登录状态与日常 Chrome 分开。只保留一个网页，保持 100% 缩放。在网页中唤出小飞，选「帮我做」，即可使用独立点击、滚动、拖动和输入。按 Esc 可停止任务。"
            info.addButton(withTitle:"打开独立浏览窗口")
            info.addButton(withTitle:"取消")
            guard presentBrowserAlert(info) == .alertFirstButtonReturn else {return}
        }
        do {try await workspace.open()} catch {
            let errorPanel=NSAlert()
            errorPanel.messageText="无法打开独立浏览窗口"
            errorPanel.informativeText=(error as? CADWorkspace.LaunchError)?.errorDescription ?? "请检查应用程序目录中的 Google Chrome 和独立配置目录是否可用。"+error.localizedDescription
            _ = presentBrowserAlert(errorPanel)
        }
    }
    @objc private func ask() { ScreenGuide.shared.start() }
    @objc private func wake() { WakeWord.on.toggle() }
    @objc private func history() { ScreenGuide.shared.openHistory() }
    @objc private func settings() { DeskSettings.shared.show() }
    @objc private func gettingStarted() { DeskSettings.shared.show(page: .start) }
    @objc private func keyboard() { KeyboardApp.open() }
    @objc private func quit() { NSApp.terminate(nil) }
}

/// Typefly AI 输入法（iPhone）：只是入口，不弹窗、不提醒，你自己点才打开
enum KeyboardApp {
    /// ct=desk：App Store Connect 里能看到有多少人是从这里过去的
    static let url = URL(string: "https://apps.apple.com/app/apple-store/id6838579900?pt=129798777&ct=desk&mt=8")!
    /// 在 Mac 上点：用浏览器开 iPhone 那一页。直接 open(url) 会进 Mac 的 App Store，把它当成「为 iPad 设计」的 App 显示 iPad 截图
    static let webURL = URL(string: "https://apps.apple.com/app/id6838579900?platform=iphone&pt=129798777&ct=desk&mt=8")!
    static func open() {
        let probe = URL(string: "https://example.com")!
        if let browser = NSWorkspace.shared.urlForApplication(toOpen: probe), !browser.path.contains("App Store") {
            NSWorkspace.shared.open([webURL], withApplicationAt: browser, configuration: NSWorkspace.OpenConfiguration())
        } else { NSWorkspace.shared.open(webURL) }
    }
    static let qr: NSImage = {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(url.absoluteString.utf8)
        f.correctionLevel = "M"
        guard let ci = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let cg = CIContext().createCGImage(ci, from: ci.extent) else { return NSImage() }
        return NSImage(size: NSSize(width: cg.width + 32, height: cg.height + 32), flipped: false) { r in
            NSColor.white.setFill(); r.fill()
            NSGraphicsContext.current?.cgContext.interpolationQuality = .none
            NSGraphicsContext.current?.cgContext.draw(cg, in: CGRect(x: 16, y: 16, width: cg.width, height: cg.height))
            return true
        }
    }()
}

@MainActor final class DeskSettings: NSObject, NSWindowDelegate {
    static let shared = DeskSettings()
    private(set) var window: NSWindow?

    func show(page: DeskPage? = nil) {
        if let page { DeskModel.shared.page = page }
        else if DeskModel.shared.stepsLeft > 0 && window?.isVisible != true { DeskModel.shared.page = .start }
        if window == nil {
            let host = NSHostingController(rootView: DeskSettingsView(m: DeskModel.shared))
            host.sizingOptions = [.preferredContentSize]
            let w = NSWindow(contentViewController: host)
            w.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
            w.title = String(localized: "Typefly Desk 设置")
            w.toolbarStyle = .unified
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.center()
            window = w
        }
        DeskModel.shared.reload()
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(nil)
    }
}

/// 设置窗口背后的数
@MainActor final class DeskModel: ObservableObject {
    static let shared = DeskModel()
    @Published var service = DeskAI.service { didSet { if service != oldValue { key = ""; DeskAI.service = service; models = []; note = "" } } }
    @Published var models: [String] = []
    @Published var model = ""
    @Published var key = ""
    @Published var url = DeskAI.otherURL
    @Published var connected = false
    @Published var note = ""
    @Published var bad = false
    @Published var working = false
    @Published var wake = WakeWord.on { didSet { if wake != oldValue { WakeWord.on = wake } } }
    @Published var bigNote = BigNote.on { didSet { if bigNote != oldValue { BigNote.on = bigNote } } }
    @Published var speaks = Speaker.on { didSet { if speaks != oldValue { Speaker.on = speaks } } }
    /// 声音变了（选了、下载了新的）：菜单重画
    @Published var voices = 0
    @Published var page = DeskPage.start
    @Published var replyStyle = ReplyStyle.current { didSet { ReplyStyle.current = replyStyle } }
    @Published var cursorPace = CursorPace.read() { didSet { if cursorPace != oldValue { cursorPace.save() } } }
    @Published var mcpOn = MCPServer.on { didSet { if mcpOn != MCPServer.on { MCPServer.on = mcpOn }; mcpRefresh() } }
    @Published var mcpURL = ""
    @Published var mcpToken = ""
    @Published var mcpLast = ""
    var mcpCommand: String { Bundle.main.executablePath ?? "TypeflyGuide" }
    var mcpJSON: String { "{\"mcpServers\": {\"typefly-desk\": {\"command\": \"\(mcpCommand)\", \"args\": [\"--mcp\"]}}}" }
    func mcpRefresh() {
        mcpURL = MCPServer.shared.port == 0 ? "" : MCPServer.shared.url
        mcpToken = MCPServer.shared.token
        mcpLast = MCPServer.shared.lastUse.map { d in
            let f = DateFormatter(); f.setLocalizedDateFormatFromTemplate("MMMd HH:mm:ss")
            return f.string(from: d) + " · " + String(localized: "共 \(MCPServer.shared.calls) 次")
        } ?? ""
    }
    func resetMCPToken() { MCPServer.shared.resetToken(); mcpRefresh() }
    @Published var aiReady = DeskAI.ready
    @Published var screenOK = SetupGuide.Item.screen.granted
    @Published var axOK = SetupGuide.Item.accessibility.granted
    @Published var micOK = SetupGuide.Item.microphone.granted
    @Published var triedIt = UserDefaults.standard.bool(forKey: "desk.triedIt")
    /// 「开始使用」还有几步没做（麦克风不算：可以不开）
    var stepsLeft: Int { [aiReady, screenOK, axOK, triedIt].filter { !$0 }.count }
    private var timer: Timer?
    /// 窗口开着时每秒看一眼：在系统设置里拨好了开关，这里马上打 ✓
    func watch(_ on: Bool) {
        timer?.invalidate(); timer = nil
        refreshSteps()
        guard on else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in Task { @MainActor in DeskModel.shared.refreshSteps() } }
    }
    func refreshSteps() {
        aiReady = DeskAI.ready
        screenOK = SetupGuide.Item.screen.granted
        axOK = SetupGuide.Item.accessibility.granted
        micOK = SetupGuide.Item.microphone.granted
        triedIt = UserDefaults.standard.bool(forKey: "desk.triedIt")
        mcpRefresh()
    }
    func openPermission(_ item: SetupGuide.Item) {
        switch item {
        case .microphone where AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { _ in Task { @MainActor in DeskModel.shared.refreshSteps() } }
        case .screen:
            // 先问一次：系统才会把 Typefly Desk 放进列表里
            if !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }
            NSWorkspace.shared.open(item.settingsURL)
        case .accessibility:
            _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: false] as CFDictionary)
            NSWorkspace.shared.open(item.settingsURL)
        default: NSWorkspace.shared.open(item.settingsURL)
        }
    }
    func tryIt() {
        UserDefaults.standard.set(true, forKey: "desk.triedIt")
        refreshSteps()
        DeskSettings.shared.window?.orderOut(nil)
        ScreenGuide.shared.start()
    }
    @Published var atLogin = false
    private var server: LoopbackServer?
    private var waiting: CheckedContinuation<URLComponents, Error>?

    func reload() {
        service = DeskAI.service
        cursorPace = CursorPace.read()
        connected = ChatGPTAuth.isConnected
        wake = WakeWord.on
        speaks = Speaker.on
        bigNote = BigNote.on
        Voices.reload()
        voices += 1
        atLogin = SMAppService.mainApp.status == .enabled
        url = DeskAI.otherURL
        key = ""
        model = [.chatgpt: DeskAI.chatgptModel, .claude: DeskAI.claudeModel, .other: DeskAI.otherModel][service] ?? ""
        if DeskAI.own && DeskAI.ready { Task { await loadModels() } }
    }
    var hasKey: Bool { service == .claude ? !DeskAI.claudeKey.isEmpty : !DeskAI.otherKey.isEmpty }

    func pickModel(_ m: String) {
        model = m
        switch service {
        case .chatgpt: DeskAI.chatgptModel = m
        case .claude: DeskAI.claudeModel = m
        case .other: DeskAI.otherModel = m
        case .keyboard: break
        }
    }
    private func say(_ s: String, bad b: Bool = false) { note = s; bad = b }

    func loadModels() async {
        let s = service
        guard s != .keyboard else { return }
        do {
            let list = try await DeskAI.models(of: s)
            guard s == service else { return }
            models = list
            if !list.contains(model), let first = list.first { pickModel(first) }
            say(DeskAI.ready ? String(localized: "接好了，可以用了。") : "")
        } catch {
            guard s == service else { return }
            say((error as? LocalizedError)?.errorDescription ?? error.localizedDescription, bad: true)
        }
    }

    /// 「同意并保存」：Key 只进钥匙串
    var credential: String {
        switch service {
        case .chatgpt: return "chatgpt.tokens"
        case .claude: return Keychain.active("claude.key")
        case .other: return Keychain.active("other.key")
        case .keyboard: return ""
        }
    }
    func authorizeCredential() async {
        guard !working, !credential.isEmpty else { return }
        let name = credential
        working = true
        defer { working = false }
        let ok = await Task.detached { Keychain.authorize(name) }.value
        guard name == credential else { return }
        guard ok && !Keychain.blocked(name) else {
            say("钥匙串仍未授权，已停止重试。", bad: true)
            return
        }
        reload()
        say("已获得钥匙串访问权限。")
    }
    func saveKey() {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if !k.isEmpty && !Keychain.saveAPI(k, base: service == .claude ? "claude.key" : "other.key") {
            say("未能保存密钥，已停止连接。", bad: true)
            return
        }
        if service == .other { DeskAI.otherURL = DeskAI.base(url) }
        key = ""
        say(String(localized: "正在连接…"))
        Task { await loadModels() }
    }
    func forgetKey() {
        guard Keychain.forgetAPI(credential) else { say("未能删除密钥。", bad: true); return }
        models = []
        say("")
        objectWillChange.send()
    }

    // MARK: ChatGPT 登录：在这台 Mac 上开一个只收一次的回调地址，用默认浏览器打开登录页

    func connect() async {
        guard !working else { return }
        working = true
        say(String(localized: "已在浏览器打开 ChatGPT 登录页，登录并允许以后回到这里…"))
        defer { working = false; server?.stop(); server = nil }
        do {
            let s = LoopbackServer()
            server = s
            let port = try await s.start()
            let (url, pending) = ChatGPTAuth.makeAuthorization(redirectURI: "http://127.0.0.1:\(port)/auth/callback")
            let back: URLComponents = try await withCheckedThrowingContinuation { k in
                waiting = k
                s.onCallback = { c in Task { @MainActor in DeskModel.shared.finish(.success(c)) } }
                NSWorkspace.shared.open(url)
            }
            DeskSettings.shared.show()
            _ = try await ChatGPTAuth.finish(callback: back, pending: pending)
            connected = true
            await loadModels()
        } catch is CancellationError { say("") }
        catch { say((error as? LocalizedError)?.errorDescription ?? error.localizedDescription, bad: true) }
    }
    func cancel() { finish(.failure(CancellationError())) }
    private func finish(_ r: Result<URLComponents, Error>) {
        let k = waiting
        waiting = nil
        k?.resume(with: r)
    }
    func disconnect() async { await ChatGPTAuth.disconnect(); connected = false; models = []; say("") }

    func pick(voice id: String, language: String) {
        Voices.choose(id, language: language)
        voices += 1
        Speaker.shared.sample(language: language)
    }
    /// 「默认 · 月（高音质）」：没选的时候用的是哪个
    func defaultTitle(_ language: String) -> String {
        let was = Voices.chosen(language: language)?.id
        Voices.choose(nil, language: language)
        let name = Voices.info(for: language)?.name
        Voices.choose(was, language: language)
        return name.map { String(localized: "默认 · \($0)") } ?? String(localized: "默认")
    }
    func login(_ on: Bool) {
        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } } catch { say(error.localizedDescription, bad: true) }
        atLogin = SMAppService.mainApp.status == .enabled
    }
}

struct DeskSettingsView: View {
    @AppStorage("cadAutomaticPointer") private var cadAutomaticPointer = false
    @ObservedObject var m: DeskModel

    var body: some View {
        NavigationSplitView {
            List(DeskPage.allCases, selection: $m.page) { p in
                Label(p.title, systemImage: p.symbol)
                    .badge(p == .start && m.stepsLeft > 0 ? Text(verbatim: "\(m.stepsLeft)") : nil)
                    .tag(p)   // tag 要放最后：放在 badge 前面会被盖掉，点了不换页
            }
            .navigationSplitViewColumnWidth(215)
        } detail: {
            Group {
                switch m.page {
                case .start: start
                case .ai: aiPage
                case .permissions: permissionsPage
                case .keys: keysPage
                case .voice: voicePage
                case .agents: agentsPage
                case .general: generalPage
                case .phone: phonePage
                }
            }
            .navigationTitle(m.page.title)
        }
        .frame(width: 790, height: 560)
        .onAppear { m.watch(true) }
        .onDisappear { m.watch(false) }
    }

    // MARK: 开始使用：一步一步

    private var start: some View {
        Form {
            Section {
                Text("跟着下面几步走一遍，大约 2 分钟。做好的会打上 ✓。").foregroundStyle(.secondary)
            }
            Section {
                step(1, done: m.aiReady, title: "接上 AI", detail: "小飞要靠 AI 看懂屏幕、想下一步。可以用你的 ChatGPT 订阅，或者 Claude 等服务的 API Key。") {
                    Button(m.aiReady ? "换一个" : "去接上") { m.page = .ai }
                }
                step(2, done: m.screenOK, title: "允许看屏幕", detail: "系统设置 › 隐私与安全性 › 录屏与系统录音：打开 Typefly Desk 右边的开关。开好以后系统会让你「退出并重新打开」，点它就行。") {
                    Button("打开系统设置") { m.openPermission(.screen) }
                }
                step(3, done: m.axOK, title: "允许替你点按和打字", detail: "系统设置 › 隐私与安全性 › 辅助功能：打开 Typefly Desk 右边的开关。") {
                    Button("打开系统设置") { m.openPermission(.accessibility) }
                }
                step(4, done: m.micOK, title: "允许听你说话（可以不开）", detail: "想直接说话、说「呼叫小飞」叫它，就要麦克风。说的话只在这台 Mac 上认字。") {
                    Button("允许麦克风") { m.openPermission(.microphone) }
                }
                step(5, done: m.triedIt, title: "记住怎么叫它", detail: "在任何 App 里双击 Control，小飞就出来；说一句或打一句要做的事。做的时候按 Esc 马上停。") {
                    Button("现在试一下") { m.tryIt() }
                }
            } footer: {
                Text("以后在屏幕右上角的纸飞机图标 › 设置… 里随时回到这里。").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func step<B: View>(_ n: Int, done: Bool, title: LocalizedStringKey, detail: LocalizedStringKey, @ViewBuilder button: () -> B) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle().fill(done ? Color.green : Color.accentColor.opacity(0.15)).frame(width: 26, height: 26)
                if done { Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(.white) }
                else { Text(verbatim: "\(n)").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.accentColor) }
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if done { Text("好了").foregroundStyle(.secondary) } else { button() }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    // MARK: 权限

    private var permissionsPage: some View {
        Form {
            Section {
                perm(.screen, ok: m.screenOK, "屏幕录制", "看屏幕上有什么。只在要看下一步时截一张，不保存。")
                perm(.accessibility, ok: m.axOK, "辅助功能", "替你点按钮、填框、改设置。")
                perm(.microphone, ok: m.micOK, "麦克风", "听你说话。只在这台 Mac 上认字，不上传、不保存。")
            } footer: {
                Text("开关在系统设置 › 隐私与安全性 里。开关你自己拨，小飞不替你拨。").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
    private func perm(_ item: SetupGuide.Item, ok: Bool, _ title: LocalizedStringKey, _ why: LocalizedStringKey) -> some View {
        LabeledContent {
            if ok { Label("已允许", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
            else { Button("打开系统设置") { m.openPermission(item) } }
        } label: {
            Text(title)
            Text(why)
        }
    }

    // MARK: 快捷键

    private var keysPage: some View {
        Form {
            Section {
                LabeledContent("叫小飞出来") { Text("双击 Control") }
                LabeledContent("叫小飞出来（备用）") { Text(verbatim: "⌃⌥G") }
                LabeledContent("马上停下") { Text(verbatim: "Esc") }
                LabeledContent("打开设置") { Text(verbatim: "⌘,") }
            } header: { Text("键盘") }
            Section {
                Toggle(isOn: $m.wake) {
                    Text("说「呼叫小飞」就来")
                    Text("麦克风会一直开着，只在这台 Mac 上认字，不上传、不保存；锁屏时不听。")
                }
                LabeledContent("做的时候插话") { Text("「停」「继续」「结束」") }
            } header: { Text("不用按键") }
        }
        .formStyle(.grouped)
    }

    private var aiPage: some View {
        Form {
            Section {
                Picker("用哪个", selection: $m.service) {
                    ForEach(DeskAI.Service.allCases.filter { $0 != .keyboard || HostAI.keyboardAPI() >= 1 }, id: \.self) { Text($0.title).tag($0) }
                }
                service
                if !m.note.isEmpty {
                    Label(m.note, systemImage: m.bad ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(m.bad ? .orange : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } header: { Text("AI 服务") } footer: {
                Text("小飞做事时，会把任务窗口的截图和你说的话发给你选的 AI 服务，直接从这台 Mac 发出，不经过我们。")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
    // MARK: 接入其他 AI（MCP）

    private var agentsPage: some View {
        Form {
            Section {
                Toggle(isOn: $m.mcpOn) {
                    Text("让其他 AI 用小飞操作这台 Mac")
                    Text("Claude、ChatGPT、Gemini 这类桌面 AI 接上以后，用小飞读按钮、点按、填字，不用一张张截图，快很多。只在这台 Mac 上开放，要带令牌。")
                }
            } footer: {
                Text("付款、删除、发送这类按钮和密码框，小飞照样不替它们按、不填。").foregroundStyle(.secondary)
            }
            if m.mcpOn {
                Section {
                    let cmd = "\"" + m.mcpCommand + "\""
                    client("Claude Code", "claude mcp add typefly-desk -- \(cmd) --mcp", note: "在终端里运行这一行。")
                    client("Claude Desktop", m.mcpJSON, note: "贴进 Claude 的「设置 › 开发者 › 编辑配置」那个文件里。")
                    client(String(localized: "ChatGPT 桌面版、Codex"), "codex mcp add typefly-desk -- \(cmd) --mcp",
                           note: "在终端里运行这一行，或者在 ChatGPT 桌面版的「设置 › MCP 服务器 › 添加」里选 STDIO，命令填上面引号里的路径，参数填 --mcp。网页版 ChatGPT 连不到这台 Mac。")
                    client("Gemini CLI", "gemini mcp add -s user typefly-desk \(cmd) --mcp", note: "在终端里运行这一行。")
                    client(String(localized: "千问（Qwen Code）"), "qwen mcp add typefly-desk \(cmd) --mcp", note: "在终端里运行这一行。")
                    client(String(localized: "DeepSeek（在 Cherry Studio、ChatWise 里用）"), m.mcpJSON,
                           note: "DeepSeek 官方没有能接 MCP 的桌面程序：在 Cherry Studio「设置 › MCP › 添加 › 从 JSON 导入」或 ChatWise「设置 › Tools › 从剪贴板导入 JSON」贴进去，再选 DeepSeek 模型。")
                } header: { Text("怎么接") }
                Section {
                    LabeledContent("命令") { copy(cmd2) }
                    LabeledContent("接口地址（HTTP）") { copy(m.mcpURL) }
                    LabeledContent("令牌") {
                        HStack {
                            copy(m.mcpToken, secret: true)
                            Button("换一个") { m.resetMCPToken() }
                        }
                    }
                } header: { Text("其他 AI（通用）") } footer: {
                    Text("能填命令的：命令填上面这行（带 --mcp），不用令牌。只能填网址的：填接口地址，再加一个请求头 Authorization: Bearer 令牌。只在这台 Mac 上能连。").foregroundStyle(.secondary)
                }
                if !m.mcpLast.isEmpty {
                    Section { LabeledContent("最近一次") { Text(verbatim: m.mcpLast) } }
                }
            }
        }
        .formStyle(.grouped)
    }
    private var cmd2: String { "\"" + m.mcpCommand + "\" --mcp" }
    /// 一种 AI 一行：名字、能拷贝的那段、下面一行灰字说在哪贴
    private func client(_ name: String, _ text: String, note: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent { copy(text) } label: { Text(verbatim: name) }
            Text(note).font(.caption).foregroundStyle(.secondary)
        }
    }
    private func copy(_ s: String, secret: Bool = false) -> some View {
        HStack(spacing: 6) {
            Text(verbatim: secret ? String(s.prefix(6)) + "••••" : s).font(.system(.caption, design: .monospaced)).lineLimit(3).textSelection(.enabled)
                .frame(maxWidth: 330, alignment: .trailing)
            Button("拷贝") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s, forType: .string) }
        }
    }

    private var generalPage: some View {
        Form {
            Section {
                Toggle("登录时打开", isOn: Binding(get: { m.atLogin }, set: { m.login($0) }))
                LabeledContent("版本") { Text(verbatim: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") }
            }
            Section {
                Toggle("做完后在屏幕上用大字提醒", isOn: $m.bigNote)
            } footer: {
                Text("弹出透明底的大字：要做的事、结果、还要你做什么。点一下就去处理那件事。")
            }
            Section {
                Toggle("在支持的建模页面自动选择鼠标并拖放", isOn: $cadAutomaticPointer)
            } footer: {
                Text("仅限「帮我做」中明确要求的建模操作。独立窗口用独立指针，普通 Chrome 会移动系统鼠标。按 Esc 可停止。")
            }
            Section {
                Picker("Typefly 指针动画速度", selection: $m.cursorPace) {
                    Text("慢速").tag(CursorPace.slow)
                    Text("标准").tag(CursorPace.standard)
                    Text("快速").tag(CursorPace.fast)
                }
            } footer: {
                Text("只调整小飞指针飞向目标的动画，不改变系统鼠标速度或安全确认。")
            }
        }
        .formStyle(.grouped)
    }
    private var voicePage: some View {
        Form {
            Section {
                Toggle("开口回答", isOn: $m.speaks)
                Picker(selection: $m.replyStyle) {
                    ForEach(ReplyStyle.allCases) { Text($0.name).tag($0) }
                } label: {
                    Text("回答的语气")
                    Text(verbatim: "「" + m.replyStyle.example + "」")
                }
                ForEach(Voices.languages, id: \.self) { language in
                    Picker(selection: Binding(get: { Voices.chosen(language: language)?.id ?? "" }, set: { m.pick(voice: $0, language: language) })) {
                        Text(m.defaultTitle(language)).tag("")
                        Divider()
                        ForEach(Voices.installed(language: language), id: \.id) { v in Text(verbatim: "\(v.name) · \(Voices.detail(v))").tag(v.id) }
                    } label: {
                        Text(Voices.languageName(language))
                        if !Voices.hasBetter(language: language) { Text("还没有「高音质」的声音，下载一个会好听很多。") }
                    }
                    .disabled(!m.speaks)
                    .id("\(language)-\(m.voices)")
                }
                LabeledContent {
                    Button("打开系统设置") { Voices.openSystemVoices() }
                } label: {
                    Text("下载更好听的声音")
                    Text("Mac 自带很多好听的声音，只是默认没下载。在「阅读与朗读」里点「系统声音」右边的 ⓘ，左边选语言，再点「声音」，下载名字后面带「高音质」的（一个约 50 MB）。回到这里就能选。")
                }
            } header: { Text("声音") } footer: {
                Text("声音都在这台 Mac 上合成，不联网，不改音调和语速。").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
    private var phonePage: some View {
        Form {
            Section {
                HStack(spacing: 16) {
                    Image(nsImage: KeyboardApp.qr).resizable().interpolation(.none).frame(width: 84, height: 84)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .accessibilityLabel("App Store 二维码")
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Typefly AI 输入法").font(.headline)
                        Text("在 iPhone 上用母语打字，发出去就是对方的语言。用 iPhone 相机扫一下。")
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Button("在 App Store 打开") { KeyboardApp.open() }.padding(.top, 4)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private var service: some View {
        if m.service == .chatgpt && Keychain.blocked(m.credential) {
            Text("钥匙串需要你授权，已暂停自动读取。")
            Button("请求钥匙串授权…") { Task { await m.authorizeCredential() } }.disabled(m.working)
        } else {
        switch m.service {
        case .keyboard:
            Text("不用再登录一次。要换 AI 服务，在 Typefly AI 输入法的设置里换。").foregroundStyle(.secondary)
        case .chatgpt:
            LabeledContent("ChatGPT 账号") {
                if m.working { ProgressView().controlSize(.small); Button("取消") { m.cancel() } }
                else if m.connected { Text("已连接"); Button("断开") { Task { await m.disconnect() } } }
                else { Button("同意并连接…") { Task { await m.connect() } } }
            }
            if m.connected { modelPicker }
        case .claude, .other:
            if m.service == .other {
                Picker("服务商", selection: Binding(get: { DeskAI.presets.first { $0.url == m.url }?.url ?? "" }, set: { if !$0.isEmpty { m.url = $0 } })) {
                    ForEach(DeskAI.presets, id: \.url) { Text($0.name).tag($0.url) }
                    Text("自己填").tag("")
                }
                TextField("接口地址", text: $m.url)
            }
            if Keychain.blocked(m.credential) {
                Text("无法自动读取旧密钥。请在下方重新粘贴 API Key，保存后改用新记录，旧记录保留。").foregroundStyle(.secondary)
            }
            SecureField("API Key", text: $m.key, prompt: m.hasKey ? Text("已保存在钥匙串里") : Text("粘贴到这里"))
            HStack {
                if let page = m.service == .claude ? "https://console.anthropic.com/settings/keys" : DeskAI.presets.first(where: { $0.url == m.url })?.keys, let u = URL(string: page) {
                    Link("去拿 Key", destination: u)
                }
                Spacer()
                if m.hasKey { Button("删掉 Key") { m.forgetKey() } }
                Button("同意并保存") { m.saveKey() }.disabled(m.key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !m.hasKey && (m.service == .claude || Keychain.blocked(m.credential)))
            }
            if m.hasKey || !m.models.isEmpty { modelPicker }
        }
    }
    }
    @ViewBuilder private var modelPicker: some View {
        if m.models.isEmpty {
            TextField("模型", text: Binding(get: { m.model }, set: { m.pickModel($0) }), prompt: Text("要能看图的模型"))
        } else {
            Picker("模型", selection: Binding(get: { m.model }, set: { m.pickModel($0) })) { ForEach(m.models, id: \.self) { Text($0).tag($0) } }
        }
    }
}

/// 设置窗口左边一栏
enum DeskPage: String, CaseIterable, Identifiable {
    case start, ai, permissions, keys, voice, agents, general, phone
    var id: String { rawValue }
    var title: String {
        switch self {
        case .start: return String(localized: "开始使用")
        case .ai: return String(localized: "AI 服务")
        case .permissions: return String(localized: "权限")
        case .keys: return String(localized: "快捷键")
        case .voice: return String(localized: "声音")
        case .agents: return String(localized: "接入其他 AI")
        case .general: return String(localized: "通用")
        case .phone: return String(localized: "推荐用 Typefly AI 输入法")
        }
    }
    var symbol: String {
        switch self {
        case .start: return "flag.checkered"
        case .ai: return "sparkles"
        case .permissions: return "lock.shield"
        case .keys: return "keyboard"
        case .voice: return "speaker.wave.2"
        case .agents: return "point.3.connected.trianglepath.dotted"
        case .general: return "gearshape"
        case .phone: return "iphone"
        }
    }
}
