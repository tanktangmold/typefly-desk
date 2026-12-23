import AppKit
import Darwin

/// A private pair of inherited descriptors to a dedicated Chrome child. No
/// listening port, no connection to existing browsers, no script evaluation.
@MainActor final class CADWorkspace {
    static let shared = CADWorkspace()
    enum Failure: Error { case closed, changed, unsupported }
    private var input: Int32 = -1
    private var output: Int32 = -1
    private var buffer = Data()
    private var serial = 0
    private var child: pid_t = -1
    private var busy = false
    private var pinned: (url:String,target:String,loader:String)?
    func resetDesign() { pinned = nil }
    private var profile: URL {
        FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
            .appendingPathComponent("com.tank.Typefly.Guide/ModelingProfile",isDirectory:true)
    }
    func owns(_ pid:pid_t) -> Bool {
        guard child > 0, pid == child, input >= 0, output >= 0 else {return false}
        let status=waitpid(child,nil,WNOHANG)
        if status == child || (status == -1 && errno==ECHILD) {disconnect();return false}
        guard status==0 else {return false}
        return true
    }
    private func disconnect() {
        if input >= 0 { close(input) }
        if output >= 0 { close(output) }
        input = -1; output = -1; child = -1; buffer.removeAll()
    }
    var running:Bool {owns(child)}
    enum LaunchError: LocalizedError {
        case exited, invisible, occupied
        var errorDescription:String? {
            switch self {
            case .exited:return "独立 Chrome 在窗口出现前退出了。如果旧的独立浏览窗口仍开着，请先保存工作并关闭它，再试一次。无需退出日常 Chrome。"
            case .invisible:return "独立 Chrome 已启动，但未检测到可见窗口。请检查其他桌面或最小化的窗口，再点一次「独立浏览窗口」。"
            case .occupied:return "独立窗口正在执行操作。请先暂停任务再打开。"
            }
        }
    }
    func open() async throws {
        let existing=running
        if !existing {try start(profile:profile)}
        let pid=child
        var activated=false
        var visibleCount=0
        for tick in 0..<80 {
            try await Task.sleep(nanoseconds:125_000_000)
            guard owns(pid) else {throw LaunchError.exited}
            let visible=WindowList.top(of:pid) != nil
            if let app=NSRunningApplication(processIdentifier:pid),app.isFinishedLaunching {
                if !activated || (visible && visibleCount==0) {
                    if app.isHidden {app.unhide()}
                    activated=app.activate(options:[])
                }
                if visible {
                    visibleCount+=1
                    if visibleCount>=3 && app.isActive {return}
                } else {visibleCount=0}
            }
            // Closing Chrome's last window on macOS may leave a live process.
            if existing && tick==9 && !visible {
                guard !busy else {throw LaunchError.occupied}
                busy=true
                defer {busy=false}
                let targets=try await call("Target.getTargets")["targetInfos"] as? [Obj]
                if let targets,!targets.contains(where:{$0["type"] as? String=="page"}) {
                    _ = try await call("Target.createTarget",["url":"about:blank","newWindow":true])
                    activated=false
                }
            }
        }
        throw LaunchError.invisible
    }
    private func start(profile:URL) throws {
        guard !busy, child == -1 else { throw Failure.changed }
        try FileManager.default.createDirectory(at:profile,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        guard try profile.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink == false else {throw Failure.unsupported}
        let exe="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
        guard FileManager.default.isExecutableFile(atPath:exe) else {throw Failure.unsupported}
        var all=[Int32]()
        defer {for fd in all where fd != input && fd != output {close(fd)}}
        for _ in 0..<2 {
            var pair=[Int32](repeating:-1,count:2)
            guard socketpair(AF_UNIX,SOCK_STREAM,0,&pair)==0 else {throw Failure.closed}
            defer {for fd in pair { close(fd) }}
            for fd in pair {
                let copy=fcntl(fd,F_DUPFD_CLOEXEC,10)
                guard copy >= 0 else {throw Failure.closed}
                all.append(copy)
            }
        }
        var noPipe:Int32=1
        guard setsockopt(all[0],SOL_SOCKET,SO_NOSIGPIPE,&noPipe,socklen_t(MemoryLayout<Int32>.size)) == 0 else {throw Failure.closed}
        var acts:posix_spawn_file_actions_t?
        var attr:posix_spawnattr_t?
        guard posix_spawn_file_actions_init(&acts)==0 else {throw Failure.closed}
        defer {posix_spawn_file_actions_destroy(&acts)}
        guard posix_spawnattr_init(&attr)==0 else {throw Failure.closed}
        defer {posix_spawnattr_destroy(&attr)}
        guard posix_spawnattr_setflags(&attr,Int16(POSIX_SPAWN_CLOEXEC_DEFAULT))==0,
              posix_spawn_file_actions_adddup2(&acts,all[1],3)==0,
              posix_spawn_file_actions_adddup2(&acts,all[3],4)==0 else {throw Failure.closed}
        for fd:Int32 in [0,1,2] {
            guard posix_spawn_file_actions_addopen(&acts,fd,"/dev/null",O_RDWR,0)==0 else {throw Failure.closed}
        }
        let args=[exe,"--user-data-dir="+profile.path,"--no-first-run","--no-default-browser-check",
                  "--disable-backgrounding-occluded-windows","--disable-renderer-backgrounding","--disable-sync","--disable-extensions","--disable-background-networking","--remote-debugging-pipe",
                  "--window-size=1520,920","--new-window","about:blank"]
        var argv=args.map{strdup($0)}+[nil]
        defer {for ptr in argv {free(ptr)}}
        var pid:pid_t=0
        guard posix_spawn(&pid,exe,&acts,&attr,&argv,environ)==0 else {throw Failure.closed}
        child=pid;output=all[0];input=all[2]
    }
    private typealias Obj=[String:Any]
    private func call(_ method:String,_ params:Obj=[:],_ session:String?=nil, wait:Bool=true) async throws -> Obj {
        guard owns(child) else {throw Failure.closed}
        serial += 1
        let id=serial
        var request:Obj=["id":id,"method":method,"params":params]
        if let session {request["sessionId"]=session}
        var data=try JSONSerialization.data(withJSONObject:request)
        data.append(0)
        guard data.withUnsafeBytes({ Darwin.send(output,$0.baseAddress,data.count,MSG_DONTWAIT) })==data.count else {throw Failure.closed}
        if !wait { return [:] }
        let deadline=ProcessInfo.processInfo.systemUptime+(method=="Page.captureScreenshot" ? 4.0:1.5)
        var bytes=[UInt8](repeating:0,count:16384)
        while ProcessInfo.processInfo.systemUptime < deadline {
            if let i=buffer.firstIndex(of:0) {
                let packet=Data(buffer[..<i])
                buffer.removeSubrange(buffer.startIndex...i)
                guard let obj=try JSONSerialization.jsonObject(with:packet) as? Obj, obj["id"] as? Int == id else {continue}
                guard let result=obj["result"] as? Obj else {throw Failure.unsupported}
                return result
            }
            guard buffer.count<16_000_000 else {throw Failure.closed}
            let n=recv(input,&bytes,bytes.count,MSG_DONTWAIT)
            if n>0 {buffer.append(contentsOf:bytes.prefix(n));continue}
            guard n<0,errno==EAGAIN || errno==EINTR else {throw Failure.closed}
            try await Task.sleep(nanoseconds:2_000_000)
        }
        throw Failure.closed
    }
    private func connect(_ url:String,_ frame:CGRect) async throws -> String {
            guard let targets=try await call("Target.getTargets")["targetInfos"] as? [Obj] else {throw Failure.closed}
            let match=targets.filter{$0["type"] as? String=="page" && $0["url"] as? String==url}
            guard match.count==1,let target=match[0]["targetId"] as? String,
                  let info=try await call("Browser.getWindowForTarget",["targetId":target])["bounds"] as? Obj,
                  info["windowState"] as? String != "minimized", let width=info["width"] as? Double,let height=info["height"] as? Double,
                  let left=info["left"] as? Double,let top=info["top"] as? Double,
                  abs(width-frame.width)<=2,abs(height-frame.height)<=2,abs(left-frame.minX)<=2,
                  abs(top-(NSScreen.screens[0].frame.height-frame.maxY))<=2,
                  let token=try await call("Target.attachToTarget",["targetId":target,"flatten":true])["sessionId"] as? String else {throw Failure.changed}
            return token
    }
    private func verify(_ token:String,_ url:String) async throws {
        let tree=try await call("Page.getFrameTree",[:],token)
        guard let main=(tree["frameTree"] as? Obj)?["frame"] as? Obj, main["url"] as? String==url,
              let loader=main["loaderId"] as? String, let target=main["id"] as? String else {throw Failure.changed}
        if let prior=pinned {
            guard prior.url==url, prior.target==target, prior.loader==loader else {throw Failure.changed}
        } else {pinned=(url,target,loader)}
    }
    private func layout(_ token:String,_ frame:CGRect) async throws -> (CGFloat,CGFloat,CGFloat) {
            let width=frame.width,height=frame.height
            let metrics=try await call("Page.getLayoutMetrics",[:],token)
            guard let viewport=metrics["cssVisualViewport"] as? Obj,
                  let vw=viewport["clientWidth"] as? Double, let vh=viewport["clientHeight"] as? Double,
                  (viewport["scale"] as? Double)==1, vw>0,vh>0 else {throw Failure.changed}
            let scale=width/vw
            guard abs(scale-1)<0.002, height-vh>=0,height-vh<=240 else {throw Failure.unsupported}
            return (vw,vh,scale)
    }
    func snapshot(pid:pid_t,url:String,frame:CGRect) async throws -> CGImage {
        guard owns(pid),CADGesture.validURL(url), !busy,frame.width>=1100,frame.height>=680,
              frame.width<=8192,frame.height<=8192 else {throw Failure.changed}
        return try await pageImage(url,frame)
    }
    private func pageImage(_ url:String,_ frame:CGRect) async throws -> CGImage {
        busy=true
        defer {busy=false}
        let token=try await connect(url,frame)
        do {
            try await verify(token,url)
            let (vw,vh,_)=try await layout(token,frame)
            let result=try await call("Page.captureScreenshot",["format":"png","fromSurface":true,"captureBeyondViewport":false],token)
            try await verify(token,url)
            let after=try await layout(token,frame)
            guard after.0==vw,after.1==vh,!Task.isCancelled,
                  let raw=result["data"] as? String,let data=Data(base64Encoded:raw),
                  let image=NSBitmapImageRep(data:data)?.cgImage,
                  abs(CGFloat(image.width)/vw-CGFloat(image.height)/vh)<0.005,
                  let context=CGContext(data:nil,width:Int(frame.width),height:Int(frame.height),bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)
            else {throw Failure.changed}
            context.setFillColor(gray:0,alpha:1)
            context.fill(CGRect(origin:.zero,size:frame.size))
            context.draw(image,in:CGRect(x:0,y:0,width:vw,height:vh))
            guard let rendered=context.makeImage() else {throw Failure.changed}
            _ = try await call("Target.detachFromTarget",["sessionId":token],wait:false)
            return rendered
        } catch {
            _ = try? await call("Target.detachFromTarget",["sessionId":token],wait:false)
            throw error
        }
    }
    /// Only an exact, unique page in our child may receive a confirmed gesture.
    func drag(pid:pid_t,url:String,frame:CGRect,points:[CGPoint],pointer:CADPointer,
              live:(CGPoint)->Bool) async -> Bool {
        guard CADGesture.validURL(url), owns(pid), !busy, points.count>=3,points.count<=52,
              points.allSatisfy({frame.contains($0)}) else {return false}
        return await run(url:url,frame:frame,points:points,pointer:pointer,live:live)
    }
    private func run(url:String,frame:CGRect,points:[CGPoint],pointer:CADPointer,live:(CGPoint)->Bool) async -> Bool {
        busy=true
        defer {busy=false;pointer.hide()}
        var session:String?
        var held:CGPoint?
        func send(_ kind:String,_ xy:CGPoint,_ token:String,wait:Bool=true) async throws {
            let pressed=kind=="mousePressed" || (kind=="mouseMoved" && held != nil)
            let args:Obj=["type":kind,"x":xy.x,"y":xy.y,"button":kind=="mouseMoved" && held==nil ? "none":"left",
                          "buttons":pressed ? 1:0,"clickCount":kind=="mouseMoved" ? 0:1]
            _ = try await call("Input.dispatchMouseEvent",args,token,wait:wait)
        }
        do {
            let token=try await connect(url,frame)
            session=token
            try await verify(token,url)
            let (vw,vh,scale)=try await layout(token,frame)
            func local(_ p:CGPoint)->CGPoint {CGPoint(x:(p.x-frame.minX)/scale,y:vh-(p.y-frame.minY)/scale)}
            guard points.allSatisfy({CGRect(x:0,y:0,width:vw,height:vh).contains(local($0))}) else {throw Failure.changed}
            let start=points[0]
            guard live(start),!Task.isCancelled else {throw Failure.changed}
            if NSWorkspace.shared.frontmostApplication?.processIdentifier==child {pointer.show(start)}
            try await send("mouseMoved",local(start),token)
            try await Task.sleep(nanoseconds:100_000_000)
            for (index,point) in points.enumerated() {
                try await verify(token,url)
                guard !Task.isCancelled,live(point) else {throw Failure.changed}
                let xy=local(point)
                if NSWorkspace.shared.frontmostApplication?.processIdentifier==child {pointer.show(point)} else {pointer.hide()}
                if index==points.count-1 {
                    try await send("mouseReleased",xy,token,wait:false)
                    held=nil
                } else {
                    held=xy
                    try await send(index==0 ? "mousePressed":"mouseMoved",xy,token)
                    try await Task.sleep(nanoseconds:index==0 ? 110_000_000:15_000_000)
                }
            }
            _ = try await call("Target.detachFromTarget",["sessionId":token],wait:false)
            return true
        } catch {
            if let token=session {
                if let xy=held {try? await send("mouseReleased",xy,token,wait:false)}
                _ = try? await call("Target.detachFromTarget",["sessionId":token],wait:false)
            }
            return false
        }
    }
}

// Limited to one page belonging to the Chrome process launched by this app.
// Coordinates are window-relative logical points, with origin at top left.
enum BrowserMove {
    case click, twice, secondary, wheel(Int,Int), drag(CGPoint), insert(String)
}
struct BrowserView {
    let pid:pid_t, frame:CGRect, url:String, target:String, loader:String, image:CGImage
    func sameSite(_ next:String)->Bool {
        guard let a=URLComponents(string:url),let b=URLComponents(string:next) else {return false}
        return a.scheme==b.scheme && a.host==b.host && a.port==b.port
    }
}
extension CADWorkspace {
    private func onlyPage() async throws -> (String,String) {
        let pages=(try await call("Target.getTargets")["targetInfos"] as? [Obj] ?? []).filter{$0["type"] as? String=="page"}
        guard pages.count==1,let page=pages.first,let url=page["url"] as? String,
              let u=URLComponents(string:url),["https","http"].contains(u.scheme),u.host != nil,
              u.password==nil,u.user==nil,!CADGesture.validURL(url),
              let id=page["targetId"] as? String else {throw Failure.changed}
        return (id,url)
    }
    private func document(_ session:String,_ target:String,_ url:String) async throws -> String {
        let info=try await call("Page.getFrameTree",[:],session)
        guard let root=(info["frameTree"] as? Obj)?["frame"] as? Obj,
              root["id"] as? String==target, (root["url"] as? String ?? "")+(root["urlFragment"] as? String ?? "")==url,
              let loader=root["loaderId"] as? String else {throw Failure.changed}
        return loader
    }
    private func webLayout(_ session:String,_ frame:CGRect) async throws -> (CGFloat,CGFloat,CGFloat) {
        let metrics=try await call("Page.getLayoutMetrics",[:],session)
        guard let v=metrics["cssVisualViewport"] as? Obj, let width=v["clientWidth"] as? Double,
              let h=v["clientHeight"] as? Double, (v["scale"] as? Double)==1,(v["zoom"] as? Double ?? 1)==1,
              (0...20).contains(frame.width-width), (0...240).contains(frame.height-h),h>0 else {throw Failure.unsupported}
        return (frame.width,h,width)
    }
    func webView(_ pid:pid_t,_ frame:CGRect,prior:BrowserView?) async throws -> BrowserView {
        guard owns(pid),!busy,frame.width>=300,frame.height>=240,frame.width<=8192,frame.height<=8192 else {throw Failure.changed}
        busy=true
        defer {busy=false}
        let (target,url)=try await onlyPage()
        if let prior {guard prior.pid==pid,prior.target==target,prior.sameSite(url) else {throw Failure.changed}}
        let session=try await connect(url,frame)
        defer {detachWeb(session)}
        let loader=try await document(session,target,url)
        let (w,h,_)=try await webLayout(session,frame)
        let reply=try await call("Page.captureScreenshot",["format":"png","fromSurface":true,"captureBeyondViewport":false],session)
        let size=try await webLayout(session,frame)
        guard try await document(session,target,url)==loader, !Task.isCancelled,size.0==w,size.1==h,
              let b64=reply["data"] as? String,let data=Data(base64Encoded:b64),let img=NSBitmapImageRep(data:data)?.cgImage,
              abs(CGFloat(img.width)/CGFloat(img.height)-w/h)<0.01,
              let ctx=CGContext(data:nil,width:Int(frame.width),height:Int(frame.height),bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue) else {throw Failure.changed}
        ctx.fill(CGRect(origin:.zero,size:frame.size))
        ctx.draw(img,in:CGRect(x:0,y:0,width:w,height:h))
        guard let image=ctx.makeImage() else {throw Failure.closed}
        return BrowserView(pid:pid,frame:frame,url:url,target:target,loader:loader,image:image)
    }
    private func detachWeb(_ session:String) {
        let pid=child
        Task { @MainActor in
            if self.owns(pid) {_ = try? await self.call("Target.detachFromTarget",["sessionId":session],wait:false)}
        }
    }
    private func inspectWeb(_ session:String,_ p:CGPoint,typing:Bool,focused:Bool=false) async throws -> Int {
        let hit=try await call("DOM.getNodeForLocation",["x":Int(p.x),"y":Int(p.y)],session)
        guard let id=hit["backendNodeId"] as? Int else {throw Failure.changed}
        let data=try await call("DOM.describeNode",["backendNodeId":id,"depth":0],session)
        guard let node=data["node"] as? Obj,let name=node["nodeName"] as? String else {throw Failure.changed}
        let attrs=node["attributes"] as? [String] ?? []
        var dict=[String:String]()
        for i in stride(from:0,to:attrs.count-1,by:2) {dict[attrs[i]]=attrs[i+1]}
        let type=(dict["type"] ?? "text").lowercased()
        guard !["IFRAME","OBJECT","EMBED"].contains(name),!["file","password","submit","reset"].contains(type),
              dict["download"]==nil,dict["disabled"]==nil else {throw Failure.changed}
        let tree=try await call("Accessibility.getPartialAXTree",["backendNodeId":id,"fetchRelatives":true],session)
        guard let nodes=tree["nodes"] as? [Obj],let first=nodes.first else {throw Failure.changed}
        for n in nodes.prefix(4) {
            let label=(n["name"] as? Obj)?["value"] as? String ?? ""
            guard !GuideStep.requiresManualReview(label),!GuideStep.isSecret(label),!GuideStep.isRisky(label),!GuideStep.soft(label) else {throw Failure.changed}
        }
        if typing {
            let props=first["properties"] as? [Obj] ?? []
            guard (name=="TEXTAREA" || (name=="INPUT" && ["text","search"].contains(type))),
                  dict["readonly"]==nil,dict["autocomplete"]==nil || dict["autocomplete"]=="off",
                  !GuideStep.isSecret(attrs.joined(separator:" ")),
                  ((first["value"] as? Obj)?["value"] as? String ?? "").isEmpty,
                  props.contains(where:{$0["name"] as? String=="editable"}),
                  !focused || props.contains(where:{$0["name"] as? String=="focused" && ($0["value"] as? Obj)?["value"] as? Bool==true})
            else {throw Failure.changed}
        }
        return id
    }
    // Swift adaptation of Puppeteer Locator stability and CdpMouse.click.
    // Copyright 2017, 2023 Google Inc. Apache-2.0. See ThirdParty/Puppeteer.txt.
    // Use two timed DOM samples without injecting code into the user's page.
    private func border(_ token:String,_ id:Int) async throws -> [Double] {
        let r=try await call("DOM.getBoxModel",["backendNodeId":id],token)
        guard let box=(r["model"] as? Obj)?["border"] as? [Double],box.count==8 else {throw Failure.changed}
        return box
    }
    func webAct(_ view:BrowserView,_ point:CGPoint,_ move:BrowserMove,live:()->Bool) async throws {
        guard owns(view.pid),!busy,live(),!Task.isCancelled else {throw Failure.changed}
        busy=true
        defer {busy=false}
        let frame=view.frame
        let session=try await connect(view.url,frame)
        defer {detachWeb(session)}
        let (_,h,w)=try await webLayout(session,frame)
        func check() async throws {
            let (id,url)=try await onlyPage()
            guard id==view.target,url==view.url,try await document(session,id,url)==view.loader,
                  owns(view.pid),live(),!Task.isCancelled else {throw Failure.changed}
        }
        func local(_ p:CGPoint)throws->CGPoint {
            let q=CGPoint(x:p.x,y:p.y-frame.height+h)
            guard CGRect(x:0,y:0,width:w,height:h).contains(q) else {throw Failure.changed}
            return q
        }
        let p=try local(point)
        try await check()
        var typing=false
        if case .insert(let text)=move {
            guard !text.isEmpty,text.count<=2000,text.rangeOfCharacter(from:.controlCharacters)==nil else {throw Failure.changed}
            typing=true
        }
        let id=try await inspectWeb(session,p,typing:typing)
        let before=try await border(session,id)
        try await check()
        _=try await call("Input.dispatchMouseEvent",["type":"mouseMoved","button":"none","buttons":0,"x":p.x,"y":p.y],session)
        try await Task.sleep(nanoseconds:35_000_000)
        guard try await border(session,id)==before,
              try await inspectWeb(session,p,typing:typing)==id else {throw Failure.changed}
        var button="left"
        if case .secondary=move {button="right"}
        func mouse(_ kind:String,_ q:CGPoint,_ count:Int=1) async throws {
            let args:Obj=["type":kind,"x":q.x,"y":q.y,"button":button,"buttons":kind=="mouseReleased" ? 0:(button=="left" ? 1:2),"clickCount":kind=="mouseMoved" ? 0:count]
            _=try await call("Input.dispatchMouseEvent",args,session)
        }
        if case .wheel(let x,let y)=move {
            try await check()
            _=try await call("Input.dispatchMouseEvent",["type":"mouseWheel","x":p.x,"y":p.y,"deltaX":x,"deltaY":y],session)
            return
        }
        var end:CGPoint?
        if case .drag(let dest)=move {let q=try local(dest); end=q; _=try await inspectWeb(session,q,typing:false)}
        var count=1
        if case .twice=move {count=2}
        for n in 1...count {
            if n>1 {guard try await inspectWeb(session,p,typing:typing)==id else {throw Failure.changed}}
            try await check()
            var last=p
            do {
                try await mouse("mousePressed",p,n)
                if let end {
                    for i in 1...16 {
                        try await Task.sleep(nanoseconds:12_000_000)
                        try await check()
                        let f=CGFloat(i)/16
                        last=CGPoint(x:p.x+(end.x-p.x)*f,y:p.y+(end.y-p.y)*f)
                        try await mouse("mouseMoved",last)
                    }
                }
                try await mouse("mouseReleased",last,n)
            } catch {
                _=try? await call("Input.dispatchMouseEvent",["type":"mouseReleased","button":button,"buttons":0,"x":last.x,"y":last.y,"clickCount":n],session,wait:false)
                throw error
            }
        }
        if case .insert(let text)=move {
            guard try await inspectWeb(session,p,typing:true,focused:true)==id else {throw Failure.changed}
            try await check()
            _=try await call("Input.insertText",["text":text],session)
        }
    }
}
