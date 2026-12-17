import AppKit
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
        menu.addItem(.separator())
        add(String(localized: "做过的事…"), #selector(history))
        add(String(localized: "设置…"), #selector(settings), key: ",")
        menu.addItem(.separator())
        add(String(localized: "iPhone 上的 Typefly AI 键盘…"), #selector(keyboard))
        menu.addItem(.separator())
        add(String(localized: "退出 Typefly Desk"), #selector(quit), key: "q")
    }
    @objc private func ask() { ScreenGuide.shared.start() }
    @objc private func wake() { WakeWord.on.toggle() }
    @objc private func history() { ScreenGuide.shared.openHistory() }
    @objc private func settings() { DeskSettings.shared.show() }
    @objc private func keyboard() { KeyboardApp.open() }
    @objc private func quit() { NSApp.terminate(nil) }
}

/// Typefly AI 键盘（iPhone）：只是入口，不弹窗、不提醒，你自己点才打开
enum KeyboardApp {
    /// ct=desk：App Store Connect 里能看到有多少人是从这里过去的
    static let url = URL(string: "https://apps.apple.com/app/apple-store/id6838579900?pt=129798777&ct=desk&mt=8")!
    static func open() { NSWorkspace.shared.open(url) }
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

    func show() {
        if window == nil {
            let host = NSHostingController(rootView: DeskSettingsView(m: DeskModel.shared))
            host.sizingOptions = [.preferredContentSize]
            let w = NSWindow(contentViewController: host)
            w.styleMask = [.titled, .closable, .miniaturizable]
            w.title = String(localized: "Typefly Desk 设置")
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
    @Published var service = DeskAI.service { didSet { if service != oldValue { DeskAI.service = service; models = []; note = "" } } }
    @Published var models: [String] = []
    @Published var model = ""
    @Published var key = ""
    @Published var url = DeskAI.otherURL
    @Published var connected = false
    @Published var note = ""
    @Published var bad = false
    @Published var working = false
    @Published var wake = WakeWord.on { didSet { if wake != oldValue { WakeWord.on = wake } } }
    @Published var speaks = Speaker.on { didSet { if speaks != oldValue { Speaker.on = speaks } } }
    @Published var person = VoicePerson.chosen?.id ?? "system"
    @Published var atLogin = false
    @Published var voiceReady = NaturalVoice.installed
    private var server: LoopbackServer?
    private var waiting: CheckedContinuation<URLComponents, Error>?

    func reload() {
        service = DeskAI.service
        connected = ChatGPTAuth.isConnected
        wake = WakeWord.on
        speaks = Speaker.on
        person = VoicePerson.chosen?.id ?? "system"
        voiceReady = NaturalVoice.installed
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
    func saveKey() {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if !k.isEmpty { Keychain.set(k, for: service == .claude ? "claude.key" : "other.key") }
        if service == .other { DeskAI.otherURL = DeskAI.base(url) }
        key = ""
        say(String(localized: "正在连接…"))
        Task { await loadModels() }
    }
    func forgetKey() {
        Keychain.set(nil, for: service == .claude ? "claude.key" : "other.key")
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

    func pick(person id: String) {
        person = id
        VoicePerson.chosen = VoicePerson.all.first { $0.id == id }
        Speaker.shared.sample()
    }
    func login(_ on: Bool) {
        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } } catch { say(error.localizedDescription, bad: true) }
        atLogin = SMAppService.mainApp.status == .enabled
    }
}

struct DeskSettingsView: View {
    @ObservedObject var m: DeskModel

    var body: some View {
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
            Section("小飞") {
                Toggle(isOn: $m.wake) {
                    Text("说「呼叫小飞」就来")
                    Text("麦克风会一直开着，只在这台 Mac 上认字，不上传、不保存；锁屏时不听。")
                }
                Toggle("开口回答", isOn: $m.speaks)
                Picker("声音", selection: Binding(get: { m.person }, set: { m.pick(person: $0) })) {
                    ForEach(VoicePerson.all, id: \.id) { Text("\($0.name) · \($0.woman ? String(localized: "女") : String(localized: "男")) · \($0.style)").tag($0.id) }
                    Text("系统的声音").tag("system")
                }
                .disabled(!m.speaks || !m.voiceReady)
                if !m.voiceReady {
                    LabeledContent("自然的声音（约 350 MB）") { Button("下载") { VoicePack.shared.download() } }
                }
                Toggle("登录时打开", isOn: Binding(get: { m.atLogin }, set: { m.login($0) }))
            }
            Section {
                HStack(spacing: 16) {
                    Image(nsImage: KeyboardApp.qr).resizable().interpolation(.none).frame(width: 84, height: 84)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .accessibilityLabel("App Store 二维码")
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Typefly AI 键盘").font(.headline)
                        Text("在 iPhone 上用母语打字，发出去就是对方的语言。用 iPhone 相机扫一下。")
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Button("在 App Store 打开") { KeyboardApp.open() }.padding(.top, 4)
                    }
                }
            } header: { Text("手机上也能用") }
        }
        .formStyle(.grouped)
        .frame(width: 500)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var service: some View {
        switch m.service {
        case .keyboard:
            Text("不用再登录一次。要换 AI 服务，在 Typefly AI 键盘的设置里换。").foregroundStyle(.secondary)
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
            SecureField("API Key", text: $m.key, prompt: Text(m.hasKey ? "已保存在钥匙串里" : "粘贴到这里"))
            HStack {
                if let page = m.service == .claude ? "https://console.anthropic.com/settings/keys" : DeskAI.presets.first(where: { $0.url == m.url })?.keys, let u = URL(string: page) {
                    Link("去拿 Key", destination: u)
                }
                Spacer()
                if m.hasKey { Button("删掉 Key") { m.forgetKey() } }
                Button("同意并保存") { m.saveKey() }.disabled(m.key.isEmpty && !m.hasKey && m.service == .claude)
            }
            if m.hasKey || !m.models.isEmpty { modelPicker }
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
