import Foundation

// MARK: - 回答的语气（用户 12-18：「关闭 ChatGPT」→「好的，关完了」太干，要能选温柔、幽默这些语气）
//
// 名字、顺序和 Typefly AI 输入法的「说话风格」一样（Shared/WritingStyle.swift 的前七种：通顺、礼貌、亲切、高情商、简洁、正式、幽默），
// 用户在两边看到的是同一套。这里管的是小飞自己开口、写出来的那句话：做完了怎么说、回答问题怎么说、「好的」怎么说。
// 只改口气，不改内容：做了什么、改成多少，照实说。

enum ReplyStyle: String, CaseIterable, Identifiable {
    case smooth, polite, warm, eq, concise, formal, playful
    var id: String { rawValue }

    static var current: ReplyStyle {
        get { UserDefaults.standard.string(forKey: "reply.style").flatMap(ReplyStyle.init(rawValue:)) ?? .smooth }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "reply.style") }
    }

    var name: String {
        switch self {
        case .smooth: return String(localized: "通顺")
        case .polite: return String(localized: "礼貌")
        case .warm: return String(localized: "亲切")
        case .eq: return String(localized: "高情商")
        case .concise: return String(localized: "简洁")
        case .formal: return String(localized: "正式")
        case .playful: return String(localized: "幽默")
        }
    }

    /// 例子：你说「关掉 ChatGPT」，它做完了这样回你
    var example: String {
        switch self {
        case .smooth: return String(localized: "好的，ChatGPT 已经关了。")
        case .polite: return String(localized: "好的，已经帮您把 ChatGPT 关掉了。")
        case .warm: return String(localized: "好嘞，ChatGPT 已经关掉啦！")
        case .eq: return String(localized: "搞定啦，ChatGPT 关好了，你可以专心忙别的了。")
        case .concise: return String(localized: "关了。")
        case .formal: return String(localized: "已为您关闭 ChatGPT。")
        case .playful: return String(localized: "ChatGPT 已经下班啦，让它歇会儿。")
        }
    }

    /// 给 AI 的要求：小飞自己说的话（say、confirm、问你的话）用这个口气
    var instruction: String {
        switch self {
        case .smooth: return ""
        case .polite: return "Sound polite and courteous; in Chinese address the user as 您."
        case .warm: return "Sound warm and friendly, like a helpful friend (Chinese particles like 啦、哦 are fine). No emoji."
        case .eq: return "Sound considerate and encouraging: acknowledge the user briefly, keep it kind. No emoji."
        case .concise: return "Be as short as possible: a few words, no pleasantries."
        case .formal: return "Sound formal and professional, like an assistant at work; in Chinese address the user as 您."
        case .playful: return "Be light and a little playful where it fits (a small joke about the app or the task, never about the user). No emoji."
        }
    }

    /// 加在 AI 规则后面的一段（通顺：什么都不加）
    var rule: String {
        instruction.isEmpty ? "" : "\n- Voice of every sentence you write for the user (say, confirm, questions): \(instruction) "
            + "Only the tone changes: keep the facts, labels and numbers exactly, and keep it short enough to say aloud."
    }

    /// 「好的」：按语气、按你说的语言
    func yes(_ lang: String) -> String {
        switch lang.prefix(2) {
        case "zh":
            switch self {
            case .warm: return "好嘞。"
            case .concise: return "好。"
            case .formal, .polite: return "好的。"
            case .playful: return "收到！"
            case .eq: return "好呀。"
            case .smooth: return "好的。"
            }
        case "ja": return self == .concise ? "はい。" : (self == .formal || self == .polite ? "かしこまりました。" : (self == .warm || self == .playful ? "りょうかい！" : "はい。"))
        case "ko": return self == .formal || self == .polite ? "알겠습니다." : "네."
        default:
            switch self {
            case .warm, .eq: return "Sure."
            case .playful: return "On it!"
            case .formal, .polite: return "Certainly."
            default: return "OK."
            }
        }
    }
}
