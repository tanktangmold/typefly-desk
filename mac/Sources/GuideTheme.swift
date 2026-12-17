import AppKit

// MARK: - 苹果简约的样子（和 Windows 0.6.5 的 GuideTheme.cs 一样）：跟着系统的浅色、深色走；
// 浅色卡片 #FBFBFD、字 #1D1D1F、灰字 #6E6E75、输入框和分段的底 #EEEEF2、次要按钮 #E8E8ED、1.5 点的边 #D6D6DC、淡淡的影子；
// 只有一种强调色：系统蓝 #0071E3。没有紫色，没有整块的红色

enum GuideTheme {
    static func hex(_ v: UInt32, _ a: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: a)
    }
    /// 浅色、深色各一个
    static func pair(_ light: NSColor, _ dark: NSColor) -> NSColor {
        NSColor(name: nil) { a in a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light }
    }

    // 颜色和 Windows 0.6.5 的 GuideTheme.cs 一样（浅色 / 深色）
    static let card = pair(hex(0xFBFBFD), hex(0x262629))
    static let text = pair(hex(0x1D1D1F), hex(0xF5F5F7))
    /// 灰字：「—」、做法下面那一行、最下面那一行、麦克风
    static let secondary = pair(hex(0x6E6E75), hex(0x98989F))
    /// 输入框、AI 写的字那一块、分段按钮的底
    static let track = pair(hex(0xEEEEF2), hex(0x38383C))
    /// 分段里选中的那一段（白的）和它的细边（只有浅色有）
    static let segment = pair(hex(0xFFFFFF), hex(0x606066))
    static let segmentEdge = pair(hex(0xDEDEE4), .clear)
    /// 次要按钮（暂停、复制、关闭、改一下……）
    static let button = pair(hex(0xE8E8ED), hex(0x3E3E42))
    /// 面板、小条的边
    static let border = pair(hex(0xD6D6DC), hex(0x4A4A50))
    /// 唯一的强调色：系统蓝（主要按钮、转圈、小条上的点、链接、继续、看看）
    static let accent = pair(hex(0x0071E3), hex(0x0A84FF))
    /// 回答选项：浅蓝底、蓝字
    static let accentTint = pair(hex(0xE4EFFD), hex(0x183454))
    /// 结束、出错的字、在听的麦克风：红字；结束的底：浅红
    static let red = pair(hex(0xD72C24), hex(0xFF6961))
    static let redTint = pair(hex(0xFDE9E8), hex(0x4E2828))
    /// 小条上「暂停着」「要你看一眼」的点
    static let amber = hex(0xFFB020)
    /// 做完了的字
    static let green = pair(hex(0x248A3D), hex(0x50D26E))
    /// 「需要你回答」「需要你自己做」那一行：粗体，和正文一样的颜色（只有一种强调色）
    static let headline = text

    /// 卡片的圆角、边
    static let radius: CGFloat = 16
    static let borderWidth: CGFloat = 1.5

    /// 解析出这个颜色在 view 现在的样子下是什么（画 CALayer 要用 CGColor）
    static func cg(_ c: NSColor, in view: NSView) -> CGColor {
        var out = c.cgColor
        view.effectiveAppearance.performAsCurrentDrawingAppearance { out = c.cgColor }
        return out
    }
}
