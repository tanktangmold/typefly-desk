import AppKit
import ApplicationServices
import CryptoKit

// Freefall v0.2.0 Guide 的元素表 / 像素落点原则（出处见 ../FREEFALL.md）。
// 只为「指给我看」做定位。这里绝不执行点击、填写、打开链接或运行命令。
enum FreefallGrounding {
    // 不模糊匹配：不把“保存为”当成“保存”，也不因大小写、全半角、隐藏方向符而选错。
    static func normalized(_ s: String) -> String {
        let clean = String(s.unicodeScalars.filter { $0.properties.generalCategory != .format })
        return clean.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    // 完整的一句话才走本机捷径。报价、翻译、复合目标、问操作方法都由原来的向导判断。
    private static let locate = try! NSRegularExpression(pattern:
        #"^(?:(?:请|請)?(?:点击|點擊|点一下|點一下|点|點|指给我看|指給我看|帮我找一下|幫我找一下|帮我找到|幫我找到|帮我找|幫我找|找到|找一下|找|打开|打開|where is |where's |show me |find |click |open )\s*(.{1,60}?)|(.{1,60}?)\s*(?:在哪儿|在哪里|在哪裡|在哪|在什么位置|在什麼位置|はどこですか|はどこ|を探して|をクリック))[?？。!！.]?$"#)
    private static let compound = try! NSRegularExpression(pattern:
        #"[,，、;；。！？?!\r\n]|然后|然后再|然後|接着|接著|再点|再點|并且|並且|或者|还是|還是|不要|しないで|してから|それから|\b(?:and|or|then|not)\b"#)

    static func requestedTitle(_ goal: String) -> String? {
        guard goal.count <= 100, !goal.contains(where: \.isNewline) else { return nil }
        let s = normalized(goal)
        guard let m = locate.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              let r = Range(m.range(at: m.range(at: 1).location == NSNotFound ? 2 : 1), in: s) else { return nil }
        var title = String(s[r]).trimmingCharacters(in: .whitespaces)
        for (open, close) in [("「","」"), ("『","』"), ("“","”"), ("\"","\""), ("'","'"), ("【","】")] {
            if title.count >= 2, title.hasPrefix(open), title.hasSuffix(close) {
                title = String(title.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                break
            }
        }
        guard !title.isEmpty, compound.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)) == nil,
              !GuideStep.isRisky(title), !GuideStep.isSecret(title) else { return nil }
        return title
    }

    private static func eligible(_ item: ScreenItem) -> Bool {
        guard item.isControl, item.kind != "password box", item.webRef?.secret != true,
              !item.state.components(separatedBy: ", ").contains("disabled"),
              item.frame.width >= 2, item.frame.height >= 2,
              item.frame.midX.isFinite, item.frame.midY.isFinite else { return false }
        let title = normalized(item.name + " " + item.label)
        return !GuideStep.isSecret(title) && !GuideStep.isRisky(title)
    }

    static func directItem(goal: String, items: [ScreenItem]) -> ScreenItem? {
        guard let title = requestedTitle(goal), items.count < 350 else { return nil }
        // 重名要算上灰掉的控件，不能因为另一个不能按就替用户猜。
        var found: ScreenItem?
        for item in items where item.isControl {
            guard normalized(item.name) == title || (item.name.isEmpty && normalized(item.label) == title) else { continue }
            guard found == nil, eligible(item) else { return nil }
            found = item
        }
        return found
    }

    /// 只在原目标窗口前台调用。再查控件身份、名称、位置和中心命中；浮层和同名控件不抢答。
    static func isCurrent(_ item: ScreenItem, in window: TaskWindow) -> Bool {
        guard let e = item.element, AX.pid(e) == window.pid, AX.windowOf(e) == window.id,
              AX.stillThere(item), AX.bool(e, kAXEnabledAttribute) != false,
              let now = AX.frame(e), abs(now.midX - item.center.x) <= 3, abs(now.midY - item.center.y) <= 3,
              abs(now.width - item.frame.width) <= 4, abs(now.height - item.frame.height) <= 4,
              normalized(AX.itemName(e, kind: item.kind)) == normalized(item.name) else { return false }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.3)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(now.midX), Float(now.midY), &hit) == .success else { return false }
        for _ in 0..<5 {
            guard let node = hit, AX.pid(node) == window.pid else { return false }
            if CFEqual(node, e) { return true }
            if AX.role(node) == kAXWindowRole { break }
            hit = AX.parent(node)
        }
        return false
    }

    static func pointStep(item: ScreenItem) -> GuideStep {
        let title = item.name.isEmpty ? item.label : item.name
        var step = GuideStep(say: String(localized: "「\(title)」在这里。"), target: item.appKitFrame,
                             targetText: title, done: true, openURL: nil, kind: nil)
        step.targetKind = item.kind
        step.item = item
        return step
    }

    /// 模型给的是 JPEG 像素，不是全局系统坐标。只吸附到包含落点、且唯一嵌在其余控件里的最小控件；
    /// 两个同层控件重叠、同面积、画面外或灰掉的都不猜。不拿父级行/卡片代替里面的密码框等控件。
    static func snappedItem(x: CGFloat, y: CGFloat, shot: GuideShot, items: [ScreenItem]) -> ScreenItem? {
        let size = shot.aiSize, f = shot.screenFrame
        guard x.isFinite, y.isFinite, size.width.isFinite, size.height.isFinite,
              x >= 0, y >= 0, x < size.width, y < size.height, f.width > 0, f.height > 0 else { return nil }
        let top = WindowList.mainHeight - f.maxY
        let area = CGRect(x: f.minX, y: top, width: f.width, height: f.height)
        let p = CGPoint(x: f.minX + x / size.width * f.width, y: top + y / size.height * f.height)
        let hits = items.filter { $0.isControl && $0.frame.contains(p) }
        guard let hit = hits.min(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }),
              area.contains(hit.center), hit.frame.width * hit.frame.height <= f.width * f.height / 4,
              eligible(hit) else { return nil }
        let others = hits.filter { $0.frame != hit.frame }
        guard others.count + 1 == hits.count, others.allSatisfy({ $0.frame.contains(hit.frame) }) else { return nil }
        return hit
    }
}

// 同一任务只留最近一帧的指纹和文字；不留图片、不写磁盘。不能用有损 JPEG、感知哈希或 AX 标题
// 认定画面没变：改一个金额、一个小数点都必须重新认字。AX 控件位置、可用状态每次另读。
actor FreefallOCRCache {
    private struct Key: Equatable {
        let hash: SHA256.Digest
        let width: Int, height: Int, stride: Int, bits: Int, component: Int
        let layout: UInt32, color: String
        let upscale: Bool
    }
    private var last: (key: Key, until: TimeInterval, texts: [FoundText])?
    private var generation: UInt = 0

    func find(in image: CGImage, upscale: Bool, recognize: () async -> [FoundText]) async -> [FoundText] {
        guard !Task.isCancelled else { return [] }
        generation &+= 1
        let token = generation
        guard let key = Self.key(for: image, upscale: upscale) else { last = nil; return await recognize() }
        if let last, last.key == key, last.until > ProcessInfo.processInfo.systemUptime { return last.texts }
        last = nil
        let texts = await recognize()
        if !Task.isCancelled, token == generation, !texts.isEmpty {
            last = (key, ProcessInfo.processInfo.systemUptime + 8, texts)
        }
        return texts
    }

    private static func key(for image: CGImage, upscale: Bool) -> Key? {
        guard !image.isMask, image.decode == nil, let color = image.colorSpace?.name,
              let source = image.dataProvider?.data, CFDataGetLength(source) > 0 else { return nil }
        return Key(hash: SHA256.hash(data: source as Data), width: image.width, height: image.height,
                   stride: image.bytesPerRow, bits: image.bitsPerPixel, component: image.bitsPerComponent,
                   layout: image.bitmapInfo.rawValue, color: color as String, upscale: upscale)
    }
}
