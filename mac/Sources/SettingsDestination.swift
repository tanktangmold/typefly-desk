import Foundation

/// Navigation only. Never interpret arbitrary substrings as permission to change a value.
enum SettingsDestination: String, CaseIterable {
    case keyboard = "Keyboard", displays = "Displays", mouse = "Mouse", sound = "Sound", trackpad = "Trackpad"
    var chinese: String {
        switch self {
        case .keyboard: return "键盘"
        case .displays: return "显示器"
        case .mouse: return "鼠标"
        case .sound: return "声效"
        case .trackpad: return "触控板"
        }
    }
    var url: URL { URL(string: "x-apple.systempreferences:com.apple.\(rawValue)-Settings.extension")! }
    static func requested(_ text: String) -> Self? {
        var q = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.last == "。" || q.last == "." { q.removeLast() }
        return allCases.first { page in
            let label = page.chinese
            return ["打开\(label)设置", "打开系统设置里的「\(label)」设置", "打开系统设置里的\(label)设置",
                    "打开系统设置中的\(label)", "open \(page.rawValue.lowercased()) settings"].contains(q)
        }
    }
    func verified(bundle: String?, title: String) -> Bool {
        bundle == "com.apple.systempreferences" && (title == chinese || title == rawValue)
    }
}
