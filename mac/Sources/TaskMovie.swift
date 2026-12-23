import AppKit
import ScreenCaptureKit
import AVFoundation

@MainActor final class TaskMovie:NSObject, SCRecordingOutputDelegate, SCStreamDelegate {
    static let shared=TaskMovie()
    enum Command { case start, stop, clarify }
    nonisolated static func command(_ s:String)->Command? {
        guard s.contains("录") || s.contains("路平"),
              !s.contains("?"), !s.contains("？") else {return nil}
        var t=s.replacingOccurrences(of:#"[，。！？!,.、\s]"#,with:"",options:.regularExpression)
        t=t.replacingOccurrences(of:#"^(?:嗯|呃|你好|小飞|请你|请|麻烦你|帮我|给我|我想要|我想|我要|现在|直接){1,8}"#,with:"",options:.regularExpression)
        func matches(_ pattern:String)->Bool {
            t.range(of:"^(?:"+pattern+")$",options:.regularExpression) != nil
        }
        let window="(?:当前|这个|我的|当前的)?(?:任务窗口|窗口|页面|屏幕|电脑屏幕)"
        let movie="(?:(?:电脑|屏幕|窗口|当前窗口|当前任务窗口)?录屏|屏幕录制|录制"+window+")"
        if matches("(?:(?:停止|结束|关闭)(?:"+movie+"|录制|路平)|保存录屏)(?:(?:并且|并|然后)?保存(?:到本机|到本地)?)?") {return .stop}
        let start="(?:开始|开启|打开|启动|开一下|开始进行)"
        let save="(?:(?:并且|并|然后)?保存到(?:本机|本地|电脑上))?"
        if matches("(?:"+start+")?(?:一下)?(?:"+movie+"|录个屏|录一下屏|录制一下"+window+")(?:功能|一下)?"+save)
            || matches(start+"(?:录制|路平)"+save)
            || matches("(?:把|将)"+window+"(?:录成视频|录制成视频|录下来|录制下来)"+save) {return .start}
        // Keep requests for a different capture scope out of the GUI planner.
        if matches("(?:"+start+")?(?:全屏录制|全屏录屏|录制整个屏幕|录制全屏|录制桌面|录制整个桌面|录制整个电脑屏幕|录制全屏幕)"+save) {return .clarify}
        return nil
    }
    private var token:UUID?
    private var stream:SCStream?
    private var output:SCRecordingOutput?
    private var monitor:Timer?
    private var file:URL?
    private var stopping=false
    private var testing=false
    private var started=false
    private var verified=false
    private var hasProgress=false
    private var lastSeconds=0
    private var lastBytes:Int=0
    private var lastUpdate:TimeInterval=0
    private var validation=false
    private(set) var status="启动中"
    private(set) var recording=false
    private func show(_ title:String, recording:Bool=false) {
        guard status != title || self.recording != recording else {return}
        status=title
        self.recording=recording
        notify()
    }
    private func sample() {
        guard active,!stopping,!validation,let o=output else {return}
        let elapsed=o.recordedDuration.seconds
        let bytes=o.recordedFileSize
        let now=ProcessInfo.processInfo.systemUptime
        if started, elapsed.isFinite, elapsed>=1, bytes>0, Int(elapsed)>lastSeconds, bytes>lastBytes {
            lastSeconds=Int(elapsed)
            lastBytes=bytes
            lastUpdate=now
            hasProgress=true
            show(String(format:"%02d:%02d",lastSeconds/60,lastSeconds%60),recording:true)
        } else if now-lastUpdate>5 {
            show(hasProgress ? "写入待核对" : "未确认启动")
            if !hasProgress && now-lastUpdate>15 {stop()}
        }
    }
    var active:Bool {token != nil}
    private func notify() {NotificationCenter.default.post(name:Self.changed,object:nil)}
    static let changed=Notification.Name("TypeflyTaskMovieChanged")
    private func message(_ title:String,_ text:String) {
        if testing {print(title,text);return}
        let alert=NSAlert()
        alert.messageText=title
        alert.informativeText=text
        alert.runModal()
    }
    func request(_ cmd:Command, target:TaskWindow?) {
        if cmd == .stop {if active {stop()} else {message("没有正在进行的录屏","说“开始录屏”或从菜单选择“录制当前任务窗口”。")};return}
        if cmd == .clarify {
            message("未开始全屏录制","小飞只录单个窗口。请切到目标窗口，说“开始录屏”。")
            return
        }
        guard !active else {message(recording ? "正在录屏" : "录屏状态",status+"。说“停止录屏”可结束并保存。");return}
        guard let w=target, w.pid != getpid(), WindowList.pid(of:w.id)==w.pid,
              WindowList.isOnScreen(w.id), CGPreflightScreenCaptureAccess() else {
            message("未开始录屏","请先打开要录的任务窗口，并检查小飞的屏幕录制权限。")
            return
        }
        let title=WindowList.title(w.id)
        let a=NSAlert()
        a.messageText="录制当前任务窗口？"
        a.informativeText=w.appName+" · "+String(title.prefix(100))+"\n\n只录这个窗口，包括切换标签页后的内容。无声音，不上传。视频保存到“影片/Typefly Desk”。从菜单栏点红色图标停止，或说“停止录屏”。"
        a.addButton(withTitle:"开始录制")
        a.addButton(withTitle:"取消")
        NSApp.activate(ignoringOtherApps:true)
        guard a.runModal() == .alertFirstButtonReturn, !active, WindowList.pid(of:w.id)==w.pid,
              WindowList.title(w.id)==title, WindowList.isOnScreen(w.id) else {return}
        let dir=FileManager.default.urls(for:.moviesDirectory,in:.userDomainMask)[0].appendingPathComponent("Typefly Desk",isDirectory:true)
        let stamp=DateFormatter()
        stamp.dateFormat="yyyy-MM-dd HH.mm.ss"
        let path=dir.appendingPathComponent("Typefly "+stamp.string(from:Date())+"-"+String(UUID().uuidString.prefix(6))+".mp4")
        begin(w,path)
    }
    private func begin(_ w:TaskWindow,_ url:URL) {
        guard !active else {return}
        let id=UUID()
        token=id
        file=url
        started=false
        stopping=false
        verified=false
        validation=false
        lastSeconds=0
        lastBytes=0
        lastUpdate=ProcessInfo.processInfo.systemUptime
        hasProgress=false
        status="启动中"
        recording=false
        notify()
        Task { @MainActor in
            try? await Task.sleep(nanoseconds:15_000_000_000)
            if token==id && !hasProgress && !stopping && !validation {stop()}
        }
        Task { @MainActor in
            do {
                let content:SCShareableContent
                if testing { content=try await SCShareableContent.currentProcess }
                else { content=try await SCShareableContent.excludingDesktopWindows(true,onScreenWindowsOnly:true) }
                guard token==id else {return}
                guard let win=content.windows.first(where:{$0.windowID==w.id && $0.owningApplication?.processID==w.pid && $0.windowLayer==0}),
                      win.frame.width>8,win.frame.height>8 else {throw CocoaError(.fileNoSuchFile)}
                try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
                let filter=SCContentFilter(desktopIndependentWindow:win)
                let config=SCStreamConfiguration()
                let scale=min(CGFloat(filter.pointPixelScale),1920/max(win.frame.width,win.frame.height))
                config.width=max(2,Int(win.frame.width*scale)/2*2)
                config.height=max(2,Int(win.frame.height*scale)/2*2)
                config.showsCursor=true
                config.capturesAudio=false
                config.captureMicrophone=false
                config.includeChildWindows=false
                config.ignoreShadowsSingleWindow=true
                config.minimumFrameInterval=CMTime(value:1,timescale:30)
                let format=SCRecordingOutputConfiguration()
                format.outputURL=url
                format.videoCodecType = .h264
                format.outputFileType = .mp4
                let out=SCRecordingOutput(configuration:format,delegate:self)
                let capture=SCStream(filter:filter,configuration:config,delegate:self)
                try capture.addRecordingOutput(out)
                output=out
                stream=capture
                try await capture.startCapture()
                guard token==id,!stopping else {try? await capture.stopCapture();return}
                do {
                    let t=Timer(timeInterval:0.25,repeats:true) { _ in
                        Task { @MainActor in
                            guard self.token==id else {return}
                            self.sample()
                            if !self.testing && (WindowList.pid(of:w.id) != w.pid || !CGPreflightScreenCaptureAccess()) {self.stop()}
                        }
                    }
                    monitor=t
                    RunLoop.main.add(t,forMode:.common)
                }
            } catch { if token==id {finish(error.localizedDescription)} }
        }
    }
    func stop() {
        guard let id=token,!stopping else {return}
        stopping=true
        show("保存中")
        monitor?.invalidate()
        guard let stream else {finish("录制已取消。");return}
        Task { @MainActor in
            do {try await stream.stopCapture()} catch {
                if token==id {finish(error.localizedDescription)}
            }
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds:12_000_000_000)
            if token==id {finish("未收到保存完成通知，请检查影片文件夹。")}
        }
    }
    private func checkSavedMovie() {
        guard let id=token, let file, !validation else {return}
        validation=true
        stopping=true
        monitor?.invalidate()
        show("核验中")
        Task { @MainActor in
            do {
                let asset=AVURLAsset(url:file)
                let duration=try await asset.load(.duration).seconds
                let tracks=try await asset.loadTracks(withMediaType:.video)
                guard duration.isFinite,duration>0,!tracks.isEmpty else {throw CocoaError(.fileReadCorruptFile)}
                let decoder=AVAssetImageGenerator(asset:asset)
                let (frame,_)=try await decoder.image(at:.zero)
                guard frame.width>0, frame.height>0 else {throw CocoaError(.fileReadCorruptFile)}
                if token==id {finish(nil)}
            } catch {
                if token==id {finish("未能验证视频时长和画面。请检查文件 "+file.path)}
            }
        }
    }
    private func finish(_ error:String?) {
        guard active else {return}
        monitor?.invalidate()
        monitor=nil
        let old=stream
        let dest=file
        stream=nil
        output=nil
        file=nil
        token=nil
        notify()
        if error != nil,let old {Task {try? await old.stopCapture()}}
        if let error {message("录屏已停止",error);return}
        verified=true
        if !testing, let dest {message("录屏已保存",dest.path)}
    }
    nonisolated func recordingOutputDidStartRecording(_ recordingOutput:SCRecordingOutput) {
        Task { @MainActor in if output === recordingOutput {started=true} }
    }
    nonisolated func recordingOutputDidFinishRecording(_ recordingOutput:SCRecordingOutput) {
        Task { @MainActor in if output === recordingOutput {checkSavedMovie()} }
    }
    nonisolated func recordingOutput(_ recordingOutput:SCRecordingOutput,didFailWithError error:Error) {
        Task { @MainActor in if output === recordingOutput {finish(error.localizedDescription)} }
    }
    nonisolated func stream(_ stream:SCStream,didStopWithError error:Error) {
        Task { @MainActor in if self.stream === stream && !stopping {finish(error.localizedDescription)} }
    }

    static func test(_ url:URL) async -> Bool {
        let starts=["开启录屏","小飞，请帮我打开电脑录屏功能。","开始路平","帮我把当前任务窗口录成视频保存到本机","录一下屏","启动屏幕录制","录制任务窗口","开始录制屏幕"]
        let stops=["停止录屏并保存","结束录制","关闭电脑录屏","停止录制当前任务窗口"]
        let ignored=["怎么开启录屏","无法开启录屏","不要开始录屏","录屏权限","路平","录屏了吗","开始录屏？","录制会议并上传","打开录屏设置","查看录屏文件"]
        guard starts.allSatisfy({command($0) == .start}), stops.allSatisfy({command($0) == .stop}),
              ignored.allSatisfy({command($0)==nil}),command("帮我录制整个屏幕") == .clarify else {return false}
        print("Intent tests passed", starts.count+stops.count+ignored.count+1)
        guard command("小飞，请帮我开始录屏。") == .start, command("停止录屏") == .stop,
              command("不要录屏")==nil,command("如何开始录屏？")==nil,command("开始录屏？")==nil,
              !FileManager.default.fileExists(atPath:url.path) else {return false}
        let win=NSWindow(contentRect:NSRect(x:60,y:60,width:360,height:220),styleMask:[.borderless],backing:.buffered,defer:false)
        win.backgroundColor = .systemBlue
        win.orderFrontRegardless()
        defer {win.orderOut(nil)}
        try? await Task.sleep(nanoseconds:350_000_000)
        let m=TaskMovie()
        m.testing=true
        m.begin(TaskWindow(id:CGWindowID(win.windowNumber),pid:getpid()),url)
        for _ in 0..<100 where m.active && !m.started {try? await Task.sleep(nanoseconds:50_000_000)}
        guard m.started else {m.stop();return false}
        guard !m.recording else {return false}
        for i in 0..<34 {
            win.backgroundColor=i%2==0 ? .systemOrange : .systemBlue
            win.display()
            try? await Task.sleep(nanoseconds:85_000_000)
        }
        let proven=m.hasProgress && m.recording
        print("Progress",m.status,m.lastBytes,"bytes")
        m.request(.stop,target:nil)
        for _ in 0..<160 where m.active {try? await Task.sleep(nanoseconds:50_000_000)}
        guard proven,m.verified else {return false}
        do {
            let movie=AVURLAsset(url:url)
            let seconds=try await movie.load(.duration).seconds
            let video=try await movie.loadTracks(withMediaType:.video)
            let audio=try await movie.loadTracks(withMediaType:.audio)
            print("Recording",seconds,"seconds",video.count,"video",audio.count,"audio")
            return seconds>1 && video.count==1 && audio.isEmpty
        } catch {print(error);return false}
    }
}
