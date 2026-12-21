import AppKit
import Security

let fm = FileManager.default
let name = "Typefly Desk.app"
let bundleID = "com.tank.Typefly.Guide"
struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}
func build(_ url: URL, signed: Bool) throws -> Int {
    let info = url.appendingPathComponent("Contents/Info.plist")
    guard try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false,
          let dict = NSDictionary(contentsOf: info),
          dict["CFBundleIdentifier"] as? String == bundleID,
          let value = dict["CFBundleVersion"] as? String, let number = Int(value)
    else { throw Failure("目标位置已有其他文件，已停止安装。") }
    if signed {
        var code: SecStaticCode?
        var req: SecRequirement?
        let rule = #"anchor apple generic and identifier "com.tank.Typefly.Guide" and certificate leaf[subject.OU] = "XQQX5HZGFX" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"#
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == 0, let code,
              SecRequirementCreateWithString(rule as CFString, [], &req) == 0, let req,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckNestedCode), req) == 0
        else { throw Failure("应用签名验证失败。") }
    }
    return number
}
func install(_ root: URL, _ zip: URL) throws {
    let dest = root.appendingPathComponent(name)
    let tmp = root.appendingPathComponent(".typefly-" + UUID().uuidString)
    try fm.createDirectory(at: tmp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: tmp) }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
    p.arguments = ["-x","-k",zip.path,tmp.path]
    try p.run()
    p.waitUntilExit()
    guard p.terminationStatus == 0 else { throw Failure("安装包解压失败。") }
    let src = tmp.appendingPathComponent(name)
    let new = try build(src, signed: true)
    let existing = fm.fileExists(atPath: dest.path)
    if existing {
        guard try build(dest, signed: false) <= new else { throw Failure("已安装更新的版本，已阻止降级。") }
    }
    #if !FIXTURE
    guard NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty else {
        throw Failure("请从菜单栏退出 Typefly Desk，再重新打开安装器。")
    }
    #endif
    guard renameatx_np(AT_FDCWD, src.path, AT_FDCWD, dest.path, UInt32(existing ? RENAME_SWAP : RENAME_EXCL)) == 0 else {
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }
}
#if FIXTURE
try install(URL(fileURLWithPath: CommandLine.arguments[1]), URL(fileURLWithPath: CommandLine.arguments[2]))
#else
let app = NSApplication.shared
app.setActivationPolicy(.regular)
app.activate(ignoringOtherApps: true)
let root = URL(fileURLWithPath: "/Applications")
let alert = NSAlert()
alert.messageText = "安装 Typefly Desk " + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
alert.informativeText = "将安装到 /Applications/Typefly Desk.app，直接替换此处的旧版。保留个人设置。请先退出 Typefly Desk。"
alert.addButton(withTitle: "安装并替换")
alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
if alert.runModal() == .alertFirstButtonReturn {
    let result = NSAlert()
    do {
        try install(root, Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/Desk.zip"))
        result.messageText = "安装完成"
        result.informativeText = "请从「应用程序」打开 Typefly Desk。"
    } catch {
        result.messageText = "未能安装"
        result.informativeText = error.localizedDescription
    }
    result.runModal()
}
#endif
