import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Timing of the visible Typefly indicator only. Never controls the hardware pointer,
/// a permission prompt, or the time allowed for a target app to settle.
enum CursorPace: String, CaseIterable {
    case slow, standard, fast

    static let defaultsKey = "desk.cursorAnimationPace"

    static func read(from defaults: UserDefaults = .standard) -> Self {
        defaults.string(forKey: defaultsKey).flatMap(Self.init(rawValue:)) ?? .standard
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.defaultsKey)
    }

    var duration: TimeInterval {
        switch self {
        case .slow: return 0.65
        case .standard: return 0.30 // original flight time
        case .fast: return 0.15
        }
    }
}

/// A last-moment, read-only copy of the destination window's public geometry and
/// identity. A match does not authorize a click; AX must already have checked the
/// control, intent and risk, and the caller must already allow event posting.
struct PostedClickTarget {
    let windowID: UInt32
    let owner: Int32
    let onScreen: Bool
    let frame: CGRect

    func accepts(_ point: CGPoint, window expectedID: UInt32, owner expectedOwner: Int32) -> Bool {
        expectedID != 0 && windowID == expectedID && expectedOwner > 0 && owner == expectedOwner
            && onScreen && !frame.isNull && !frame.isInfinite && !frame.isEmpty
            && frame.origin.x.isFinite && frame.origin.y.isFinite && frame.width.isFinite && frame.height.isFinite
            && point.x.isFinite && point.y.isFinite && frame.contains(point)
    }
}

/// No event is posted unless both halves exist and the caller revalidated the target.
/// Once down is sent, always release that same target, even if the task is cancelled
/// while held. There is intentionally no fallback to the system-wide mouse.
enum ScopedClickPair {
    static func send<Event>(down: Event?, up: Event?, isCurrent: () -> Bool,
                            hold: () async -> Void, post: (Event) -> Void) async -> Bool {
        guard !Task.isCancelled, let down, let up, isCurrent(), !Task.isCancelled else { return false }
        post(down)
        await hold()
        post(up)
        return true // dispatched, not proof of the target app's response
    }
}
