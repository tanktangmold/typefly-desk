// Run with: zsh Tests/freefall-test.sh. No screen capture, input events, credentials, or network.
// TYPEFLY_BASELINE can also be compiled against the unmodified 0.9.19 Sources directory.
import AppKit
import CoreText
#if TYPEFLY_TEST_MODULE
@testable import TypeflyGuide
#endif

@main @MainActor
struct FreefallTests {
    static var checks = 0, failures = 0

    static func check(_ ok: Bool, _ name: String) {
        checks += 1
        if !ok { failures += 1; print("FAIL: \(name)") }
    }

    // Simulate a second monitor left of the main display, including a nonzero top offset.
    // Retina source 1920x1080, in-screen 960x540 points, model image 640x360 pixels.
    static func fixture(_ text: String = "Inventory 31415") -> GuideShot {
        let ctx = CGContext(data: nil, width: 1920, height: 1080, bitsPerComponent: 8,
                            bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 1920, height: 1080))
        let font = CTFontCreateWithName("Helvetica" as CFString, 48, nil)
        for (index, value) in [text, "Search", "Settings", "Cancel", "Save"].enumerated() {
            ctx.textPosition = CGPoint(x: 116, y: 935 - 125 * index)
            CTLineDraw(CTLineCreateWithAttributedString(
                NSAttributedString(string: value, attributes: [.font: font])), ctx)
        }
        return GuideShot(image: ctx.makeImage()!,
                         screenFrame: CGRect(x: -1024, y: WindowList.mainHeight - 588, width: 960, height: 540),
                         aiImage: Data(), aiSize: CGSize(width: 640, height: 360), scale: 2)
    }

    static func button(_ id: Int, _ name: String, _ row: Int, kind: String = "button", state: String = "") -> ScreenItem {
        ScreenItem(id: id, kind: kind, name: name,
                   frame: CGRect(x: -964, y: 78 + row * 60, width: 150, height: 36), state: state)
    }

    static func targetTests(_ shot: GuideShot) {
        let controls = [button(17, "设置", 0), button(3, "Save", 1), button(29, "保存", 2),
                        button(0, "検索", 3), button(41, "取消", 4), button(6, "Help", 5)]
        func parsed(_ x: Int, _ y: Int, id: Int = -1, kind: String = "open", mode: GuideMode = .point,
                    done: Bool = false) -> GuideStep {
            let answer: [String: Any] = ["kind": kind, "target_id": id, "x": x, "y": y, "done": done, "say": "Use this"]
            #if TYPEFLY_BASELINE
            return GuideBrain.parse(answer, shot: shot, texts: [], items: controls)
            #else
            return GuideBrain.parse(answer, shot: shot, texts: [], items: controls, mode: mode)
            #endif
        }
        var named = 0, inside = 0
        for (index, expected) in controls.enumerated() {
            // Deliberately off-center, but inside the unique button. No target_id supplied by the model.
            let step = parsed(64, 32 + 40 * index)
            if let frame = step.target, expected.appKitFrame.contains(CGPoint(x: frame.midX, y: frame.midY)) { inside += 1 }
            if step.item?.id == expected.id && step.targetText == expected.name && step.target == expected.appKitFrame { named += 1 }
        }
        print("GuideBrain.parse: center inside correct control \(inside)/\(controls.count); exact id+label+frame \(named)/\(controls.count)")
        check(inside == controls.count, "point placement")
        #if !TYPEFLY_BASELINE
        check(named == controls.count, "coordinate-only point mode snaps to exact control")
        #endif
        check(parsed(64, 32, id: 0).item?.id == 0, "explicit target ID wins, including ID zero")
        check(parsed(64, 32, id: 999).item == nil, "unknown explicit ID not reassigned")
        check(parsed(64, 32, mode: .together).item == nil, "no redirect in together mode")
        check(parsed(64, 32, mode: .goal).item == nil, "no redirect in goal mode")
        check(parsed(64, 32, kind: "change").item == nil, "changes never redirected")
        check(parsed(64, 32, done: true).item == nil, "completed steps never redirected")
        check(parsed(611, 222).item == nil && parsed(642, 360).target == nil, "no nearby or off-image guess")

        #if !TYPEFLY_BASELINE
        let single = controls[0]
        for (request, expected) in [("点一下「设置」", 17), ("点击设置", 17), ("Where is Save?", 3), ("保存はどこ？", 29)] {
            let hit = FreefallGrounding.directItem(goal: request, items: controls)
            check(hit?.id == expected, "exact lookup: \(request)")
            if let hit {
                let step = FreefallGrounding.pointStep(item: hit)
                check(step.target == hit.appKitFrame && step.kind == nil && step.openURL == nil && step.command.isEmpty &&
                      step.text.isEmpty && step.key.isEmpty && step.then.isEmpty, "guidance cannot execute: \(request)")
            }
        }
        let duplicate = button(45, "设置", 6)
        check(FreefallGrounding.directItem(goal: "点击设置", items: controls + [duplicate]) == nil, "duplicate labels")
        check(FreefallGrounding.directItem(goal: "点击设置然后选择帮助", items: controls) == nil, "multiple actions")
        check(FreefallGrounding.directItem(goal: "点击设", items: controls) == nil, "partial target")
        check(FreefallGrounding.directItem(goal: "不要点击设置", items: controls) == nil, "negated request")
        for bad in [button(48, "设置", 0, kind: "text (OCR)"), button(49, "设置", 0, state: "disabled"),
                    button(50, "设置", 0, kind: "password box"), button(51, "密码", 0), button(52, "设置", 0, kind: "text")] {
            check(FreefallGrounding.directItem(goal: "点击" + bad.name, items: [bad]) == nil, "not a usable target: \(bad.id)")
            check(FreefallGrounding.snappedItem(x: 64, y: 32, shot: shot, items: [bad]) == nil, "not a snap target: \(bad.id)")
        }
        for name in ["付款", "送信", "Delete", "提交", "购买"] {
            check(FreefallGrounding.directItem(goal: "点击" + name, items: [button(15, name, 0)]) == nil, "risky label: \(name)")
        }
        check(FreefallGrounding.snappedItem(x: 64, y: 32, shot: shot, items: [single, button(18, "B", 0)]) == nil, "equal-area overlap")
        check(FreefallGrounding.snappedItem(x: .nan, y: 32, shot: shot, items: controls) == nil, "non-finite x")
        #endif
    }

    static func benchmark(_ frame: GuideShot) async {
        // Same real read path as the guide after capture. Disable automation and AX for this test.
        AutoClick.pretendNotAllowed = true
        ScreenGuide.fakeActions = true
        let other = fixture("Inventory 92653")
        func read(_ shot: GuideShot) async -> [FoundText] {
            await ScreenGuide.readScreen(shot, window: nil).0
        }
        func ms(_ start: UInt64) -> Double { Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000 }
        func stats(_ values: [Double]) -> String {
            let sorted = values.sorted()
            let p50 = (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
            let p95 = sorted[Int(ceil(0.95 * Double(sorted.count))) - 1]
            return String(format: "n=%d p50=%.2f ms p95=%.2f ms", sorted.count, p50, p95)
        }
        func same(_ l: [FoundText], _ r: [FoundText]) -> Bool {
            l.count == r.count && zip(l, r).allSatisfy { $0.id == $1.id && $0.text == $1.text && $0.box == $1.box }
        }
        let reference = await read(frame)
        let changed = await read(other)
        check(reference.contains { $0.text.contains("31415") } && changed.contains { $0.text.contains("92653") },
              "Vision read both different rendered numbers")
        guard !reference.isEmpty, !changed.isEmpty else { return }
        var uncached: [Double] = []
        #if !TYPEFLY_BASELINE
        let cache = FreefallOCRCache()
        func cached(_ shot: GuideShot) async -> [FoundText] {
            await ScreenGuide.readScreen(shot, window: nil, cache: cache).0
        }
        let first = await cached(frame)
        check(same(first, reference), "initial OCR result")
        var hits: [Double] = []
        #endif
        for _ in 0..<20 {
            let start = DispatchTime.now().uptimeNanoseconds
            let a = await read(frame)
            uncached.append(ms(start))
            check(same(a, reference), "uncached OCR text, ids and boxes")
            #if !TYPEFLY_BASELINE
            let start2 = DispatchTime.now().uptimeNanoseconds
            let b = await cached(frame)
            hits.append(ms(start2))
            check(same(b, a), "cached OCR identical to uncached")
            #endif
        }
        print("ScreenGuide.readScreen, synthetic 1920x1080, OCR only, unchanged, no AX/AI. Uncached: " + stats(uncached))
        #if !TYPEFLY_BASELINE
        print("Cached: " + stats(hits))
        let updated = await cached(other)
        check(same(updated, changed) && !same(updated, reference), "changed pixels invalidate OCR")
        let back = await cached(frame)
        check(same(back, reference), "restore original pixels")
        #endif
    }

    #if !TYPEFLY_BASELINE

    // Construct the same guide panel as the app, but never present it or register a shortcut.
    static func panelTests() {
        let panel = GuidePanel()
        func button(_ view: NSView) -> NSButton? {
            if let b = view as? NSButton, b.attributedTitle.string.contains("Freefall") { return b }
            for child in (view as? NSStackView)?.arrangedSubviews ?? view.subviews {
                if let b = button(child) { return b }
            }
            return nil
        }
        panel.setMode(.point)
        guard let root = panel.contentView, let option = button(root) else {
            check(false, "Freefall option in GuidePanel"); return
        }
        check(!option.isHidden && option.action != nil && option.target === panel, "point mode offers settings")
        let enabled = FreefallGuide.configuredProvider != nil
        check(panel.footnoteText.contains("Freefall") == enabled, "provider status is visible only when enabled")
        if enabled { check(panel.footnoteTipForTest.contains("云端"), "potential forwarding disclosure") }
        panel.asked = true
        check(option.isHidden, "no configuration changes during active request")
        panel.asked = false
        check(!option.isHidden, "point mode before question restored")
        for mode in [GuideMode.goal, .together] {
            panel.setMode(mode)
            check(option.isHidden && !panel.footnoteText.contains("Freefall"), "no Freefall control for \(mode.name)")
        }
        check(!panel.isVisible, "offscreen fixture")
    }

    static func command(_ line: String = "point #1 \"Search\"", id: String = "c1",
                        override: [String: Any] = [:]) -> [String: Any] {
        var c: [String: Any] = ["cmd_id": id, "mode": "guide", "frame_seq": 1, "line": line]
        if line.hasPrefix("point #") { c["element"] = ["table": "t1", "n": 1] }
        return c.merging(override, uniquingKeysWith: { _, new in new })
    }

    static func previewTests() {
        func fresh() -> FreefallGuide.Preview { .init(width: 200, height: 100, ids: [1: 0]) }
        var a = fresh()
        check(a.accept(command()) && a.itemID == 0, "Freefall #1 maps to Typefly ID 0")
        check(!a.accept(command("say \"Replay\"")), "do not replay cmd_id")
        var b = fresh()
        let pixel = command("point 40 30 \"Search\"", override: ["target": ["x": 40, "y": 30]])
        check(b.accept(pixel) && b.point == CGPoint(x: 40, y: 30), "pixel target")
        var c = fresh()
        check(c.accept(command("say \"前往商品\"")) && c.speech.contains("前往商品"), "single spoken hint")
        let rejected: [[String: Any]] = [
            command(id: ""), command(id: String(repeating: "a", count: 129)),
            command(override: ["mode": "act"]), command(override: ["frame_seq": 2]),
            command(override: ["frame_seq": true]), command(override: ["seq": 2]), command(override: ["image": "fake"]),
            command(override: ["element": ["table": "t0", "n": 1]]),
            command(override: ["element": ["table": "t1", "n": 2]]),
            command("point #2 \"Search\"", override: ["element": ["table": "t1", "n": 2]]),
            command("point 40 30 \"Search\"", override: ["target": ["x": 41, "y": 30]]),
            command("point 200 30 \"Search\"", override: ["target": ["x": 200, "y": 30]]),
            command("point 40 100 \"Search\"", override: ["target": ["x": 40, "y": 100]]),
            command("point #1 \"Search\"\nclick #1"), command("point #1; click #1"),
            command("click #1"), command("press Return"), command("type \"test\""),
            command("open https://example.invalid/"), command("say \"Search\"\npress Return")
        ]
        for (i, row) in rejected.enumerated() {
            var p = fresh()
            check(!p.accept(row), "reject malformed, stale or active command #\(i)")
        }
        for good in ["ollama:qwen3-vl:8b", "openrouter:vendor/model"] {
            check(FreefallGuide.validProvider(good) == good, "accept explicit provider: \(good)")
        }
        for bad in ["", "openai:sk-proj-abcdefghi", "ollama:", "ollama:http://localhost", "ollama:a b", "codex:test", "fake:model"] {
            check(FreefallGuide.validProvider(bad) == nil, "reject invalid provider: \(bad)")
        }
        let controls = [button(0, "Search", 0)]
        check(FreefallGuide.canShare(goal: "Search", items: controls), "ordinary synthetic controls")
        check(!FreefallGuide.canShare(goal: "Search", items: []), "no items to inspect")
        check(!FreefallGuide.canShare(goal: "Search", items: controls + [button(1, "", 2, kind: "password box")]), "password field")
        check(!FreefallGuide.canShare(goal: "填写验证码", items: controls), "secret in ask")
        check(!FreefallGuide.canShare(goal: "ＰＡＳＳＷＯＲＤ", items: controls), "wide characters in secret")
        check(!FreefallGuide.canShare(goal: "API key", items: controls), "secret key field")
        check(!FreefallGuide.canShare(goal: "Search", items: controls + [button(2, "パスワード", 3)]), "secret in screen label")
    }

    static func exchangeTests() async throws {
        typealias Wire = URLSessionWebSocketTask.Message
        func message(_ type: String, _ data: [String: Any]) throws -> Wire {
            let raw = try JSONSerialization.data(withJSONObject: ["type": type, "session": "s1", "data": data])
            return .string(String(decoding: raw, as: UTF8.self))
        }
        func run(provider: String = "ollama:qwen", decider: String = "local", current: Bool = true,
                 commands: [[String: Any]]) async throws -> (FreefallGuide.Preview?, [Wire]) {
            var inbound = [
                try message("session.created", ["session": "s1", "brain": "freefall/0.2", "provider": provider, "decider": decider]),
                try message("computer.commands", ["cmds": commands])
            ]
            var outbound = [Wire]()
            let result = try await FreefallGuide.exchange(
                provider: "ollama:qwen", app: "Fixture", question: "Search",
                jpeg: Data([0xff, 0xd8, 0xff, 0xd9]), width: 200, height: 100,
                rows: [["n": 1, "role": "button", "title": "Search", "x": 0, "y": 0, "w": 20, "h": 20]],
                ids: [1: 0], stillCurrent: { current },
                send: { outbound.append($0) },
                receive: {
                    guard !inbound.isEmpty else { throw URLError(.badServerResponse) }
                    return inbound.removeFirst()
                })
            return (result, outbound)
        }
        let safe = [command("say \"Search\"", id: "c0"), command()]
        let (result, outgoing) = try await run(commands: safe)
        check(result?.itemID == 0 && result?.speech.contains("Search") == true, "mock local exchange maps exact control")
        let types: [String] = try outgoing.map { packet in
            switch packet {
            case .string(let text):
                let object = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
                return object?["type"] as? String ?? "invalid"
            case .data(let frame):
                check(frame.count == 17 && frame.first == 1 && Array(frame.suffix(8)) == [0, 0, 0, 1, 255, 216, 255, 217],
                      "JPEG media header and frame sequence")
                return "jpeg"
            @unknown default: return "invalid"
            }
        }
        check(types == ["session.create", "jpeg", "media.frame.meta", "ax.elements", "input.text.append", "computer.command.results"],
              "event sequence and receipt")
        for (reason, provider, decider, current) in [
            ("wrong provider", "ollama:other", "local", true), ("remote", "ollama:qwen", "cloud", true),
            ("window changed", "ollama:qwen", "local", false)
        ] {
            let (preview, sent) = try await run(provider: provider, decider: decider, current: current, commands: safe)
            check(preview == nil && sent.count <= 1, "stop before image for \(reason)")
        }
        let (bad, _) = try await run(commands: [command("click #1")])
        check(bad == nil, "active command ends exchange without step")
        let (mixed, _) = try await run(commands: safe + [command("click #1", id: "c2")])
        check(mixed == nil, "reject entire batch containing an executable command")
    }

    static func cacheTests(_ shot: GuideShot) async {
        let cache = FreefallOCRCache(), alternate = fixture("Inventory 92653")
        let known = [FoundText(id: 7, text: "stable", box: CGRect(x: 0.10, y: 0.12, width: 0.20, height: 0.18))]
        let _ = await cache.find(in: shot.image, upscale: false) { known }
        let hit = await cache.find(in: fixture().image, upscale: false) { [] }
        check(hit.first?.id == 7, "different CGImage object with identical pixels hits")
        let empty = await cache.find(in: shot.image, upscale: true) { [] }
        check(empty.isEmpty, "no cross-upscale cache")
        let retry = await cache.find(in: shot.image, upscale: true) { known }
        check(retry.first?.id == 7, "empty result is not cached")
        let different = await cache.find(in: alternate.image, upscale: true) { [] }
        check(different.isEmpty, "changed amount invalidates")
        let previous = await cache.find(in: shot.image, upscale: true) { [] }
        check(previous.isEmpty, "only the latest frame is retained")
        let fresh = FreefallOCRCache()
        let _ = await cache.find(in: shot.image, upscale: false) { known }
        let another = await fresh.find(in: shot.image, upscale: false) { [] }
        check(another.isEmpty, "task-local cache")
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await cache.find(in: shot.image, upscale: false) { known }
        }
        check(await cancelled.value.isEmpty, "cancellation never returns stale text")
    }
    #endif
    static func main() async {
        setvbuf(stdout, nil, _IOLBF, 0)
        HostAI.blockedForTest = true
        HostAI.searchForTest = false
        let frame = fixture()
        targetTests(frame)
        #if !TYPEFLY_BASELINE
        Asked.follow("Please permanently delete these files", full: true)
        for label in ["Delete permanently", "Empty Recycle Bin", "永久删除", "完全に削除"] {
            check(GuideStep.requiresManualReview(label) && GuideStep.isRisky(label), "Keep irreversible action manual: \(label)")
        }
        check(!GuideStep.requiresManualReview("Open Trash"), "Opening Trash is not permanent deletion")
        Asked.reset()
        for command in ["Stop!", "请先停", "一旦、待って", "pause", "等一下", "停一下", "等等", "等一等", "wait"] {
            let shouldPause = command != "一旦、待って"
            check(TalkWords.earlyPause(command) == shouldPause, "Partial voice pause allowlist: \(command)")
        }
        for command in ["continue", "cancel", "听", "stop sharing", "暂停共享", "等待上传", "wait for the image", "点击等待按钮"] {
            check(!TalkWords.earlyPause(command), "Do not execute partial speech: \(command)")
        }
        previewTests()
        do { try await exchangeTests() } catch { check(false, "synthetic wire protocol failed: \(error)") }
        await cacheTests(frame)
        #endif
        if !CommandLine.arguments.contains("--skip-vision") { await benchmark(frame) }
        #if !TYPEFLY_BASELINE
        NSApplication.shared.setActivationPolicy(.prohibited)
        panelTests()
        #endif
        check(GuideBrain.requestsForTest == 0, "offline: no model requests")
        print("Freefall: \(checks) checks, \(failures) failures")
        if failures != 0 { exit(1) }
    }
}
