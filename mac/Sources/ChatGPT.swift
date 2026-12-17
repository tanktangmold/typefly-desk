import Foundation
import CryptoKit
import Security

/// 用 ChatGPT 订阅（Plus / Pro）的额度：OpenAI 官方「Sign in with ChatGPT」的套餐额度（plan usage）流程。
/// 文档：https://developers.openai.com/siwc/token-sharing-open-source
/// 凭证保存、自动刷新、调用 /v1/responses、模型列表、断开连接；登录的本机回调在 Loopback.swift。

enum ChatGPTError: LocalizedError {
    case notConnected
    case reconnect
    case notEligible
    case usageLimit
    case unavailable
    case notGranted
    case truncated
    case interrupted
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .notConnected: return String(localized: "还没连接 ChatGPT：菜单栏小飞图标 › 设置…")
        case .reconnect: return String(localized: "ChatGPT 连接已失效，请重新连接：菜单栏小飞图标 › 设置…")
        case .notEligible: return String(localized: "这个 ChatGPT 账号不能把订阅额度用在其他 App 里（需要 Plus 或 Pro）")
        case .usageLimit: return String(localized: "ChatGPT 订阅额度暂时用完了，可在 chatgpt.com/settings/usage 查看")
        case .unavailable: return String(localized: "ChatGPT 暂时不可用，请稍后再试")
        case .notGranted: return String(localized: "登录时没有允许使用 ChatGPT 订阅额度，请重新连接并允许")
        case .truncated: return String(localized: "内容太长，回答被截断了：把事情分小一点再说")
        case .interrupted: return String(localized: "ChatGPT 的回复中断了，请再试一次")
        case .failed(let msg): return String(localized: "ChatGPT 出错：\(msg)")
        }
    }
}

/// 一次登录得到的凭证
struct ChatGPTTokens: Codable {
    var clientID: String
    var accessToken: String
    var refreshToken: String
    var expiresAt: Date
    var email: String?
}

enum ChatGPTAuth {
    static let authorizeURL = URL(string: "https://auth.openai.com/api/accounts/authorize")!
    static let tokenURL = URL(string: "https://auth.openai.com/api/accounts/oauth/token")!
    static let discoveryURL = URL(string: "https://auth.openai.com/.well-known/openid-configuration")!
    static let resource = "https://api.openai.com/v1"
    static let scope = "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"
    static let appName = "Typefly Desk"
    static let usageURL = URL(string: "https://chatgpt.com/settings/usage")!

    // MARK: 保存在钥匙串

    /// 本设备的 host ID：第一次登录前生成，之后一直用同一个
    static var hostID: String {
        if let id = Keychain.get("chatgpt.hostID") { return id }
        let id = "urn:uuid:" + UUID().uuidString.lowercased()
        Keychain.set(id, for: "chatgpt.hostID")
        return id
    }

    /// 第一次登录时 OpenAI 发给这个 App 的 client ID（oaiapp_…），以后登录都用它
    static var issuedClientID: String? {
        get { Keychain.get("chatgpt.clientID") }
        set { Keychain.set(newValue, for: "chatgpt.clientID") }
    }

    static func load() -> ChatGPTTokens? {
        guard let s = Keychain.get("chatgpt.tokens"), let data = s.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(ChatGPTTokens.self, from: data)
    }

    static func save(_ t: ChatGPTTokens?) {
        guard let t, let data = try? JSONEncoder().encode(t) else {
            Keychain.set(nil, for: "chatgpt.tokens")
            return
        }
        Keychain.set(String(data: data, encoding: .utf8), for: "chatgpt.tokens")
    }

    static var isConnected: Bool { load() != nil }

    // MARK: 登录第一步：拼授权网址（PKCE）

    struct Pending {
        let clientID: String      // 第一次是 dynamic_agent_client，之后是发下来的 oaiapp_…
        let isRegistration: Bool
        let verifier: String
        let state: String
        let nonce: String
        let redirectURI: String
    }

    static func makeAuthorization(redirectURI: String) -> (URL, Pending) {
        let issued = issuedClientID
        let clientID = issued ?? "dynamic_agent_client"
        let verifier = randomString(32)
        let pending = Pending(clientID: clientID, isRegistration: issued == nil, verifier: verifier,
                              state: randomString(16), nonce: randomString(16), redirectURI: redirectURI)
        var items: [URLQueryItem] = [
            .init(name: "client_id", value: clientID),
            .init(name: "ext_agent_host_id", value: hostID),
            .init(name: "response_type", value: "code"),
            .init(name: "redirect_uri", value: redirectURI),
            .init(name: "scope", value: scope),
            .init(name: "resource", value: resource),
            .init(name: "state", value: pending.state),
            .init(name: "nonce", value: pending.nonce),
            .init(name: "code_challenge", value: codeChallenge(verifier)),
            .init(name: "code_challenge_method", value: "S256"),
        ]
        if pending.isRegistration { items.append(.init(name: "agent_name_hint", value: appName)) }
        var c = URLComponents(url: authorizeURL, resolvingAgainstBaseURL: false)!
        c.percentEncodedQuery = items.map { "\($0.name)=\(formEscape($0.value ?? ""))" }.joined(separator: "&")
        return (c.url!, pending)
    }

    // MARK: 登录第二步：用回调里的 code 换凭证

    static func finish(callback: URLComponents, pending: Pending) async throws -> ChatGPTTokens {
        let q = Dictionary((callback.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        guard q["state"] == pending.state else { throw ChatGPTError.failed(String(localized: "登录回调校验失败（state 不一致），请重试")) }
        if let err = q["error"] {
            throw err == "access_denied" ? ChatGPTError.notGranted : ChatGPTError.failed(q["error_description"] ?? err)
        }
        guard let code = q["code"], !code.isEmpty else { throw ChatGPTError.failed(String(localized: "登录回调里没有 code")) }

        // 第一次登录：回调带回发给这个 App 的 client ID；以后登录可能不带，带了就必须一致
        let clientID: String
        if pending.isRegistration {
            guard let issued = q["client_id"], !issued.isEmpty, issued != "dynamic_agent_client" else {
                throw ChatGPTError.failed(String(localized: "注册没有完成（没收到 client ID），请重试"))
            }
            clientID = issued
        } else {
            if let returned = q["client_id"], !returned.isEmpty, returned != pending.clientID {
                throw ChatGPTError.failed(String(localized: "登录回调的 client ID 不一致，请重试"))
            }
            clientID = pending.clientID
        }

        let json = try await postForm(tokenURL, [
            "grant_type": "authorization_code",
            "client_id": clientID,
            "code": code,
            "code_verifier": pending.verifier,
            "redirect_uri": pending.redirectURI,
            "resource": resource,
        ])
        guard let access = json["access_token"] as? String, let refresh = json["refresh_token"] as? String else {
            throw ChatGPTError.failed(String(localized: "登录没有拿到凭证"))
        }
        // 必须真的授予了「使用 ChatGPT 订阅额度」
        let granted = (json["scope"] as? String ?? "").split(separator: " ").map(String.init)
        guard granted.contains("chatgpt.tokens.use.direct") else { throw ChatGPTError.notGranted }

        // ID token 直接从 OpenAI 的 token 接口通过 HTTPS 拿到；核对 nonce、aud、过期时间
        var email: String?
        if let idToken = json["id_token"] as? String, let claims = jwtClaims(idToken) {
            guard claims["nonce"] as? String == pending.nonce else { throw ChatGPTError.failed(String(localized: "登录校验失败（nonce 不一致）")) }
            let aud = (claims["aud"] as? String).map { [$0] } ?? (claims["aud"] as? [String] ?? [])
            guard aud.contains(clientID) else { throw ChatGPTError.failed(String(localized: "登录校验失败（aud 不一致）")) }
            if let exp = claims["exp"] as? Double, Date(timeIntervalSince1970: exp) < Date() {
                throw ChatGPTError.failed(String(localized: "登录校验失败（ID token 已过期）"))
            }
            email = claims["email"] as? String
        }

        issuedClientID = clientID
        let expires = Date().addingTimeInterval((json["expires_in"] as? Double) ?? 3600)
        let tokens = ChatGPTTokens(clientID: clientID, accessToken: access, refreshToken: refresh,
                                   expiresAt: expires, email: email)
        save(tokens)
        return tokens
    }

    // MARK: 断开连接：撤销 refresh token，清掉本地凭证（client ID 和 host ID 保留，下次登录复用）

    static func disconnect() async {
        if let t = load() {
            do {
                let (data, _) = try await URLSession.shared.data(from: discoveryURL)
                if let doc = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let s = doc["revocation_endpoint"] as? String, let url = URL(string: s) {
                    _ = try? await postForm(url, ["token": t.refreshToken, "token_type_hint": "refresh_token",
                                                  "client_id": t.clientID], expectJSON: false)
                }
            } catch { /* 撤销失败也清掉本地凭证；用户还可以在 ChatGPT 设置里断开 */ }
        }
        save(nil)
    }

    // MARK: 工具

    static func randomString(_ bytes: Int) -> String {
        var b = [UInt8](repeating: 0, count: bytes)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes, &b)
        return base64url(Data(b))
    }

    static func codeChallenge(_ verifier: String) -> String {
        base64url(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    static func base64url(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    static func jwtClaims(_ jwt: String) -> [String: Any]? {
        let parts = jwt.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var s = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        guard let data = Data(base64Encoded: s) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// application/x-www-form-urlencoded 的转义（+ 也要转义）
    static func formEscape(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    static func postForm(_ url: URL, _ fields: [String: String], expectJSON: Bool = true) async throws -> [String: Any] {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 30
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "content-type")
        req.httpBody = fields.map { "\($0.key)=\(formEscape($0.value))" }.joined(separator: "&").data(using: .utf8)
        let (data, resp) = try await URLSession.shared.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard (200..<300).contains(status) else {
            let code = json["error"] as? String ?? "HTTP \(status)"
            throw OAuthError(code: code, description: json["error_description"] as? String)
        }
        return json
    }

    struct OAuthError: Error {
        let code: String
        let description: String?
    }
}

/// 自动刷新：access token 一小时过期，提前两分钟换新的；同一进程里只同时刷新一次
actor ChatGPTSession {
    static let shared = ChatGPTSession()
    private var refreshing: Task<ChatGPTTokens, Error>?

    func accessToken(forceRefresh: Bool = false) async throws -> String {
        guard let t = ChatGPTAuth.load() else { throw ChatGPTError.notConnected }
        if !forceRefresh && t.expiresAt.timeIntervalSinceNow > 120 { return t.accessToken }
        if let refreshing { return try await refreshing.value.accessToken }
        let task = Task { try await Self.refresh(t) }
        refreshing = task
        defer { refreshing = nil }
        return try await task.value.accessToken
    }

    private static func refresh(_ t: ChatGPTTokens) async throws -> ChatGPTTokens {
        do {
            let json = try await ChatGPTAuth.postForm(ChatGPTAuth.tokenURL, [
                "grant_type": "refresh_token",
                "client_id": t.clientID,
                "refresh_token": t.refreshToken,
                "resource": ChatGPTAuth.resource,
            ])
            guard let access = json["access_token"] as? String else { throw ChatGPTError.reconnect }
            var n = t
            n.accessToken = access
            if let r = json["refresh_token"] as? String { n.refreshToken = r } // 每次刷新都会换新的 refresh token
            n.expiresAt = Date().addingTimeInterval((json["expires_in"] as? Double) ?? 3600)
            ChatGPTAuth.save(n)
            return n
        } catch let e as ChatGPTAuth.OAuthError {
            // App 和键盘可能同时刷新：另一个进程刚换过的话，用它存下的新凭证
            if e.code == "refresh_token_reused", let latest = ChatGPTAuth.load(),
               latest.refreshToken != t.refreshToken, latest.expiresAt.timeIntervalSinceNow > 60 {
                return latest
            }
            if e.code == "invalid_client" { throw ChatGPTError.failed(String(localized: "App 配置有误（invalid_client）")) }
            // invalid_grant、refresh_token_expired 等：凭证作废，需要重新登录
            ChatGPTAuth.save(nil)
            throw ChatGPTError.reconnect
        }
    }
}

/// 调用 POST https://api.openai.com/v1/responses（这个流程只支持 Responses API，必须 store=false、stream=true）
enum ChatGPTClient {
    /// 边收边显示：每收到一段就把到目前为止的全部文字交给界面
    typealias Progress = @MainActor (String) -> Void

    /// images：JPEG，和文字一起发（Mac「找不到在哪」发屏幕截图用）；不带图时和以前完全一样
    /// quick：翻译、润色这种短任务，让推理模型少想（见 QuickEffort）
    /// progress：收到一段文字就交给界面显示（Mac 输入法的翻译、润色用）
    /// tools：服务器端工具（屏幕向导的「上网查」传 [["type": "web_search"]]），查了几次、引用了哪些网页记在 lastWeb
    static func complete(model: String, instructions: String, input: String, images: [Data] = [],
                         quick: Bool = false, tools: [[String: Any]]? = nil, progress: Progress? = nil) async throws -> String {
        guard !model.isEmpty else { throw ChatGPTError.failed(String(localized: "还没选模型：菜单栏小飞图标 › 设置…")) }
        var forcedRefresh = false
        var effort = quick ? QuickEffort.value(for: model) : nil
        var attempt = 0
        while attempt < 3 {
            let token = try await ChatGPTSession.shared.accessToken(forceRefresh: forcedRefresh)
            do {
                return try await stream(model: model, instructions: instructions, input: input, images: images,
                                        effort: effort, tools: tools, progress: progress, token: token)
            } catch let e as Failure {
                switch e {
                case .effortRejected(let message):
                    // 这个模型不收这一档：换服务器列出的最低档马上再试（不算重试次数，最多换三次就不传了）
                    effort = effort.flatMap { QuickEffort.rejected($0, model: model, message: message) }
                    continue
                case .unauthorized where !forcedRefresh:
                    forcedRefresh = true // access token 可能刚被撤销或过期：强制刷新一次再试
                case .unauthorized:
                    ChatGPTAuth.save(nil)
                    throw ChatGPTError.reconnect
                case .retryable where attempt < 2:
                    try await Task.sleep(nanoseconds: UInt64(attempt + 1) * 1_000_000_000)
                case .retryable:
                    throw ChatGPTError.unavailable
                case .final(let err):
                    throw err
                }
            }
            attempt += 1
        }
        throw ChatGPTError.unavailable
    }

    private enum Failure: Error {
        case unauthorized
        case retryable
        case effortRejected(String)
        case final(Error)
    }

    /// 翻译、润色这种短任务让推理模型少想：Windows 上量到不传时平均 2.5 秒、偶尔 3.6 秒，传 low 平均 2.0 秒。
    /// 各模型收的档位不一样（gpt-6.2-sol 只收 low 以上，none、minimal 报 400）：先试 none；
    /// 被拒时从报错里列出的可选值中挑最低的，一个都没有就不传。按模型记在 App Group 里（键盘和 App 共用），以后直接用。
    /// Windows 版（WindowsIME/helper/ChatGPT）也这样试、这样记，两边发出去的请求一样。
    enum QuickEffort {
        static let order = ["none", "minimal", "low"]
        private static func key(_ model: String) -> String { "chatgpt.quickEffort." + model }

        static func value(for model: String) -> String? {
            guard let saved = UserDefaults.standard.string(forKey: key(model)) else { return order[0] }
            return saved.isEmpty ? nil : saved
        }

        /// effort 被拒。message 一般是「… Supported values are: 'low', 'medium', 'high', 'xhigh', and 'max'.」
        static func rejected(_ effort: String, model: String, message: String) -> String? {
            let quoted = message.split(separator: "'", omittingEmptySubsequences: false)
                .enumerated().filter { $0.offset % 2 == 1 }.map { String($0.element) }
            let later = order.drop { $0 != effort }.dropFirst()
            let next = quoted.isEmpty ? later.first : later.first { quoted.contains($0) }
            UserDefaults.standard.set(next ?? "", forKey: key(model))
            return next
        }
    }

    static func cacheKey(_ instructions: String) -> String {
        "typefly-" + SHA256.hash(data: Data(instructions.utf8)).map { String(format: "%02x", $0) }.joined().prefix(16)
    }

    /// 这个进程最近一次带 tools 的请求：上网查了几次、引用了哪些网页（只有网址和标题）。向导经 --ext-ai 拿去显示来源
    private(set) static var lastWeb: [String: Any]?

    private static func stream(model: String, instructions: String, input: String, images: [Data] = [],
                               effort: String? = nil, tools: [[String: Any]]? = nil, progress: Progress? = nil,
                               token: String) async throws -> String {
        var req = URLRequest(url: URL(string: "\(ChatGPTAuth.resource)/responses")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 90
        req.setValue("Bearer \(token)", forHTTPHeaderField: "authorization")
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue("text/event-stream", forHTTPHeaderField: "accept")
        // 带图时内容拆成文字 + 图片（data URL）；high：看得清界面上的小字
        let content: Any = images.isEmpty ? input : [["type": "input_text", "text": input] as [String: Any]]
            + images.map { ["type": "input_image", "image_url": "data:image/jpeg;base64," + $0.base64EncodedString(), "detail": "high"] }
        var body: [String: Any] = [
            "model": model,
            "instructions": instructions,
            "input": [["role": "user", "content": content]],
            "store": false,
            "stream": true,
            // 固定说明一字不差时命中服务器缓存（省 token）。键只由说明文字算出，不含用户打的字；
            // 用 SHA-256 而不是 hashValue：后者每个进程种子不同，向导每问一次都是新进程。与 Windows ChatGPT.cs CacheKey 相同。
            "prompt_cache_key": cacheKey(instructions),
        ]
        if let effort { body["reasoning"] = ["effort": effort] }
        if let tools, !tools.isEmpty { body["tools"] = tools; req.timeoutInterval = 120 }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (bytes, resp) = try await URLSession.shared.bytes(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            var raw = ""
            for try await line in bytes.lines {
                raw += line
                if raw.count > 4000 { break }
            }
            let json = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any]
            // 推理档位不被接受（400，param 是 reasoning.effort）：交给 complete 换一档
            if status == 400, effort != nil, let err = json?["error"] as? [String: Any],
               (err["param"] as? String)?.hasPrefix("reasoning") == true {
                throw Failure.effortRejected(err["message"] as? String ?? "")
            }
            throw classify(status: status, json: json)
        }

        var text = ""
        var completed = false
        var searches = 0
        var sources: [[String: String]] = []
        func cite(_ a: [String: Any]) {
            guard a["type"] as? String == "url_citation", let url = a["url"] as? String,
                  !sources.contains(where: { $0["url"] == url }) else { return }
            sources.append(["url": url, "title": a["title"] as? String ?? ""])
        }
        defer { if tools != nil { lastWeb = ["searches": searches, "sources": sources] } }
        for try await line in bytes.lines {
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" { break }
            guard let obj = (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? [String: Any] else { continue }
            switch obj["type"] as? String {
            case "response.output_text.delta":
                text += obj["delta"] as? String ?? ""
                if let progress {
                    let soFar = text
                    await progress(soFar)
                }
            case "response.completed":
                completed = true
                if text.isEmpty, let r = obj["response"] as? [String: Any] { text = outputText(r) }
                if let u = (obj["response"] as? [String: Any])?["usage"] as? [String: Any] {
                    DeskAI.used(model: model,
                                   input: u["input_tokens"] as? Int ?? 0, output: u["output_tokens"] as? Int ?? 0,
                                   cached: (u["input_tokens_details"] as? [String: Any])?["cached_tokens"] as? Int ?? 0)
                }
            // 不存的流式回复里 response.completed 不带 web_search_call：一条一条完成时数
            case "response.output_item.done":
                let item = obj["item"] as? [String: Any] ?? [:]
                if item["type"] as? String == "web_search_call" { searches += 1 }
                for part in item["content"] as? [[String: Any]] ?? [] {
                    for a in part["annotations"] as? [[String: Any]] ?? [] { cite(a) }
                }
            case "response.output_text.annotation.added":
                if let a = obj["annotation"] as? [String: Any] { cite(a) }
            case "response.incomplete":
                throw Failure.final(ChatGPTError.truncated)
            case "response.failed":
                let err = (obj["response"] as? [String: Any])?["error"] as? [String: Any]
                throw classify(status: 0, json: ["error": err ?? [:]])
            case "error":
                throw classify(status: 0, json: ["error": obj["error"] ?? obj])
            default:
                break
            }
            if completed { break }
        }
        guard completed else { throw Failure.final(ChatGPTError.interrupted) }
        let result = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.isEmpty else { throw Failure.final(ChatGPTError.failed(String(localized: "没有返回内容"))) }
        return result
    }

    /// 从完整的 response 里取文字（没收到 delta 时用）
    private static func outputText(_ response: [String: Any]) -> String {
        let output = response["output"] as? [[String: Any]] ?? []
        return output.flatMap { ($0["content"] as? [[String: Any]]) ?? [] }
            .compactMap { $0["type"] as? String == "output_text" ? $0["text"] as? String : nil }
            .joined()
    }

    /// 按文档里的错误码分类：哪些要重试、哪些要重新登录、哪些直接告诉用户
    private static func classify(status: Int, json: [String: Any]?) -> Failure {
        let err = json?["error"] as? [String: Any]
        let code = err?["code"] as? String ?? ""
        let message = err?["message"] as? String ?? json?["detail"] as? String ?? "HTTP \(status)"
        switch code {
        case "subscription_sharing_user_not_eligible": return .final(ChatGPTError.notEligible)
        case "subscription_sharing_usage_limit_exceeded": return .final(ChatGPTError.usageLimit)
        case "subscription_sharing_usage_unavailable", "subscription_sharing_user_unavailable": return .retryable
        // 服务器太忙：有时在回复的流里才说（HTTP 200），按状态码认不出来。等一下再试，不直接报错（Windows 12-13 0:36 就是这样失败的）
        case "server_is_overloaded", "server_error", "slow_down": return .retryable
        case "subscription_sharing_invalid_user": return .unauthorized
        case "chatpass_v2_scope_not_authorized", "chatpass_v2_invalid_authorization_context":
            return .final(ChatGPTError.notGranted)
        default: break
        }
        switch status {
        case 401: return .unauthorized
        case 429: return .final(ChatGPTError.usageLimit)
        case 500, 502, 503, 504: return .retryable
        default: return .final(ChatGPTError.failed(code.isEmpty ? message : "\(code)：\(message)"))
        }
    }

    // MARK: 预热：快要翻译、润色时先换好凭证、连上服务器（不发任何文字）

    /// 空闲一阵后第一次请求要多花时间：重新握手（TLS），凭证过期了还要先换新。
    /// 用户开始打要翻译的话时先做这两件事，按回车时就只剩 AI 本身的时间。
    static func warmUp() {
        Task.detached(priority: .utility) {
            guard let token = try? await ChatGPTSession.shared.accessToken() else { return }
            var req = URLRequest(url: URL(string: "\(ChatGPTAuth.resource)/models")!)
            req.httpMethod = "HEAD"
            req.timeoutInterval = 10
            req.setValue("Bearer \(token)", forHTTPHeaderField: "authorization")
            _ = try? await URLSession.shared.data(for: req)
        }
    }

    // MARK: 模型列表：只列 visibility 为 list 的

    struct Model: Identifiable, Hashable {
        let id: String
        let name: String
    }

    static func models() async throws -> [Model] {
        let token = try await ChatGPTSession.shared.accessToken()
        var req = URLRequest(url: URL(string: "\(ChatGPTAuth.resource)/models")!)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "authorization")
        let (data, resp) = try await URLSession.shared.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw ChatGPTError.failed(String(localized: "拿不到模型列表（HTTP \(status)）")) }
        let json = try? JSONSerialization.jsonObject(with: data)
        let items = modelItems(in: json)
        let all = items.compactMap { m -> (Model, String?)? in
            guard let id = (m["slug"] as? String) ?? (m["id"] as? String) ?? (m["model"] as? String) else { return nil }
            let name = (m["display_name"] as? String) ?? (m["name"] as? String) ?? id
            return (Model(id: id, name: name), m["visibility"] as? String)
        }
        // 文档说只列 visibility 为 list 的；全被过滤掉时退回显示全部
        let listed = all.filter { $0.1 == nil || $0.1 == "list" }.map(\.0)
        let result = listed.isEmpty ? all.map(\.0) : listed
        guard !result.isEmpty else {
            // 格式没认出来：把字段名和开头一小段带出来，方便排查（模型列表里没有隐私信息）
            let keys = (json as? [String: Any]).map { $0.keys.sorted().joined(separator: ", ") } ?? String(localized: "无")
            let head = String(decoding: data.prefix(160), as: UTF8.self)
            throw ChatGPTError.failed(String(localized: "模型列表格式不认识（字段：\(keys)）\(head)"))
        }
        return result
    }

    /// 模型列表可能是 {"data":[…]}、{"models":[…]}，也可能直接是数组；都兼容
    private static func modelItems(in json: Any?) -> [[String: Any]] {
        if let array = json as? [[String: Any]] { return array }
        guard let dict = json as? [String: Any] else { return [] }
        for key in ["data", "models", "items", "results"] {
            if let array = dict[key] as? [[String: Any]] { return array }
        }
        // 其他字段名：取第一个「元素是对象的数组」
        for value in dict.values {
            if let array = value as? [[String: Any]], !array.isEmpty { return array }
        }
        return []
    }
}
