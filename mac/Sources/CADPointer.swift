import AppKit

/// Delivery is fixed by the confirmation button, never by model output.
enum CADDelivery {
    case independent, system
    var title: String { self == .independent ? "独立指针" : "系统鼠标" }
}

@MainActor final class CADPointer {
    private let mode: CADDelivery
    private let pid: pid_t
    private let window: CGWindowID
    private let marker: Int64
    private let screenHeight: CGFloat
    private let indicator: NSPanel?
    private let initial = NSEvent.mouseLocation
    var stationary: Bool {
        mode == .system || NSEvent.mouseLocation == initial
    }
    init(mode:CADDelivery, pid:pid_t, window:CGWindowID, marker:Int64, screenHeight:CGFloat) {
        self.mode=mode
        self.pid=pid
        self.window=window
        self.marker=marker
        self.screenHeight=screenHeight
        guard mode == .independent else {indicator=nil;return}
        let panel=NSPanel(contentRect:NSRect(x:0,y:0,width:28,height:32),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.isOpaque=false
        panel.backgroundColor = .clear
        panel.hasShadow=false
        panel.ignoresMouseEvents=true
        panel.isReleasedWhenClosed=false
        panel.level = .floating
        panel.animationBehavior = .none
        panel.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle]
        panel.contentView=Arrow(frame:panel.contentRect(forFrameRect:panel.frame))
        indicator=panel
    }
    private final class Arrow:NSView {
        override func draw(_ dirtyRect:NSRect) {
            let path=NSBezierPath()
            path.move(to:NSPoint(x:2,y:30))
            for point in [NSPoint(x:7,y:6),NSPoint(x:12,y:13),NSPoint(x:18,y:3),NSPoint(x:23,y:6),NSPoint(x:17,y:16),NSPoint(x:26,y:17)] {path.line(to:point)}
            path.close()
            NSColor(calibratedRed:0.08,green:0.38,blue:0.97,alpha:1).setFill()
            path.fill()
            path.lineJoinStyle = .round
            path.lineWidth=2
            NSColor.white.setStroke()
            path.stroke()
        }
    }
    func show(_ p:CGPoint) {
        guard let indicator else {return}
        indicator.setFrameOrigin(NSPoint(x:p.x-2,y:p.y-30))
        if !indicator.isVisible { indicator.orderFrontRegardless() }
    }
    func hide() {indicator?.orderOut(nil)}
    func make(_ type:CGEventType, at p:CGPoint) -> CGEvent? {
        guard pid>0,window != 0,p.x.isFinite,p.y.isFinite,
              let e=CGEvent(mouseEventSource:nil,mouseType:type,mouseCursorPosition:CGPoint(x:p.x,y:screenHeight-p.y),mouseButton:.left) else {return nil}
        e.flags=[]
        e.setIntegerValueField(.eventSourceUserData,value:marker)
        e.setIntegerValueField(.mouseEventClickState,value:type == .mouseMoved ? 0 : 1)
        e.setIntegerValueField(.mouseEventWindowUnderMousePointer,value:Int64(window))
        e.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent,value:Int64(window))
        return e
    }
    func send(_ e:CGEvent) {
        guard mode == .system else {return}
        e.timestamp=DispatchTime.now().uptimeNanoseconds
        CADInput.sent.note(e.type,e.location,ProcessInfo.processInfo.systemUptime)
        e.post(tap:.cghidEventTap)
    }
}
