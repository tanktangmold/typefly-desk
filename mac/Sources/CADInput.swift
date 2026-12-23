import AppKit

// Only the three event types emitted during a system drag. If the user-data
// tag is stripped, require our PID AND a recent matching dispatch.
struct CADInput {
    struct Receipt {
        let type: CGEventType
        let point: CGPoint
        let time: TimeInterval
    }
    private var recent:[Receipt] = []
    mutating func note(_ type:CGEventType, _ point:CGPoint, _ now:TimeInterval) {
        recent.append(Receipt(type:type,point:point,time:now))
        if recent.count > 60 {recent.removeFirst()}
    }
    func recognizes(_ type:CGEventType, _ point:CGPoint, _ pid:Int64, _ now:TimeInterval) -> Bool {
        guard pid == Int64(getpid()), [.mouseMoved,.leftMouseDown,.leftMouseDragged].contains(type) else {return false}
        return recent.reversed().contains {
            $0.type == type && now >= $0.time && now-$0.time < 0.5 &&
            abs($0.point.x-point.x)<=1 && abs($0.point.y-point.y)<=1
        }
    }
    // Both NSEvent monitors and CADPointer.send run on the main thread.
    static var sent = Self()
    static func ours(_ event:NSEvent) -> Bool {
        if AutoClick.isOurs(event) {return true}
        guard Thread.isMainThread, let e=event.cgEvent else {return false}
        return sent.recognizes(e.type,e.location,e.getIntegerValueField(.eventSourceUnixProcessID),ProcessInfo.processInfo.systemUptime)
    }
    static func test() -> Bool {
        var log=Self()
        let p=CGPoint(x:100,y:90), pid=Int64(getpid())
        log.note(.leftMouseDown,p,10)
        return log.recognizes(.leftMouseDown,p,pid,10.1) &&
            !log.recognizes(.leftMouseDown,p,0,10.1) &&
            !log.recognizes(.leftMouseDown,p,pid+1,10.1) &&
            !log.recognizes(.leftMouseDown,.zero,pid,10.1) &&
            !log.recognizes(.leftMouseDown,p,pid,11) &&
            !log.recognizes(.keyDown,p,pid,10.1) &&
            !log.recognizes(.scrollWheel,p,pid,10.1)
    }
}

struct CADIdle {
    let window:TaskWindow
    let page:String
    let epoch:TimeInterval?
    let goal:String
    let started:TimeInterval
    var lastInput:TimeInterval
    enum Decision { case wait, observe, pause }
    func decide(now:TimeInterval, idle:TimeInterval, buttons:Int, busy:Bool, valid:Bool)->Decision {
        guard valid, now >= started, now-started < 60 else {return .pause}
        guard !busy, buttons==0, now-lastInput>=3, idle>=3 else {return .wait}
        return .observe
    }
}
