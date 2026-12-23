import AppKit

// A literal user instruction in window points, measured from the top left.
// No model output, web text or recorded recipe can invoke this parser.
struct CADGesture {
    static let staleFrame = "起点或落点画面已变化，未拖动。"
    let shape: String
    let a: CGPoint
    let b: CGPoint
    static func parse(_ input:String) -> Self? {
        let p=input.split(separator:" ").map(String.init)
        guard p.count==7, p[0].lowercased()=="tinkercad", p[1]=="拖放",
              ["球","方块","圆柱","圆锥","屋顶","金字塔","圆环","手柄"].contains(p[2]) else {return nil}
        let v=p.dropFirst(3).compactMap(Int.init)
        guard v.count==4, v.allSatisfy({(0...8192).contains($0)}) else {return nil}
        return Self(shape:p[2],a:CGPoint(x:v[0],y:v[1]),b:CGPoint(x:v[2],y:v[3]))
    }
    static func validURL(_ url:String) -> Bool {
        guard let u=URLComponents(string:url),u.scheme=="https",u.host=="www.tinkercad.com" || u.host=="tinkercad.com",
              u.user==nil,u.password==nil,u.port==nil else { return false }
        return u.path.range(of:"^/things/[A-Za-z0-9_-]+/edit/?$",options:.regularExpression) != nil
    }
    func permitted(_ size:CGSize) -> Bool {
        let work=CGRect(x:110,y:285,width:size.width-430,height:size.height-345)
        let palette=CGRect(x:size.width-300,y:340,width:282,height:size.height-370)
        guard size.width>=1100,size.height>=680,work.contains(b),hypot(a.x-b.x,a.y-b.y)>=8 else {return false}
        return shape=="手柄" ? work.contains(a) : palette.contains(a)
    }
    func matches(_ r:Int,_ g:Int,_ b:Int) -> Bool {
        switch shape {
        case "球","圆环":return b>100 && b-r>55 && g-r>30 && b>g
        case "方块":return r>105 && r-g>65 && r-b>65
        case "圆柱":return r>115 && r-g>40 && g-b>35
        case "圆锥":return b>68 && b-g>26 && r-g>18
        case "金字塔":return r>140 && g>110 && g-b>70
        case "屋顶":return g>75 && g-r>25 && g-b>20
        default:return max(r,g,b)<100 || min(r,g,b)>248
        }
    }
    func count(_ shot:GuideShot,at p:CGPoint,radius:Int)->Int {
        let n=radius*2+1
        let scale=CGFloat(shot.image.width)/shot.screenFrame.width
        let box=CGRect(x:(p.x-CGFloat(radius))*scale,y:(p.y-CGFloat(radius))*scale,width:CGFloat(n)*scale,height:CGFloat(n)*scale)
        guard let image=shot.image.cropping(to:box),let ctx=CGContext(data:nil,width:n,height:n,bitsPerComponent:8,bytesPerRow:n*4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue),let data=ctx.data else{return 0}
        ctx.draw(image,in:CGRect(x:0,y:0,width:n,height:n))
        let bytes=data.assumingMemoryBound(to:UInt8.self)
        var total=0
        for i in stride(from:0,to:n*n*4,by:4) {
            if matches(Int(bytes[i]),Int(bytes[i+1]),Int(bytes[i+2])) {total+=1}
        }
        return total
    }
    static func editor(_ w:TaskWindow) -> String? {
        if let u=AX.fullWebURL(of:w) {return u}
        guard let f=WindowList.frame(w.id),var e=AX.resolve(CGPoint(x:f.midX,y:f.midY),in:nil,front:true) else{return nil}
        for _ in 0..<18 {
            guard AX.pid(e)==w.pid else{return nil}
            if AX.role(e)=="AXWebArea",let raw=AX.attr(e,kAXURLAttribute) {
                return (raw as? NSURL)?.absoluteString ?? (raw as? String)
            }
            guard let parent=AX.element(e,kAXParentAttribute) else {break}
            e=parent
        }
        return nil
    }
    @MainActor static func pageShot(_ w:TaskWindow,_ url:String,_ frame:CGRect) async -> GuideShot? {
        guard AutoClick.allowed,CGPreflightScreenCaptureAccess(), WindowList.pid(of:w.id)==w.pid,
              WindowList.frame(w.id)==frame,WindowList.isOnScreen(w.id),!AX.isMinimized(w),
              WindowList.sameAppAbove(w.id).isEmpty,
              let image=try? await CADWorkspace.shared.snapshot(pid:w.pid,url:url,frame:frame),
              WindowList.frame(w.id)==frame,WindowList.pid(of:w.id)==w.pid,!Task.isCancelled else {return nil}
        return GuideShot(image:image,screenFrame:frame,aiImage:Data(),aiSize:.zero,scale:1)
    }
    @MainActor private func isolatedDrag(_ w:TaskWindow,_ frame:CGRect,_ url:String,_ observed:CADObservation,current:()->Bool) async -> String? {
        let ws=CADWorkspace.shared
        func valid() -> Bool {
            current() && !Task.isCancelled && ws.owns(w.pid) && WindowList.pid(of:w.id)==w.pid &&
            WindowList.frame(w.id)==frame && WindowList.isOnScreen(w.id) && WindowList.sameAppAbove(w.id).isEmpty
        }
        func global(_ p:CGPoint)->CGPoint {CGPoint(x:frame.minX+p.x,y:frame.maxY-p.y)}
        guard valid(),permitted(frame.size),let before=await Self.pageShot(w,url,frame),
              let fresh=CADObservation(before,frame:frame,a:a,b:b),observed.current(fresh),valid() else {
            return "独立窗口或画布已变化，未拖动。"
        }
        guard shape=="手柄" ? fresh.source.handle : count(before,at:a,radius:6)>15 else {
            return "无法核实形状或尺寸手柄，未拖动。"
        }
        for p in [a,b] {
            guard let target=AX.resolve(global(p),in:w,front:false),AX.pid(target)==w.pid,
                  AX.windowOf(target)==w.id,!AX.risky(target),AX.subrole(target) != kAXSecureTextFieldSubrole else {
                return "无法在独立窗口核对拖放位置，未拖动。"
            }
        }
        let points=PointerSequence.plan(.drag,from:global(a),to:global(b),bounds:frame).map(\.point)
        let pointer=CADPointer(mode:.independent,pid:w.pid,window:w.id,marker:AutoClick.marker,screenHeight:WindowList.mainHeight)
        guard valid(), await ws.drag(pid:w.pid,url:url,frame:frame,points:points,pointer:pointer,live:{_ in valid()}) else {
            return "已中断独立拖动，请核对设计。没有改用系统鼠标。"
        }
        try? await Task.sleep(nanoseconds:420_000_000)
        guard valid(),let after=await Self.pageShot(w,url,frame),valid() else {return "已发送拖动，无法复核设计页。"}
        return outcome(before,after,.independent)
    }
    @MainActor func drag(_ w:TaskWindow, frame:CGRect, url:String, delivery:CADDelivery, observed:CADObservation? = nil, isolated:Bool=false, onInput:()->Void = {}, current:()->Bool) async -> String? {
        if isolated {
            guard delivery == .independent, let observed else {return nil}
            return await isolatedDrag(w,frame,url,observed,current:current)
        }
        func global(_ p:CGPoint)->CGPoint { CGPoint(x:frame.minX+p.x,y:frame.maxY-p.y) }
        let samples=PointerSequence.plan(.drag,from:global(a),to:global(b),bounds:frame)
        func covered()->Bool {
            for id in WindowList.sameAppAbove(w.id) {
                guard let bounds=WindowList.frame(id) else {continue}
                if samples.contains(where:{bounds.contains($0.point)}) {return true}
            }
            return false
        }
        func stable()->Bool {
            current() && DesktopAction.front(w) && WindowList.frame(w.id)==frame && !covered()
        }
        for _ in 0..<16 {
            guard current(),!Task.isCancelled,WindowList.front()==w else {return "目标窗口已切换。"}
            if stable() {break}
            try? await Task.sleep(nanoseconds:75_000_000)
        }
        guard DesktopAction.front(w) else {return "Chrome 没有获得系统前台焦点。"}
        guard WindowList.frame(w.id)==frame,permitted(frame.size) else{return "窗口大小或位置已改变。"}
        guard !covered() else {return "Chrome 弹层遮住了拖动路径。"}
        guard current() else{return nil}
        guard let before=try? await ScreenShot.capture(window:w.id,forAI:false) else {return "未能获取设计窗口画面。"}
        guard before.screenFrame==frame else{return "窗口未完整显示在同一块屏幕上。"}
        if let observed {
            guard let fresh = CADObservation(before,frame:frame,a:a,b:b), observed.current(fresh) else {
                return Self.staleFrame
            }
            if shape == "手柄" && !fresh.source.handle {return "没有识别到选中的方形手柄，未拖动。"}
        }
        if shape == "手柄" {
            guard CADPatch(before,center:a,radius:10)?.handle == true else {return "未确认方形手柄，未拖动。"}
        } else if count(before,at:a,radius:6)<=15 { return "起点颜色与预期不符。请检查形状栏。" }
        guard stable(),Self.editor(w)==url else{return "设计页已改变，已停止。"}
        func visible(_ point:CGPoint) -> Bool {
            guard let target=AX.resolve(point,in:nil,front:true),AX.pid(target)==w.pid,
                  AX.windowOf(target)==w.id, !AX.risky(target),AX.subrole(target) != kAXSecureTextFieldSubrole else {return false}
            return true
        }
        let pointer=CADPointer(mode:delivery,pid:w.pid,window:w.id,marker:AutoClick.marker,screenHeight:WindowList.mainHeight)
        defer { pointer.hide() }
        guard visible(global(a)),visible(global(b)),stable(),NSEvent.pressedMouseButtons==0,
              let hover=pointer.make(.mouseMoved,at:global(a)) else {
            return "起点或落点被遮住，或鼠标还在按下。"
        }
        var interrupted=false
        guard let monitor=NSEvent.addGlobalMonitorForEvents(matching:[.leftMouseDown,.rightMouseDown,.otherMouseDown,.keyDown,.scrollWheel,.mouseMoved,.leftMouseDragged],handler:{ e in
            if !CADInput.ours(e) {interrupted=true}
        }) else {return "无法监测中断，已停止。"}
        defer {NSEvent.removeMonitor(monitor); if interrupted {onInput()} }
        guard pointer.stationary, stable(), Self.editor(w)==url else {return "设计页或鼠标位置变化，未执行。"}
        let sent:Bool
        if delivery == .independent {
            let title=WindowList.title(w.id)
            sent=await CADWorkspace.shared.drag(pid:w.pid,url:url,frame:frame,points:samples.map(\.point),pointer:pointer,live:{ p in
                current() && !interrupted && WindowList.front()==w && WindowList.frame(w.id)==frame &&
                WindowList.title(w.id)==title && WindowList.top(at:p)?.id==w.id &&
                NSWorkspace.shared.frontmostApplication?.processIdentifier==w.pid
            })
            pointer.hide()
            guard sent else {return "独立指针已停止。请检查设计页、遮挡和 Chrome 缩放（需 100%）。未切换到系统鼠标。"}
            try? await Task.sleep(nanoseconds:420_000_000)
        } else {
            pointer.send(hover)
            try? await Task.sleep(nanoseconds:100_000_000)
            guard !interrupted,pointer.stationary,stable(),Self.editor(w)==url,visible(global(a)),visible(global(b)) else {return "指针移动期间目标已变化，未按下鼠标。"}
            let title=WindowList.title(w.id)
            func event(_ s:PointerSequence.Sample)->CGEvent? {
                let type:CGEventType
                switch s.phase {case .down:type = .leftMouseDown;case .move:type = .leftMouseDragged;case .up:type = .leftMouseUp}
                return pointer.make(type,at:s.point)
            }
            sent=await PointerSequence.play(samples,make:event,live:{ s in
                current() && !interrupted && pointer.stationary && WindowList.front()==w && WindowList.frame(w.id)==frame &&
                WindowList.title(w.id)==title && WindowList.top(at:s.point)?.id==w.id && NSWorkspace.shared.frontmostApplication?.processIdentifier==w.pid
            },send:{ e in
                pointer.send(e)
            },wait:{ phase in
                let ms:UInt64
                switch phase {case .down: ms=110;case .move:ms=15;case .up:ms=0}
                try? await Task.sleep(nanoseconds:ms*1_000_000)
            })
        }
        pointer.hide()
        guard sent && !interrupted && pointer.stationary else{return "拖动受到其他输入或遮挡影响，已释放鼠标。"}
        // Once the button is up, ordinary cursor motion cannot cancel an already sent drag.
        if delivery == .system {try? await Task.sleep(nanoseconds:420_000_000)}
        guard stable(),Self.editor(w)==url,let after=try? await ScreenShot.capture(window:w.id,forAI:false),
              after.screenFrame==frame,stable(),Self.editor(w)==url else{return nil}
        return outcome(before,after,delivery)
    }
    private func outcome(_ before:GuideShot,_ after:GuideShot,_ delivery:CADDelivery)->String {
        if shape == "手柄", let old = CADPatch(before,center:a,radius:80),
           let new = CADPatch(after,center:a,radius:80) {
            let change = old.silhouetteDelta(new)
            if max(change.added,change.removed) >= 120, abs(change.added-change.removed) >= 90,
               CADPatch(after,center:a,radius:10)?.handle == false {
                return "轮廓变化，局部彩色面积增加 \(change.added)、减少 \(change.removed) 个采样点。仍需复核大小和方向。"
            }
        }
        let delta=count(after,at:b,radius:46)-count(before,at:b,radius:46)
        if shape != "手柄" && delta>120 {return "落点附近新增了与「"+shape+"」颜色相符的区域。请核对形状和位置。"}
        return delivery == .independent ? "独立指针已发送事件，但没有确认形状或尺寸变化。请检查画布。未切换到系统鼠标，也未重复执行。" : "系统鼠标已发送拖动，未确认形状或尺寸变化。请核对画布，未自动重试。"
    }
}
