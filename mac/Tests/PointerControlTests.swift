// Geometry and timing only: no GUI, AX access or real mouse required.
import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

@main
struct PointerControlTests {
    static func main() async {
        let suite = "desk.pointer-test." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else { fatalError("test defaults unavailable") }
        defer { defaults.removePersistentDomain(forName: suite) }
        precondition(CursorPace.read(from: defaults) == .standard)
        defaults.set("unknown-from-future-release", forKey: CursorPace.defaultsKey)
        precondition(CursorPace.read(from: defaults) == .standard)
        for pace in CursorPace.allCases {
            pace.save(to: defaults)
            precondition(CursorPace.read(from: defaults) == pace)
        }
        precondition(CursorPace.standard.duration == 0.3)
        precondition(0 < CursorPace.fast.duration && CursorPace.fast.duration < CursorPace.standard.duration)
        precondition(CursorPace.standard.duration < CursorPace.slow.duration)

        // A secondary display may have a negative origin. Do not clamp to the main screen.
        func window(_ frame: CGRect = CGRect(x: -1200, y: -50, width: 800, height: 600),
                    onScreen: Bool = true, owner: Int32 = 7) -> PostedClickTarget {
            PostedClickTarget(windowID: 42, owner: owner, onScreen: onScreen, frame: frame)
        }
        let point = CGPoint(x: -900, y: 200)
        let live = window()
        precondition(live.accepts(point, window: 42, owner: 7))
        precondition(!live.accepts(point, window: 11, owner: 7))
        precondition(!live.accepts(point, window: 42, owner: 18))
        precondition(!window(owner: 0).accepts(point, window: 42, owner: 0))
        precondition(!window(onScreen: false).accepts(point, window: 42, owner: 7))
        precondition(!live.accepts(.zero, window: 42, owner: 7))
        precondition(!live.accepts(CGPoint(x: CGFloat.nan, y: 4), window: 42, owner: 7))
        precondition(!live.accepts(CGPoint(x: 80, y: CGFloat.infinity), window: 42, owner: 7))
        for bad in [CGRect.null, .infinite, .zero, CGRect(x: 10, y: 5, width: 80, height: 40)] {
            precondition(!window(bad).accepts(point, window: 42, owner: 7))
        }

        // Capture only synthetic event names; never use or move a system cursor.
        var sent: [String] = []
        let valid = await ScopedClickPair.send(down: "down", up: "up", isCurrent: { true },
                                               hold: { sent.append("hold") }, post: { sent.append($0) })
        precondition(valid && sent == ["down", "hold", "up"])
        let invalidPairs: [(String?, String?, Bool)] = [(nil, "up", true), ("down", nil, true), ("down", "up", false)]
        for (d, u, current) in invalidPairs {
            sent = []
            let ok = await ScopedClickPair.send(down: d, up: u, isCurrent: { current },
                                               hold: { sent.append("hold") }, post: { sent.append($0) })
            precondition(!ok && sent.isEmpty)
        }
        let stopped = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            var events = [String]()
            let ok = await ScopedClickPair.send(down: "down", up: "up", isCurrent: { true },
                                               hold: {}, post: { events.append($0) })
            return !ok && events.isEmpty
        }.value
        precondition(stopped)
        let stoppedAtCheck = await Task {
            var events = [String]()
            let ok = await ScopedClickPair.send(down: "down", up: "up", isCurrent: {
                withUnsafeCurrentTask { $0?.cancel() }
                return true
            }, hold: {}, post: { events.append($0) })
            return !ok && events.isEmpty
        }.value
        precondition(stoppedAtCheck)
        let released = await Task {
            var events = [String]()
            let ok = await ScopedClickPair.send(down: "down", up: "up", isCurrent: { true },
                                               hold: { withUnsafeCurrentTask { $0?.cancel() } },
                                               post: { events.append($0) })
            return ok && events == ["down", "up"]
        }.value
        precondition(released)
        print("PASS: pointer pace, live destination guards and paired event delivery (synthetic)")
    }
}
