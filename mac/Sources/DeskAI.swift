import Foundation
import Security

// MARK: - 自己接的 AI
//
// 选一种就能用：ChatGPT 订阅（官方登录，走你自己的套餐额度）、Claude 的 API Key、别家 OpenAI 兼容的接口（DeepSeek、通义、Kimi、Gemini……）。
// 装了 Typefly AI 输入法的人不用再接一次：默认借它接好的那个（HostAI，经 Typefly --ext-ai）。
// 钥匙和登录凭证只存在这台 Mac 的钥匙串里；请求从这台 Mac 直接发给你选的那家，不经过我们。

enum DeskAI {
    enum Service: String, CaseIterable {
        case keyboard, chatgpt, claude, other
        var title: String {
            switch self {
            case .keyboard: return String(localized: "用 Typefly AI 输入法里接好的")
            case .chatgpt: return String(localized: "ChatGPT 订阅（不用 Key）")
            case .claude: return "Claude（API Key）"
            case .other: return String(localized: "其他（OpenAI 兼容接口）")
            }
        }
    }

    /// 别家的接口：名字、地址、去哪里拿 Key
    static let presets: [(name: String, url: String, keys: String)] = [
        ("OpenAI", "https://api.openai.com/v1", "https://platform.openai.com/api-keys"),
        ("Google Gemini", "https://generativelanguage.googleapis.com/v1beta/openai", "https://aistudio.google.com/apikey"),
        ("DeepSeek", "https://api.deepseek.com/v1", "https://platform.deepseek.com/api_keys"),
        ("Qwen 通义千问", "https://dashscope.aliyuncs.com/compatible-mode/v1", "https://bailian.console.aliyun.com/"),
        ("Kimi", "https://api.moonshot.cn/v1", "https://platform.moonshot.cn/console/api-keys"),
        ("GLM 智谱", "https://open.bigmodel.cn/api/paas/v4", "https://open.bigmodel.cn/"),
        ("Doubao 豆包", "https://ark.cn-beijing.volces.com/api/v3", "https://console.volcengine.com/ark"),
        ("OpenRouter", "https://openrouter.ai/api/v1", "https://openrouter.ai/keys"),
    ]

    private static var d: UserDefaults { .standard }
    static var service: Service {
        get {
            if let s = d.string(forKey: "ai.service").flatMap(Service.init) { return s }
            return HostAI.keyboardAPI() >= 1 ? .keyboard : .chatgpt
        }
        set { d.set(newValue.rawValue, forKey: "ai.service") }
    }
    static var chatgptModel: String { get { d.string(forKey: "ai.chatgpt.model") ?? "" } set { d.set(newValue, forKey: "ai.chatgpt.model") } }
    static var claudeModel: String { get { d.string(forKey: "ai.claude.model") ?? "claude-opus-5-5" } set { d.set(newValue, forKey: "ai.claude.model") } }
    /// 一般不用改（测试时指到这台电脑上的假服务器）
    static var claudeURL: String { d.string(forKey: "ai.claude.url") ?? "https://api.anthropic.com" }
    private static func local(_ u: String) -> Bool { u.hasPrefix("http://localhost") || u.hasPrefix("http://127.0.0.1") }
    static var otherURL: String { get { d.string(forKey: "ai.other.url") ?? presets[0].url } set { d.set(newValue, forKey: "ai.other.url") } }
    static var otherModel: String { get { d.string(forKey: "ai.other.model") ?? "" } set { d.set(newValue, forKey: "ai.other.model") } }
    static var claudeKey: String { Keychain.get(Keychain.active("claude.key")) ?? "" }
    static var otherKey: String { Keychain.get(Keychain.active("other.key")) ?? "" }

    /// 用自己接的（不借键盘的）
    static var own: Bool { service != .keyboard }
    static var ready: Bool {
        switch service {
        case .keyboard: return HostAI.keyboardAPI() >= 1
        case .chatgpt: return ChatGPTAuth.isConnected && !chatgptModel.isEmpty
        case .claude: return (!claudeKey.isEmpty || local(claudeURL)) && !claudeModel.isEmpty
        case .other: return !otherURL.isEmpty && !otherModel.isEmpty && (!otherKey.isEmpty || local(otherURL))
        }
    }
    /// 能不能在服务器那边上网搜（只有 ChatGPT 订阅那条路有）
    static var canSearch: Bool { service == .chatgpt && ready }

    // MARK: 用了多少（只记这一次的 token 数，交给 GuideCost）

    private static let lock = NSLock()
    nonisolated(unsafe) private static var lastUsage: [String: Any]?
    static func used(model: String, input: Int, output: Int, cached: Int = 0) {
        lock.lock(); defer { lock.unlock() }
        lastUsage = ["service": service.rawValue, "model": model, "input": input, "output": output, "cached": cached]
    }
    private static var usage: [String: Any]? { lock.lock(); defer { lock.unlock() }; return lastUsage }

    // MARK: 问

    /// 和 Typefly --ext-ai 一样的请求、一样的回答，上面的代码不用管是谁答的
    static func call(_ r: [String: Any]) async throws -> [String: Any] {
        guard ready else { throw HostAI.Failure.notConfigured }
        if r["models"] as? Bool == true {
            return ["ok": true, "answer": ["models": service == .chatgpt ? try await ChatGPTClient.models().map(\.id) : [String]()]]
        }
        let system = (r["system"] as? String ?? "") + "\nReturn only the JSON object.", user = r["user"] as? String ?? ""
        let image = Data(base64Encoded: r["image"] as? String ?? "") ?? Data()
        let tools = r["tools"] as? [[String: Any]]
        var last = ""
        // 偶尔多写了几句、JSON 没写完：再问一次
        for _ in 0..<2 {
            last = try await ask(system: system, user: user, image: image, schema: r["schema"] as? [String: Any], tools: tools, quick: false, model: "", progress: nil)
            guard let answer = json(last) else { continue }
            var out: [String: Any] = ["ok": true, "answer": answer]
            if let usage { out["usage"] = usage }
            if tools != nil { out["_web"] = ChatGPTClient.lastWeb ?? ["searches": 0, "sources": [[String: String]]()] }
            return out
        }
        throw HostAI.Failure.failed(String(localized: "AI 的回答看不懂，再说一次？"))
    }

    /// 边写边交：到现在为止的全部文字
    static func text(system: String, user: String, image: Data, model: String, progress: @escaping @MainActor (String) -> Void) async throws -> (String, [String: Any]?) {
        guard ready else { throw HostAI.Failure.notConfigured }
        let t = try await ask(system: system, user: user, image: image, schema: nil, tools: nil, quick: true, model: service == .chatgpt ? model : "", progress: progress)
        return (t, usage)
    }

    private static func ask(system: String, user: String, image: Data, schema: [String: Any]?, tools: [[String: Any]]?, quick: Bool, model: String,
                            progress: (@MainActor (String) -> Void)?) async throws -> String {
        switch service {
        case .keyboard: throw HostAI.Failure.notConfigured
        case .chatgpt:
            return try await ChatGPTClient.complete(model: model.isEmpty ? chatgptModel : model, instructions: system, input: user,
                                                    images: image.isEmpty ? [] : [image], quick: quick, tools: tools, progress: progress)
        case .claude: return try await claude(system: system, user: user, image: image, schema: schema, progress: progress)
        case .other: return try await other(system: system, user: user, image: image, progress: progress)
        }
    }

    static func json(_ s: String) -> [String: Any]? {
        guard let a = s.firstIndex(of: "{"), let b = s.lastIndex(of: "}"), a < b else { return nil }
        return (try? JSONSerialization.jsonObject(with: Data(s[a...b].utf8))) as? [String: Any]
    }

    // MARK: Claude（POST /v1/messages，流式）

    static func claudeBody(model: String, system: String, user: String, image: Data, schema: [String: Any]?) -> [String: Any] {
        var content: [[String: Any]] = [["type": "text", "text": user]]
        if !image.isEmpty {
            content.insert(["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": image.base64EncodedString()]], at: 0)
        }
        var config: [String: Any] = ["effort": "low"]
        if let schema, !schema.isEmpty { config["format"] = ["type": "json_schema", "schema": schema] }
        return ["model": model, "max_tokens": 16000, "stream": true, "output_config": config,
                // 说明每次一字不差：让服务器记着，省钱也快
                "system": [["type": "text", "text": system, "cache_control": ["type": "ephemeral"]]],
                "messages": [["role": "user", "content": content]]]
    }
    private static func claude(system: String, user: String, image: Data, schema: [String: Any]?, progress: (@MainActor (String) -> Void)?) async throws -> String {
        var req = URLRequest(url: URL(string: claudeURL + "/v1/messages")!)
        req.setValue(claudeKey, forHTTPHeaderField: "x-api-key")
        req.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        let model = claudeModel
        var text = "", input = 0, cached = 0, output = 0, stop = ""
        for try await o in events(&req, body: claudeBody(model: model, system: system, user: user, image: image, schema: schema)) {
            switch o["type"] as? String {
            case "message_start":
                let u = (o["message"] as? [String: Any])?["usage"] as? [String: Any] ?? [:]
                cached = u["cache_read_input_tokens"] as? Int ?? 0
                input = (u["input_tokens"] as? Int ?? 0) + (u["cache_creation_input_tokens"] as? Int ?? 0) + cached
            case "content_block_delta":
                if let t = (o["delta"] as? [String: Any])?["text"] as? String { text += t; let now = text; await progress?(now) }
            case "message_delta":
                stop = (o["delta"] as? [String: Any])?["stop_reason"] as? String ?? stop
                output = (o["usage"] as? [String: Any])?["output_tokens"] as? Int ?? output
            case "error": throw HostAI.Failure.failed("Claude：" + ((o["error"] as? [String: Any])?["message"] as? String ?? ""))
            default: break
            }
        }
        used(model: model, input: input, output: output, cached: cached)
        if stop == "refusal" { throw HostAI.Failure.failed(String(localized: "AI 不愿意做这件事。")) }
        guard !text.isEmpty, stop != "max_tokens" else { throw HostAI.Failure.failed(String(localized: "AI 没有回答，再试一次？")) }
        return text
    }

    // MARK: OpenAI 兼容（POST /chat/completions，流式）

    static func base(_ s: String) -> String {
        var b = s.trimmingCharacters(in: .whitespacesAndNewlines)
        while b.hasSuffix("/") { b.removeLast() }
        return b
    }
    private static func other(system: String, user: String, image: Data, progress: (@MainActor (String) -> Void)?) async throws -> String {
        guard let url = URL(string: base(otherURL) + "/chat/completions") else { throw HostAI.Failure.failed(String(localized: "接口地址不对")) }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(otherKey)", forHTTPHeaderField: "authorization")
        let model = otherModel
        let content: Any = image.isEmpty ? user : [["type": "text", "text": user],
                                                    ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + image.base64EncodedString()]]] as [[String: Any]]
        var text = ""
        for try await o in events(&req, body: ["model": model, "stream": true, "stream_options": ["include_usage": true],
                                               "messages": [["role": "system", "content": system], ["role": "user", "content": content]]]) {
            if let e = o["error"] as? [String: Any] { throw HostAI.Failure.failed(e["message"] as? String ?? "") }
            if let t = ((o["choices"] as? [[String: Any]])?.first?["delta"] as? [String: Any])?["content"] as? String, !t.isEmpty {
                text += t
                let now = text
                await progress?(now)
            }
            if let u = o["usage"] as? [String: Any] {
                used(model: model, input: u["prompt_tokens"] as? Int ?? 0, output: u["completion_tokens"] as? Int ?? 0,
                     cached: (u["prompt_tokens_details"] as? [String: Any])?["cached_tokens"] as? Int ?? 0)
            }
        }
        guard !text.isEmpty else { throw HostAI.Failure.failed(String(localized: "AI 没有回答，再试一次？")) }
        return text
    }

    /// 发出去，一条一条收（SSE）。出错时把服务商自己说的原因交出来
    private static func events(_ req: inout URLRequest, body: [String: Any]) -> AsyncThrowingStream<[String: Any], Error> {
        req.httpMethod = "POST"
        req.timeoutInterval = 90
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        let r = req
        return AsyncThrowingStream { k in
            let t = Task {
                do {
                    let (bytes, resp) = try await URLSession.shared.bytes(for: r)
                    let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
                    guard status == 200 else {
                        var raw = ""
                        for try await l in bytes.lines { raw += l; if raw.count > 4000 { break } }
                        throw HostAI.Failure.failed(why(status, raw))
                    }
                    for try await l in bytes.lines where l.hasPrefix("data:") {
                        let p = l.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        if p == "[DONE]" { break }
                        if let o = (try? JSONSerialization.jsonObject(with: Data(p.utf8))) as? [String: Any] { k.yield(o) }
                    }
                    k.finish()
                } catch { k.finish(throwing: error) }
            }
            k.onTermination = { _ in t.cancel() }
        }
    }
    static func why(_ status: Int, _ raw: String) -> String {
        let j = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any]
        let said = ((j?["error"] as? [String: Any])?["message"] as? String) ?? (j?["error"] as? String) ?? (j?["message"] as? String) ?? ""
        switch status {
        case 401, 403: return String(localized: "API Key 不对，或者没有权限：菜单栏小飞图标 › 设置… 里换一个。") + (said.isEmpty ? "" : "\n" + said)
        case 429: return String(localized: "额度用完了，或者问得太快，等一会儿再试。") + (said.isEmpty ? "" : "\n" + said)
        default: return String(localized: "AI 服务出错（\(status)）") + (said.isEmpty ? "" : "\n" + said)
        }
    }

    /// 这家有哪些模型（GET /models）
    static func models(of s: Service) async throws -> [String] {
        if s == .chatgpt { return try await ChatGPTClient.models().map(\.id) }
        guard let url = URL(string: s == .claude ? claudeURL + "/v1/models?limit=100" : base(otherURL) + "/models") else { return [] }
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        if s == .claude {
            req.setValue(claudeKey, forHTTPHeaderField: "x-api-key")
            req.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        } else { req.setValue("Bearer \(otherKey)", forHTTPHeaderField: "authorization") }
        let (data, resp) = try await URLSession.shared.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200, let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let list = j["data"] as? [[String: Any]] else {
            throw HostAI.Failure.failed(why(status, String(decoding: data.prefix(4000), as: UTF8.self)))
        }
        let ids = list.compactMap { $0["id"] as? String }
        return s == .claude ? ids : ids.sorted()
    }
}

/// 钥匙和登录凭证：这台 Mac 的钥匙串
enum Keychain {
    private static let service = "com.tank.Typefly.Desk"
    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }
    // Legacy login keychain. Never block a UI refresh on a password dialog.
    private static let gate = NSLock()
    private static func quiet<T>(_ fallback: T, _ operation: () -> T) -> T {
        gate.lock()
        defer { gate.unlock() }
        var previous: DarwinBoolean = false
        guard SecKeychainGetUserInteractionAllowed(&previous) == errSecSuccess,
              SecKeychainSetUserInteractionAllowed(false) == errSecSuccess else { return fallback }
        defer { SecKeychainSetUserInteractionAllowed(previous.boolValue) }
        return operation()
    }
    private static func read(_ account: String) -> (OSStatus,String?) {
        quiet((errSecInteractionNotAllowed,nil)) {
            readQuiet(account)
        }
    }
    private static func readQuiet(_ account: String) -> (OSStatus,String?) {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        guard status == errSecSuccess, let data = out as? Data else { return (status,nil) }
        return (status,String(data:data,encoding:.utf8))
    }
    static func get(_ account: String) -> String? { read(account).1 }
    static func blocked(_ account: String) -> Bool {
        let status = read(account).0
        return status != errSecSuccess && status != errSecItemNotFound
    }
    private static func copyStatus(_ account: String) -> OSStatus {
        var q = query(account)
        q[kSecReturnData as String] = true
        var out: CFTypeRef?
        return SecItemCopyMatching(q as CFDictionary, &out)
    }
    static func authorize(_ account: String) -> Bool {
        copyStatus(account) == errSecSuccess
    }
    // Only an opaque slot identifier goes in preferences. Never fall back to
    // an obsolete credential after the replacement was deleted.
    static func active(_ base: String) -> String {
        guard let suffix = UserDefaults.standard.string(forKey:"credential.slot." + base),
              UUID(uuidString:suffix) != nil else { return base }
        return base + "." + suffix
    }
    static func saveAPI(_ value: String, base: String) -> Bool {
        guard !value.isEmpty, ["claude.key","other.key"].contains(base) else { return false }
        return quiet(false) {
            let current = active(base)
            let status = readQuiet(current).0
            if status == errSecSuccess || status == errSecItemNotFound {
                return set(value,for:current) && readQuiet(current).1 == value
            }
            let suffix = UUID().uuidString
            let fresh = base + "." + suffix
            var item = query(fresh)
            item[kSecValueData as String] = Data(value.utf8)
            guard SecItemAdd(item as CFDictionary,nil) == errSecSuccess else { return false }
            guard readQuiet(fresh).1 == value else {
                SecItemDelete(query(fresh) as CFDictionary)
                return false
            }
            UserDefaults.standard.set(suffix,forKey:"credential.slot." + base)
            return true
        }
    }
    static func forgetAPI(_ account: String) -> Bool {
        quiet(false) { set(nil,for:account) }
    }
    @discardableResult static func set(_ value: String?, for account: String) -> Bool {
        let q = query(account)
        guard let value, !value.isEmpty else {
            let status = SecItemDelete(q as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        }
        let data = [kSecValueData as String: Data(value.utf8)]
        let s = SecItemUpdate(q as CFDictionary, data as CFDictionary)
        guard s == errSecItemNotFound else { return s == errSecSuccess }
        return SecItemAdd(q.merging(data) { a, _ in a } as CFDictionary, nil) == errSecSuccess
    }
}
