import AppKit
import CoreImage
import Foundation

/// Run on a logged-in standard macOS cloud runner. Never grants permissions.
@main struct Probe {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        app.finishLaunching()
        Task { @MainActor in
            guard CGPreflightScreenCaptureAccess() else {
                print("BLOCKED: sandbox lacks Screen Recording permission; not modifying system settings"); exit(75)
            }
            let cap = WindowFrames()
            func window(_ name: String, _ color: NSColor, _ p: NSPoint) -> NSWindow {
                let w = NSWindow(contentRect: NSRect(origin: p, size: NSSize(width: 280, height: 180)), styleMask: [.titled],
                                 backing: .buffered, defer: false)
                w.title = name; w.backgroundColor = color; w.isReleasedWhenClosed = false
                w.orderFront(nil); return w
            }
            let other = window("TypeFly private decoy fixture", .green, NSPoint(x: 160,y: 140))
            let target = window("TypeFly observed fixture", .red, NSPoint(x: 50,y: 80))
            _ = other; target.makeKeyAndOrderFront(nil)
            let scope = ObservedWindow(id: CGWindowID(target.windowNumber), pid: getpid())
            let decoy = ObservedWindow(id: CGWindowID(other.windowNumber), pid: getpid())
            var authorized = true
            func rgb(_ image: CGImage) -> [UInt8] {
                var b = [UInt8](repeating: 0, count: 4)
                let box = CGRect(x: image.width/2, y: image.height/2, width: 1, height: 1)
                CIContext().render(CIImage(cgImage: image), toBitmap: &b, rowBytes: 4, bounds: box,
                                   format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
                return b
            }
            func waitFor(_ c: Int) async -> ObservationStamp? {
                for _ in 0..<50 {
                    if let (image, stamp) = cap.image(for: scope) {
                        let rgb = rgb(image)
                        if rgb[c] > 155 && rgb[(c+1)%3] < 100 && rgb[(c+2)%3] < 100 { return stamp }
                    }
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }
                return nil
            }
            do {
                try await cap.begin(scope, allowed: { authorized })
                guard let red = await waitFor(0) else { print("FAIL: no red from target"); exit(11) }
                guard cap.image(for: decoy) == nil else { print("FAIL: accepted decoy ID"); exit(12) }
                other.setFrameOrigin(NSPoint(x: 50,y: 80)); other.orderFront(nil)
                target.backgroundColor = .blue; target.displayIfNeeded()
                guard let blue = await waitFor(2), red != blue, blue.session == red.session else {
                    print("FAIL: no new blue frame or stale red stamp"); exit(13)
                }
                print("PASS: changing target seen despite overlapping separate window; red stamp cannot validate blue")
                cap.stop()
                guard !cap.active, cap.image(for: scope) == nil else { print("FAIL: frame survived stop"); exit(14) }
                target.makeKeyAndOrderFront(nil); try await cap.begin(scope, allowed: { authorized })
                guard let restarted = await waitFor(2), restarted.session != red.session else { print("FAIL: no independent new session"); exit(15) }
                authorized = false
                for _ in 0..<15 where cap.active { try? await Task.sleep(nanoseconds: 100_000_000) }
                guard !cap.active, cap.stamp(for: scope) == nil else { print("FAIL: authorization revocation ignored"); exit(16) }
                print("PASS: explicit stop, new generation, scope revocation clear frames. Native capture layer only."); exit(0)
            } catch { print("FAIL: native stream start failed: \(error)"); exit(17) }
        }
        app.run()
    }
}
