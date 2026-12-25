import AppKit
import ApplicationServices
import Darwin

// MARK: - 系统的打开、存储面板：键要送给替它画面板的那个服务

/// 网页上点「上传」「选择文件」弹出来的「打开」面板（NSOpenPanel），和「存储」面板（NSSavePanel），
/// 不是那个 App 自己画的：系统另起一个服务（openAndSavePanelService）替它画。面板开着的时候，键盘只交给那个服务，
/// 送给 App 本身的键面板收不到（⌘⇧G 叫不出「前往文件夹」，回车也选不上文件）；辅助功能（读、写框里的字、按按钮）照常走 App。
/// 所以：那个 App 的焦点在系统面板里时，按键、打字改送给替它画面板的服务（还是只送给它，光标不动，别的 App 收不到）。
/// 认面板：从焦点往上找，有一层的辅助功能标识是系统面板的（open-panel、save-panel）。
/// 认服务：系统记着每个进程「算在哪个 App 名下」：替这个 App 开的服务和这个 App 算在同一个名下；同一个名下有几个，取最新起来的那个。
enum FilePanel {
    /// 0.9.15 实测（macOS 27.2）：打开面板（表单 AXSheet、单独的窗口 AXDialog）是 open-panel，存储面板是 save-panel；
    /// ⌘⇧G 出来的「前往文件夹」是贴在面板上的表单 GoToWindow（框是 PathTextField），这时焦点窗口是它。
    /// 面板开着时，键送给服务：App 在前面、在后面都收得到（⌘⇧G、/、回车、Esc 都试过）
    static let panelIDs: Set<String> = ["open-panel", "save-panel"]
    private static let serviceName = "com.apple.appkit.xpc.openAndSavePanelService"
    /// 按键这一步的结果：面板开在后面的窗口上，收不到键（不送）
    static let behind = "file dialog in the background"
    /// 那时告诉 AI 的话
    static let behindForAI = "the file dialog takes keys only while its window is in front, and this window is in the background, so the guide "
        + "could not press keys there. Choose the file by clicking it in the dialog's list (open folders by clicking them, or use the sidebar), "
        + "then click Open; if it is not there, ask the user to pick the file."

    /// 送键给 pid 时真正该送给谁：焦点在系统的打开、存储面板里 → 替它画面板的服务；不然就是它自己
    static func keyTarget(_ pid: pid_t) -> pid_t {
        guard focusInPanel(pid), let s = service(for: pid) else { return pid }
        return s
    }

    /// 这个 App 的焦点在系统的打开、存储面板里：它的焦点窗口是那个面板（表单、单独的窗口都是），
    /// 或者是贴在面板上的「前往文件夹」（表单 GoToWindow，它上一层才是 open-panel）。
    /// 只从焦点窗口往上看几层，每次送键前问也不慢（浏览器网页的辅助功能树很深，不从焦点那一项一层层往上找）
    static func focusInPanel(_ pid: pid_t) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        var e = element(app, kAXFocusedWindowAttribute)
        for _ in 0..<4 {
            guard let x = e else { return false }
            AXUIElementSetMessagingTimeout(x, 0.5)
            var id: AnyObject?
            if AXUIElementCopyAttributeValue(x, "AXIdentifier" as CFString, &id) == .success, panelIDs.contains(id as? String ?? "") { return true }
            e = element(x, kAXParentAttribute)
        }
        return false
    }

    /// 替这个 App 画面板的服务（找不到是 nil）
    static func service(for pid: pid_t) -> pid_t? {
        guard let responsible else { return nil }
        let owner = responsible(pid)
        var best: (pid: pid_t, start: Double)?
        for p in allPids() where p != pid && p > 0 {
            guard path(p).hasSuffix("/" + serviceName), responsible(p) == owner else { continue }
            let t = startTime(p)
            if best == nil || t > best!.start { best = (p, t) }
        }
        return best?.pid
    }

    // MARK: 进程

    private typealias Responsible = @convention(c) (pid_t) -> pid_t
    /// 系统记着的「这个进程算在哪个 App 名下」（libquarantine 里的函数，按名字找；找不到就不改送）
    private static let responsible: Responsible? = {
        guard let f = dlsym(dlopen(nil, RTLD_NOW), "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(f, to: Responsible.self)
    }()

    private static func allPids() -> [pid_t] {
        let n = proc_listallpids(nil, 0)
        guard n > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(n) + 64)
        let got = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        return Array(pids.prefix(Int(max(0, got))))
    }

    private static func path(_ p: pid_t) -> String {
        var buf = [CChar](repeating: 0, count: 4096)
        return proc_pidpath(p, &buf, UInt32(buf.count)) > 0 ? String(cString: buf) : ""
    }

    private static func startTime(_ p: pid_t) -> Double {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, p]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return 0 }
        let t = info.kp_proc.p_starttime
        return Double(t.tv_sec) + Double(t.tv_usec) / 1e6
    }

    private static func element(_ e: AXUIElement, _ a: String) -> AXUIElement? {
        var v: AnyObject?
        guard AXUIElementCopyAttributeValue(e, a as CFString, &v) == .success, let x = v, CFGetTypeID(x) == AXUIElementGetTypeID() else { return nil }
        return (x as! AXUIElement)
    }
}

extension FilePanel {
    struct Layer {
        let root: AXUIElement
        let frame: CGRect
        let path: Bool
        func matches(_ other:Layer)->Bool {
            path == other.path && CFEqual(root,other.root) && frame.equalTo(other.frame)
        }
    }
    // A file sheet and its nested Go To box share the document's process.
    // Require the actual parent chain, never infer ownership from a path string.
    static func layer(_ task:TaskWindow)->Layer? {
        let app=AXUIElementCreateApplication(task.pid)
        AXUIElementSetMessagingTimeout(app,0.18)
        guard let focus=AX.element(app,kAXFocusedWindowAttribute) else {return nil}
        var cursor:AXUIElement?=focus
        var file=false, path=false
        for _ in 0..<6 {
            guard let e=cursor else {break}
            AXUIElementSetMessagingTimeout(e,0.18)
            let identifier=AX.string(e,"AXIdentifier") ?? ""
            file = file || panelIDs.contains(identifier)
            path = path || identifier=="GoToWindow"
            if file, AX.isTask(e,task),let f=AX.frame(focus),f.width>0,f.height>0 {
                return Layer(root:focus,frame:f,path:path)
            }
            cursor=AX.element(e,kAXParentAttribute)
        }
        return nil
    }
}

struct ShortPass {
    private(set) var attempts=0
    private var previous=""
    mutating func retry(_ missing:String,eligible:Bool)->Bool {
        let key=missing.lowercased().filter{$0.isLetter || $0.isNumber}
        guard eligible,attempts<2,!key.isEmpty,key != previous,
              !GuideStep.isSecret(missing), !GuideStep.isRisky(missing), !GuideStep.soft(missing),
              !["登录","授权","权限","选择账号","需用户","需要你","确认后","手动","sign in","login","permission","user input","confirm","ログイン","権限"].contains(where:missing.lowercased().contains)
        else {return false}
        previous=key
        attempts+=1
        return true
    }
    static func canQueue(_ o:[String:Any])->Bool {
        guard let k=o["kind"] as? String, k=="type" || k=="change",
              let id=(o["target_id"] as? NSNumber)?.intValue,id>=0,
              o["done"] as? Bool != true else {return false}
        // 会发给别人的一步要看着当时的画面做，不排在后面
        return (o["sends"] as? String).map { $0.lowercased() == "no" } ?? true
    }
}
