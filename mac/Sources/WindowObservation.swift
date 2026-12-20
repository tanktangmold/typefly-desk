import AppKit
import AVFoundation
import CoreImage
import CoreMedia
import CoreVideo
import ScreenCaptureKit
import Foundation

/// One named window and its newest frame. No files, network, audio or input events.
struct ObservedWindow: Equatable { let id: CGWindowID; let pid: pid_t; var documentTitle: String? = nil }
struct ObservationStamp: Equatable { let session: UUID; let revision: UInt64 }

final class WindowFrames: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    enum Failure: Error { case permission, scopeChanged, unavailable }
    static let shared = WindowFrames()
    static let changed = Notification.Name("Typefly.WindowObservationStateChanged")
    private let lock = NSLock(), queue = DispatchQueue(label: "com.tank.Typefly.Guide.live-window", qos: .utility)
    private var session: UUID?, target: ObservedWindow?, activeStream: SCStream?
    private var deadline: Double = 0, lastPTS: Double = -1
    private var frame: CVPixelBuffer?, digest: Int?, revision: UInt64 = 0
    private var monitor: Timer?
    private let ctx = CIContext(options: [.cacheIntermediates: false])
    private static var now: Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds }
    var active: Bool { lock.withLock { session != nil } }
    var observed: ObservedWindow? { lock.withLock { target } }

    private func announce() {
        DispatchQueue.main.async { NotificationCenter.default.post(name: Self.changed, object: self) }
    }
    /// Revoke synchronously before the OS tears down the stream.
    func stop() { stop(ifSession: nil) }
    private func stop(ifSession expected: UUID?) {
        let result: (Bool, SCStream?, Timer?) = lock.withLock {
            guard session != nil, expected == nil || session == expected else { return (false, nil, nil) }
            let old = activeStream, tick = monitor
            session = nil; target = nil; frame = nil; digest = nil; revision = 0
            deadline = 0; lastPTS = -1; activeStream = nil; monitor = nil
            return (true, old, tick)
        }
        guard result.0 else { return }
        DispatchQueue.main.async { result.2?.invalidate() }
        if let old = result.1 { Task { try? await old.stopCapture() } }
        announce()
    }

    /// Never revive a cancelled permission/discovery request; do not follow window changes.
    @MainActor func begin(_ scope: ObservedWindow, allowed: @escaping @MainActor () -> Bool) async throws {
        stop()
        guard CGPreflightScreenCaptureAccess() else { throw Failure.permission }
        guard allowed() else { throw Failure.scopeChanged }
        let key = UUID()
        lock.withLock { session = key; target = scope; deadline = Self.now + 120 }
        announce()
        let tick = Timer(timeInterval: 0.20, repeats: true) { [weak self] t in
            Task { @MainActor in
                guard let self, self.lock.withLock({ self.session == key }) else { t.invalidate(); return }
                if !(allowed() && self.lock.withLock({ Self.now < self.deadline }) && CGPreflightScreenCaptureAccess()) {
                    self.stop(ifSession: key)
                }
            }
        }
        lock.withLock { monitor = tick }; RunLoop.main.add(tick, forMode: .common)
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            guard allowed(), lock.withLock({ session == key }),
                  let w = content.windows.first(where: { $0.windowID == scope.id && $0.owningApplication?.processID == scope.pid }),
                  w.windowLayer == 0, w.frame.width > 8, w.frame.height > 8 else { throw Failure.scopeChanged }
            let filter = SCContentFilter(desktopIndependentWindow: w)
            let config = SCStreamConfiguration()
            let ratio = min(CGFloat(filter.pointPixelScale), 1280 / max(w.frame.width, w.frame.height))
            config.width = max(2, Int(w.frame.width * ratio) / 2 * 2)
            config.height = max(2, Int(w.frame.height * ratio) / 2 * 2)
            config.minimumFrameInterval = CMTime(value: 1, timescale: 4)
            config.queueDepth = 3; config.pixelFormat = kCVPixelFormatType_32BGRA
            config.showsCursor = false; config.ignoreShadowsSingleWindow = true
            config.capturesAudio = false; config.captureMicrophone = false; config.includeChildWindows = false
            let stream = SCStream(filter: filter, configuration: config, delegate: self)
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
            guard lock.withLock({ if session == key { activeStream = stream; return true }; return false }) else { throw Failure.scopeChanged }
            try await stream.startCapture()
            guard allowed(), lock.withLock({ session == key }) else {
                try? await stream.stopCapture(); throw Failure.scopeChanged
            }
        } catch { stop(ifSession: key); throw error }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        if let key = lock.withLock({ activeStream === stream ? session : nil }) { stop(ifSession: key) }
    }
    func stream(_ stream: SCStream, didOutputSampleBuffer b: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, b.isValid, let key = lock.withLock({ activeStream === stream ? session : nil }) else { return }
        guard let rows = CMSampleBufferGetSampleAttachmentsArray(b, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = (rows.first?[.status] as? NSNumber)?.intValue,
              let status = SCFrameStatus(rawValue: raw) else { stop(ifSession: key); return }
        // Blank/suspended/stopped surfaces must not be treated as the previous frame.
        if status == .started || status == .blank {
            lock.withLock { if session == key { frame = nil; digest = nil; lastPTS = -1; revision &+= 1 } }
            return
        }
        if status != .complete && status != .idle { stop(ifSession: key); return }
        let pts = CMSampleBufferGetPresentationTimeStamp(b).seconds
        guard pts.isFinite, Self.now - pts >= -0.05, Self.now - pts <= 1 else { return }
        if status == .idle {
            lock.withLock { if session == key, frame != nil, pts >= lastPTS, Self.now < deadline { lastPTS = pts } }
            return
        }
        guard let pixels = CMSampleBufferGetImageBuffer(b),
              let value = Self.signature(pixels) else { stop(ifSession: key); return }
        lock.withLock {
            guard session == key, activeStream === stream, pts >= lastPTS, Self.now < deadline else { return }
            if frame == nil || digest != value { revision &+= 1 }
            digest = value; frame = pixels; lastPTS = pts
        }
    }

    /// A change veto, not proof that a particular target is safe to click. No pixel hash is logged.
    private static func signature(_ pixels: CVPixelBuffer) -> Int? {
        guard CVPixelBufferGetPixelFormatType(pixels) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(pixels, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        guard let row0 = CVPixelBufferGetBaseAddress(pixels) else { return nil }
        let w = CVPixelBufferGetWidth(pixels), h = CVPixelBufferGetHeight(pixels), stride = CVPixelBufferGetBytesPerRow(pixels)
        guard (1...1280).contains(w), (1...1280).contains(h), stride >= w * 4 else { return nil }
        var hasher = Hasher(); hasher.combine(w); hasher.combine(h)
        for row in 0..<h { hasher.combine(bytes: UnsafeRawBufferPointer(start: row0.advanced(by: row * stride), count: w * 4)) }
        return hasher.finalize()
    }

    private func fresh(_ scope: ObservedWindow, now: Double) -> ObservationStamp? {
        guard scope == target, let key = session, now < deadline, lastPTS >= 0,
              (0...1).contains(now - lastPTS), frame != nil else { return nil }
        return ObservationStamp(session: key, revision: revision)
    }
    func stamp(for scope: ObservedWindow) -> ObservationStamp? { lock.withLock { fresh(scope, now: Self.now) } }
    func image(for scope: ObservedWindow) -> (CGImage, ObservationStamp)? {
        guard let pair: (CVPixelBuffer, ObservationStamp) = lock.withLock({
            guard let token = fresh(scope, now: Self.now), let b = frame else { return nil }
            return (b, token)
        }) else { return nil }
        let ci = CIImage(cvPixelBuffer: pair.0)
        guard let image = ctx.createCGImage(ci, from: ci.extent), stamp(for: scope) == pair.1 else { return nil }
        return (image, pair.1)
    }
}
