import Foundation

// MARK: - 「运行命令」这一步

/// AI 给一条 zsh 命令（打开 App、文件夹、系统设置的某一页，或者查屏幕上看不到的信息：系统版本、IP、磁盘空间、电池……），
/// 提问框里给你看完整的命令，你点「运行」才在后台跑（不开「终端」窗口），跑出来的字交给 AI 看下一步。
/// 会删东西、改东西、装软件、要管理员权限、上网下载或往外发、跑别的程序或脚本、关程序、读剪贴板或密码的命令，向导不运行：
/// AI 被告知不许给这种命令，这里再拦一道。和 Windows 版（WindowsIME/guide/Commands.cs）同一套规则、同样的说法
enum Commands {
    static let maxLength = 1000
    static let timeout: TimeInterval = 30

    // MARK: 哪些命令不跑

    private static func R(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }
    private static func has(_ re: NSRegularExpression, _ s: String) -> Bool {
        re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    // 前面不是字母、数字、减号、点：整个命令名才算（foo.rm、--rm 不算；/bin/rm 算）
    private static let B = #"(?<![\w\-.])"#
    private static let E = #"(?![\w\-])"#

    private struct Rule {
        let why: String
        /// 在命令里哪里出现都算（宁可多拦，和 Windows 版一样）
        var anywhere: NSRegularExpression?
        /// 只在当命令名用时才算：这些词在别处也常见（more、touch、security、Hardware Port……）
        var names: Set<String> = []
        /// 看命令的结构：重定向写文件、$(…)、奇怪的命令名……
        var shape: ((Parsed) -> Bool)?
    }

    private static let rules: [Rule] = [
        Rule(why: "删除或抹掉东西",
             anywhere: R(B + #"(rm|rmdir|unlink|srm|shred|newfs\w*|fdisk|gpt|asr)"# + E
                         + #"|"# + B + #"find\b[^;]*\s-delete\b"#
                         + #"|"# + B + #"diskutil(?!\s+(list\w*|info\w*|activity|(apfs|cs|ar|appleraid|corestorage)\s+list\w*)\b)"# + E),
             names: ["trash"]),
        Rule(why: "改动或写入文件",
             anywhere: R(B + #"(cp|mv|ln|mkdir|mkfifo|mknod|tee|ditto|rsync|dd|zip|unzip|tar|gzip|gunzip|bzip2|bunzip2|xz|unxz|cpio|pax|sqlite3|sips|tiffutil|afconvert|avconvert|screencapture|mkfile|setfile)"# + E
                         + #"|"# + B + #"(sed\b[^;]*\s(-[a-z]*i[a-z]*|--in-place\S*)|(sort|say)\b[^;]*\s(-[a-z]*o\S*|--output\S*)|textutil\b[^;]*\s-(convert|cat|output)|plutil\b[^;]*\s-(convert|insert|replace|remove|create|extract)|qlmanage\b[^;]*\s-o|find\b[^;]*\s-(fprint\w*|fls)|open\b[^;]*\s--(stdout|stderr)|xattr\b[^;]*\s-[a-z]*[wdc][a-z]*)"# + E),
             names: ["touch", "link", "patch", "compress", "uncompress", "split", "csplit", "aa", "bsdtar", "ar", "iconutil",
                     "lipo", "strip", "install_name_tool"],
             shape: { sedWrites($0) || uniqWrites($0) }),
        // 和 Windows 版一样单独一条：> 写进文件（> /dev/null、2>&1 不算）
        Rule(why: "写入文件", shape: { $0.writes }),
        Rule(why: "安装、卸载或更新软件",
             anywhere: R(B + #"(brew|pip|pip3|pipx|npm|npx|yarn|pnpm|installer|softwareupdate(?!\s+(-l|--list\S*|--history)(?![\w\-]))|hdiutil(?!\s+(info|imageinfo)\b))"# + E
                         + #"|"# + B + #"(pkgutil\b[^;]*\s--(forget|expand\S*|flatten|learn)|xcode-select\b[^;]*\s(--install|-s|--switch|-r|--reset))"# + E
                         + #"|\.(pkg|mpkg|dmg)\b"#),
             names: ["install", "port", "gem", "mas", "cargo"]),
        Rule(why: "改系统设置、账户或权限",
             anywhere: R(B + #"(defaults(?!\s+(-\S+\s+)*(read|read-type|domains|find|help)\b)|networksetup(?!\s+-(get|list|print|show|is|version|help)\w*)|systemsetup(?!\s+-(get|list|help|printcommands)\w*)|scutil(?=\s+--set)|pmset(?!\s+-g)|nvram|csrutil(?!\s+status\b)|spctl(?!\s+(--status|-s|--assess|-a)\b)|tccutil|fdesetup(?!\s+(status|isactive|haspersonalrecoverykey|hasinstitutionalrecoverykey)\b)|launchctl(?!\s+(list|print[\w-]*|blame|dump\w*|version|help|manager\w+|getenv|error|hostinfo)\b)|crontab(?!\s+-l\b)|mdutil(?!\s+-s)|tmutil(?!\s+(list\w*|latestbackup|status|destinationinfo|isexcluded|version|machinedirectory|calculatedrift|uniquesize|compare|verifychecksums)\b)|profiles(?!\s+(list|show|status|-[lpc])\b)|sharing(?!\s+-l\b)|dscl|dseditgroup|sysadminctl|pwpolicy|chsh|chfn|chpass|createhomedir|kickstart|dsenableroot|lpadmin|cupsctl|chmod|chown|chgrp|chflags|setfacl|kextload|kextunload|kmutil|bless|systemextensionsctl(?!\s+list\b)|apachectl|httpd|ipconfig(?=\s+set)|route(?=\s+(add|delete|change|flush))|sysctl(?=[^;]*(\s-\w*w|=))|ifconfig(?=[^;]*\s(up|down|delete|alias|-alias|ether|lladdr|mtu|create|destroy|inet6?\s+[\d:]))|codesign(?=[^;]*\s(-s|--sign|--remove-signature)(?![\w\-])))"# + E
                         + #"|\.mobileconfig\b"#),
             names: ["passwd"]),
        Rule(why: "要管理员权限",
             anywhere: R(B + #"(sudo|su|doas|authopen|visudo)"# + E + #"|with\s+administrator\s+privileges"#),
             names: ["login"]),
        Rule(why: "上网下载或往外发东西",
             anywhere: R(B + #"(curl|wget|nc|ncat|netcat|socat|telnet|ssh|scp|sftp|ftp|tftp|nscurl|networkquality|git|svn|smbutil|mount_\w+)"# + E),
             names: ["mail", "mailx", "sendmail"]),
        Rule(why: "运行别的程序或脚本",
             anywhere: R(B + #"(sh|bash|zsh|dash|ksh|csh|tcsh|python[\d.]*|pythonw|perl[\d.]*|ruby|irb|nodejs|deno|php|lua|tclsh|osascript|osacompile|swiftc|jshell|jsc|eval|exec|nohup|xargs|tmux|zmodload|autoload|zcompile|emulate|zf_\w+|lldb|gdb|dtrace|xcrun|xcodebuild|gcc|clang|vim|nvim|emacs|nano)"# + E
                         + #"|"# + B + #"(env\s+-[\w-]*|shortcuts\s+run|find\b[^;]*\s-(exec\w*|ok\w*)|base64\b[^;]*\s(-[a-z]*d[a-z]*|--decode)|xxd\b[^;]*\s-[a-z]*r[a-z]*|open\b[^;]*\s--(args|env|stdin))"# + E
                         // 脚本、能跑命令的文件；下载来的、临时文件夹里的 App；带着文件打开「终端」这类 App
                         + #"|--compress-program|javascript:|shortcuts:|\.(sh|zsh|bash|command|tool|py|pl|rb|js|php|scpt|scptd|applescript|workflow|terminal|fileloc|jar)\b"#
                         + #"|(downloads|desktop|documents|tmp|temp|var/folders)/[^;]*\.app\b|open\b[^;]*\s(/private)?/(tmp|var/folders)/"#
                         + #"|(terminal|iterm2?|ghostty|warp|kitty|alacritty|wezterm|script\s*editor)(\.app)?\s+[^\s;-]"#),
             names: ["swift", "java", "node", "expect", "wish", "fish", "trap", "alias", "hash", "source", "sched", "script", "screen",
                     "make", "cc", "man", "vi", "view", "ex", "ed", "red", "more", "less", "most", "pico", "fc", "enable", "disable",
                     "set", "setopt", "unsetopt", "cd", "pushd", "popd", "watch", "at", "batch", "function",
                     // 把参数里的程序跑起来的
                     "arch", "sandbox-exec", "taskpolicy", "leaks", "heap", "vmmap", "malloc_history", "xctrace", "instruments",
                     "automator", "pydoc", "pydoc3", "idle", "idle3", "jrunscript", "jjs"],
             shape: { runsOther($0) }),
        Rule(why: "关掉程序、服务或电脑",
             anywhere: R(B + #"(kill|killall|pkill|shutdown|reboot|halt|logout)"# + E)),
        Rule(why: "读剪贴板或密码",
             anywhere: R(B + #"(pbpaste|pbcopy|ssh-keygen|ssh-add|ssh-agent|ssh-keyscan|gpg2?)"# + E
                         + #"|login\s*data|cookies|\.kdbx\b|/keychains?\b|\.keychain(-db)?\b|\.ssh\b|\.gnupg\b|\.netrc\b|\.aws\b|id_(rsa|dsa|ecdsa|ed25519)\b"#),
             names: ["security"]),
    ]

    /// 向导不运行这条命令的原因（给你看的话，接在「这条命令会」后面）；能运行时是 nil
    static func blocked(_ command: String) -> String? { Asked.allows(command) ? nil : blockedAlways(command) }

    /// 不看你说了什么，按规则本来跑不跑
    static func blockedAlways(_ command: String) -> String? {
        let c = command.trimmingCharacters(in: .whitespacesAndNewlines)
        if c.isEmpty { return "什么也不做" }
        if c.count > maxLength { return "太长，看不过来" }
        return blockedBy(parse(c))
    }

    private static func blockedBy(_ p: Parsed) -> String? {
        let plain = p.plain
        let names = Set(p.commands.compactMap { words in nameIndex(words).map { ((words[$0].text as NSString).lastPathComponent).lowercased() } })
        for rule in rules {
            if let re = rule.anywhere, has(re, plain) { return rule.why }
            if !rule.names.isDisjoint(with: names) { return rule.why }
            if let shape = rule.shape, shape(p) { return rule.why }
        }
        return nil
    }

    // MARK: 「帮我做」全部放开时多能跑的（Asked.full）

    /// 一段一段看：建文件夹、抄、挪、压缩解压、下载、装载安装包、brew、退出 App 这些，只要不盖掉、不删掉已有的东西就跑；
    /// 剩下的几段照原来的规则。写的地方只能在你的文件夹里，不碰「资源库」和点开头的（那里放着开机自己跑的东西、密钥）
    static func allowedFully(_ command: String) -> Bool {
        guard command.count <= maxLength, !command.isEmpty else { return false }
        var p = parse(command)
        // cd 到哪里，后面的相对路径就从哪里算
        var here = NSHomeDirectory()
        guard !p.glued, !p.substitution else { return false }
        for w in Array(p.commands.joined()) + p.targets where w.shell.contains("`") || has(dollar, w.shell) { return false }
        var left: [[Parsed.Word]] = []
        for words in p.commands {
            if words.first?.text == "cd" {
                guard words.count == 2, let to = path(words[1], here), readable(words[1], here) else { return false }
                here = to
            } else if !safePart(words, here) { left.append(words) }
        }
        if p.writes {
            guard p.targets.allSatisfy({ $0.text.hasPrefix("/dev/") || newFile($0, here) }) else { return false }
            p.writes = false
        }
        p.commands = left
        return p.commands.allSatisfy(\.isEmpty) && p.targets.isEmpty || blockedBy(p) == nil
    }

    /// 真正的路径；引号里的 ~ 不会展开，不认
    private static func path(_ w: Parsed.Word, _ here: String) -> String? {
        var t = w.text
        if t.hasPrefix("~") { if w.quoted { return nil }; t = (t as NSString).expandingTildeInPath }
        t = t.replacingOccurrences(of: "$HOME", with: NSHomeDirectory())
        guard !t.isEmpty, !t.contains("$") else { return nil }
        if !t.hasPrefix("/") { t = here + "/" + t }
        return URL(fileURLWithPath: t).standardizedFileURL.path
    }
    private static let secretPlace = R(#"/\.(ssh|gnupg|aws|netrc|config|kube)|keychain|cookies|login data|id_(rsa|ed25519)|\.kdbx"#)
    private static func readable(_ w: Parsed.Word, _ here: String) -> Bool { path(w, here).map { !has(secretPlace, $0) } ?? false }
    /// 能写的地方
    private static func writable(_ w: Parsed.Word, _ here: String) -> Bool {
        guard let t = path(w, here), !t.contains(where: { "*?[{".contains($0) }) else { return false }
        let home = NSHomeDirectory()
        if t.hasPrefix("/Applications/"), t.hasSuffix(".app"), Asked.has("install") { return !FileManager.default.fileExists(atPath: t) }
        if t == home + "/.Trash" { return Asked.has("delete") }
        guard t.hasPrefix(home + "/") || t.hasPrefix("/Volumes/") || t.hasPrefix("/private/tmp/") || t.hasPrefix("/tmp/") else { return false }
        let rest = t.hasPrefix(home + "/") ? String(t.dropFirst(home.count)) : t
        return !rest.contains("/.") && !rest.hasPrefix("/Library")
    }
    private static func newFile(_ w: Parsed.Word, _ here: String) -> Bool { writable(w, here) && !FileManager.default.fileExists(atPath: path(w, here) ?? "/") }

    private static func safePart(_ words: [Parsed.Word], _ here: String) -> Bool {
        func path(_ w: Parsed.Word) -> String? { Commands.path(w, here) }
        func readable(_ w: Parsed.Word) -> Bool { Commands.readable(w, here) }
        func writable(_ w: Parsed.Word) -> Bool { Commands.writable(w, here) }
        func newFile(_ w: Parsed.Word) -> Bool { Commands.newFile(w, here) }
        func globbed(_ w: Parsed.Word) -> Bool { Commands.globbed(w, here) }
        guard let first = words.first, has(plainName, first.text) else { return words.isEmpty }
        let name = (first.text as NSString).lastPathComponent
        let rest = Array(words.dropFirst())
        let flags = rest.filter { $0.text.hasPrefix("-") && $0.text != "-" }.map(\.text), args = rest.filter { !$0.text.hasPrefix("-") || $0.text == "-" }
        func only(_ p: String) -> Bool { flags.allSatisfy { $0.range(of: "^(" + p + ")$", options: .regularExpression) != nil } }
        switch name {
        case "mkdir": return only("-[pv]+") && !args.isEmpty && args.allSatisfy(writable)
        case "touch": return flags.isEmpty && !args.isEmpty && args.allSatisfy(newFile)
        case "cp", "mv":
            guard only("-[RrapnvX]+"), args.count >= 2, let to = args.last, args.dropLast().allSatisfy(readable), writable(to) else { return false }
            if name == "mv", !args.dropLast().allSatisfy({ writable($0) || globbed($0) }) { return false }
            return newFile(to) || flags.contains { $0.contains("n") }
        case "ditto" where flags.contains { $0.contains("c") }:
            return only("-[ck]+|--keepParent|--sequesterRsrc|--norsrc") && args.count == 2 && readable(args[0]) && newFile(args[1])
        case "test", "[", "true", "false", "stat", "basename", "dirname": return rest.allSatisfy { !$0.text.hasPrefix("/") || readable($0) }
        case "tar":
            guard let mode = rest.first?.text else { return false }
            if mode.range(of: "^-?t[zjvf]+$", options: .regularExpression) != nil { return rest.count == 2 && readable(rest[1]) }
            return mode.range(of: "^-?c[zjvJ]*f$", options: .regularExpression) != nil && rest.count >= 3 && newFile(rest[1]) && rest.dropFirst(2).allSatisfy { !$0.text.hasPrefix("-") && readable($0) }
        case "ditto": return only("-[Vxk]+") && args.count == 2 && readable(args[0]) && newFile(args[1])
        case "zip": return only("-[rqjXy]+") && args.count >= 2 && (args[0].text == "-" || newFile(args[0])) && args.dropFirst().allSatisfy(readable)
        case "unzip":
            if only("-[ltqZ]+") && !flags.isEmpty { return args.count >= 1 && readable(args[0]) }
            return only("-[nqdj]+") && args.count == 2 && flags.contains("-d") && readable(args[0]) && writable(args[1])
                && (newFile(args[1]) || flags.contains { $0.contains("n") })
        case "curl":
            // 只是取一个网址看，或者下载成一个新文件；带数据、带身份、存到别处的不跑
            var i = 0, urls = 0
            while i < rest.count {
                let t = rest[i].text
                if ["-o", "--output"].contains(t) { guard i + 1 < rest.count, newFile(rest[i + 1]) || rest[i + 1].text == "/dev/null" else { return false }; i += 2; continue }
                if ["-m", "--max-time", "--connect-timeout", "--retry", "-w"].contains(t) { i += 2; continue }
                if t.range(of: "^(-[fsSLI#]+|--(fail|silent|show-error|location|head|compressed|progress-bar|no-clobber|no-progress-meter))$", options: .regularExpression) != nil { i += 1; continue }
                guard !t.hasPrefix("-"), t.range(of: #"^(https?://)?[\w.-]+\.[a-z]{2,}([/:?].*)?$"#, options: [.regularExpression, .caseInsensitive]) != nil else { return false }
                urls += 1; i += 1
            }
            return urls == 1
        case "hdiutil":
            guard let verb = args.first?.text else { return false }
            if verb == "attach" || verb == "mount" { return only("-(nobrowse|quiet|readonly|noautoopen)") && args.count == 2 && readable(args[1]) }
            return ["detach", "eject", "unmount"].contains(verb) && args.count == 2 && args[1].text.hasPrefix("/Volumes/") && flags.allSatisfy { $0 == "-quiet" }
        case "brew":
            guard let verb = args.first?.text else { return false }
            if ["list", "info", "search", "outdated", "deps", "config"].contains(verb) { return true }
            return ["install", "upgrade"].contains(verb) && Asked.has("install") && only("--(cask|formula|quiet)") && args.count >= 2
                && args.dropFirst().allSatisfy { $0.text.range(of: "^[a-z0-9][a-z0-9@+._-]*$", options: .regularExpression) != nil }
        case "osascript":
            // 调声音：只认这几句，别的脚本都不放行
            if flags == ["-e"], args.count == 1, args[0].text.range(of: #"^(set volume output volume \d{1,3}|set volume output muted (true|false)|set volume (with|without) output muted|output volume of \(get volume settings\)|get volume settings)$"#, options: .regularExpression) != nil { return true }
            return Asked.has("quit") && flags == ["-e"] && args.count == 1
                && args[0].text.range(of: #"^(quit app "[^"]+"|tell app(lication)? "[^"]+" to quit)$"#, options: .regularExpression) != nil
        default: return false
        }
    }
    private static func globbed(_ w: Parsed.Word, _ here: String) -> Bool {
        guard let t = path(w, here), let star = t.firstIndex(where: { "*?[".contains($0) }) else { return false }
        var dir = w; dir.text = (String(t[..<star]) as NSString).deletingLastPathComponent + "/x"; dir.quoted = false
        return writable(dir, here)
    }

    /// 下载、抄大文件、装软件要久一点
    static func patience(_ command: String) -> TimeInterval {
        command.range(of: #"\b(curl|brew|ditto|cp|mv|unzip|zip|hdiutil)\b"#, options: .regularExpression) != nil ? 300 : timeout
    }

    // MARK: 把命令拆开看

    /// 命令拆成一段段（; | & 换行 ( ) 和单独的 { } ! 隔开），每段是一串词。引号、反斜杠按 zsh 的规矩去掉：
    /// r''m、"r"m、r\m 都还原成 rm，再拿去比
    struct Parsed {
        struct Word {
            var text = ""                 // 去掉引号以后的字
            var shell = ""                // shell 会展开的部分（单引号里的、转义了的字换成 _）：看 $ 和 ` 用
            var bare = ""                 // 没在引号里的部分（引号里的字都换成 _）：看是不是 FOO=bar
            var quoted = false
        }
        var commands: [[Word]] = [[]]
        var targets: [Word] = []          // 重定向的目标（< 读的文件也算：不许读 ~/.ssh 这种）
        var writes = false                // > 写进文件（/dev/null 不算）
        var glued = false                 // 词后面紧跟着 (：定义函数、$(…)、通配符限定词（zsh 会在那里跑代码）
        var substitution = false          // <( >(：拿另一个命令的输出当文件

        /// 所有的词连成一串（一段一段用 ; 隔开），拿去和规则比
        var plain: String {
            (commands.map { $0.map(\.text).joined(separator: " ") } + [targets.map(\.text).joined(separator: " ")])
                .filter { !$0.isEmpty }.joined(separator: " ; ")
        }
    }

    static func parse(_ s: String) -> Parsed {
        var p = Parsed()
        let c = Array(s)
        var i = 0
        var w = Parsed.Word()
        var inWord = false
        var redirect: String?                 // 还在等目标的重定向（> >> < …）

        func split() {
            if !(p.commands.last?.isEmpty ?? true) { p.commands.append([]) }
        }
        func endWord() {
            guard inWord else { return }
            defer { w = Parsed.Word(); inWord = false }
            if let r = redirect {
                redirect = nil
                p.targets.append(w)
                if r.contains(">") && !["/dev/null", "/dev/stdout", "/dev/stderr"].contains(w.text) { p.writes = true }
                return
            }
            // 单独的 { } ! 是 zsh 的保留字：后面是另一个命令
            if !w.quoted && ["{", "}", "!"].contains(w.text) { split(); return }
            p.commands[p.commands.count - 1].append(w)
            // if [[ … ]] cmd、while [[ … ]] cmd（zsh 的短写法）：]] 后面是另一个命令
            if !w.quoted && w.text == "]]" { split() }
        }

        while i < c.count {
            let ch = c[i]
            switch ch {
            case " ", "\t":
                endWord(); i += 1
            case "\n", "\r", ";", "|", ")":
                endWord(); split(); i += 1
            case "&":
                if i + 1 < c.count, c[i + 1] == ">" {
                    // &> &>>：输出和错误一起写进文件
                    endWord()
                    i += 2
                    while i < c.count, ">|!".contains(c[i]) { i += 1 }
                    redirect = "&>"
                } else {
                    endWord(); split(); i += 1
                }
            case "(":
                if inWord { p.glued = true }
                endWord(); split(); i += 1
            case "<", ">":
                // 2> 里的 2 是文件号，不是一个词
                if inWord && !w.quoted && !w.text.isEmpty && w.text.allSatisfy(\.isNumber) {
                    w = Parsed.Word(); inWord = false
                } else {
                    endWord()
                }
                var op = String(ch)
                i += 1
                while i < c.count, "<>|!&".contains(c[i]) { op.append(c[i]); i += 1 }
                if i < c.count, c[i] == "(" { p.substitution = true }
                if op.hasSuffix("&") {
                    // >&2、>&-、<&0：只是复制、关掉一个文件号，不写文件
                    var j = i
                    while j < c.count, c[j].isNumber || c[j] == "-" { j += 1 }
                    if j > i { i = j; continue }
                }
                if op == "<>" { p.writes = true }
                redirect = op
            case "'":
                inWord = true; w.quoted = true; i += 1
                while i < c.count, c[i] != "'" { w.text.append(c[i]); w.shell.append("_"); w.bare.append("_"); i += 1 }
                i += 1
            case "\"":
                inWord = true; w.quoted = true; i += 1
                while i < c.count, c[i] != "\"" {
                    if c[i] == "\\", i + 1 < c.count, "$`\"\\\n".contains(c[i + 1]) {
                        if c[i + 1] != "\n" { w.text.append(c[i + 1]); w.shell.append("_"); w.bare.append("_") }
                        i += 2
                        continue
                    }
                    w.text.append(c[i]); w.shell.append(c[i]); w.bare.append("_"); i += 1
                }
                i += 1
            case "\\":
                if i + 1 < c.count {
                    if c[i + 1] != "\n" { inWord = true; w.quoted = true; w.text.append(c[i + 1]); w.shell.append("_"); w.bare.append("_") }
                    i += 2
                } else {
                    i += 1
                }
            default:
                inWord = true
                w.text.append(ch); w.shell.append(ch); w.bare.append(ch); i += 1
            }
        }
        endWord()
        if p.commands.count > 1, p.commands.last?.isEmpty == true { p.commands.removeLast() }
        return p
    }

    /// 这些词后面跟的才是真正要跑的命令
    private static let leading: Set<String> = ["if", "then", "else", "elif", "do", "while", "until", "time", "nocorrect", "noglob",
                                              "command", "builtin", "coproc", "-", "nice", "caffeinate", "env", "repeat"]

    /// 一段里真正要跑的命令名在第几个词：跳过前面的 FOO=bar，和 if、then、command、nice -n 5、caffeinate -t 10 这种
    private static func nameIndex(_ words: [Parsed.Word]) -> Int? {
        var afterLeading = false
        for (i, w) in words.enumerated() {
            let t = w.text
            if isAssignment(w.bare) { continue }
            if !w.quoted && leading.contains(t) { afterLeading = true; continue }
            if afterLeading && (t.hasPrefix("-") || (!t.isEmpty && t.allSatisfy(\.isNumber))) { continue }
            return i
        }
        return nil
    }

    private static let assignment = try! NSRegularExpression(pattern: #"^([A-Za-z_]\w*)(\[[^\]]*\])?\+?="#)
    private static func isAssignment(_ t: String) -> Bool { has(assignment, t) }
    /// 只许设这几个（语言、时区、宽度）：PATH、PAGER、DYLD_… 这种会换掉要跑的程序；设了别的变量也用不上（见下面的 $）
    private static let settable = try! NSRegularExpression(pattern: #"^(LANG|LC_[A-Z]+|TZ|COLUMNS|LINES|NO_COLOR|CLICOLOR)="#)

    /// 能用的 $：只有这几个（向导给的、改不了的）。$(…)、${…}、$[…]、别的变量都不行
    private static let dollar = try! NSRegularExpression(pattern: #"\$(?!(HOME|USER|LOGNAME|TMPDIR|SHELL|OSTYPE|ZSH_VERSION)(?![\w]))"#)
    /// 命令名：普通的名字，或者系统目录里的程序
    private static let plainName = try! NSRegularExpression(pattern: #"^([\w.+:-]+|/(usr/)?s?bin/[\w.+-]+|\[\[?)$"#)

    /// 「运行别的程序或脚本」看结构：$(…)、`…`、变量、<(…)、定义函数、通配符限定词、
    /// 命令名是变量或通配符或别的地方的程序、改 PATH 这类变量、awk 里跑命令、open 一个程序
    private static func runsOther(_ p: Parsed) -> Bool {
        if p.glued || p.substitution { return true }
        for w in Array(p.commands.joined()) + p.targets where w.shell.contains("`") || has(dollar, w.shell) { return true }
        for words in p.commands {
            for w in words where isAssignment(w.bare) && !has(settable, w.text) { return true }
            guard let n = nameIndex(words) else { continue }
            let name = words[n].text
            if name == "." || name == ".." || !has(plainName, name) { return true }
            let base = (name as NSString).lastPathComponent.lowercased()
            if ["awk", "gawk", "nawk", "mawk"].contains(base) && !awkIsSafe(words, after: n) { return true }
            if base == "open" && opensProgram(words, after: n) { return true }
        }
        return false
    }

    /// awk 的程序里跑命令（system、getline、| "命令"）或写文件（print > "文件"）、从文件读程序（-f）都不行
    private static let awkUnsafe = R(#"system\s*\(|getline|(?<!\|)\|(?!\|)|\bprintf?\b[^;}]*>|\bclose\s*\(|\bfflush\b"#)
    private static func awkIsSafe(_ words: [Parsed.Word], after n: Int) -> Bool {
        var j = n + 1
        while j < words.count {
            let t = words[j].text
            if t == "--" { j += 1; break }
            if t.hasPrefix("-f") || t.hasPrefix("--file") || t == "-E" { return false }
            if t == "-F" || t == "-v" { j += 2; continue }
            if t.hasPrefix("-") && t.count > 1 { j += 1; continue }
            break
        }
        guard j < words.count else { return true }
        return !has(awkUnsafe, words[j].text)
    }

    /// uniq 输入 输出：第二个文件会被写掉
    private static func uniqWrites(_ p: Parsed) -> Bool {
        p.commands.contains { words in
            guard let n = nameIndex(words), (words[n].text as NSString).lastPathComponent.lowercased() == "uniq" else { return false }
            // 单独一个 - 是「从管道读」，也算一个文件
            let files = words[(n + 1)...].filter { ($0.text == "-" || !$0.text.hasPrefix("-")) && !$0.text.allSatisfy(\.isNumber) }
            return files.count >= 2
        }
    }

    /// sed 的脚本里 w 文件名、s/…/…/w 文件名 会写文件（-i 在上面的规则里拦了）
    private static let sedWrite = try! NSRegularExpression(pattern: #"((^|[;{}])\s*([\d$,]+\s*)?|/[gpIi\d]*)[wW]\s*\S"#)
    private static func sedWrites(_ p: Parsed) -> Bool {
        for words in p.commands {
            guard let n = nameIndex(words), (words[n].text as NSString).lastPathComponent.lowercased() == "sed" else { continue }
            var scripts: [String] = []
            var j = n + 1
            var sawE = false
            while j < words.count {
                let t = words[j].text
                if t == "-e" || t == "--expression" {
                    if j + 1 < words.count { scripts.append(words[j + 1].text) }
                    sawE = true; j += 2; continue
                }
                if t.hasPrefix("-f") { return true }     // 从文件读脚本：看不到里面写什么
                if t.hasPrefix("-") { j += 1; continue }
                if !sawE { scripts.append(t) }
                break
            }
            if scripts.contains(where: { has(sedWrite, $0) }) { return true }
        }
        return false
    }

    /// open 的东西是个程序（能执行的文件、不在「应用程序」里的 App）：打开就等于运行它
    private static func opensProgram(_ words: [Parsed.Word], after n: Int) -> Bool {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let appDirs = ["/Applications/", "/System/Applications/", "/System/Library/CoreServices/", home + "/Applications/",
                       "/System/Volumes/Preboot/Cryptexes/App/System/Applications/"]
        var j = n + 1
        while j < words.count {
            let t = words[j].text
            j += 1
            if t == "-b" || t == "-u" { j += 1; continue }
            if t.hasPrefix("-") && t != "-a" { continue }
            var arg = t
            if t == "-a" {
                guard j < words.count else { break }
                arg = words[j].text
                j += 1
                guard arg.contains("/") else { continue }      // App 的名字：系统去找，没问题
            }
            if arg.range(of: #"^[A-Za-z][A-Za-z0-9+.\-]*:"#, options: .regularExpression) != nil { continue }   // 链接
            var path = arg
            if path == "~" { path = home } else if path.hasPrefix("~/") { path = home + path.dropFirst() } else if !path.hasPrefix("/") { path = home + "/" + path }
            path = (path as NSString).standardizingPath
            var dir: ObjCBool = false
            guard fm.fileExists(atPath: path, isDirectory: &dir) else { continue }
            if dir.boolValue {
                if path.lowercased().hasSuffix(".app") && !appDirs.contains(where: { (path + "/").hasPrefix($0) }) { return true }
            } else if fm.isExecutableFile(atPath: path) && (path as NSString).pathExtension.isEmpty {
                // 没有扩展名、能执行的文件：打开它会在「终端」里跑（带扩展名的文稿就算有执行位，也是用对应的 App 打开）
                return true
            }
        }
        return false
    }

    /// 命令里有 open（打开 App、文件夹、页面）：跑完要等新窗口出来
    static func opens(_ command: String) -> Bool {
        parse(command).commands.contains { words in
            nameIndex(words).map { (words[$0].text as NSString).lastPathComponent.lowercased() == "open" } ?? false
        }
    }

    // MARK: 并成一行

    /// 一条命令并成一行：上一行以 | & { ( ; 结尾、上一行最后一个词是 then do else、或者这一行以 | && 开头的接着写；
    /// 行尾的 \ 是续行；只有注释的行不要（并成一行以后 # 后面的都会当成注释）；别的换行当成分号
    static func oneLine(_ command: String) -> String {
        var out = ""
        for raw in command.replacingOccurrences(of: "\r", with: "").split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if !out.isEmpty {
                let lastWord = out.split(separator: " ").last.map(String.init) ?? ""
                if out.hasSuffix("\\") {
                    out.removeLast()
                    while out.hasSuffix(" ") { out.removeLast() }
                    out += " "
                } else if ["|", "&", "{", "(", ";"].contains(where: { out.hasSuffix($0) }) || ["then", "do", "else"].contains(lastWord)
                            || line.hasPrefix("|") || line.hasPrefix("&&") {
                    out += " "
                } else {
                    out += "; "
                }
            }
            out += line
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    // MARK: 在后台跑

    struct Result {
        var exit: Int32
        var output: String
        var timedOut: Bool
    }

    /// 在后台跑（不开「终端」窗口），最多 timeout 秒。用 zsh -f（不读你的 .zshrc），在你的个人文件夹里，
    /// 只给系统的 PATH、不接键盘输入。命令在自己的进程组里：跑完、到时间、或者你按了「结束」，连它留在后台的东西一起停掉
    /// （用 open 打开的 App 不在这个组里，不受影响）。不等输出管道关上再收尾：停了以后最多再等 0.4 秒把字收完
    static func run(_ command: String, timeout: TimeInterval = Commands.timeout) async -> Result {
        let job = Job()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (done: CheckedContinuation<Result, Never>) in
                DispatchQueue.global(qos: .userInitiated).async { done.resume(returning: job.run(command, timeout: timeout)) }
            }
        } onCancel: {
            job.stop()
        }
    }

    /// 交给 AI 的输出：太长就截掉
    static func cap(_ text: String, max: Int = 3000) -> String {
        text.count <= max ? text : String(text.prefix(max)) + "\n…(another \(text.count - max) characters cut)"
    }

    private final class Job: @unchecked Sendable {
        private let lock = NSLock()
        private var pid: pid_t = 0
        private var reaped = false
        private var cancelled = false

        /// 你按了「结束」：整组停掉（还没收尸时进程组号一直占着，不会停错别人）
        func stop() {
            lock.lock(); defer { lock.unlock() }
            cancelled = true
            if pid > 0 && !reaped { killpg(pid, SIGKILL) }
        }

        func run(_ command: String, timeout: TimeInterval) -> Result {
            var outPipe: [Int32] = [-1, -1], errPipe: [Int32] = [-1, -1]
            guard pipe(&outPipe) == 0 else { return Result(exit: -1, output: "! no pipe", timedOut: false) }
            guard pipe(&errPipe) == 0 else {
                close(outPipe[0]); close(outPipe[1])
                return Result(exit: -1, output: "! no pipe", timedOut: false)
            }
            let home = FileManager.default.homeDirectoryForCurrentUser.path

            var actions: posix_spawn_file_actions_t?
            posix_spawn_file_actions_init(&actions)
            defer { posix_spawn_file_actions_destroy(&actions) }
            posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
            posix_spawn_file_actions_adddup2(&actions, outPipe[1], 1)
            posix_spawn_file_actions_adddup2(&actions, errPipe[1], 2)
            posix_spawn_file_actions_addchdir(&actions, home)

            var attr: posix_spawnattr_t?
            posix_spawnattr_init(&attr)
            defer { posix_spawnattr_destroy(&attr) }
            // 自己一个进程组；只留上面那三个文件号（向导自己开着的别的东西不给它）；信号恢复默认（向导忽略了 SIGPIPE）
            posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
            posix_spawnattr_setpgroup(&attr, 0)
            var defaults = sigset_t()
            sigemptyset(&defaults)
            for s in [SIGPIPE, SIGINT, SIGQUIT, SIGTERM, SIGHUP, SIGCHLD, SIGALRM, SIGTSTP, SIGTTIN, SIGTTOU, SIGXFSZ, SIGUSR1, SIGUSR2] {
                sigaddset(&defaults, s)
            }
            posix_spawnattr_setsigdefault(&attr, &defaults)
            var noMask = sigset_t()
            sigemptyset(&noMask)
            posix_spawnattr_setsigmask(&attr, &noMask)

            // 只给它这些：系统的 PATH（不用你装的工具，结果说得准）、UTF-8（中文文件名不变成 ?）、不翻页
            let env = ProcessInfo.processInfo.environment
            var vars = ["PATH=/usr/bin:/bin:/usr/sbin:/sbin", "HOME=\(home)", "SHELL=/bin/zsh", "USER=\(NSUserName())",
                        "LOGNAME=\(NSUserName())", "LANG=en_US.UTF-8", "LC_CTYPE=en_US.UTF-8", "PAGER=cat", "MANPAGER=cat", "NO_COLOR=1"]
            for k in ["TMPDIR", "__CF_USER_TEXT_ENCODING"] { if let v = env[k] { vars.append("\(k)=\(v)") } }

            // Keep the array's element type explicit for Swift's imported C overloads.
            let arguments: [String] = ["/bin/zsh", "-f", "-c", command]
            var argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
            var envp: [UnsafeMutablePointer<CChar>?] = vars.map { strdup($0) } + [nil]
            defer { argv.forEach { free($0) }; envp.forEach { free($0) } }
            var child: pid_t = 0
            let rc = posix_spawn(&child, "/bin/zsh", &actions, &attr, &argv, &envp)
            close(outPipe[1]); close(errPipe[1])
            guard rc == 0 else {
                close(outPipe[0]); close(errPipe[0])
                return Result(exit: -1, output: "! zsh did not start (\(rc))", timedOut: false)
            }
            lock.lock()
            pid = child
            if cancelled { killpg(child, SIGKILL) }
            lock.unlock()

            let output = Output()
            let readers = [Reader(fd: outPipe[0], into: output, error: false), Reader(fd: errPipe[0], into: output, error: true)]

            // 等它跑完（先不收尸，进程组号还占着，停留在后台的东西不会停错）
            let exited = DispatchSemaphore(value: 0)
            DispatchQueue.global(qos: .utility).async {
                var info = siginfo_t()
                while waitid(P_PID, id_t(child), &info, WEXITED | WNOWAIT) == -1 && errno == EINTR {}
                exited.signal()
            }
            var timedOut = false
            if exited.wait(timeout: .now() + timeout) == .timedOut {
                timedOut = true
                killpg(child, SIGTERM)
                if exited.wait(timeout: .now() + 1) == .timedOut {
                    killpg(child, SIGKILL)
                    exited.wait()
                }
            }
            // 它留在后台的东西（cmd &）一起停掉
            killpg(child, SIGKILL)
            var status: Int32 = 0
            lock.lock()
            while waitpid(child, &status, 0) == -1 && errno == EINTR {}
            reaped = true
            lock.unlock()

            _ = output.closed.wait(timeout: .now() + 0.4)
            readers.forEach { $0.stop() }
            let signal = status & 0x7f
            let exit: Int32 = timedOut ? -1 : (signal == 0 ? (status >> 8) & 0xff : 128 + signal)
            return Result(exit: exit, output: output.text.trimmingCharacters(in: .whitespacesAndNewlines), timedOut: timedOut)
        }
    }

    /// 收到的字（最多 2 万个字节；错误输出每行前面加「! 」，好让 AI 分得清）
    private final class Output: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        private var open = 2
        let closed = DispatchSemaphore(value: 0)

        func add(_ chunk: Data, error: Bool) {
            lock.lock(); defer { lock.unlock() }
            guard data.count < 20_000 else { return }
            if error {
                var s = String(decoding: chunk, as: UTF8.self)
                if s.hasSuffix("\n") { s.removeLast() }
                data.append(Data((s.split(separator: "\n", omittingEmptySubsequences: false).map { "! " + $0 }.joined(separator: "\n") + "\n").utf8))
            } else {
                data.append(chunk)
            }
        }

        func ended() {
            lock.lock()
            open -= 1
            let all = open == 0
            lock.unlock()
            if all { closed.signal() }
        }

        var text: String {
            lock.lock(); defer { lock.unlock() }
            return String(decoding: data.prefix(20_000), as: UTF8.self)
        }
    }

    /// 一个管道：有字就收，关上了说一声。不阻塞（收尾时随时可以不收了）
    private final class Reader: @unchecked Sendable {
        private let handle: FileHandle
        private let lock = NSLock()
        private var done = false

        init(fd: Int32, into output: Output, error: Bool) {
            handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            handle.readabilityHandler = { [weak self] h in
                let chunk = h.availableData
                guard let self else { return }
                self.lock.lock()
                let already = self.done
                if chunk.isEmpty { self.done = true }
                self.lock.unlock()
                if already { return }
                if chunk.isEmpty {
                    h.readabilityHandler = nil
                    output.ended()
                } else {
                    output.add(chunk, error: error)
                }
            }
        }

        func stop() {
            lock.lock()
            done = true
            lock.unlock()
            handle.readabilityHandler = nil
        }
    }
}
