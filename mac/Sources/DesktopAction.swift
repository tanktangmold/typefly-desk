import AppKit
import ApplicationServices

/// A one-shot action bound to a particular app, window and AX objects.
struct DesktopAction {
    let window: TaskWindow
    let intent: DesktopIntent
    var start: ScreenItem?
    var end: ScreenItem?
    var anchor: CGPoint?
    var focused: AXUIElement?
    var selected: String?
    var selectionRange: CFTypeRef?
    var clipGeneration: Int?
    var originalDocument: String?

    static func front(_ w: TaskWindow) -> Bool {
        guard AutoClick.allowed, w.pid != getpid(), w.pid > 0,
              WindowList.front() == w, WindowList.pid(of:w.id) == w.pid,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == w.pid,
              WindowList.isOnScreen(w.id), let app = NSRunningApplication(processIdentifier:w.pid),
              let id = app.bundleIdentifier, app.activationPolicy == .regular else { return false }
        return !["com.apple.systempreferences","com.apple.SecurityAgent","com.apple.keychainaccess",
                 "com.apple.Passwords","com.apple.Terminal","com.googlecode.iterm2"].contains(id)
    }

    static func allowedLabel(_ label: String) -> Bool {
        !label.isEmpty && !GuideStep.isRisky(label) && !GuideStep.soft(label)
            && !GuideStep.isSecret(label) && !GuideStep.requiresManualReview(label)
    }
    static func exact(_ label: String, items: [ScreenItem]) -> ScreenItem? {
        let found = items.filter { $0.name == label && $0.element != nil }
        return found.count == 1 ? found[0] : nil
    }

    static func belongs(_ element: AXUIElement, to w: TaskWindow) -> Bool {
        guard AX.pid(element) == w.pid, let owner = AX.element(element,kAXWindowAttribute),
              AX.windowID(owner) == w.id, AX.subrole(element) != kAXSecureTextFieldSubrole,
              AX.bool(element,kAXEnabledAttribute) != false else { return false }
        return true
    }

    static func hit(_ item: ScreenItem, in w: TaskWindow) -> Bool {
        let p = AX.cg(item.center)
        guard allowedLabel(item.name), let e=item.element, belongs(e,to:w),
              !item.name.hasSuffix("…"), AX.bool(e,"AXHidden") != true,
              AX.stillThere(item), AX.frame(e) == item.frame, !AX.risky(e),
              AX.itemName(e,kind:item.kind) == item.name,
              WindowList.top(at:p)?.id == w.id,
              var under=AX.resolve(p,in:nil,front:true) else { return false }
        for _ in 0..<7 {
            guard AX.pid(under) == w.pid, !AX.risky(under),
                  AX.subrole(under) != kAXSecureTextFieldSubrole else { return false }
            if CFEqual(under,e) { return true }
            guard ["AXStaticText","AXImage","AXGroup","AXCell"].contains(AX.role(under)),
                  let parent = AX.element(under,kAXParentAttribute) else { return false }
            under=parent
        }
        return false
    }

    static func focus(_ w: TaskWindow) -> AXUIElement? {
        let app = AXUIElementCreateApplication(w.pid)
        AXUIElementSetMessagingTimeout(app,0.4)
        guard let e=AX.element(app,kAXFocusedUIElementAttribute), belongs(e,to:w),
              ["AXTextArea","AXTextField","AXComboBox","AXStaticText","AXWebArea"].contains(AX.role(e)),
              !GuideStep.isSecret(AX.name(e)) else { return nil }
        return e
    }

    static func prepare(_ intent: DesktopIntent, window w: TaskWindow, at point: CGPoint) -> Self? {
        guard front(w) else { return nil }
        var action=Self(window:w,intent:intent)
        switch intent {
        case .calculate: return nil
        case let .pointer(kind,label,to):
            guard !AX.isKeynote(w) else { return nil }
            let items=AX.readItems(in:w)
            guard let source=exact(label,items:items),hit(source,in:w) else { return nil }
            let selectable=["row","cell","item","tab","radio button"]
            switch kind {
            case .select: guard selectable.contains(source.kind) else { return nil }
            case .click: guard (selectable + ["button","link","image button","text"]).contains(source.kind) else { return nil }
            case .open: guard ["row","cell","item","text"].contains(source.kind) else { return nil }
            case .drag:
                guard let to, let target=exact(to,items:items),hit(target,in:w),
                      ["row","cell","item","tab"].contains(source.kind),
                      ["row","cell","item","tab"].contains(target.kind),
                      !source.frame.intersects(target.frame) else { return nil }
                action.end=target
            }
            action.start=source
        case .wheel:
            guard WindowList.top(at:point)?.id == w.id, let e=AX.resolve(point,in:nil,front:true),
                  belongs(e,to:w), !["AXSlider","AXIncrementor","AXComboBox","AXPopUpButton"].contains(AX.role(e)) else { return nil }
            action.anchor=point
            action.focused=e
        case let .edit(edit):
            if edit == .crop {
                guard NSRunningApplication(processIdentifier:w.pid)?.bundleIdentifier == "com.apple.Preview",
                      let win = AX.window(w), let doc = AX.string(win,kAXDocumentAttribute),
                      !doc.isEmpty, menu(.crop,w:w) != nil else { return nil }
                action.originalDocument = doc
                return action
            }
            guard let e=focus(w) else { return nil }
            action.focused=e
            action.selectionRange=AX.attr(e,kAXSelectedTextRangeAttribute)
            if edit == .paste {
                guard ["AXTextArea","AXTextField","AXComboBox"].contains(AX.role(e)),
                      action.selectionRange != nil else { return nil }
            } else {
                guard let text=AX.string(e,kAXSelectedTextAttribute), !text.isEmpty, text.count<=50000 else { return nil }
                action.selected=text
            }
        }
        return action
    }

    // Use the application's enabled native Edit/Tools command. No clipboard contents
    // are read, and a localized menu mismatch never becomes an arbitrary keystroke.
    private static func menu(_ edit: DesktopIntent.Edit, w: TaskWindow) -> AXUIElement? {
        let names: [String]
        switch edit {
        case .copy: names=["Copy","复制","拷贝","拷貝","コピー"]
        case .paste: names=["Paste","粘贴","黏貼","貼り付け","粘貼"]
        case .cut: names=["Cut","剪切","剪下","カット"]
        case .crop: names=["Crop","裁剪","裁切","トリミング"]
        case .share: return nil
        }
        let groups = edit == .crop ? ["Tools","工具","ツール"] : ["Edit","编辑","編輯","編集"]
        let app=AXUIElementCreateApplication(w.pid)
        AXUIElementSetMessagingTimeout(app,0.4)
        guard let bar=AX.element(app,kAXMenuBarAttribute) else { return nil }
        let matches=AX.elements(bar,kAXChildrenAttribute)
            .filter { groups.contains(AX.string($0,kAXTitleAttribute) ?? "") }
            .flatMap { AX.elements($0,kAXChildrenAttribute) }
            .flatMap { AX.elements($0,kAXChildrenAttribute) }
            .filter { AX.role($0)==kAXMenuItemRole && names.contains(AX.string($0,kAXTitleAttribute) ?? "")
                && AX.bool($0,kAXEnabledAttribute)==true && AX.pid($0)==w.pid }
        return matches.count==1 ? matches[0] : nil
    }

    func sameFocus() -> Bool {
        guard let focused, let now=Self.focus(window), CFEqual(focused,now) else { return false }
        if let selectionRange {
            guard let current=AX.attr(now,kAXSelectedTextRangeAttribute),CFEqual(current,selectionRange) else { return false }
        }
        if let selected { return AX.string(now,kAXSelectedTextAttribute)==selected }
        return true
    }

    @MainActor func perform(panel: NSPanel, current: @escaping () -> Bool) async -> String? {
        let w=window
        func live() -> Bool { !Task.isCancelled && current() && Self.front(w) }
        guard live() else { return nil }
        switch intent {
        case .calculate: return nil
        case let .edit(edit):
            if edit == .share {
                guard let selected, sameFocus(),live() else { return nil }
                let picker=NSSharingServicePicker(items:[selected as NSString])
                guard let view=panel.contentView else { return nil }
                picker.show(relativeTo:view.bounds,of:view,preferredEdge:.maxY)
                return "已打开系统分享菜单，请自行选择应用、收件人并确认发送。"
            }
            if edit == .crop {
                guard let originalDocument, let win=AX.window(w),
                      AX.string(win,kAXDocumentAttribute) == originalDocument else { return nil }
            }
            guard let entry=Self.menu(edit,w:w), edit == .crop || sameFocus(),
                  edit != .paste || clipGeneration == NSPasteboard.general.changeCount, live(),
                  AXUIElementPerformAction(entry,kAXPressAction as CFString) == .success else { return nil }
            return "已调用「" + edit.rawValue + "」菜单，请核对当前文档。"
        case let .wheel(direction):
            guard let anchor,let focused,let under=AX.resolve(anchor,in:nil,front:true), CFEqual(focused,under),
                  live(), WindowList.top(at:anchor)?.id==w.id else { return nil }
            guard let bounds=WindowList.frame(w.id) else { return nil }
            let started=Date()
            for delta:Int32 in [30,50,70,80,80,70,60,40] {
                guard live(), AutoClick.lastUserInput < started, WindowList.frame(w.id)==bounds,
                      WindowList.top(at:anchor)?.id==w.id,
                      let event=CGEvent(scrollWheelEvent2Source:nil,units:.pixel,wheelCount:1,
                                        wheel1:Int32(direction)*delta,wheel2:0,wheel3:0) else { return nil }
                event.flags=[]
                event.location=AX.cg(anchor)
                event.setIntegerValueField(.eventSourceUserData,value:AutoClick.marker)
                event.setIntegerValueField(.mouseEventWindowUnderMousePointer,value:Int64(w.id))
                event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent,value:Int64(w.id))
                event.postToPid(w.pid)
                try? await Task.sleep(nanoseconds:25_000_000)
            }
            return "已请求滚动，请核对当前位置。"
        case let .pointer(kind,_,_):
            guard let start,let bounds=WindowList.frame(w.id),Self.hit(start,in:w),
                  end.map({ Self.hit($0,in:w) }) ?? true, live() else { return nil }
            let samples=PointerSequence.plan(kind,from:AX.cg(start.center),to:end.map { AX.cg($0.center) },bounds:bounds)
            let started=Date()
            let sent=await PointerSequence.play(samples, make: { s -> CGEvent? in
                let type:CGEventType
                let count:Int
                switch s.phase {
                case .down(let n): type = .leftMouseDown; count=n
                case .up(let n): type = .leftMouseUp; count=n
                case .move: type = .leftMouseDragged; count=1
                }
                guard let e=CGEvent(mouseEventSource:nil,mouseType:type,mouseCursorPosition:AX.cg(s.point),mouseButton:.left) else { return nil }
                e.flags=[]
                e.setIntegerValueField(.eventSourceUserData,value:AutoClick.marker)
                e.setIntegerValueField(.mouseEventClickState,value:Int64(count))
                e.setIntegerValueField(.mouseEventWindowUnderMousePointer,value:Int64(w.id))
                e.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent,value:Int64(w.id))
                return e
            }, live: { s in
                guard live(), AutoClick.lastUserInput < started, WindowList.frame(w.id)==bounds,
                      WindowList.top(at:s.point)?.id==w.id else { return false }
                if case .down = s.phase { return Self.hit(start,in:w) }
                if let end, let e=end.element {
                    // Drag capture can redirect AX hit tests to the source while held.
                    guard Self.belongs(e,to:w), AX.frame(e)==end.frame, AX.itemName(e,kind:end.kind)==end.name else { return false }
                }
                return true
            }, send: { e in
                e.timestamp=DispatchTime.now().uptimeNanoseconds
                e.postToPid(w.pid)
            }, wait: { phase in
                let ms:UInt64
                switch phase { case .move: ms=12; case .up: ms=40; case .down: ms=55 }
                try? await Task.sleep(nanoseconds:ms*1_000_000)
            })
            guard sent else { return nil }
            if kind == .select, let e=start.element, Self.belongs(e,to:w),
               AX.bool(e,kAXSelectedAttribute)==true || (start.kind=="radio button" && AX.number(e,kAXValueAttribute)==1) {
                return "已核对目标处于选中状态。"
            }
            return "已向目标窗口发送操作，请核对结果。"
        }
    }
}
