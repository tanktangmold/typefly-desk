import AppKit
import os

/// 测成本：每问一次 AI 记一行数字——问的是计划还是一步、输入 / 输出多少 token、图多大、字多长、等了多久。
/// 只记数字，不记你的问题、屏幕上的字和 AI 的回答。token 数是输入法（Typefly --ext-ai）从 AI 服务的回答里拿到交回来的
enum GuideCost {
    struct Ask {
        var kind: String          // "plan"：交给 AI 先做的计划；"step"：看一眼、给一步
        var model = ""
        var input = 0             // 输入 token（图 + 字）
        var cached = 0            // 其中服务商缓存过的（便宜很多）
        var output = 0
        var imageBytes = 0
        var imageSize = CGSize.zero
        var textChars = 0         // 发过去的字（系统说明 + 这一次的话）
        var items = 0             // 控件列表几行
        var seconds = 0.0
    }

    /// 这个任务（从问一句开始）里每次问 AI 的记录
    private(set) static var asks: [Ask] = []

    static func startTask() { asks = [] }

    static func add(_ a: Ask) {
        asks.append(a)
        guideLog.notice("ai cost: \(a.kind, privacy: .public) \(a.model, privacy: .public) in \(a.input) cached \(a.cached) out \(a.output) image \(Int(a.imageSize.width))x\(Int(a.imageSize.height)) \(a.imageBytes) B text \(a.textChars) items \(a.items) \(a.seconds, format: .fixed(precision: 1)) s")
        if CommandLine.arguments.contains("--live-test") {
            print("COST ask \(a.kind) model=\(a.model) in=\(a.input) cached=\(a.cached) out=\(a.output) img=\(Int(a.imageSize.width))x\(Int(a.imageSize.height)) bytes=\(a.imageBytes) text=\(a.textChars) items=\(a.items) secs=\(String(format: "%.1f", a.seconds))")
        }
    }

    /// 一个任务合计：问了几次（计划几次、步骤几次）、输入 / 输出 token、平均每次、一共等了多久
    static var summary: String {
        guard !asks.isEmpty else { return "no AI asks" }
        let input = asks.reduce(0) { $0 + $1.input }, output = asks.reduce(0) { $0 + $1.output }
        let cached = asks.reduce(0) { $0 + $1.cached }
        let plans = asks.filter { $0.kind == "plan" }.count
        let secs = asks.reduce(0) { $0 + $1.seconds }
        return "asks=\(asks.count) plans=\(plans) in=\(input) cached=\(cached) out=\(output) avg_in=\(input / asks.count) avg_out=\(output / asks.count) secs=\(String(format: "%.0f", secs))"
    }
}
