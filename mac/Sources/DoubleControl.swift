import AppKit
import Carbon.HIToolbox

// MARK: - 双击 Control（0.9.12；和 Windows 0.6.7 的 DoubleCtrl 一样）
//
// 双击 Control 叫向导，和以前点一下 ⌃⌥G 一样：没开就打开、还没问就关掉、在帮你做事时收起放下；
// 第二下按住不放（超过 0.4 秒）就是说话，松开就问（和以前按住 ⌃⌥G 一样）。⌃⌥G 还留着备用。
// 算一次双击：一下要短（按着超过 0.3 秒就是在用组合键或者按着不放），第一下松开到第二下按下不超过 0.35 秒，
// 中间没按别的键、没点鼠标，按的时候没按着 ⇧⌥⌘。第二下按着时按了别的键（⌃C 这种）：不算，松开时不开关向导。
// 只看 Control 按下、松开和「有没有按别的键、点鼠标」，不记按了什么键；向导自己送的按键不算。
// 要辅助功能权限（向导本来就要）才看得到别的 App 里的按键；还没给的时候 ⌃⌥G 照样能用。
// 0.9.13：选中了文字时双击归输入法（翻译成常用语言），见下面「输入法接手」。

/// 只管算：喂进按键（带时间），说是不是双击的第二下按下、松开
final class DoubleControl {
    /// 一下要短
    static let tap: TimeInterval = 0.3
    /// 第一下松开到第二下按下
    static let gap: TimeInterval = 0.35
    /// 第二下按住多久算「按住说话」
    static let hold: TimeInterval = 0.4

    enum Out: Equatable {
        case none
        /// 双击的第二下按下去了（和按下 ⌃⌥G 一样）
        case down
        /// 第二下松开了（和松开 ⌃⌥G 一样）
        case up
        /// 第二下按着时按了别的键、点了鼠标：这次不算
        case cancel
    }

    private var firstDownAt: TimeInterval = 0
    /// 能接第二下的第一下松开的时刻；0 = 没有
    private var firstUpAt: TimeInterval = 0
    private var isDown = false
    private var clean = false
    private var second = false
    /// 刚喂进的这一下是新的一轮（第一下按下；不是第二下、不是按着不放）：清掉上一轮剩下的「输入法接手了」
    private(set) var started = false

    /// Control 按下、松开。others：还按着 ⇧⌥⌘；mouseHeld：松开时鼠标还按着（在拖东西）
    func control(down: Bool, others: Bool, at t: TimeInterval, mouseHeld: Bool = false) -> Out {
        started = false
        if down {
            if isDown { return .none }   // 两边的 Control 都按着、按着不放
            isDown = true
            if !others && firstUpAt > 0 && clean && t - firstUpAt <= Self.gap {
                firstUpAt = 0
                second = true
                return .down
            }
            firstDownAt = t
            firstUpAt = 0
            clean = !others
            started = true
            return .none
        }
        guard isDown else { return .none }
        isDown = false
        if second {
            // 第三下不接着算：要重新双击
            second = false
            clean = false
            return .up
        }
        firstUpAt = clean && !mouseHeld && t - firstDownAt <= Self.tap ? t : 0
        return .none
    }

    /// 按了别的键（不是 Control）、按下 ⇧⌥⌘ 或 fn、点了鼠标
    func other() -> Out {
        started = false
        clean = false
        firstUpAt = 0
        return second ? .cancel : .none
    }

    /// 系统的按键事件喂进来（全局、本地的 monitor 都走这里）
    private var lastFlags: NSEvent.ModifierFlags = []
    func feed(_ e: NSEvent) -> Out {
        started = false
        switch e.type {
        case .flagsChanged:
            let f = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
            defer { lastFlags = f }
            if e.keyCode == UInt16(kVK_Control) || e.keyCode == UInt16(kVK_RightControl) {
                return control(down: f.contains(.control), others: !f.intersection([.shift, .option, .command]).isEmpty,
                               at: e.timestamp, mouseHeld: NSEvent.pressedMouseButtons != 0)
            }
            // 别的修饰键按下去了（⇧⌥⌘ fn）；松开不算
            let added = f.subtracting(lastFlags).intersection([.shift, .option, .command, .function])
            return added.isEmpty ? .none : other()
        case .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown:
            return other()
        default:
            return .none
        }
    }

    // MARK: 一直开着的监听（开机加载起，和 ⌃⌥G 一起装）

    static let shared = DoubleControl()
    /// 第二下按下、松开、作废：交给向导（和 ⌃⌥G 的按下、松开一样）
    static var onOut: ((Out) -> Void)?
    private static var monitors: [Any] = []
    private static var installedTrusted = false
    private static var trustTimer: Timer?

    /// 装上；装的时候还没有辅助功能权限：每 3 秒看一次，给了就重装（不然别的 App 里的按键一直收不到）
    static func install() {
        let trusted = AXIsProcessTrusted()
        if !monitors.isEmpty && (installedTrusted || !trusted) { return }
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        installedTrusted = trusted
        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        // 在别的 App 里按的（只是看，不吞掉，那个 App 照样收到）
        if let m = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { handle($0) }) { monitors.append(m) }
        // 向导自己的提问框在前面时按的
        if let m = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { handle($0); return $0 }) { monitors.append(m) }
        trustTimer?.invalidate()
        trustTimer = nil
        if !trusted {
            let t = Timer(timeInterval: 3, repeats: true) { _ in if AXIsProcessTrusted() { install() } }
            t.tolerance = 1
            RunLoop.main.add(t, forMode: .common)
            trustTimer = t
        }
        guideLog.notice("double Control: watching\(trusted ? "" : " (no Accessibility yet: ⌃⌥G works)", privacy: .public)")
    }

    /// 测试用：真按 Control 的测试送的按键带着向导的记号（你装的向导、输入法都不理），测试里的向导要收
    static var acceptOursForTest = false

    /// 全局、本地的 monitor 收到的按键（自测也从这里喂）
    static func handle(_ e: NSEvent) {
        guard acceptOursForTest || !AutoClick.isOurs(e) else { return }
        let out = shared.feed(e)
        // 新的一轮（第一下按下）：上一轮剩下的「输入法接手了」不算
        if shared.started { claimed = false }
        if out != .none { onOut?(out) }
    }

    // MARK: 输入法接手（0.9.13；和 Windows 0.6.9 一样）
    //
    // 选中了文字时双击 Control = 输入法把选中的字翻译成常用语言；什么都没选 = 照旧叫向导。
    // 输入法自己也认双击：选区不是空的、当前输入法是自由输入法，它就发系统通知 claimName（「我接手了」，
    // 相当于 Windows 的事件 Local\Typefly.DoubleCtrl.Claimed）。向导认出双击（第二下按下）以后先等 claimWait 秒
    // （不在按键处理里等，见 ScreenGuide.doubleControl）：收到了就不管这一次，没收到就照旧。
    // 每一轮的第一下按下时清掉上一轮剩下的。旧版输入法、输入法没开、没选中：收不到，向导照旧（晚 0.15 秒）

    /// 输入法说「我接手了」的系统通知（测试用别的名字，碰不到你装的向导）
    static var claimName = Notification.Name("com.typefly.doubleControl.claimed")
    /// 认出双击以后等输入法多久
    static let claimWait: TimeInterval = 0.15
    /// 这一轮输入法说了「接手了」
    private(set) static var claimed = false
    private static var claimObserver: ClaimObserver?

    /// 开始听输入法的「接手了」（换了名字再叫一次：换成新名字）。
    /// 向导不在前面时 AppKit 会把系统通知攒着、等向导到前面再送：这个要马上送
    static func listenForClaims() {
        if let o = claimObserver { DistributedNotificationCenter.default().removeObserver(o) }
        let o = ClaimObserver()
        DistributedNotificationCenter.default().addObserver(o, selector: #selector(ClaimObserver.got(_:)), name: claimName,
                                                            object: nil, suspensionBehavior: .deliverImmediately)
        claimObserver = o
    }

    private final class ClaimObserver: NSObject {
        @objc func got(_ n: Notification) {
            let mark = { DoubleControl.claimed = true }
            if Thread.isMainThread { mark() } else { DispatchQueue.main.async(execute: mark) }
            guideLog.notice("double Control: the input method says it took this one")
        }
    }
}
