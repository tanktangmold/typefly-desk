import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

@main
struct KeynotePrecisionTests {
    static func main() {
        typealias P = KeynotePrecision
        let window = CGRect(x: -400, y: 0, width: 1000, height: 800)
        let small = CGRect(x: -290, y: 250, width: 110, height: 60)
        let point = CGPoint(x: -250, y: 270)
        let other = small.offsetBy(dx: 180, dy: 0)
        func target(_ name: String = "Agenda", _ role: String = P.canvasObject,
                    _ frame: CGRect? = nil, id: String = "") -> P.Target {
            P.Target(role: role, name: name, identifier: id, frame: frame ?? small)
        }
        let title = target()
        let duplicate = target("Agenda", P.canvasObject, other)
        let overlapping = target("Quarterly targets", P.canvasObject, small.offsetBy(dx: 3, dy: 5))
        let broad = target("Entire canvas", P.canvasObject, window.insetBy(dx: 10, dy: 10))
        let layout = target("Navigator", "AXLayoutArea", window)
        let button = target("Format", "AXButton")
        let menu = target("Text", "AXMenuItem")
        let field = target("Title", "AXTextField")
        let labeled = target("Agenda", P.canvasObject, id: "slide1-object4")
        let labeledOther = target("Agenda", P.canvasObject, other, id: "slide1-object7")

        precondition(P.stillMatches(title, target("Ａｇｅｎｄａ\u{200E}")))
        precondition(P.stillMatches(title, target("Agenda", P.canvasObject, small.offsetBy(dx: 1, dy: -1))))
        precondition(!P.stillMatches(title, duplicate))
        precondition(!P.stillMatches(title, target("Agenda 2")))
        precondition(!P.stillMatches(button, target("Format", "AXLayoutItem")))
        precondition(!P.stillMatches(title, target("Agenda", P.canvasObject, small.insetBy(dx: -5, dy: -5))))
        precondition(!P.stillMatches(labeled, target("Agenda", P.canvasObject, id: "slide2-object4")))
        precondition(!P.stillMatches(title, target(" ")))
        precondition(!P.stillMatches(title, target("Agenda", P.canvasObject, .null)))
        precondition(P.canReuseQueued(labeled, labeled, sameAXObject: true))
        precondition(!P.canReuseQueued(labeled, labeled, sameAXObject: false)) // identical title + frame is not identity
        precondition(!P.canReuseQueued(title, duplicate, sameAXObject: true)) // original moved substantially

        precondition(P.unambiguous(title, in: [title, button], explicitID: true))
        precondition(!P.unambiguous(title, in: [title, duplicate], explicitID: true))
        precondition(P.unambiguous(labeled, in: [labeled, labeledOther], explicitID: true))
        precondition(!P.unambiguous(labeled, in: [labeled, labeledOther], explicitID: false))
        precondition(!P.unambiguous(labeled, in: [labeled, labeled], explicitID: true))
        precondition(P.coordinateIndex(at: point, from: [title, layout]) == 0)
        precondition(P.coordinateIndex(at: point, from: [title, duplicate]) == nil)
        precondition(P.coordinateIndex(at: point, from: [title, overlapping]) == nil)
        precondition(P.coordinateIndex(at: point, from: [layout]) == nil)
        precondition(P.coordinateIndex(at: CGPoint(x: CGFloat.nan, y: 1), from: [title]) == nil)

        func route(_ t: P.Target, id: Bool = true, select: Bool = false, focus: Bool = false, press: Bool = false,
                   menu: Bool = false, canObserve: Bool = false, enabled: Bool = true,
                   risky: Bool = false, changing: Bool = false) -> P.Route? {
            P.route(for: t, window: window, explicitID: id, changing: changing, enabled: enabled, risky: risky,
                    select: select, focus: focus, press: press, showMenu: menu, observableSelection: canObserve)
        }
        let fixtures: [(P.Route?, P.Route?)] = [
            (route(button, press: true), .press),
            (route(field, focus: true, press: true), .focus),
            (route(target("Slide 3", "AXRow"), select: true, menu: true), .select),
            (route(target("Slide 3", "AXRow"), menu: true), nil),
            (route(menu, press: true), .press),
            (route(menu, menu: true), .showMenu),
            (route(labeled, select: true, press: true, canObserve: true), .select),
            (route(title, id: false, select: true, canObserve: true), .select),
            (route(title, canObserve: true), .pairedClick),
            (route(title, id: false, canObserve: true), .pairedClick),
            (route(title), nil),
            (route(title, press: true), nil),
            (route(title, select: true, changing: true), nil),
            (route(layout, press: true, canObserve: true), nil),
            (route(broad, canObserve: true), nil),
            (route(broad, id: false, select: true, canObserve: true), nil),
            (route(button), nil),
            (route(menu, canObserve: true), nil),
            (route(button, press: true, enabled: false), nil),
            (route(button, press: true, risky: true), nil)
        ]
        precondition(fixtures.allSatisfy { $0.0 == $0.1 })
        precondition(P.isBroadSelection("Select All") && P.isBroadSelection("全選") && P.isBroadSelection("すべてを選択"))
        precondition(!P.isBroadSelection("Select the Agenda text box"))

        let fakeDelivery = true
        precondition(!P.confirmed(.pairedClick, role: P.canvasObject, dispatched: fakeDelivery, observed: false))
        precondition(P.confirmed(.pairedClick, role: P.canvasObject, dispatched: fakeDelivery, observed: true))
        precondition(!P.confirmed(.select, role: P.canvasObject, dispatched: fakeDelivery, observed: false))
        precondition(!P.confirmed(.press, role: P.canvasObject, dispatched: fakeDelivery, observed: false))
        precondition(P.confirmed(.press, role: "AXButton", dispatched: true, observed: false))
        precondition(!P.confirmed(.press, role: "AXButton", dispatched: false, observed: true))

        var attempts = P.Attempts()
        func attempt(_ t: P.Target, window: UInt32 = 4, evidence: String = "unselected") -> P.Attempt {
            .init(pid: 77, window: window, target: t, evidence: evidence)
        }
        precondition(attempts.insert(attempt(title)))
        precondition(attempts.insert(attempt(button))) // another route in between doesn't reset the failure record
        precondition(!attempts.insert(attempt(target("Agenda", P.canvasObject, small.offsetBy(dx: 4, dy: 3)))))
        precondition(attempts.insert(attempt(title, window: 8)))
        precondition(attempts.insert(attempt(title, evidence: "selected")))
        precondition(attempts.insert(attempt(duplicate))) // a different verified object/location, subject to ambiguity check
        attempts.forgetConfirmed(attempt(button)) // screen changed after the verified AX action
        precondition(attempts.insert(attempt(button)))
        let permit = P.Permit()
        precondition(permit.isAllowed)
        permit.cancel()
        precondition(!permit.isAllowed)

        let semantic = fixtures.filter { $0.0 != nil && $0.0 != .pairedClick }.count
        let coordinate = fixtures.filter { $0.0 == .pairedClick }.count
        let rejected = fixtures.filter { $0.0 == nil }.count
        print("PASS: \(fixtures.count) expected route choices (AX \(semantic), scoped pair \(coordinate), blocked \(rejected)); interleaved/jitter repeats blocked and dispatch \u{2260} selection.")
    }
}
