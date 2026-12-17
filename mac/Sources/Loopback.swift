import Foundation
import Network

/// 只监听 127.0.0.1 的一次性 HTTP 服务：收 /auth/callback 的 GET 请求
final class LoopbackServer: @unchecked Sendable {
    var onCallback: ((URLComponents) -> Void)?
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "chatgpt.loopback")

    func start() async throws -> UInt16 {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: params)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] conn in self?.handle(conn) }
        return try await withCheckedThrowingContinuation { cont in
            let once = Once() // 状态回调都在同一个串行队列上，只恢复一次
            listener.stateUpdateHandler = { state in
                guard !once.done else { return }
                switch state {
                case .ready:
                    once.done = true
                    cont.resume(returning: listener.port?.rawValue ?? 0)
                case .failed(let e):
                    once.done = true
                    cont.resume(throwing: e)
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }

    private final class Once: @unchecked Sendable {
        var done = false
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    private func handle(_ conn: NWConnection) {
        conn.start(queue: queue)
        receive(conn, buffer: Data())
    }

    private func receive(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, done, error in
            guard let self else { return }
            var buf = buffer
            if let data { buf.append(data) }
            let headerEnd = buf.range(of: Data("\r\n\r\n".utf8))
            if headerEnd == nil && !done && error == nil && buf.count < 65_536 {
                self.receive(conn, buffer: buf)
                return
            }
            let request = String(decoding: buf, as: UTF8.self)
            let firstLine = request.components(separatedBy: "\r\n").first ?? ""
            let parts = firstLine.split(separator: " ")
            let target = parts.count >= 2 ? String(parts[1]) : ""
            let comps = URLComponents(string: "http://127.0.0.1" + target)
            if parts.first == "GET", let comps, comps.path == "/auth/callback" {
                let ok = comps.queryItems?.contains { $0.name == "code" } ?? false
                self.respond(conn, status: "200 OK", body: Self.page(ok: ok))
                self.onCallback?(comps)
            } else {
                self.respond(conn, status: "404 Not Found", body: "")
            }
        }
    }

    private func respond(_ conn: NWConnection, status: String, body: String) {
        let bytes = Data(body.utf8)
        let head = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(bytes.count)\r\nConnection: close\r\n\r\n"
        conn.send(content: Data(head.utf8) + bytes, completion: .contentProcessed { _ in conn.cancel() })
    }

    private static func page(ok: Bool) -> String {
        let msg = ok ? String(localized: "已连接 ChatGPT，可以关掉这个页面，回到 Typefly Desk 设置窗口。") : String(localized: "没有完成连接，请回到 Typefly Desk 设置窗口重试。")
        return """
        <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>Typefly Desk</title></head><body style="font-family:-apple-system;text-align:center;padding:60px 24px;color:#333">
        <p style="font-size:18px">\(msg)</p></body></html>
        """
    }
}
