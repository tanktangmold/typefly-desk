import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Local adapter only: the editor receives a newly generated SVG with one sanitized
/// raster. No foreground-window targeting, model call, unrestricted action or shell prompt.
final class PhotoInkJob: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    private var child: Process?
    func cancel() {
        lock.lock(); defer { lock.unlock() }
        stopped = true
        if let p = child, p.isRunning { p.terminate() }
    }
    func invoke(script: URL, args: [String], at dir: URL, session: URL) throws -> String {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = [script.path] + args
        p.currentDirectoryURL = dir
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        env["LC_ALL"] = "C"
        env["INKSCAPE_PROFILE_DIR"] = session.appendingPathComponent("profile").path
        p.environment = env
        p.standardOutput = out; p.standardError = FileHandle.nullDevice
        lock.lock()
        guard !stopped else { lock.unlock(); throw CancellationError() }
        do { try p.run(); child = p } catch { lock.unlock(); throw error }
        lock.unlock()
        // Only this isolated editor subprocess can be stopped. The user's live editor is never killed.
        DispatchQueue.global().asyncAfter(deadline: .now() + 25) { [weak self, weak p] in
            guard let self, let p else { return }
            self.lock.lock(); defer { self.lock.unlock() }
            if self.child === p && p.isRunning { self.stopped = true; p.terminate() }
        }
        let bytes = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        lock.lock(); child = nil; let cancelled = stopped; lock.unlock()
        guard !cancelled, p.terminationStatus == 0, bytes.count < 160,
              let answer = String(data: bytes, encoding: .utf8) else { throw PhotoEditError.unverified }
        return answer.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
enum PhotoEditError: Error { case unverified, badPhoto }
private func photoText(_ en: String, _ zh: String, _ ja: String) -> String {
    let l = UserLanguage.current
    return l.hasPrefix("zh") ? zh : l.hasPrefix("ja") ? ja : en
}
private struct PhotoSource {
    let svg: URL
    let w: Int
    let h: Int
    static func create(_ input: URL, template: URL, in dir: URL) throws -> PhotoSource {
        let size = try input.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard size.isRegularFile == true, let bytes = size.fileSize, bytes > 0, bytes <= 24 * 1024 * 1024,
              let src = CGImageSourceCreateWithURL(input as CFURL, [kCGImageSourceShouldCache:false] as CFDictionary),
              let ident = CGImageSourceGetType(src) as String?, [UTType.png.identifier, UTType.jpeg.identifier].contains(ident),
              CGImageSourceGetCount(src) == 1,
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String:Any],
              let ow = (props[kCGImagePropertyPixelWidth as String] as? NSNumber)?.intValue,
              let oh = (props[kCGImagePropertyPixelHeight as String] as? NSNumber)?.intValue,
              ow >= 16, oh >= 16, ow <= 16000, oh <= 16000, ow * oh <= 48_000_000 else { throw PhotoEditError.badPhoto }
        // ImageIO honors camera orientation. Re-encoding only pixels as PNG strips
        // camera/GPS metadata, filenames, ancillary chunks and external references.
        let options: [CFString:Any] = [kCGImageSourceCreateThumbnailFromImageAlways:true,
            kCGImageSourceCreateThumbnailWithTransform:true, kCGImageSourceThumbnailMaxPixelSize:1600]
        guard let image = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary),
              image.width >= 16, image.height >= 16 else { throw PhotoEditError.badPhoto }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, UTType.png.identifier as CFString, 1, nil) else { throw PhotoEditError.badPhoto }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw PhotoEditError.badPhoto }
        let xml = try String(contentsOf: template, encoding: .utf8)
            .replacingOccurrences(of: "@W@", with: String(image.width))
            .replacingOccurrences(of: "@H@", with: String(image.height))
            .replacingOccurrences(of: "@RASTER@", with: (data as Data).base64EncodedString())
        let url = dir.appendingPathComponent("source.svg")
        try xml.write(to: url, atomically: true, encoding: .utf8)
        return Self(svg:url, w:image.width, h:image.height)
    }
}
final class InkscapePhotoWindow: NSWindowController, NSWindowDelegate {
    // An explicit NEW task; never absorb replies to plans/history/other apps as an activation.
    static func requested(_ text: String) -> Bool {
        let t = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        // Do not use fuzzy matching. Actual English Dictation heard “edit” as
        // “add” once; this exact alias can only open the visible photo picker.
        return ["open photo editor", "open the photo editor", "edit a photo copy", "add a photo copy",
                "edit a photo in inkscape", "编辑照片副本", "打开照片编辑", "用inkscape编辑照片", "写真のコピーを編集"].contains(t)
    }
    private static func installedApp() -> (URL, URL)? {
        let f = FileManager.default
        for base in [URL(fileURLWithPath:"/Applications", isDirectory:true), f.homeDirectoryForCurrentUser.appendingPathComponent("Applications",isDirectory:true)] {
            let app = base.appendingPathComponent("Inkscape.app")
            guard let b = Bundle(url:app), b.bundleIdentifier?.lowercased() == "org.inkscape.inkscape",
                  let bin = b.executableURL?.resolvingSymlinksInPath(),
                  bin.path.hasPrefix(app.resolvingSymlinksInPath().path + "/Contents/"), f.isExecutableFile(atPath:bin.path) else { continue }
            return (app,bin)
        }
        return nil
    }
    var onClose: (() -> Void)?
    var onMic: (() -> Void)?
    private let picture = NSImageView(), info = NSTextField(wrappingLabelWithString:"")
    private var choose: NSOpenPanel?, save: NSSavePanel?
    private var root: URL?, source: PhotoSource?, latest: URL?, saved: URL?
    private var history = [[String]](), state = ["60","50","50","original"]
    private var generation = 0, paused = false, closed = false
    private var job: PhotoInkJob?
    private var editing = [NSButton]()
    private let installed = InkscapePhotoWindow.installedApp()
    private lazy var saveButton = BlockButton(photoText("Save SVG copy…","另存 SVG 副本…","SVG コピーを保存…")) { [weak self] in self?.exportCopy() }
    private lazy var externalButton = BlockButton(photoText("Open saved copy in Inkscape","用 Inkscape 打开已存副本","保存したコピーを Inkscape で開く")) { [weak self] in self?.openSaved() }
    private lazy var pauseButton = BlockButton("Pause") { [weak self] in guard let self else { return }; self.setPaused(!self.paused) }
    private lazy var undoButton = BlockButton(photoText("Undo","撤销","元に戻す")) { [weak self] in self?.undo() }
    private var resources: URL? { Bundle.main.resourceURL?.appendingPathComponent("PhotoEdit",isDirectory:true) }
    init() {
        let w = NSWindow(contentRect:NSRect(x:0,y:0,width:660,height:550),styleMask:[.titled,.closable,.resizable],backing:.buffered,defer:false)
        w.title = photoText("Edit a photo copy · Inkscape","编辑照片副本 · Inkscape","写真のコピーを編集 · Inkscape")
        super.init(window:w); w.isReleasedWhenClosed = false; w.delegate = self; w.minSize = NSSize(width:590,height:510)
        let box = NSStackView()
        box.orientation = .vertical; box.alignment = .leading; box.spacing = 10
        box.edgeInsets = NSEdgeInsets(top:16,left:16,bottom:16,right:16)
        w.contentView = box
        let label = NSTextField(wrappingLabelWithString:photoText("Choose a photo, preview each edit, then save a separate SVG. Your original and open editor windows are untouched.","选择照片后先看预览，再另存 SVG。不会改动原图或已经打开的编辑器窗口。","写真を選んでプレビューし、別の SVG として保存します。元の写真や開いているウィンドウは変更しません。"))
        let load = BlockButton(photoText("Choose photo…","选择照片…","写真を選択…")) { [weak self] in self?.pick() }
        let mic = BlockButton(photoText("Speak","语音","話す")) { [weak self] in self?.onMic?() }
        let row = NSStackView(views:[load,mic,pauseButton,undoButton]); row.spacing = 8
        let defs = [("−","smaller"),("+","larger"),("←","left"),("→","right"),("↑","up"),("↓","down"),
          (photoText("B&W","黑白","白黒"),"mono"),(photoText("Warm","暖色","暖色"),"warm"),(photoText("Cool","冷色","寒色"),"cool"),
          (photoText("Original color","原色","元の色"),"original")]
        let ops = NSStackView(); ops.spacing = 4
        for (title,command) in defs {
            let b = BlockButton(title) { [weak self] in self?.receive(command) }; b.toolTip = command; b.setAccessibilityLabel(command); ops.addArrangedSubview(b); editing.append(b)
        }
        picture.imageScaling = .scaleProportionallyUpOrDown
        picture.setContentHuggingPriority(.defaultLow,for:.vertical)
        for v in [label,row,picture,ops,info,NSStackView(views:[saveButton,externalButton])] as [NSView] { box.addArrangedSubview(v) }
        picture.widthAnchor.constraint(equalTo:box.widthAnchor,constant:-32).isActive = true
        picture.heightAnchor.constraint(greaterThanOrEqualToConstant:180).isActive = true
        label.widthAnchor.constraint(lessThanOrEqualTo:picture.widthAnchor).isActive = true
        info.widthAnchor.constraint(lessThanOrEqualTo:picture.widthAnchor).isActive = true
        sync()
    }
    required init?(coder:NSCoder) { fatalError() }
    func present(fixture: URL? = nil) {
        window?.center(); showWindow(nil); NSApp.activate(ignoringOtherApps:true)
        if installed == nil { info.stringValue = photoText("This mode needs Inkscape in Applications. Nothing was installed or changed.","这个模式需要 Applications 里已安装的 Inkscape。没有安装或改动任何东西。","このモードには Applications 内の Inkscape が必要です。何もインストール・変更していません。") }
        else if let fixture { load(fixture) }
        else { pick() }
    }
    private func sync() {
        let can = !closed && !paused && job == nil && source != nil && choose == nil && save == nil
        editing.forEach { $0.isEnabled = can }; undoButton.isEnabled = can && !history.isEmpty
        saveButton.isEnabled = can && latest != nil
        externalButton.isEnabled = can && saved != nil
        pauseButton.title = paused ? photoText("Resume","继续","再開") : photoText("Pause","暂停","一時停止")
    }
    private func invalidate() { generation += 1; job?.cancel(); job = nil }
    func setPaused(_ value: Bool) {
        guard !closed, paused != value else { return }
        if value { invalidate(); save?.cancel(nil); choose?.cancel(nil) }
        paused = value
        info.stringValue = value ? photoText("Paused. Unverified edits were discarded.","已暂停，未验证的改动已丢弃。","一時停止。未確認の変更は破棄しました。") : photoText("Resumed. Say one edit at a time.","已继续，请每次说一个动作。","再開。操作を一つずつ話してください。")
        sync()
        if !value, source != nil, latest == nil { render(nil, undo:false) }
    }
    func pick() {
        guard !closed, !paused, choose == nil, save == nil, job == nil, let w = window, installed != nil else { return }
        // A second file is a new edit session, not an implicit discard of work.
        if source != nil { info.stringValue = photoText("Close this session before choosing a different photo.","先关闭这个编辑窗口，再选择另一张照片。","別の写真を選ぶにはこの編集ウィンドウを閉じてください。"); return }
        let p = NSOpenPanel(); p.allowedContentTypes = [.png,.jpeg]; p.allowsMultipleSelection = false; p.canChooseDirectories = false
        choose = p; sync(); p.beginSheetModal(for:w) { [weak self] reply in
            guard let self else { return }; self.choose = nil; self.sync()
            guard reply == .OK, !self.closed, !self.paused, let u = p.url else { return }
            self.load(u)
        }
    }
    private func load(_ u:URL) {
        guard !closed, !paused, let template = resources?.appendingPathComponent("layout.svg.in") else { return }
        invalidate(); let mark = generation, work = PhotoInkJob(); job = work
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("TypeflyPhoto-" + UUID().uuidString,isDirectory:true)
        do { try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700]) }
        catch { job = nil; info.stringValue = photoText("Could not create private preview.","不能创建私有预览。","プレビューを作成できません。"); sync(); return }
        root = dir; sync()
        DispatchQueue.global(qos:.userInitiated).async {
            let image = try? PhotoSource.create(u,template:template,in:dir)
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.closed, self.generation == mark else { try? FileManager.default.removeItem(at:dir); return }
                self.job = nil
                guard let image else {
                    try? FileManager.default.removeItem(at:dir); self.root = nil
                    self.info.stringValue = photoText("Choose one PNG/JPEG under 24 MB and 48 MP, at least 16 px wide and tall.","请选单张 PNG/JPEG，不超过 24 MB 和 4800 万像素，宽高至少 16 像素。","24 MB・4800 万画素以下、縦横 16 px 以上の PNG/JPEG を選んでください。"); self.sync(); return
                }
                self.source = image; self.render(nil,undo:false)
            }
        }
    }
    func receive(_ words:String) {
        guard !closed else { return }
        // All words in this private editing session stay here. Unknown/compound
        // phrases do not fall back to a model, shell, screenshot or another app.
        guard !paused, choose == nil, save == nil, source != nil else {
            if paused { info.stringValue = photoText("Paused. Resume first.","已暂停，请先继续。","一時停止中です。先に再開してください。") }
            return
        }
        // A new finalized instruction supersedes a still-rendering edit, not the
        // last verified preview. There is no unbounded queue of stale gestures.
        if job != nil {
            guard latest != nil else { return }  // first import has not verified
            invalidate()
        }
        let t = words.lowercased().trimmingCharacters(in:.whitespacesAndNewlines.union(.punctuationCharacters))
        if ["undo","撤销","元に戻す"].contains(t) { undo(); return }
        guard !words.isEmpty, words.utf8.count <= 256 else { return }
        render(words,undo:false)
    }
    private func undo() {
        guard !history.isEmpty, !paused, job == nil, choose == nil, save == nil else { return }
        render(nil,undo:true)
    }
    private func render(_ words:String?, undo:Bool) {
        guard !closed, !paused, job == nil, let image = source, let dir = root, let bin = installed?.1,
              let script = resources?.appendingPathComponent("edit.sh") else { sync(); return }
        invalidate(); let rev = generation, operation = PhotoInkJob(), before = state
        let initial = undo ? (history.last ?? state) : state
        let stage = dir.appendingPathComponent(UUID().uuidString,isDirectory:true)
        job = operation; sync()
        info.stringValue = photoText("Rendering in Inkscape…","正在用 Inkscape 生成预览…","Inkscape でプレビューを作成中…")
        DispatchQueue.global(qos:.userInitiated).async {
            var next = initial, box:String?
            do {
                try FileManager.default.createDirectory(at:stage,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
                if let words {
                    let s = try operation.invoke(script:script,args:["--next"] + initial + [words],at:stage,session:dir)
                    let values = s.split(separator:" ").map(String.init); guard values.count == 4 else { throw PhotoEditError.unverified }
                    next = values
                }
                box = try operation.invoke(script:script,args:["--render",bin.path,image.svg.path,String(image.w),String(image.h)] + next,at:stage,session:dir)
            } catch { box = nil }
            let calculated = next, checked = box
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.closed, !self.paused, self.generation == rev else { try? FileManager.default.removeItem(at:stage); return }
                self.job = nil
                guard let checked, let preview = NSImage(contentsOf:stage.appendingPathComponent("preview.png")) else {
                    try? FileManager.default.removeItem(at:stage); self.sync()
                    self.info.stringValue = photoText("Nothing changed. Say one edit (e.g. “move left”) or try an edit button.","未修改。请单说一个操作，例如「往左移一点」，也可用窗口里的按钮。","変更していません。「左に移動」のように一つだけ話すかボタンを使ってください。"); return
                }
                let priorStage = self.latest
                if undo { if !self.history.isEmpty { self.history.removeLast() } }
                else if words != nil, calculated != before { self.history.append(before); if self.history.count > 32 { self.history.removeFirst() } }
                self.state = calculated; self.latest = stage; self.picture.image = preview
                if calculated != before { self.saved = nil }
                self.info.stringValue = photoText("Verified preview","已验证预览","確認済みプレビュー") + " · x y w h: " + checked
                self.sync()
                if let priorStage { try? FileManager.default.removeItem(at:priorStage) }
            }
        }
    }
    var verifiedStateForTest: [String]? { !closed && job == nil && latest != nil ? state : nil }
    var svgForTest: URL? { latest?.appendingPathComponent("edited.svg") }
    var pauseForTest: Bool { paused }
    static func copyAsNew(_ verified:URL, to url:URL) throws {
        try FileManager.default.copyItem(at:verified,to:url)
    }
    private func exportCopy() {
        guard !closed, !paused, job == nil, save == nil, let w = window, let stage = latest else { return }
        let rev = generation, p = NSSavePanel(); p.allowedContentTypes = [.svg]; p.nameFieldStringValue = "Typefly-photo-copy.svg"
        save = p; sync()
        p.beginSheetModal(for:w) { [weak self] reply in
            guard let self else { return }; self.save = nil; defer { self.sync() }
            guard reply == .OK, self.generation == rev, !self.closed, !self.paused, let u = p.url else { return }
            do {
                // copyItem refuses an existing destination, even if the system asked to replace it.
                try Self.copyAsNew(stage.appendingPathComponent("edited.svg"),to:u)
                self.saved = u; self.info.stringValue = photoText("Saved a separate SVG: ","已另存 SVG 副本：","別の SVG として保存：") + u.lastPathComponent
            } catch { self.info.stringValue = photoText("Not saved. Choose a new filename; existing files are never replaced.","未保存。请用新文件名，不会替换已有文件。","保存しませんでした。既存のファイルは置換できません。別名を選んでください。") }
        }
    }
    private func openSaved() {
        guard !closed, !paused, job == nil, let u = saved, let app = installed?.0 else { return }
        NSWorkspace.shared.open([u],withApplicationAt:app,configuration:NSWorkspace.OpenConfiguration()) { [weak self] _,e in
            if e != nil { DispatchQueue.main.async { self?.info.stringValue = photoText("Could not open the saved copy in Inkscape.","Inkscape 未能打开已存副本。","Inkscape でコピーを開けませんでした。") } }
        }
    }
    func dismiss() { if !closed { window?.close() } }
    func windowWillClose(_ notification:Notification) {
        guard !closed else { return }; closed = true; invalidate()
        save?.cancel(nil); choose?.cancel(nil); picture.image = nil
        if let dir = root { try? FileManager.default.removeItem(at:dir) }
        root = nil; source = nil; latest = nil; saved = nil; history.removeAll()
        let h = onClose; onClose = nil; h?()
    }
}
