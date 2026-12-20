import AppKit
import ApplicationServices

/// A checked document and current AX target, never a loose screen location.
struct KeynoteBoundTarget {
    let window: TaskWindow
    let element: AXUIElement
    let snapshot: KeynotePrecision.Target
    let point: NSPoint
    let route: KeynotePrecision.Route
    let evidence: String
}

extension AX {
    static func isKeynote(_ task: TaskWindow) -> Bool {
        NSRunningApplication(processIdentifier: task.pid)?.bundleIdentifier == KeynotePrecision.bundleID
    }

    static func keynoteFront(_ task: TaskWindow) -> Bool {
        guard AutoClick.allowed, isKeynote(task), task.pid != getpid(),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == task.pid,
              WindowList.front() == task,
              WindowList.pid(of: task.id) == task.pid else { return false }
        let app = AXUIElementCreateApplication(task.pid)
        return element(app, kAXFocusedWindowAttribute).flatMap(windowID) == task.id
    }

    private static func keynoteTitle(_ e: AXUIElement, role r: String) -> String {
        if r == KeynotePrecision.canvasObject { return itemName(e, kind: "slide object") }
        return itemName(e, kind: itemKind(role: r, subrole: subrole(e), web: false, actions: { actions(e) }) ?? "menu item")
    }

    static func keynoteSnapshot(_ item: ScreenItem) -> KeynotePrecision.Target? {
        guard item.element != nil, !item.web, KeynotePrecision.roles.contains(item.role) else { return nil }
        return KeynotePrecision.Target(role: item.role, name: item.name,
                                       identifier: item.axIdentifier, frame: item.frame)
    }

    static func keynoteSameQueuedTarget(_ earlier: ScreenItem, _ current: ScreenItem) -> Bool {
        guard let was = earlier.element, let now = current.element,
              let a = keynoteSnapshot(earlier), let b = keynoteSnapshot(current) else { return false }
        return KeynotePrecision.canReuseQueued(a, b, sameAXObject: CFEqual(was, now))
    }

    private static func keynoteSnapshot(_ e: AXUIElement) -> KeynotePrecision.Target? {
        let r = role(e)
        guard KeynotePrecision.roles.contains(r), !KeynotePrecision.chrome.contains(subrole(e)), let f = frame(e) else { return nil }
        return KeynotePrecision.Target(role: r, name: keynoteTitle(e, role: r),
                                       identifier: string(e, KeynotePrecision.identifierAttribute) ?? "", frame: f)
    }

    private static func keynoteOwns(_ e: AXUIElement, _ task: TaskWindow) -> Bool {
        guard pid(e) == task.pid else { return false }
        if let id = windowOf(e) { return id == task.id }
        // The application menu does not expose AXWindow on every item. Accept only a menu
        // chain owned by Keynote and anchored in that document or its own menu bar.
        let menu = [kAXMenuItemRole, kAXMenuBarItemRole].contains(role(e))
        var next = parent(e)
        for _ in 0..<8 {
            guard let x = next, pid(x) == task.pid else { return false }
            if let id = windowOf(x) { return id == task.id }
            let r = role(x)
            if r == kAXMenuBarRole { return menu }
            if r == kAXApplicationRole || menu && ![kAXMenuRole, kAXMenuItemRole, kAXMenuBarItemRole].contains(r) { return false }
            next = parent(x)
        }
        return false
    }

    private static func keynoteExactHit(_ target: AXUIElement, point: NSPoint, task: TaskWindow) -> Bool {
        let q = cg(point)
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.25)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(q.x), Float(q.y), &hit) == .success,
              let found = hit, pid(found) == task.pid else { return false }
        var node = found
        for _ in 0..<3 {
            if CFEqual(node, target) { return true }
            // Only descriptive text/images may be part of the same hit. Never climb past
            // a different control, resize handle, layout area, popup or document.
            guard KeynotePrecision.passiveHitRoles.contains(role(node)), !risky(node), let p = parent(node) else { return false }
            node = p
        }
        return false
    }

    private static func keynoteSafe(_ e: AXUIElement, changing: Bool) -> Bool {
        let r = role(e)
        guard bool(e, kAXEnabledAttribute) != false, subrole(e) != kAXSecureTextFieldSubrole,
              changing || !isToggle(r, subrole(e)) else { return false }
        let title = keynoteTitle(e, role: r)
        guard !GuideStep.isRisky(title), !GuideStep.isSecret(title),
              !KeynotePrecision.isBroadSelection(title), !risky(e) else { return false }
        var next = parent(e)
        for _ in 0..<4 {
            guard let x = next, !stopRoles.contains(role(x)) else { break }
            if risky(x) { return false }
            next = parent(x)
        }
        return true
    }

    private static func keynoteSelected(_ e: AXUIElement) -> Bool? {
        if let p = parent(e), let selection = attr(p, kAXSelectedChildrenAttribute) as? [AXUIElement] {
            return selection.count == 1 && CFEqual(selection[0], e)
        }
        return bool(e, kAXSelectedAttribute)
    }

    /// Available only while the original document is actually frontmost. Inspect a fresh
    /// AX tree for duplicates and re-check exact AX identity at the point. No clicks here.
    static func keynotePrepare(in task: TaskWindow, nominated: ScreenItem?, proposed: NSPoint,
                               observed: [ScreenItem], changing: Bool) -> KeynoteBoundTarget? {
        guard keynoteFront(task), let windowFrame = WindowList.frame(task.id) else { return nil }
        let explicit = nominated != nil
        let item: ScreenItem
        if let nominated { item = nominated }
        else {
            let seen = observed.compactMap { item -> (ScreenItem, KeynotePrecision.Target)? in
                keynoteSnapshot(item).map { (item, $0) }
            }
            guard let i = KeynotePrecision.coordinateIndex(at: cg(proposed), from: seen.map(\.1)) else { return nil }
            item = seen[i].0
        }
        guard let e = item.element, let before = keynoteSnapshot(item), let now = keynoteSnapshot(e),
              KeynotePrecision.stillMatches(before, now), keynoteOwns(e, task),
              keynoteSafe(e, changing: changing) else { return nil }
        let menu = [kAXMenuItemRole, kAXMenuBarItemRole].contains(now.role)
        let possible: [KeynotePrecision.Target]
        if explicit {
            // The fast path checks the numbered element's exact role, label, AX identity and
            // actual hit, and re-reads sibling identities in that same semantic container.
            // Reject duplicates already visible outside that container too. No extra whole-tree
            // AX read and no extra model request for an explicit control.
            guard let p = parent(e) else { return nil }
            if !menu {
                let seen = observed.compactMap { keynoteSnapshot($0) }
                guard KeynotePrecision.unambiguous(now, in: seen, explicitID: true) else { return nil }
            }
            let siblings = children(p)
            guard siblings.count <= 150, siblings.contains(where: { CFEqual($0, e) }) else { return nil }
            possible = siblings.compactMap { role($0) == now.role ? keynoteSnapshot($0) : nil }
        } else {
            // New visual coordinates require a complete fresh window snapshot and a unique
            // hit in both original and live evidence. Never walk or post into a menu this way.
            guard !menu, let verified = keynoteVisibleTargets(in: task), verified.contains(where: {
                $0.element.map { CFEqual($0, e) } == true
            }) else { return nil }
            let exact = verified.compactMap { keynoteSnapshot($0) }
            guard let i = KeynotePrecision.coordinateIndex(at: cg(proposed), from: exact),
                  KeynotePrecision.stillMatches(now, exact[i]) else { return nil }
            possible = exact
        }
        guard KeynotePrecision.unambiguous(now, in: possible, explicitID: explicit) else { return nil }
        let point = explicit ? NSPoint(x: now.frame.midX, y: WindowList.mainHeight - now.frame.midY) : proposed
        guard now.frame.contains(cg(point)), keynoteExactHit(e, point: point, task: task) else { return nil }
        let supported = actions(e)
        let field = isField(e, now.role)
        let selectable = settable(e, kAXSelectedAttribute) && (!menu && (now.role == KeynotePrecision.canvasObject
                                                                        || now.role == kAXRowRole || now.role == kAXCellRole))
        let cgf = CGRect(x: windowFrame.minX, y: WindowList.mainHeight - windowFrame.maxY,
                         width: windowFrame.width, height: windowFrame.height)
        guard let route = KeynotePrecision.route(for: now, window: cgf, explicitID: explicit, changing: changing,
                                                 enabled: true, risky: false, select: selectable,
                                                 focus: field && settable(e, kAXFocusedAttribute),
                                                 press: supported.contains(kAXPressAction),
                                                 showMenu: supported.contains(kAXShowMenuAction),
                                                 observableSelection: keynoteSelected(e) != nil) else { return nil }
        let evidence = itemState(e, kind: item.kind) + "|selected:" + String(describing: keynoteSelected(e))
        return KeynoteBoundTarget(window: task, element: e, snapshot: now, point: point, route: route, evidence: evidence)
    }

    static func keynoteStillValid(_ hit: KeynoteBoundTarget, changing: Bool) -> Bool {
        guard keynoteFront(hit.window), keynoteOwns(hit.element, hit.window),
              let now = keynoteSnapshot(hit.element), KeynotePrecision.stillMatches(hit.snapshot, now),
              keynoteSafe(hit.element, changing: changing), now.frame.contains(cg(hit.point)) else { return false }
        return keynoteExactHit(hit.element, point: hit.point, task: hit.window)
    }

    static func keynotePerform(_ hit: KeynoteBoundTarget, changing: Bool, permit: KeynotePrecision.Permit) -> AXError? {
        guard permit.isAllowed, keynoteStillValid(hit, changing: changing), permit.isAllowed else { return nil }
        let e = hit.element
        AXUIElementSetMessagingTimeout(e, 0.5)
        switch hit.route {
        case .select:
            if keynoteSelected(e) == true { return .success }
            return AXUIElementSetAttributeValue(e, kAXSelectedAttribute as CFString, kCFBooleanTrue)
        case .focus:
            if bool(e, kAXFocusedAttribute) == true { return .success }
            return AXUIElementSetAttributeValue(e, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        case .press:
            return AXUIElementPerformAction(e, kAXPressAction as CFString)
        case .showMenu:
            return AXUIElementPerformAction(e, kAXShowMenuAction as CFString)
        case .pairedClick:
            return nil // The caller may send one checked PID-only click and read back its effect.
        }
    }

    static func keynoteObservedEffect(_ hit: KeynoteBoundTarget) -> Bool {
        guard keynoteFront(hit.window), keynoteOwns(hit.element, hit.window),
              let now = keynoteSnapshot(hit.element), KeynotePrecision.stillMatches(hit.snapshot, now) else { return false }
        if hit.route == .focus { return bool(hit.element, kAXFocusedAttribute) == true }
        return keynoteSelected(hit.element) == true
    }
}
