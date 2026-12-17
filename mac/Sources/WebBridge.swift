import AppKit
import ApplicationServices
import Darwin
import Network

// MARK: - 试验（12-17 前）：向导和浏览器扩展之间的本机通道（和 Windows 0.7.2 的 WebBridge 一样）
//
// 扩展（BrowserExtension/，Mac 和 Windows 共用）只装在测试用的浏览器配置里。向导带 --ext 打开时才在 127.0.0.1:47831 上等它连进来，
// 不连外面任何服务器。只认我们自己那个扩展：握手时 Origin 不是 chrome-extension://<固定的扩展编号> 的不接
// （浏览器里的网页改不了 Origin）；接了的也要先说 hello 才算连上。没带 --ext 什么都不开，向导照旧。
// 网页内容只在内存里交给 AI，不写日志、不保存：日志里只记命令名、条数和用时。

final class WebBridge: @unchecked Sendable {
    static let port: UInt16 = 47831
    static let extensionID = "gpcbpjmnalnlalpgpkmokdfadceimaml"
    static let origin = "chrome-extension://" + extensionID
    static let shared = WebBridge()

    /// 连上的一个扩展（一个浏览器里一个）：它在哪个浏览器（连进来的那一头是哪个进程、它的上一级）
    private final class Peer {
        let c: NWConnection
        let version: String
        let pids: Set<pid_t>
        init(_ c: NWConnection, version: String, pids: Set<pid_t>) { self.c = c; self.version = version; self.pids = pids }
    }

    private let q = DispatchQueue(label: "com.tank.Typefly.Guide.web-bridge")
    private var listener: NWListener?
    /// 说过 hello 的（新的在后面）。几个浏览器都装了扩展时，命令只发给任务窗口所在的那个浏览器
    private var peers: [Peer] = []
    /// 连进来、还没说 hello 的（5 秒不说就关掉；握手时 Origin 不对的永远说不了）
    private var pending: [ObjectIdentifier: NWConnection] = [:]
    /// 握手时 Origin 对得上、放进来的次数：说 hello 的连接不能比它多（保险）
    private var admitted = 0
    private var waiting: [Int: (peer: ObjectIdentifier, k: CheckedContinuation<[String: Any]?, Never>)] = [:]
    private var nextID = 0
    private var pinger: DispatchSourceTimer?

    var connected: Bool { q.sync { !peers.isEmpty } }
    var version: String { q.sync { peers.last?.version ?? "" } }
    /// 连上的扩展各在哪个浏览器
    var browserPids: [Set<pid_t>] { q.sync { peers.map(\.pids) } }

    /// 只认我们的扩展：网页、别的扩展连不进来
    static func allowed(origin: String?) -> Bool { origin == Self.origin }

    /// 开始等扩展连进来（端口被占了就不开：试验功能，不影响别的）
    @discardableResult
    func start(port: UInt16 = WebBridge.port) -> Bool {
        q.sync {
            if listener != nil { return true }
            let ws = NWProtocolWebSocket.Options()
            ws.autoReplyPing = true
            ws.maximumMessageSize = 64 << 20
            ws.setClientRequestHandler(q) { [weak self] _, headers in
                let origin = headers.first { $0.name.lowercased() == "origin" }?.value
                let ok = Self.allowed(origin: origin)
                if ok { self?.admitted += 1 } else { guideLog.notice("ext: a connection that is not our extension, refused") }
                return NWProtocolWebSocket.Response(status: ok ? .accept : .reject, subprotocol: nil, additionalHeaders: nil)
            }
            let params = NWParameters.tcp
            params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
            // 只在本机：127.0.0.1，别的电脑连不进来
            params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port) ?? 47831)
            params.allowLocalEndpointReuse = true
            do {
                let l = try NWListener(using: params)
                l.newConnectionHandler = { [weak self] c in self?.incoming(c) }
                l.stateUpdateHandler = { s in
                    if case .failed(let e) = s { guideLog.error("ext: cannot listen on 127.0.0.1:\(port) (\(String(describing: e), privacy: .public))") }
                }
                l.start(queue: q)
                listener = l
                startPinger()
                guideLog.notice("ext: waiting for the extension on 127.0.0.1:\(port)")
                return true
            } catch {
                guideLog.error("ext: cannot open the local channel (\(String(describing: type(of: error)), privacy: .public))")
                return false
            }
        }
    }

    func stop() {
        q.sync {
            listener?.cancel()
            listener = nil
            pinger?.cancel()
            pinger = nil
            for c in pending.values { c.cancel() }
            pending = [:]
            for p in peers { drop(p.c); p.c.cancel() }
        }
    }

    /// 任务窗口所在的浏览器里有没有连上的扩展（pid nil：随便哪个）
    func hasPeer(for pid: pid_t?) -> Bool { q.sync { peer(for: pid) != nil } }

    /// 等扩展连上（最多 seconds 秒；给了 pid 就等那个浏览器里的）
    func waitConnected(seconds: Double, pid: pid_t? = nil) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !hasPeer(for: pid) && Date() < end { try? await Task.sleep(nanoseconds: 150_000_000) }
        return hasPeer(for: pid)
    }

    /// 命令发给哪个扩展：任务窗口所在的那个浏览器里的；看不出哪个进程的扩展只有一个时用它（只在 Chrome 系的窗口上）
    private func peer(for pid: pid_t?) -> Peer? {
        guard let pid else { return peers.last }
        if let p = peers.last(where: { $0.pids.contains(pid) }) { return p }
        let unknown = peers.filter { $0.pids.isEmpty }
        return unknown.count == 1 && peers.allSatisfy({ !$0.pids.contains(pid) }) && AX.isChromium(pid) ? unknown[0] : nil
    }

    /// 发一条命令给任务窗口所在的浏览器里的扩展，等它回话。没连上、超时、出错都返回 nil（日志里只写命令名和用时）
    func call(_ cmd: String, _ args: [String: Any] = [:], pid: pid_t?, timeout: Double = 15) async -> Any? {
        let t0 = Date()
        let reply: [String: Any]? = await withCheckedContinuation { k in
            q.async {
                guard let p = self.peer(for: pid) else { k.resume(returning: nil); return }
                self.nextID += 1
                let id = self.nextID
                guard let data = try? JSONSerialization.data(withJSONObject: ["id": id, "cmd": cmd, "args": args]) else {
                    k.resume(returning: nil)
                    return
                }
                self.waiting[id] = (ObjectIdentifier(p.c), k)
                self.send(data, on: p.c)
                self.q.asyncAfter(deadline: .now() + timeout) { self.waiting.removeValue(forKey: id)?.k.resume(returning: nil) }
            }
        }
        let ms = Int(Date().timeIntervalSince(t0) * 1000)
        guard let reply else {
            guideLog.notice("ext: \(cmd, privacy: .public) got no answer (\(ms) ms)")
            return nil
        }
        guard reply["ok"] as? Bool == true else {
            guideLog.notice("ext: \(cmd, privacy: .public) failed (\(ms) ms)")
            return nil
        }
        return reply["result"]
    }

    // MARK: 连接（都在 q 上）

    private func incoming(_ c: NWConnection) {
        pending[ObjectIdentifier(c)] = c
        c.stateUpdateHandler = { [weak self, weak c] s in
            guard let self, let c else { return }
            switch s {
            case .ready: self.receive(c)
            case .failed, .cancelled: self.drop(c)
            default: break
            }
        }
        c.start(queue: q)
        q.asyncAfter(deadline: .now() + 5) { [weak self, weak c] in
            guard let self, let c, self.pending.removeValue(forKey: ObjectIdentifier(c)) != nil else { return }
            c.cancel()
        }
    }

    private func receive(_ c: NWConnection) {
        c.receiveMessage { [weak self, weak c] data, context, _, error in
            guard let self, let c else { return }
            if let data, !data.isEmpty, let m = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                self.message(m, from: c)
            }
            let meta = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
            if error != nil || meta?.opcode == .close {
                self.drop(c)
                c.cancel()
                return
            }
            self.receive(c)
        }
    }

    private func message(_ m: [String: Any], from c: NWConnection) {
        if m["hello"] as? String == "typefly-bridge" {
            guard pending.removeValue(forKey: ObjectIdentifier(c)) != nil, admitted > 0 else { return }
            admitted -= 1
            let pids = Self.peerPids(c)
            let version = (m["version"] as? String).map { String($0.prefix(20)) } ?? ""
            // 同一个浏览器又连了一次（重开了扩展）：旧的那条不要了
            for old in peers where !pids.isEmpty && old.pids == pids { drop(old.c); old.c.cancel() }
            peers.append(Peer(c, version: version, pids: pids))
            guideLog.notice("ext: connected (version \(version, privacy: .public), browser found: \(!pids.isEmpty), \(self.peers.count) connected)")
            return
        }
        // 没说 hello 的不理
        guard peers.contains(where: { $0.c === c }) else { return }
        if m["pong"] != nil { return }
        if let id = (m["id"] as? NSNumber)?.intValue, let w = waiting[id], w.peer == ObjectIdentifier(c) {
            waiting[id] = nil
            w.k.resume(returning: m)
        }
    }

    private func send(_ data: Data, on c: NWConnection) {
        let meta = NWProtocolWebSocket.Metadata(opcode: .text)
        let ctx = NWConnection.ContentContext(identifier: "message", metadata: [meta])
        c.send(content: data, contentContext: ctx, isComplete: true, completion: .contentProcessed { [weak self, weak c] e in
            guard e != nil, let self, let c else { return }
            self.q.async { self.drop(c); c.cancel() }
        })
    }

    /// 扩展在后台会睡着：20 秒说一句话，让它一直醒着
    private func startPinger() {
        pinger?.cancel()
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now() + 20, repeating: 20, leeway: .seconds(2))
        t.setEventHandler { [weak self] in
            guard let self, let data = try? JSONSerialization.data(withJSONObject: ["ping": Int(Date().timeIntervalSince1970 * 1000)]) else { return }
            for p in self.peers { self.send(data, on: p.c) }
        }
        t.resume()
        pinger = t
    }

    private func drop(_ c: NWConnection) {
        pending[ObjectIdentifier(c)] = nil
        guard let i = peers.firstIndex(where: { $0.c === c }) else { return }
        peers.remove(at: i)
        let key = ObjectIdentifier(c)
        for (id, w) in waiting where w.peer == key {
            waiting[id] = nil
            w.k.resume(returning: nil)
        }
        guideLog.notice("ext: disconnected (\(self.peers.count) still connected)")
    }

    // MARK: 连进来的是哪个浏览器

    /// 连进来的那一头（扩展的网络进程）和它的上一级（浏览器本身）
    private static func peerPids(_ c: NWConnection) -> Set<pid_t> {
        guard case let .hostPort(_, port) = c.endpoint, let owner = pidOwning(localPort: port.rawValue, remotePort: Self.port) else { return [] }
        var out: Set<pid_t> = [owner]
        if let p = parent(of: owner), p > 1 { out.insert(p) }
        return out
    }

    /// 哪个进程开着这条本机连接（它那头的端口是 localPort、连到向导的 remotePort）：只看得到自己这个用户的进程
    static func pidOwning(localPort: UInt16, remotePort: UInt16) -> pid_t? {
        let me = getpid()
        var pids = [pid_t](repeating: 0, count: 8192)
        let bytes = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard bytes > 0 else { return nil }
        for pid in pids.prefix(Int(bytes)) where pid > 1 && pid != me {
            let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
            guard size > 0 else { continue }
            var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / MemoryLayout<proc_fdinfo>.stride + 8)
            let got = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(fds.count * MemoryLayout<proc_fdinfo>.stride))
            guard got > 0 else { continue }
            for fd in fds.prefix(Int(got) / MemoryLayout<proc_fdinfo>.stride) where fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
                var si = socket_fdinfo()
                let n = proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &si, Int32(MemoryLayout<socket_fdinfo>.size))
                guard n == Int32(MemoryLayout<socket_fdinfo>.size), si.psi.soi_kind == Int32(SOCKINFO_TCP) else { continue }
                let ini = si.psi.soi_proto.pri_tcp.tcpsi_ini
                let l = UInt16(bigEndian: UInt16(truncatingIfNeeded: ini.insi_lport))
                let f = UInt16(bigEndian: UInt16(truncatingIfNeeded: ini.insi_fport))
                if l == localPort && f == remotePort { return pid }
            }
        }
        return nil
    }

    static func parent(of pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info.kp_eproc.e_ppid
    }
}

// MARK: - 网页里的一样东西（扩展读到的）

/// 哪个标签页、哪个框架、页面里的编号（这一页里不变）
struct WebRef: Equatable {
    let tab: Int
    let frame: Int
    let n: Int
    let kind: String          // 向导这边的种类（checkbox、pop-up menu、file picker…）
    var secret = false        // 密码框：扩展不读不填，向导也不填
    var pid: pid_t = 0        // 哪个浏览器（命令发给它里面的扩展）
}

// MARK: - 试验：任务窗口是装了扩展的浏览器窗口时，网页里的东西叫扩展读、点、填、选、滚、按键、交文件（和 Windows 0.7.2 的 Web 一样）
//
// 不动鼠标、不抢前台；网页被挡住、在后面也一样做。发送、付款、删除、提交、登录照旧留给你（向导这边的规则不变）；
// 密码框扩展那边也不读不填，「选择文件」框不点开系统的打开文件窗口，直接把你给的文件交给它。

enum Web {
    /// 打开了「网页扩展试验」（--ext）
    static var trial = false
    /// 测试记数：叫扩展在网页里做了几次事
    static var calls = 0

    private static var lastWindow: TaskWindow?
    private static var lastTab = 0
    private static var lastTabAt = Date.distantPast

    /// 这个窗口是扩展所在的浏览器的窗口吗：是的话给出它正在显示的标签页（窗口标题 = 正在看的标签页的标题）
    @MainActor static func tab(for w: TaskWindow?) async -> Int? {
        guard trial, let w, WebBridge.shared.hasPeer(for: w.pid) else { return nil }
        if w == lastWindow && Date().timeIntervalSince(lastTabAt) < 0.8 { return lastTab }
        guard let tabs = await WebBridge.shared.call("tabs", [:], pid: w.pid, timeout: 3) as? [[String: Any]] else { return nil }
        var title = WindowList.title(w.id)
        if title.isEmpty { title = await AX.run { AX.window(w).flatMap { AX.string($0, kAXTitleAttribute) } ?? "" } }
        guard let best = bestTab(tabs, windowTitle: title) else { return nil }
        lastWindow = w
        lastTab = best
        lastTabAt = Date()
        return best
    }

    /// 窗口标题开头就是哪个活动标签页的标题（最长的那个）；没有标题的标签页按网址对
    static func bestTab(_ tabs: [[String: Any]], windowTitle title: String) -> Int? {
        var best: Int?
        var bestLen = -1
        for t in tabs where t["active"] as? Bool == true {
            let tt = t["title"] as? String ?? "", url = t["url"] as? String ?? ""
            let len = !tt.isEmpty && title.hasPrefix(tt) ? tt.count : tt.isEmpty && !url.isEmpty && title.hasPrefix(url) ? 1 : -1
            if len > bestLen, let id = (t["id"] as? NSNumber)?.intValue { bestLen = len; best = id }
        }
        return bestLen < 0 ? nil : best
    }

    /// 扩展的种类 → 向导这边的种类（AI 看到的和辅助功能读出来的一样叫法）
    static func kind(_ k: String, control: Bool, state: String) -> String {
        guard control else { return "text" }
        switch k {
        case "check box": return "checkbox"
        case "drop-down": return "pop-up menu"
        case "text box": return state.contains("password") ? "password box" : "text box"
        case "clickable", "list item", "tree item": return "item"
        case "heading", "label", "text": return "text"
        default: return k   // button, link, switch, radio button, file picker, date field, slider, tab, menu item, cell
        }
    }

    /// 扩展给的单子 → 屏幕上的单子（位置换算成屏幕上的点，和截图对得上）。area：网页显示的那一块在屏幕上的位置（左上角原点）；
    /// scale：一个 CSS 像素是几个点。露在那一块外面的剪掉，剪完太小的不要
    static func items(from snap: [String: Any], area: CGRect, scale: CGFloat, tab: Int, pid: pid_t = 0) -> [ScreenItem] {
        var out: [ScreenItem] = []
        for case let it as [String: Any] in snap["items"] as? [Any] ?? [] {
            guard let n = (it["n"] as? NSNumber)?.intValue else { continue }
            let raw = it["kind"] as? String ?? "clickable"
            let control = it["control"] as? Bool ?? false
            var state = it["state"] as? String ?? ""
            let kind = kind(raw, control: control, state: state)
            let name = AX.clean(it["name"] as? String ?? "")
            let value = (it["value"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if control && (!value.isEmpty || ScreenItem.inputKinds.contains(kind) || kind == "file picker") && kind != "password box" {
                let v = value.count > 40 ? String(value.prefix(40)) + "…" : value
                state = state.isEmpty ? "value: \"\(v)\"" : state + ", value: \"\(v)\""
            }
            func num(_ k: String) -> CGFloat { CGFloat((it[k] as? NSNumber)?.doubleValue ?? 0) }
            let box = CGRect(x: area.minX + num("x") * scale, y: area.minY + num("y") * scale, width: num("w") * scale, height: num("h") * scale)
                .intersection(area)
            guard !box.isNull, box.width >= 2, box.height >= 2 else { continue }
            if kind == "text" && name.isEmpty { continue }
            var item = ScreenItem(kind: kind, name: name, frame: box, state: state, web: true, element: nil, role: "web " + raw)
            item.webRef = WebRef(tab: tab, frame: (it["frameId"] as? NSNumber)?.intValue ?? 0, n: n, kind: kind,
                                 secret: kind == "password box" || state.contains("password"), pid: pid)
            out.append(item)
        }
        return out
    }

    /// 网页显示的那一块在屏幕上的位置（左上角原点）和一个 CSS 像素是几个点：先问辅助功能（AXWebArea），问不到就按窗口估（网页贴着窗口底边、左边）
    @MainActor static func viewport(of w: TaskWindow, vp: [String: Any]) async -> (area: CGRect, scale: CGFloat)? {
        let vw = CGFloat((vp["w"] as? NSNumber)?.doubleValue ?? 0), vh = CGFloat((vp["h"] as? NSNumber)?.doubleValue ?? 0)
        guard vw > 0, vh > 0 else { return nil }
        if let f = await AX.run({ AX.webAreaFrame(in: w) }), f.width > 40, f.height > 40 {
            return (f, f.width / vw)
        }
        guard let wf = WindowList.frame(w.id) else { return nil }
        let top = WindowList.mainHeight - wf.maxY
        let screen = NSScreen.screens.first { $0.frame.contains(NSPoint(x: wf.midX, y: wf.midY)) } ?? NSScreen.main
        let dpr = CGFloat((vp["dpr"] as? NSNumber)?.doubleValue ?? 1)
        let scale = dpr / (screen?.backingScaleFactor ?? 2)
        let h = min(wf.height, vh * scale)
        return (CGRect(x: wf.minX, y: top + wf.height - h, width: min(wf.width, vw * scale), height: h), scale)
    }

    /// 读这个窗口里看得到的东西：网页里的叫扩展读（按编号、带值、iframe 里的也有），浏览器自己那一条（标签页、地址栏、按钮）照旧用辅助功能读。
    /// 不是装了扩展的浏览器窗口、扩展没回话：nil（照旧读）
    @MainActor static func readItems(window w: TaskWindow) async -> [ScreenItem]? {
        guard let tab = await tab(for: w) else { return nil }
        let t0 = Date()
        _ = await WebBridge.shared.call("wait", ["tabId": tab, "ms": 300, "quietTimeout": 2500], pid: w.pid, timeout: 12)
        guard let snap = await WebBridge.shared.call("snapshot", ["tabId": tab], pid: w.pid, timeout: 12) as? [String: Any],
              let vp = snap["vp"] as? [String: Any], let (area, scale) = await viewport(of: w, vp: vp) else { return nil }
        let web = items(from: snap, area: area, scale: scale, tab: tab, pid: w.pid)
        guard !web.isEmpty else { return nil }
        let bar = await AX.run { AX.browserBarItems(in: w) }.filter { !area.contains($0.center) }
        let frames = (snap["frames"] as? NSNumber)?.intValue ?? 1
        guideLog.notice("ext: read \(web.count) items (\(frames) frames) + \(bar.count) browser items in \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
        return AX.number(AX.labelled(bar + web))
    }

    // MARK: 做

    private static func act(_ w: WebRef, _ action: String, _ value: Any? = nil, settle: Bool = true) async -> [String: Any]? {
        calls += 1
        var args: [String: Any] = ["tabId": w.tab, "frameId": w.frame, "n": w.n, "action": action]
        if let value { args["value"] = value }
        let r = await WebBridge.shared.call("act", args, pid: w.pid, timeout: 15) as? [String: Any]
        // 等网页反应过来（跳转、弹出、加载）再往下看
        if settle { _ = await WebBridge.shared.call("wait", ["tabId": w.tab, "ms": 400, "quietTimeout": 4000], pid: w.pid, timeout: 20) }
        return r
    }

    static func acted(_ r: [String: Any]?, _ what: String) -> Acted {
        guard let r else { return Acted(did: .gone, how: "web: no answer") }
        if r["ok"] as? Bool == true { return Acted(did: .done, how: "web " + (r["how"] as? String ?? what)) }
        let why = String((r["why"] as? String ?? "").prefix(60))
        if why == "gone" { return Acted(did: .gone, how: "web: gone") }
        if why.hasPrefix("password") { return Acted(did: .refused, how: "web: password") }
        if let opts = r["options"] as? [String] {
            var a = Acted(did: .noWay, how: "choice not found")
            a.items = opts.map { AX.clean($0) }
            return a
        }
        return Acted(did: .noWay, how: "web: " + why)
    }

    static func click(_ w: WebRef) async -> Acted { acted(await act(w, "click"), "click") }

    /// 开关、勾选、单选：扩展按现在的样子点一下；别的当成点
    static func toggle(_ w: WebRef) async -> Acted {
        ["checkbox", "switch", "radio button"].contains(w.kind) ? acted(await act(w, "check"), "toggle") : await click(w)
    }

    static func pick(_ w: WebRef, _ choose: String) async -> Acted { acted(await act(w, "select", choose), "select") }

    /// 填字：扩展选中原来的字，换成新的（像你打的一样）；返回填好没有、框里现在是什么
    static func fill(_ w: WebRef, _ text: String) async -> (ok: Bool, now: String) {
        let r = await act(w, "fill", text)
        return (r?["ok"] as? Bool == true, r?["now"] as? String ?? "")
    }

    /// 框里现在的值（下拉菜单是选中的那一项）；读不到是 nil
    static func value(_ w: WebRef) async -> String? {
        guard let r = await act(w, "read", settle: false) else { return nil }
        let v = r["value"] as? String ?? ""
        return v.isEmpty ? r["name"] as? String ?? "" : v
    }

    /// 滚动：滚 w 所在的那一层（没指东西就滚整页）。返回做了没有、滚之前、滚之后（0…1，滚不动时两个一样）
    static func scroll(_ w: WebRef?, tab: Int, pid: pid_t, _ dir: String) async -> (Acted, Double, Double) {
        calls += 1
        let args: [String: Any] = ["tabId": w?.tab ?? tab, "frameId": w?.frame ?? 0, "n": w?.n ?? 0, "action": "scroll", "value": dir]
        let r = await WebBridge.shared.call("act", args, pid: pid, timeout: 15) as? [String: Any]
        _ = await WebBridge.shared.call("wait", ["tabId": w?.tab ?? tab, "ms": 400, "quietTimeout": 3000], pid: pid, timeout: 15)
        guard let r else { return (Acted(did: .gone, how: "web: no answer"), -1, -1) }
        let moved = r["moved"] as? Bool == true
        let at = ((r["at"] as? NSNumber)?.doubleValue ?? 0) / 100
        return (Acted(did: .done, how: "web scroll " + (r["how"] as? String ?? "")), moved ? max(0, at - 0.01) : at, at)
    }

    /// 扩展能按的键：回车、Esc、Tab、↓、↑、空格（别的照旧）
    static func key(_ raw: String) -> String? {
        switch KeyPress.parse(raw)?.name {
        case "Return": return "Enter"
        case "Escape": return "Escape"
        case "Tab": return "Tab"
        case "Down": return "ArrowDown"
        case "Up": return "ArrowUp"
        case "Space": return "Space"
        default: return nil
        }
    }

    static func press(_ w: WebRef?, tab: Int, pid: pid_t, _ name: String) async -> Bool {
        calls += 1
        let args: [String: Any] = ["tabId": w?.tab ?? tab, "frameId": w?.frame ?? 0, "n": w?.n ?? 0, "action": "key", "value": name]
        let r = await WebBridge.shared.call("act", args, pid: pid, timeout: 15) as? [String: Any]
        _ = await WebBridge.shared.call("wait", ["tabId": w?.tab ?? tab, "ms": 500, "quietTimeout": 5000], pid: pid, timeout: 20)
        return r?["ok"] as? Bool == true
    }

    /// 上传：把你给的文件（最多 5 个，每个不超过 20 MB）交给网页上的「选择文件」框。不按上传、提交
    static func files(_ w: WebRef, _ paths: [String]) async -> Acted {
        var list: [[String: Any]] = []
        for p in paths.prefix(5) {
            let url = URL(fileURLWithPath: p)
            guard let size = (try? FileManager.default.attributesOfItem(atPath: p)[.size] as? NSNumber)?.intValue, size <= 20 << 20,
                  let data = try? Data(contentsOf: url) else { continue }
            list.append(["name": url.lastPathComponent, "type": mime(url.pathExtension), "data": data.base64EncodedString()])
        }
        guard !list.isEmpty else { return Acted(did: .noWay, how: "web: no file") }
        return acted(await act(w, "files", list), "files")
    }

    static func mime(_ ext: String) -> String {
        switch ext.lowercased() {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "heic": return "image/heic"
        case "pdf": return "application/pdf"
        case "xlsx": return "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
        case "docx": return "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
        case "pptx": return "application/vnd.openxmlformats-officedocument.presentationml.presentation"
        case "csv": return "text/csv"
        case "txt", "md": return "text/plain"
        case "zip": return "application/zip"
        default: return ""
        }
    }

    /// 整页的字（所有框架），给 read_page
    static func pageText(tab: Int, pid: pid_t, max: Int) async -> String? {
        guard let frames = await WebBridge.shared.call("text", ["tabId": tab, "limit": max], pid: pid, timeout: 15) as? [[String: Any]] else { return nil }
        let parts = frames.sorted { (($0["frameId"] as? NSNumber)?.intValue ?? 0) < (($1["frameId"] as? NSNumber)?.intValue ?? 0) }
            .map { $0["text"] as? String ?? "" }.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let all = parts.joined(separator: "\n\n")
        return all.count > max ? String(all.prefix(max)) : all
    }
}

// MARK: - 浏览器窗口里：网页那一块在哪、网页外面的那一条（标签页、地址栏、按钮）

extension AX {
    /// 窗口里最大的那块网页（AXWebArea）在屏幕上的位置（左上角原点）。不往网页里面读（快）
    static func webAreaFrame(in task: TaskWindow) -> CGRect? {
        guard let w = window(task) else { return nil }
        AXUIElementSetMessagingTimeout(w, 1.0)
        var best: CGRect?
        var queue: [(AXUIElement, Int)] = [(w, 0)]
        var seen = 0
        let deadline = Date().addingTimeInterval(0.8)
        while !queue.isEmpty && seen < 600 && Date() < deadline {
            let (x, depth) = queue.removeFirst()
            seen += 1
            if role(x) == "AXWebArea" {
                if let f = frame(x), f.width * f.height > (best.map { $0.width * $0.height } ?? 0) { best = f }
                continue
            }
            if depth < 14 { queue += children(x).map { ($0, depth + 1) } }
        }
        return best
    }
}
