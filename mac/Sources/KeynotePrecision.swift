import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Conservative policy for Keynote's document editor. This file has no AX or input posting
/// and is exercised by portable fixtures. Screen coordinates cannot create an identity.
enum KeynotePrecision {
    static let bundleID = "com.apple.iWork.Keynote"
    static let identifierAttribute = "AXIdentifier"
    static let canvasObject = "AXLayoutItem"
    static let passiveHitRoles: Set<String> = ["AXStaticText", "AXImage", "AXValueIndicator"]
    static let roles: Set<String> = [
        canvasObject, "AXButton", "AXCheckBox", "AXRadioButton", "AXSwitch", "AXMenuItem",
        "AXMenuBarItem", "AXMenuButton", "AXPopUpButton", "AXRow", "AXCell",
        "AXDisclosureTriangle", "AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"
    ]
    static let chrome: Set<String> = ["AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton"]

    struct Target: Equatable {
        let role: String
        let name: String
        let identifier: String
        let frame: CGRect

        var named: Bool { !KeynotePrecision.normalize(name).isEmpty }
    }

    enum Route: String {
        case select, focus, press, showMenu, pairedClick
    }

    static func normalize(_ text: String) -> String {
        let clean = String(text.unicodeScalars.filter { $0.properties.generalCategory != .format })
        return clean.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func usable(_ frame: CGRect) -> Bool {
        !frame.isNull && !frame.isInfinite && frame.minX.isFinite && frame.minY.isFinite
            && frame.width.isFinite && frame.height.isFinite && frame.width >= 2 && frame.height >= 2
    }

    static func sameFrame(_ a: CGRect, _ b: CGRect, slack: CGFloat = 2) -> Bool {
        usable(a) && usable(b) && abs(a.minX - b.minX) <= slack && abs(a.minY - b.minY) <= slack
            && abs(a.width - b.width) <= slack && abs(a.height - b.height) <= slack
    }

    static func stillMatches(_ earlier: Target, _ current: Target) -> Bool {
        earlier.named && current.named && earlier.role == current.role
            && normalize(earlier.name) == normalize(current.name)
            && (earlier.identifier.isEmpty || earlier.identifier == current.identifier)
            && sameFrame(earlier.frame, current.frame)
    }

    static func canReuseQueued(_ earlier: Target, _ current: Target, sameAXObject: Bool) -> Bool {
        sameAXObject && stillMatches(earlier, current)
    }

    /// Duplicated names need an explicit target with a distinct AX identity, never just x/y.
    static func unambiguous(_ target: Target, in items: [Target], explicitID: Bool) -> Bool {
        guard target.named else { return false }
        let matching = items.filter { $0.role == target.role && normalize($0.name) == normalize(target.name) }
        if matching.count == 1 { return true }
        return explicitID && !target.identifier.isEmpty
            && matching.filter({ $0.identifier == target.identifier }).count == 1
    }

    static func coordinateIndex(at point: CGPoint, from items: [Target]) -> Int? {
        guard point.x.isFinite, point.y.isFinite else { return nil }
        let hits = items.indices.filter {
            roles.contains(items[$0].role) && items[$0].named && usable(items[$0].frame) && items[$0].frame.contains(point)
        }
        guard hits.count == 1, unambiguous(items[hits[0]], in: items, explicitID: false) else { return nil }
        return hits[0]
    }

    /// A named object that really fills the canvas can still use semantic AX selection, but it
    /// must never become a broad click target. Check the actual AX hit as well before posting.
    static func route(for target: Target, window: CGRect, explicitID: Bool, changing: Bool,
                      enabled: Bool, risky: Bool, select: Bool, focus: Bool, press: Bool,
                      showMenu: Bool, observableSelection: Bool) -> Route? {
        guard roles.contains(target.role), target.named, usable(target.frame), enabled, !risky else { return nil }
        if target.role == canvasObject {
            guard !changing else { return nil }
            let narrow = usable(window) && window.contains(target.frame)
                && target.frame.width * target.frame.height <= window.width * window.height / 4
            guard explicitID || narrow else { return nil }
            if select { return .select }
            if press && explicitID && observableSelection { return .press }
            return narrow && observableSelection ? .pairedClick : nil
        }
        if focus && !changing { return .focus }
        if press { return .press }
        if select && !changing { return .select }
        if showMenu && ["AXMenuItem", "AXMenuBarItem", "AXMenuButton", "AXPopUpButton"].contains(target.role) {
            return .showMenu
        }
        return nil
    }

    static func requiresReadback(_ route: Route, role: String) -> Bool {
        role == canvasObject || route == .pairedClick || route == .select || route == .focus
    }

    static func confirmed(_ route: Route, role: String, dispatched: Bool, observed: Bool) -> Bool {
        dispatched && (!requiresReadback(route, role: role) || observed)
    }

    /// AX callbacks run on a dispatch queue; Swift's Task cancellation is otherwise
    /// invisible to a synchronous callback once it has been queued.
    final class Permit: @unchecked Sendable {
        private let lock = NSLock()
        private var allowed = true

        var isAllowed: Bool {
            lock.lock()
            defer { lock.unlock() }
            return allowed
        }

        func cancel() {
            lock.lock()
            allowed = false
            lock.unlock()
        }
    }

    private static let broadSelection = Set([
        "select all", "全选", "全選", "すべてを選択", "すべて選択", "項目をすべて選択", "alle auswählen",
        "seleccionar todo", "tout sélectionner", "전체 선택", "selecionar tudo", "выбрать все", "เลือกทั้งหมด",
        "chọn tất cả"
    ].map(normalize))

    static func isBroadSelection(_ title: String) -> Bool {
        broadSelection.contains(normalize(title))
    }

    struct Attempt: Equatable {
        let pid: Int32
        let window: UInt32
        let target: Target
        let evidence: String

        func duplicates(_ other: Self) -> Bool {
            guard pid == other.pid, window == other.window, evidence == other.evidence,
                  target.role == other.target.role, normalize(target.name) == normalize(other.target.name)
            else { return false }
            if !target.identifier.isEmpty, !other.target.identifier.isEmpty { return target.identifier == other.target.identifier }
            return sameFrame(target.frame, other.target.frame, slack: 8)
        }
    }

    struct Attempts {
        private var recent: [Attempt] = []

        mutating func insert(_ attempt: Attempt) -> Bool {
            guard !recent.contains(where: { $0.duplicates(attempt) }) else { return false }
            recent.append(attempt)
            if recent.count > 24 { recent.removeFirst() }
            return true
        }

        mutating func forgetConfirmed(_ attempt: Attempt) {
            recent.removeAll { $0 == attempt }
        }
    }
}
