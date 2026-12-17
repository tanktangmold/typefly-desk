import AppKit

// MARK: - 语音图标（0.13.0）：一眼看出「在听」「听到你了」「在想」「在说」
//
// 以前是一个红色的话筒：一直不动，分不出它有没有听到你，红色也像出错了。现在是五根小竖条：
// - 在听、你没说话：紫蓝色，小点轻轻起伏
// - 听到你了：竖条跟着你的声音高低跳，外面有一圈光
// - 在想、在做：一道亮光从左往右走
// - 它在说话：换成绿色，竖条跟着它说的每个词跳
// 提问框里和收起来的小条上是同一个样子。

enum VoiceLook: String { case off, waiting, hearing, thinking, speaking }

/// 现在是哪个样子、声音多大（提问框和小条都看它）
final class VoiceLight {
    nonisolated(unsafe) static let shared = VoiceLight()
    var listening = false
    var busy = false
    private var mic: CGFloat = 0, micAt = Date.distantPast, loudAt = Date.distantPast
    private var wordAt = Date.distantPast
    /// 看样子、测试用：固定成这个样子
    var lookForTest: VoiceLook?

    func heard(_ level: CGFloat) {
        mic = max(0, min(1, level))
        micAt = Date()
        if mic > 0.35 { loudAt = micAt }
    }
    /// 听写出了新的字：一定是你在说
    func heardWords() { loudAt = Date() }
    /// 它又说出一个词
    func spokeWord() { wordAt = Date() }

    var look: VoiceLook {
        if let l = lookForTest { return l }
        if Speaker.shared.speaking { return .speaking }
        guard listening else { return .off }
        if Date().timeIntervalSince(loudAt) < 0.45 { return .hearing }
        return busy ? .thinking : .waiting
    }

    /// 0…1：竖条该跳多高
    var level: CGFloat {
        let now = Date()
        switch look {
        case .hearing: return now.timeIntervalSince(micAt) < 0.3 ? max(0.25, mic) : 0.25
        case .speaking: return 0.35 + 0.65 * max(0, 1 - CGFloat(now.timeIntervalSince(wordAt)) / 0.32)
        default: return 0
        }
    }
}

/// 一次动画的状态：高低变化是平滑的，不一跳一跳
struct VoiceWave {
    private var smooth: CGFloat = 0
    private var last = Date()
    private let began = Date()
    private(set) var bars: [CGFloat] = Array(repeating: 0, count: 5)
    private(set) var alphas: [CGFloat] = Array(repeating: 1, count: 5)
    private(set) var glow: CGFloat = 0

    mutating func step(_ look: VoiceLook, level: CGFloat, still: Bool) {
        let now = Date(), dt = CGFloat(min(0.1, now.timeIntervalSince(last)))
        last = now
        let t = CGFloat(now.timeIntervalSince(began))
        // 上去快、下来慢
        smooth += (level - smooth) * min(1, dt * (level > smooth ? 26 : 9))
        glow = look == .hearing || look == .speaking ? smooth : 0
        let shape: [CGFloat] = [0.5, 0.82, 1, 0.82, 0.5]
        let speed: [CGFloat] = [7.1, 9.3, 8.2, 10.4, 6.6]
        for i in 0..<5 {
            let x = CGFloat(i)
            switch look {
            case .hearing, .speaking:
                let wave = still ? 0.8 : 0.62 + 0.38 * sin(t * speed[i] + x * 1.7)
                bars[i] = 0.1 + 0.9 * smooth * shape[i] * wave
                alphas[i] = 1
            case .thinking:
                let p = still ? 0.5 : (t * 1.1).truncatingRemainder(dividingBy: 1) * 7 - 1
                let near = max(0, 1 - abs(p - x) / 1.6)
                bars[i] = 0.12 + 0.3 * near
                alphas[i] = 0.5 + 0.5 * near
            case .waiting:
                bars[i] = still ? 0.12 : 0.12 + 0.1 * (0.5 + 0.5 * sin(t * 2.4 - x * 0.8))
                alphas[i] = 0.95
            case .off:
                bars[i] = 0
            }
        }
    }
}

enum VoicePaint {
    private static func colors(_ look: VoiceLook) -> (NSColor, NSColor) {
        look == .speaking ? (GuideTheme.hex(0x0CA99A), GuideTheme.hex(0x2EBD62)) : (GuideTheme.hex(0x7A5AF8), GuideTheme.hex(0x2F80F6))
    }
    /// 外面那圈光是什么颜色
    static func glow(_ look: VoiceLook) -> NSColor { look == .speaking ? colors(look).1 : colors(look).0 }

    static func draw(_ look: VoiceLook, _ wave: VoiceWave, in r: NSRect, pressed: Bool = false) {
        let path = NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2)
        let (a, b) = colors(look)
        NSGradient(starting: a, ending: b)?.draw(in: path, angle: -35)
        if pressed { NSColor.black.withAlphaComponent(0.14).setFill(); path.fill() }
        let w = round(r.height / 10 * 2) / 2, gap = w * 0.95
        let total = 5 * w + 4 * gap, top = r.height * 0.62
        var x = r.midX - total / 2
        for i in 0..<5 {
            let h = max(w, top * wave.bars[i])
            NSColor.white.withAlphaComponent(wave.alphas[i]).setFill()
            NSBezierPath(roundedRect: NSRect(x: x, y: r.midY - h / 2, width: w, height: h), xRadius: w / 2, yRadius: w / 2).fill()
            x += w + gap
        }
    }
}

/// 让一个 view 在有动静的时候一直重画（停下来就不占 CPU）
final class VoiceTicker {
    private var timer: Timer?
    private let tick: () -> Void
    init(_ tick: @escaping () -> Void) { self.tick = tick }
    deinit { timer?.invalidate() }
    static var still: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    func run(_ on: Bool) {
        guard on != (timer != nil) else { return }
        timer?.invalidate()
        timer = nil
        guard on else { return }
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
}

/// 提问框里的语音按钮：没在听是灰色话筒，在听是会动的声波
final class VoiceOrb: NSButton {
    static let size = NSSize(width: 46, height: 30)
    private var wave = VoiceWave()
    private var shown = VoiceLook.off
    private lazy var ticker = VoiceTicker { [weak self] in self?.tick() }

    override var needsPanelToBecomeKey: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var intrinsicContentSize: NSSize { Self.size }
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }

    /// 在听、在说变了：开始动、停下来
    func refresh() {
        ticker.run(VoiceLight.shared.look != .off && window != nil)
        tick()
    }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); refresh() }

    private func tick() {
        let look = VoiceLight.shared.look
        wave.step(look, level: VoiceLight.shared.level, still: VoiceTicker.still)
        if look != shown {
            shown = look
            if look == .off { ticker.run(false) }
            setAccessibilityValue(Self.name(look))
        }
        if let layer {
            layer.masksToBounds = false
            layer.shadowColor = VoicePaint.glow(look).cgColor
            layer.shadowOffset = .zero
            layer.shadowRadius = 3 + 6 * wave.glow
            layer.shadowOpacity = look == .off ? 0 : Float(0.15 + 0.7 * wave.glow)
        }
        needsDisplay = true
    }

    static func name(_ look: VoiceLook) -> String {
        switch look {
        case .off: return String(localized: "没在听")
        case .waiting: return String(localized: "在听")
        case .hearing: return String(localized: "听到你说话")
        case .thinking: return String(localized: "在做，也在听")
        case .speaking: return String(localized: "正在说话")
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        // 不管格子被拉多高，都画成固定大小、居中
        let r = NSRect(x: bounds.midX - Self.size.width / 2 + 1, y: bounds.midY - Self.size.height / 2 + 1,
                       width: Self.size.width - 2, height: Self.size.height - 2)
        guard shown == .off else { VoicePaint.draw(shown, wave, in: r, pressed: isHighlighted); return }
        if isHighlighted { NSColor.black.withAlphaComponent(34 / 255).setFill(); NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2).fill() }
        guard let img = image else { return }
        let s: CGFloat = 15
        let tinted = NSImage(size: NSSize(width: s, height: s), flipped: false) { box in
            img.draw(in: box)
            GuideTheme.secondary.set()
            box.fill(using: .sourceAtop)
            return true
        }
        tinted.draw(in: NSRect(x: bounds.midX - s / 2, y: bounds.midY - s / 2, width: s, height: s))
    }
}
