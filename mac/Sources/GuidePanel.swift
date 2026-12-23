import AppKit

// MARK: - 提问框：一张浅色的圆角卡片（苹果简约的样子，跟着系统的浅色、深色走），平时不抢前台；点进去打字时才让向导变成前台
// 按 ⌃⌥G，它出现在屏幕上方正中间（菜单栏下面）；按住标题那一行或者空白的地方可以拖，每块屏幕记一个位置。
// 向导自己在做的时候，过 1.5 秒收成屏幕下边的小条（Notch.swift），不挡你的界面；要你决定、看结果的时候再放下来；
// 「—」收成小条，右键「—」、小条有更多选项（PanelTuck.swift）。圈住的地方在它下面时往旁边让。
// 和 Windows 版 GuidePanel.cs、GuidePanelTuck.cs（0.6.4–0.6.6）一样

final class GuidePanel: NSPanel, NSTextFieldDelegate {
    /// 自测用：向导的窗口都不摆到屏幕上（不占你的屏幕）
    static var invisibleForTest = false

    // 不占屏幕的自测（--long-test）：窗口不摆出来（照样排版、能画成图）
    override func orderFrontRegardless() { if !GuidePanel.invisibleForTest { super.orderFrontRegardless() } }
    override func makeKeyAndOrderFront(_ sender: Any?) { if !GuidePanel.invisibleForTest { super.makeKeyAndOrderFront(sender) } }
    override func orderFront(_ sender: Any?) { if !GuidePanel.invisibleForTest { super.orderFront(sender) } }

    enum Kind { case info, error, done }

    var onSubmit: ((String) -> Void)?
    var onNext: (() -> Void)?
    /// 「结束」（右上角、小条上，和 Esc 一样）
    var onEnd: (() -> Void)?
    /// 「暂停」「继续」（右上角、小条上）；结束后小结下面的「关闭」
    var onPause: (() -> Void)?
    var onResume: (() -> Void)?
    var onClose: (() -> Void)?
    /// 要打开的设置页，打开后要不要接着看下一步
    var onOpen: ((URL, Bool) -> Void)?
    /// 改设置前问你：true 是「改」
    var onConfirm: ((Bool) -> Void)?
    /// 换了做法（指给我看 / 一起做 / 帮我做）
    var onModeChanged: ((GuideMode) -> Void)?
    /// 「帮我做」：计划和问题摆出来以后点「开始」（带着框里的回答，空着就是按默认来）；计划列好了点「开始做」
    var onStart: ((String) -> Void)?
    /// 停下的任务：「继续做」「换个办法」；「不回的时候」换了
    var onGoOn: (() -> Void)?
    var onOtherWay: (() -> Void)?
    var onAutoWait: ((Int) -> Void)?
    /// 「帮我做」：计划下面的「改一下」；暂停时的「这步教我」；等你做的那一步上的「剩下的你帮我做」（和 Windows 版一样）
    var onRevise: (() -> Void)?
    var onTeach: (() -> Void)?
    var onHandOver: (() -> Void)?
    /// 等你做的那一步上给不给「剩下的你帮我做」（向导用技能设：「帮我做」自己就会接着做，不给）
    var offerHandOver = false
    /// 收起来的控制条上的名字：空的是「向导正在操作：第 k/N 步…」，「帮我做」是「帮我做：第 k/N 步」
    var runTitle = ""
    var activityLabel = ""

    /// 「帮我做」在后台做：不讲解，向导在忙的时候马上收起来，只留最上面的控制条
    var quietRun = false
    /// 点了麦克风
    var onMic: (() -> Void)?
    /// 真正需要回答的澄清问题。普通步骤只显示，不打断用户。
    var onVoiceQuestion: ((String) -> Void)?
    /// 「打字」这一步：「填进去」「复制」
    var onFill: (() -> Void)?
    var onCopy: (() -> Void)?
    /// 「运行命令」这一步：「运行」（「复制」和打字那一步共用）
    var onRun: (() -> Void)?
    /// 你在输入框里改了字（打字、删字、粘贴；听到的字放进来不算）
    var onEdited: (() -> Void)?
    /// 放入文件（0.9.14，和 Windows 0.7 一样）：点了 📎、文件拖到面板上、点了一个文件小块（去掉它）
    var onAttach: (() -> Void)?
    var onDropFiles: (([URL]) -> Void)? { didSet { body.onDropFiles = onDropFiles } }
    var onRemoveFile: ((Int) -> Void)?
    /// 点了一个回答选项：第几个问题、第几个选项
    var onOption: ((Int, Int) -> Void)?
    /// 第一次用：一步一步打开权限。onSetupOpen：「一起做」缺辅助功能时那一行的「去打开」；
    /// onSetupPrimary：卡片上的紫色按钮（打开设置、允许使用麦克风、退出并重新打开）；onSetupSecondary：「不用语音，跳过」
    var onSetupOpen: ((Int) -> Void)?
    var onSetupPrimary: (() -> Void)?
    var onSetupSecondary: (() -> Void)?
    var onRecheck: (() -> Void)?
    var onSkipSetup: (() -> Void)?
    /// 还没提问时的「我的技能」（存着的做法、提醒和定时）
    var onRecipes: (() -> Void)?
    /// 还没提问时的「看我做」：你自己做一遍，向导记下每一步，存成技能
    var onWatch: (() -> Void)?
    /// 「历史记录」：做成的任务记录（看、搜、删）
    var onHistory: (() -> Void)?

    /// 卡片有多宽、两边留多少（和 Windows 0.6.5 一样：520，两边各 18）
    private let width: CGFloat = 520
    private let pad: CGFloat = 18
    private var inner: CGFloat { width - 2 * pad }
    private let body = CardBody()
    private let stack = NSStackView()
    private let titleLabel = NSTextField(labelWithString: "")
    /// 右上角：「结束」永远在最右边、永远在（浅红底、红字）；向导在操作（或暂停了）时左边多一个「暂停 / 继续」；最左边是「—」（收成小条）
    private lazy var stopButton: ControlButton = {
        let b = ControlButton(title: String(localized: "结束"), glyph: .stop, target: self, action: #selector(endTapped))
        b.style = .danger
        b.toolTip = String(localized: "马上停下（也可以随时按 Esc）。改过的地方不会撤销。")
        return b
    }()
    private lazy var pauseButton = ControlButton(title: String(localized: "暂停"), glyph: .pause, target: self, action: #selector(pauseTapped))
    /// 「—」：26×26，只有灰色的字（鼠标移上去才有底色）；一直都在
    private lazy var minusButton: ControlButton = {
        let b = ControlButton(title: "—", glyph: .none, target: self, action: #selector(minusTapped))
        b.style = .plain
        b.square = true
        b.font = .systemFont(ofSize: 13, weight: .bold)
        b.toolTip = String(localized: "收成小条（向导接着做，点小条再打开）。右键：隐藏、默认怎么放")
        b.setAccessibilityLabel(String(localized: "收成小条"))
        b.onRightClick = { [weak self] e in self?.showLookMenu(e, from: b) }
        return b
    }()
    /// 向导在自己操作（「一起做」「帮我做」在做任务）：可以暂停
    private var canPause = false
    /// 暂停着：右上角是「继续」，小条是「已暂停」+「继续」「结束」
    private(set) var paused = false
    /// 小条上的「第 3/25 步」
    private var stepNow = 0
    private var stepMax = 0
    private let field = GuideField()
    private lazy var micButton: VoiceOrb = {
        let b = VoiceOrb(image: Self.symbol("mic.fill"), target: self, action: #selector(micTapped))
        b.isBordered = false
        b.refusesFirstResponder = true
        b.toolTip = String(localized: "说出你的问题（也可以双击 Control、第二下按住不放说）")
        b.setAccessibilityLabel(String(localized: "语音提问"))
        return b
    }()
    /// 小喇叭：它开不开口（只在你用嘴说的时候开口；打字问的本来就不出声）
    private lazy var voiceButton: MicButton = {
        let b = MicButton(image: Self.symbol("speaker.wave.2.fill"), target: self, action: #selector(voiceTapped))
        b.isBordered = false
        b.refusesFirstResponder = true
        return b
    }()
    private func showVoiceButton() {
        voiceButton.image = Self.symbol(Speaker.on ? "speaker.wave.2.fill" : "speaker.slash.fill")
        voiceButton.toolTip = Speaker.on ? String(localized: "语音回复：开着。点开可以选谁的声音，也可以关掉")
                                         : String(localized: "语音回复：关着。点开可以打开")
        voiceButton.setAccessibilityLabel(String(localized: "语音回复和声音"))
        voiceButton.needsDisplay = true
    }
    @objc private func voiceTapped() {
        voiceMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: voiceButton.bounds.height + 4), in: voiceButton)
    }
    /// 小喇叭点开：要不要它开口、现在用哪个声音（换声音在设置里，每种语言各选各的）
    func voiceMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ t: String, _ sel: Selector?, tag: Int = 0, on: Bool = false, enabled: Bool = true) {
            let it = NSMenuItem(title: t, action: sel, keyEquivalent: "")
            it.target = self; it.tag = tag; it.state = on ? .on : .off; it.isEnabled = enabled && sel != nil
            menu.addItem(it)
        }
        add(String(localized: "语音回复"), #selector(voiceOnOff), on: Speaker.on)
        add(String(localized: "说「呼叫小飞」就来"), #selector(wakeOnOff), on: WakeWord.on)
        menu.items.last?.toolTip = String(localized: "不用按键，说「呼叫小飞，帮我……」。向导没打开时麦克风也一直开着，只在这台 Mac 上认字，不上传、不保存；锁屏时不听")
        menu.addItem(.separator())
        if let v = Voices.info(for: Voices.main) { add(String(localized: "声音：\(v.name)"), nil) }
        add(String(localized: "换一个声音…"), #selector(voiceChoose))
        return menu
    }
    @objc private func wakeOnOff() { WakeWord.on.toggle() }
    @objc private func voiceOnOff() { Speaker.on.toggle(); showVoiceButton() }
    @objc private func voiceChoose() { DeskSettings.shared.show(page: .voice) }
    @objc private func menuSettings() { DeskSettings.shared.show() }
    /// 📎 放入文件：在输入框里麦克风左边（和 Windows 一样）；放进来的文件在输入框下面一排小块，点一下去掉；也可以直接把文件拖到面板上
    private lazy var attachButton: MicButton = {
        let b = MicButton(image: Self.symbol("paperclip"), target: self, action: #selector(attachTapped))
        b.isBordered = false
        b.refusesFirstResponder = true
        b.toolTip = String(localized: "放入文件：Excel、Word、PPT、PDF、照片（可以多选，也可以直接拖到这里）。向导在这台 Mac 上读出内容，按内容做任务")
        b.setAccessibilityLabel(String(localized: "放入文件"))
        return b
    }()
    private let filesRow = ChipFlow()
    private let spinner = NSProgressIndicator()
    private let message = NSTextField(wrappingLabelWithString: "")
    /// 字太多时（几十步的清单）：在这一块里滚（滚到最后，看到最新的），面板不会比屏幕高；
    /// 清单只显示最后 5 步，「展开全部」看全部（和 Windows 版一样）
    private let messageDoc = FlippedView()
    private lazy var messageScroll: NSScrollView = {
        let s = NSScrollView()
        s.drawsBackground = false
        s.hasVerticalScroller = true
        s.autohidesScrollers = true
        s.borderType = .noBorder
        s.scrollerStyle = .overlay
        messageDoc.addSubview(message)
        s.documentView = messageDoc
        s.translatesAutoresizingMaskIntoConstraints = false
        return s
    }()
    private lazy var messageHeight = messageScroll.heightAnchor.constraint(equalToConstant: 20)
    private lazy var messageRow = NSStackView(views: [spinner, messageScroll, peek])
    /// 正在做的那个窗口的小图（它不在最前面时，比如后台查机票）：点一下把那个窗口拿到最前面，不用在一堆窗口里找（用户 12-18）
    private lazy var peek: WindowPeek = {
        let p = WindowPeek()
        p.isHidden = true
        p.onClick = { [weak self] in self?.onPeek?() }
        return p
    }()
    var onPeek: (() -> Void)?
    /// 字那一块有多宽：右边摆着小图时让出来
    private var messageTextWidth: CGFloat { inner - 26 - (peek.isHidden ? 0 : WindowPeek.size.width + 8) }
    private lazy var messageWidth = messageScroll.widthAnchor.constraint(equalToConstant: inner - 26)
    /// 摆上 / 换掉 / 拿掉小图（image 是 nil：拿掉）
    func showPeek(_ image: CGImage?, app: String) {
        let hide = image == nil
        if let image { peek.set(image, app: app) }
        guard peek.isHidden != hide else { return }
        peek.isHidden = hide
        messageWidth.constant = messageTextWidth
        if !messageRow.isHidden { fitMessage() }
    }
    var peekShownForTest: Bool { !peek.isHidden }
    func clickPeekForTest() { peek.onClick?() }
    private lazy var expandAllButton: NSButton = {
        let b = NSButton(title: "", target: self, action: #selector(expandAllTapped))
        b.isBordered = false
        b.refusesFirstResponder = true
        b.isHidden = true
        return b
    }()
    /// 整段话（「展开全部」看到的）、清单收起来的那段（平时看到的）
    private var fullMessage = ""
    private var fullKind = Kind.info
    private var fullHeadline: String?
    private var showAll = false
    var resultTextForTest: String { message.stringValue }
    var resultStyleForTest: Bool { body.terminal && message.textColor == NSColor.white && message.font?.pointSize == 16 }
    /// 字比这一块高：在滚
    private(set) var messageScrolls = false
    // 主要的按钮（改、填进去、运行、开始、继续做……）是蓝底白字；别的是灰底的圆角按钮（和 Windows 0.6.5 一样）
    private lazy var changeButton = PillButton(title: String(localized: "改"), target: self, action: #selector(changeTapped))
    private lazy var keepButton = PillButton(title: String(localized: "不改"), style: .secondary, target: self, action: #selector(keepTapped))
    private lazy var openButton = PillButton(title: "", target: self, action: #selector(openTapped))
    private lazy var restartButton = PillButton(title: String(localized: "重启向导"), style: .secondary, target: self, action: #selector(restartTapped))
    private lazy var nextButton = PillButton(title: String(localized: "下一步"), style: .secondary, target: self, action: #selector(nextTapped))
    private lazy var closeButton = PillButton(title: String(localized: "关闭"), style: .secondary, target: self, action: #selector(closeTapped))
    private lazy var fillButton = PillButton(title: String(localized: "填进去"), target: self, action: #selector(fillTapped))
    private lazy var copyButton = PillButton(title: String(localized: "复制"), style: .secondary, target: self, action: #selector(copyTapped))
    private lazy var runButton = PillButton(title: String(localized: "运行"), target: self, action: #selector(runTapped))
    private lazy var startButton = PillButton(title: String(localized: "开始"), target: self, action: #selector(startTapped))
    private lazy var reviseButton = PillButton(title: String(localized: "改一下"), style: .secondary, target: self, action: #selector(reviseTapped))
    private lazy var teachButton: NSButton = {
        let b = PillButton(title: String(localized: "这步教我"), style: .secondary, target: self, action: #selector(teachTapped))
        b.toolTip = String(localized: "换成「指给我看」：下一步圈给你看，你自己点")
        return b
    }()
    private lazy var handOverButton: NSButton = {
        let b = PillButton(title: String(localized: "剩下的你帮我做"), target: self, action: #selector(handOverTapped))
        b.toolTip = String(localized: "换成「帮我做」：从这一步接着在后台做完")
        return b
    }()
    private lazy var goOnButton = PillButton(title: String(localized: "继续做"), target: self, action: #selector(goOnTapped))
    private lazy var otherWayButton: NSButton = {
        let b = PillButton(title: String(localized: "换个办法"), style: .secondary, target: self, action: #selector(otherWayTapped))
        b.toolTip = String(localized: "接着做，但不重复刚才没成的那几下：比如不点日历了，直接把日期打进框里")
        return b
    }()
    private lazy var recheckButton = PillButton(title: String(localized: "再检查一次"), target: self, action: #selector(recheckTapped))
    private lazy var skipButton = PillButton(title: String(localized: "先不管，开始用"), style: .secondary, target: self, action: #selector(skipTapped))
    private lazy var buttons = NSStackView(views: [goOnButton, otherWayButton, startButton, reviseButton, recheckButton, changeButton, keepButton, fillButton, runButton, copyButton,
                                                   openButton, restartButton, nextButton, handOverButton, teachButton, skipButton, closeButton])
    /// 回答选项（一排排按钮）、权限单子（一行一项，缺的有「去打开」）
    private let choices = NSStackView()
    private var optionButtons: [[PillButton]] = []
    private lazy var header = NSStackView()
    /// 输入框：灰色圆角的底、没有边框，麦克风在里面靠右（在听的时候是红的）
    private lazy var fieldRow: FieldBox = {
        let row = FieldBox(views: [field, attachButton, voiceButton, micButton])
        row.setCustomSpacing(2, after: attachButton)
        row.setCustomSpacing(4, after: voiceButton)
        showVoiceButton()
        return row
    }()
    /// 输入框挪到问题下面（在回答问题时）
    private var fieldBelow = false
    private lazy var fieldHeight = field.heightAnchor.constraint(equalToConstant: 30)
    /// 输入框里放字的那一块有多宽：灰底左边留 12、右边 5；字和 📎 中间空 6，📎 28，小喇叭 28，再空 4，语音按钮 46
    private var fieldWidth: CGFloat { inner - 12 - 6 - 28 - 2 - 28 - 4 - VoiceOrb.size.width - 5 }
    /// 正摆着第一次用的权限单子
    private(set) var setupShown = false
    /// 「打字」这一步 AI 写好的字（只读，可以选中）
    private let draftView = NSTextView()
    private lazy var draftScroll: NSScrollView = {
        let s = NSScrollView()
        s.documentView = draftView
        s.hasVerticalScroller = true
        s.hasHorizontalScroller = false
        s.autohidesScrollers = true
        s.borderType = .noBorder
        s.drawsBackground = true
        s.backgroundColor = GuideTheme.track
        s.wantsLayer = true
        s.layer?.cornerRadius = 8
        s.layer?.masksToBounds = true
        return s
    }()
    private lazy var draftHeight = draftScroll.heightAnchor.constraint(equalToConstant: 60)
    // 收成小条（默认在屏幕下边）
    private lazy var notch = GuideNotch()
    /// 隐藏着、要你看一眼时：右下角的小卡片
    private lazy var toast: GuideToast = {
        let t = GuideToast()
        t.onLook = { [weak self] in self?.expand(byUser: true) }
        t.onEnd = { [weak self] in self?.endTapped() }
        return t
    }()
    /// 你把面板收起来了（「—」、右键「收成小条」「隐藏」、拖到屏幕边上），或者开始做事时按「做事的时候面板默认」收起来了：
    /// 向导自己在做的时候不放下来；要你看一眼时小条的点变成橙色闪，隐藏着的在右下角冒小卡片（和 Windows 0.6.4 一样）
    private(set) var tucked = PanelTuckState.none
    /// 你点了小条、「看看」、按了 ⌃⌥G 把它放下来了：这个任务剩下的时间都展开着
    private(set) var userExpanded = false
    /// 向导在做一个任务（问过了、还没做完、没结束）：小条上至少有「结束」
    var working = false { didSet { if working != oldValue && collapsed && notch.isVisible { showNotch() } } }
    /// 要你看一眼（收着的时候）：小条的点橙色闪
    private var needsYouNow = false
    private var collapseTimer: Timer?
    private(set) var collapsed = false
    private var busy = false
    private var pill = ""
    private var pendingPill = ""
    /// 你按 ⌃⌥G、点小刘海放下来的时候
    private var userOpenedAt = Date.distantPast
    private let trustLabel = NSTextField(wrappingLabelWithString: "")
    private lazy var trustButton = PillButton(title: String(localized: "去打开"), target: self, action: #selector(trustTapped))
    private lazy var trustRow = NSStackView(views: [trustLabel, trustButton])
    /// 三种做法：一个分段按钮（灰色的底，选中的那一段是白的、浮起来一点）；下面一行灰字说明（和 Windows 0.6.5 一样）
    private lazy var modeButtons: [PillButton] = GuideMode.allCases.map { m in
        let b = PillButton(title: Self.modeTitle(m), style: .segment, target: self, action: #selector(modePicked(_:)))
        b.tag = m.rawValue
        b.font = .systemFont(ofSize: 12, weight: .medium)
        b.height = 24
        b.refusesFirstResponder = true
        return b
    }
    private lazy var modeRow: NSStackView = {
        let row = SegmentTrack(views: modeButtons)
        row.setAccessibilityElement(true)
        row.setAccessibilityRole(.radioGroup)
        row.setAccessibilityLabel(String(localized: "向导怎么帮你"))
        return row
    }()
    /// 「不回的时候：10 秒后自动 ▾」：做法按钮那一排的最右边（和 Windows 版一样）
    private lazy var autoPickButton: NSButton = {
        let b = NSButton(title: "", target: self, action: #selector(autoPickTapped(_:)))
        b.isBordered = false
        b.refusesFirstResponder = true
        b.toolTip = String(localized: "向导给了建议、你没回的时候怎么办（发送、付款、删除、安装、登录永远等你自己按）")
        return b
    }()
    /// 「我的技能」：还没提问时在做法按钮那一排（存着的做法、提醒和定时）
    private lazy var recipesButton: NSButton = {
        let b = NSButton(title: "", target: self, action: #selector(recipesTapped))
        b.isBordered = false
        b.refusesFirstResponder = true
        let t = String(localized: "我的技能")
        b.attributedTitle = NSAttributedString(string: t, attributes: [.font: NSFont.systemFont(ofSize: 11.5, weight: .medium),
                                                                      .foregroundColor: GuideTheme.accent])
        b.setAccessibilityLabel(t)
        b.toolTip = String(localized: "存着的技能（照着再做一次）、提醒和定时任务")
        b.isHidden = true
        return b
    }()
    /// 「历史记录」（0.9.18）：向导做成的任务，一个窗口里看、搜、删
    private lazy var historyButton: NSButton = {
        let b = NSButton(title: "", target: self, action: #selector(historyTapped))
        b.isBordered = false
        b.refusesFirstResponder = true
        let t = String(localized: "历史记录")
        b.attributedTitle = NSAttributedString(string: t, attributes: [.font: NSFont.systemFont(ofSize: 11.5, weight: .medium),
                                                                      .foregroundColor: GuideTheme.accent])
        b.setAccessibilityLabel(t)
        b.toolTip = String(localized: "向导帮你做成的事：让它做了什么、什么时候、做了哪几步；可以删")
        b.isHidden = true
        return b
    }()
    /// 「看我做」（和 Windows 0.6.3 一样在「我的技能」旁边）：你自己做一遍，向导记下每一步，存成技能
    private lazy var watchButton: NSButton = {
        let b = NSButton(title: "", target: self, action: #selector(watchTapped))
        b.isBordered = false
        b.refusesFirstResponder = true
        let t = String(localized: "看我做")
        b.attributedTitle = NSAttributedString(string: t, attributes: [.font: NSFont.systemFont(ofSize: 11.5, weight: .medium),
                                                                      .foregroundColor: GuideTheme.accent])
        b.setAccessibilityLabel(t)
        b.toolTip = String(localized: "你自己做一遍，向导记下每一步，存成技能：下次它照着做，也能定时自动做。密码、验证码不记")
        b.isHidden = true
        return b
    }()
    private lazy var modeLine: NSStackView = {
        let spacer = NSView()
        spacer.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        let line = NSStackView(views: [modeRow, spacer, watchButton, recipesButton, historyButton, autoPickButton])
        // 一排刚好放下（以前左边的「指给我看」被挤掉一截）
        line.spacing = 5
        line.setCustomSpacing(6, after: historyButton)
        return line
    }()
    static var autoWaitNames: [String] { [String(localized: "每步等我确认"), String(localized: "10 秒后自动"), String(localized: "直接做")] }
    /// 不回的时候：0 每步等我确认，1 10 秒后自动（默认），2 直接做
    var autoWait = 1 { didSet { styleAutoPick() } }
    private let modeHint = NSTextField(wrappingLabelWithString: "")
    private lazy var freefallButton: NSButton = {
        let b = NSButton(title: "Freefall…", target: self, action: #selector(freefallSettings))
        b.isBordered = false
        b.refusesFirstResponder = true
        b.isHidden = true
        b.setContentCompressionResistancePriority(.required, for: .horizontal)
        b.toolTip = String(localized: "可选：连接你自己运行的 Freefall 服务。只指位置，不代操作。")
        return b
    }()
    private lazy var hintRow: NSStackView = {
        let spacer = NSView()
        spacer.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        modeHint.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [modeHint, spacer, freefallButton])
        row.alignment = .centerY
        row.spacing = 6
        return row
    }()
    private var mode = GuideMode.together
    /// 在等你回答（计划里的问题、做到一半问你的）：输入框用来回答
    private(set) var answering = false
    /// 输入框里的提示（nil：平时的「想找什么？」）
    private var fieldPrompt: String?
    private let footnote = NSTextField(wrappingLabelWithString: "")
    private var openURL: URL?
    private var openFollows = false
    /// 圈住的地方（屏幕坐标）：提问框让开它
    private var avoidRect: NSRect?
    /// 两边都让不开，提问框会挡着圈住的地方
    private var blocked = false
    /// 关掉时缩回刘海，缩完才拿走；中间又打开了就不拿走
    private var hideToken = 0
    private weak var screenRef: NSScreen?
    /// 现在那行字是「在听…」
    private var showingListening = false
    /// 正在把听到的字放进输入框（不算你改的）
    private var writingHeard = false

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 540, height: 160),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isFloatingPanel = true
        // 浮在别的窗口上面（菜单栏那一层再高一点：拖到屏幕最上面也不被菜单栏盖住）；你点开的菜单、输入法的候选框还在它上面
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 2)
        // 点按钮、打勾不抢键盘，前台 App 不变（向导替你点的还是它）；只有点进输入框才接收键盘
        becomesKeyOnlyIfNeeded = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true                // 淡淡的影子（系统画）
        hidesOnDeactivate = false
        isMovable = false               // 自己拖（松手时看要不要贴到屏幕边上收成小条）
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        contentView = body

        titleLabel.stringValue = String(localized: "找不到在哪？问小飞")
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = GuideTheme.text
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        // 标题 …… [—][暂停][结束]
        for v in [titleLabel, spacer, minusButton, pauseButton, stopButton] { header.addArrangedSubview(v) }
        header.alignment = .centerY
        header.setCustomSpacing(4, after: minusButton)
        header.setCustomSpacing(6, after: pauseButton)
        pauseButton.isHidden = true
        stylePause()

        field.placeholderString = String(localized: "想找什么？比如：怎么关掉通知预览")
        field.font = .systemFont(ofSize: 15)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.textColor = GuideTheme.text
        field.delegate = self
        // 字长了自动换行，框跟着长高（最多 5 行，再多就在框里滚）
        field.usesSingleLineMode = false
        field.cell?.wraps = true
        field.cell?.isScrollable = false
        field.lineBreakMode = .byWordWrapping
        field.maximumNumberOfLines = 0

        choices.orientation = .vertical
        choices.alignment = .leading
        choices.spacing = 8
        choices.isHidden = true

        spinner.style = .spinning
        spinner.controlSize = .small
        message.font = .systemFont(ofSize: 14.5)
        message.textColor = GuideTheme.text
        message.preferredMaxLayoutWidth = inner - 26
        message.isSelectable = false
        messageRow.alignment = .centerY
        messageRow.spacing = 8

        buttons.spacing = 8

        draftView.frame = NSRect(x: 0, y: 0, width: inner, height: 60)
        draftView.isEditable = false
        draftView.isSelectable = true
        draftView.font = .systemFont(ofSize: 14)
        draftView.textColor = GuideTheme.text
        draftView.drawsBackground = false
        draftView.textContainerInset = NSSize(width: 10, height: 6)
        draftView.isVerticallyResizable = true
        draftView.isHorizontallyResizable = false
        draftView.autoresizingMask = [.width]
        draftView.textContainer?.widthTracksTextView = true
        draftView.textContainer?.containerSize = NSSize(width: inner - 20, height: .greatestFiniteMagnitude)
        draftView.setAccessibilityLabel(String(localized: "AI 写好的字"))
        draftScroll.isHidden = true
        notch.onClick = { [weak self] in self?.expand(byUser: true) }
        notch.onToggle = { [weak self] in self?.pauseTapped() }
        notch.onEnd = { [weak self] in self?.endTapped() }
        notch.onMenu = { [weak self] e in
            guard let self else { return }
            self.showLookMenu(e, from: nil)
        }
        notch.onMoved = { [weak self] bottom, x, screen in
            PanelPrefs.setPillSpot(bottom: bottom, x: x, on: screen)
            guard let self else { return }
            self.screenRef = screen
            self.showNotch()
        }

        trustLabel.font = .systemFont(ofSize: 12)
        trustLabel.textColor = GuideTheme.amber
        trustLabel.preferredMaxLayoutWidth = inner - 140
        trustRow.alignment = .centerY
        trustRow.spacing = 8
        trustRow.isHidden = true

        modeHint.font = .systemFont(ofSize: 12)
        modeHint.textColor = GuideTheme.secondary
        modeHint.preferredMaxLayoutWidth = inner
        modeHint.maximumNumberOfLines = 1
        modeHint.lineBreakMode = .byTruncatingTail

        footnote.font = .systemFont(ofSize: 11)
        footnote.textColor = GuideTheme.secondary
        footnote.preferredMaxLayoutWidth = inner
        footnote.maximumNumberOfLines = 1
        footnote.lineBreakMode = .byTruncatingTail

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 14, left: pad, bottom: 16, right: pad)
        for v in [header, fieldRow, filesRow, messageRow, expandAllButton, choices, draftScroll, buttons, trustRow, modeLine, hintRow, footnote] {
            stack.addArrangedSubview(v)
        }
        filesRow.width = inner
        filesRow.isHidden = true
        filesRow.onRemove = { [weak self] in self?.onRemoveFile?($0) }
        stack.setCustomSpacing(6, after: modeLine)
        stack.setCustomSpacing(4, after: messageRow)
        styleAutoPick()
        stack.translatesAutoresizingMaskIntoConstraints = false
        body.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: body.leadingAnchor),
            stack.topAnchor.constraint(equalTo: body.topAnchor),
            stack.widthAnchor.constraint(equalToConstant: width),
            header.widthAnchor.constraint(equalToConstant: inner),
            header.heightAnchor.constraint(equalToConstant: 26),
            minusButton.widthAnchor.constraint(equalToConstant: 26),
            fieldRow.widthAnchor.constraint(equalToConstant: inner),
            field.widthAnchor.constraint(equalToConstant: fieldWidth),
            fieldHeight,
            micButton.widthAnchor.constraint(equalToConstant: VoiceOrb.size.width),
            micButton.heightAnchor.constraint(equalToConstant: VoiceOrb.size.height),
            attachButton.widthAnchor.constraint(equalToConstant: 28),
            attachButton.heightAnchor.constraint(equalToConstant: 30),
            voiceButton.widthAnchor.constraint(equalToConstant: 28),
            voiceButton.heightAnchor.constraint(equalToConstant: 30),
            filesRow.widthAnchor.constraint(equalToConstant: inner),
            draftScroll.widthAnchor.constraint(equalToConstant: inner),
            draftHeight,
            messageWidth,
            messageHeight,
            modeLine.widthAnchor.constraint(equalToConstant: inner),
            hintRow.widthAnchor.constraint(equalToConstant: inner),
        ])
        fitField()
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onEnd?() }

    // MARK: 几种状态

    /// 问过问题了：⌃⌥G 变成收起、放下提问框（还没问时是按住说话、点一下关掉）
    var asked = false { didSet { updateKeyHint(); recipesButton.isHidden = asked; watchButton.isHidden = asked; historyButton.isHidden = asked } }

    /// 最下面一行（和 Windows 0.6.7 一样）：「双击 Control 开关 · 第二下按住说话 · Esc 结束 · 截图只发给你设好的 AI，不保存 · 版本」；
    /// 说话、隐私的全文在提示里
    private func updateKeyHint() {
        let enabled = mode == .point && FreefallGuide.configuredProvider != nil
        freefallButton.isHidden = mode != .point || asked
        let title = enabled ? String(localized: "Freefall 已启用…") : "Freefall…"
        freefallButton.attributedTitle = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 11.5, weight: .medium), .foregroundColor: GuideTheme.accent])
        freefallButton.setAccessibilityLabel(title)
        if enabled {
            footnote.stringValue = String(localized: "双击 Control 开关 · Esc 结束 · 已选 Freefall，可能转发到云端 · 不可用时用原 AI") + " · " + Self.version
            footnote.toolTip = String(localized: "本机找不到时，会把问题、任务窗口截图和控件名交给你指定的本机 Freefall 服务。服务可能使用云端模型。不可用时用你设好的 AI。") + "\n" + Self.versionLine
        } else {
            footnote.stringValue = String(localized: "双击 Control 开关 · 第二下按住说话 · Esc 结束 · 截图只发给你设好的 AI，不保存") + " · " + Self.version
            footnote.toolTip = privacyText
        }
    }

    /// 隐私的全文（最下面那一行的提示里）
    private var privacyText = ""

    /// 右上角那一排：「暂停」在操作时（或者暂停着）才有；「—」一直都在
    private func layoutHeader() {
        pauseButton.isHidden = !(canPause || paused)
    }

    /// 「暂停」灰底两条竖杠；暂停了变成「继续」蓝底白字三角
    private func stylePause() {
        pauseButton.title = paused ? String(localized: "继续") : String(localized: "暂停")
        pauseButton.glyph = paused ? .play : .pause
        pauseButton.style = paused ? .primary : .secondary
        pauseButton.toolTip = paused ? String(localized: "接着做：先重新看一眼屏幕") : String(localized: "先停一下：手上这一下做完就停，目标和做过的步骤都记着")
        pauseButton.invalidateIntrinsicContentSize()
    }

    /// 向导在自己操作（「一起做」「帮我做」在做任务）：右上角多一个「暂停」，收起来的小条变成控制条；step/max：第几步、最多几步
    func setRun(canPause: Bool, step: Int, max: Int) {
        let changed = self.canPause != canPause
        self.canPause = canPause
        stepNow = step
        stepMax = max
        if changed && isVisible && !collapsed { relayout() }
        if collapsed && notch.isVisible { showNotch() }
    }

    /// 暂停了：「已暂停」+「继续」「结束」。expand：放下提问框（你按的暂停）；false：收着就只在小条上说（你在操作，不挡你）。
    /// canTeach：「帮我做」暂停着，下面多一个「这步教我」
    func showPaused(_ text: String, pill: String, expand: Bool, canTeach: Bool = false) {
        paused = true
        stylePause()
        setMessage(text, kind: .info, busy: false, pill: pill)
        show(open: nil, follow: false, restart: false, next: false, teach: canTeach, present: false)
        self.pill = pendingPill
        if collapsed && !expand { showNotch(); return }
        self.expand(byUser: false)
    }

    /// 你在用任务窗口（和 Windows 0.6.6 的 ShowPaused(expand: false) 一样）：向导停手、让开，不放下面板：
    /// 收着就只换小条上的字（「继续」「结束」，点是橙色的但不闪；隐藏着什么都不摆），开着（你只按了键）就开着、写这一段；
    /// 你停手 3 秒它自己接着做（GuideFlow 里看）
    func showYield(_ text: String, pill: String, canTeach: Bool = false) {
        paused = true
        stylePause()
        setMessage(text, kind: .info, busy: false, pill: pill)
        show(open: nil, follow: false, restart: false, next: false, teach: canTeach, present: false)
        self.pill = pendingPill
        guard asked else { return }
        if collapsed { showNotch(); return }
        expand(byUser: false)
    }

    /// 按了「暂停」、手上这一下还没做完（字还是「做完这一下就停…」）：按钮马上变成「继续」，
    /// 这时再按一下就是不停了、接着做（不会被当成又按了一次暂停）
    func markPausing() {
        guard !paused else { return }
        paused = true
        stylePause()
        if isVisible && !collapsed { relayout() }
        if collapsed && notch.isVisible { showNotch() }
    }

    /// 接着做了（或者结束了）：「继续」变回「暂停」
    func clearPaused() {
        guard paused else { return }
        paused = false
        stylePause()
        if isVisible && !collapsed { relayout() }
        if collapsed && notch.isVisible { showNotch() }
    }

    /// 结束了：一张小结（做了什么、还没做什么），留着等你看完点「关闭」。
    /// why：开发模式下「为什么停？」点一个（点了就是回答，不是新的问题）
    func showEnded(_ text: String, why: [String]? = nil) {
        paused = false
        canPause = false
        avoidRect = nil
        stylePause()
        setMessage(text, kind: .info, busy: false, pill: String(localized: "已结束"), terminal: true)
        if let why { setChoices([(nil, why)]) }
        show(open: nil, follow: false, restart: false, next: false, close: true)
        if collapsed || !isVisible { expand(byUser: false) }
    }

    /// 结束的小结上接一句（「改进建议已记下」）
    func appendEnded(_ line: String) {
        setMessage(fullMessage + "\n\n" + line, kind: .info, busy: false, pill: String(localized: "已结束"), terminal: true)
        show(open: nil, follow: false, restart: false, next: false, close: true)
    }

    /// 任务停下来了（交接时 AI 看出卡住了、做不了，或者到了保险的步数）：等你选「继续做」（stuck：再多一个「换个办法」）；
    /// 右上角「结束」照样在。不倒计时：只有你能让它接着做
    func showCheckpoint(_ text: String, stuck: Bool) {
        paused = false
        canPause = false
        stylePause()
        quietRun = false
        setMessage(text, kind: .info, busy: false, pill: stuck ? String(localized: "好像卡住了") : String(localized: "还没做完"))
        show(open: nil, follow: false, restart: false, next: false, goOn: true, otherWay: stuck)
        if collapsed || !isVisible { expand(byUser: false) }
    }

    /// 测试用：右上角 / 小条上的「暂停 / 继续」「结束」现在在屏幕上的哪里（收着时是小条上的）：测试真的去点它
    var toggleOnScreen: NSRect? {
        if collapsed { return notch.toggleOnScreen }
        guard isVisible, !pauseButton.isHidden else { return nil }
        return convertToScreen(pauseButton.convert(pauseButton.bounds, to: nil))
    }
    /// 测试用：提问框上「我的技能」在屏幕上的位置
    var recipesOnScreen: NSRect? {
        guard isVisible, !collapsed, !recipesButton.isHidden else { return nil }
        return convertToScreen(recipesButton.convert(recipesButton.bounds, to: nil))
    }
    /// 测试用：提问框上「看我做」在屏幕上的位置
    var watchOnScreen: NSRect? {
        guard isVisible, !collapsed, !watchButton.isHidden else { return nil }
        return convertToScreen(watchButton.convert(watchButton.bounds, to: nil))
    }
    var endOnScreen: NSRect? {
        if collapsed { return notch.endOnScreen }
        guard isVisible else { return nil }
        return convertToScreen(stopButton.convert(stopButton.bounds, to: nil))
    }
    var closeOnScreen: NSRect? {
        guard isVisible, !collapsed, !buttons.isHidden, !closeButton.isHidden else { return nil }
        return convertToScreen(closeButton.convert(closeButton.bounds, to: nil))
    }
    /// 测试用：真的点一下（屏幕坐标的这一块的正中间）：按下、松开送给向导自己的窗口（提问框、小条），和你用鼠标点一样走一遍，
    /// 但光标不动、别的 App 收不到
    private static var testClicks = 0
    static func clickForTest(_ r: NSRect?) -> Bool {
        guard let r else { return false }
        let p = NSPoint(x: r.midX, y: r.midY)
        guard let w = NSApp.windows.first(where: { $0.isVisible && $0.frame.contains(p) && ($0 is GuidePanel || $0 is GuideNotch || $0 is GuideToast) })
        else { return false }
        return postClick(p, in: w)
    }

    /// 测试用：在向导自己的这个窗口里（屏幕坐标的这一点）真的点一下：「我的技能」窗口、它上面的框也用这个
    static func postClick(_ p: NSPoint, in w: NSWindow) -> Bool {
        guard w.isVisible, w.frame.contains(p) else { return false }
        let at = w.convertPoint(fromScreen: p)
        let t = ProcessInfo.processInfo.systemUptime
        // 每一下点击一个新的编号（按下、松开同一个号），和系统发来的点击一样
        testClicks += 1
        let n = 9000 + testClicks
        guard let down = NSEvent.mouseEvent(with: .leftMouseDown, location: at, modifierFlags: [], timestamp: t, windowNumber: w.windowNumber,
                                            context: nil, eventNumber: n, clickCount: 1, pressure: 1),
              let up = NSEvent.mouseEvent(with: .leftMouseUp, location: at, modifierFlags: [], timestamp: t + 0.05, windowNumber: w.windowNumber,
                                          context: nil, eventNumber: n, clickCount: 1, pressure: 0) else { return false }
        // 按下、松开都排进 App 的事件队列，由 App 自己分给窗口，和系统送来的点击走同一条路。
        // （直接 window.sendEvent 按下去的话，系统按钮第二次就收不到：那条路和真的点击不一样）点完要等一下才生效
        NSApp.postEvent(down, atStart: false)
        NSApp.postEvent(up, atStart: false)
        return true
    }

    /// 测试用：小条上写的字、有哪几个按钮
    var notchText: String { notch.isVisible ? notch.text : "" }
    var notchControls: BarControls { notch.controls }
    var isBusy: Bool { busy }
    var notchFrame: NSRect? { notch.isVisible ? notch.frame : nil }

    static func modeTitle(_ m: GuideMode) -> String {
        switch m {
        case .point: return String(localized: "指给我看")
        case .together: return String(localized: "一起做")
        case .goal: return String(localized: "帮我做")
        }
    }

    /// 选中的那一段是白的（浮起来一点），下面一行短短的灰字说它怎么做，全文在提示里（和 Windows 0.6.5 一样）
    func setMode(_ m: GuideMode) {
        mode = m
        updateKeyHint()
        for b in modeButtons {
            let on = b.tag == m.rawValue
            b.style = on ? .segmentOn : .segment
            b.setAccessibilityRole(.radioButton)
            b.setAccessibilityValue(on ? 1 : 0)
        }
        let how: String, short: String
        switch m {
        case .point:
            how = String(localized: "圈出来给你看，你自己点。")
            short = String(localized: "圈出来给你看，你自己点。")
        case .together:
            how = String(localized: "能做的向导直接做（点、滚、改设置、填字），不一步步问你；你随时可以自己插手。")
            short = String(localized: "能做的向导直接做，你随时可以插手。")
        case .goal:
            how = String(localized: "说一句要做什么：向导直接开始，在后台一口气做完，最后给你一张改动清单。")
            short = String(localized: "说一句，一口气做完。")
        }
        modeLong = how + (m == .goal ? String(localized: "发送、删除、安装都直接做；付款、密码你自己来。") : String(localized: "发送、付款、删除留给你自己按。"))
        modeHint.stringValue = short + (m == .goal ? String(localized: "发送、删除、安装都直接做；付款、密码你自己来。") : String(localized: "发送、付款、删除留给你按。"))
        modeHint.toolTip = modeLong
        for b in modeButtons { b.toolTip = b.tag == m.rawValue ? modeLong : nil }
        if isVisible { relayout() }
    }
    /// 做法的说明全文（提示里）
    private var modeLong = ""

    /// 输入框里的提示（nil：平时的「想找什么？」）
    func setFieldPrompt(_ prompt: String?) {
        fieldPrompt = prompt
        field.placeholderString = prompt ?? String(localized: "想找什么？比如：怎么关掉通知预览")
        fitField()
    }

    /// 输入框跟着字长高：一行起，最多 5 行；再多就在框里滚（光标在哪滚到哪）。空着的时候按提示的字算
    func fitField() {
        guard let base = field.cell as? NSTextFieldCell, let cell = base.copy() as? NSTextFieldCell else { return }
        let bounds = NSRect(x: 0, y: 0, width: fieldWidth, height: 10_000)
        func height(_ text: String) -> CGFloat {
            cell.stringValue = text
            return ceil(cell.cellSize(forBounds: bounds).height)
        }
        let one = height("测")
        let line = max(1, height("测\n测") - one)
        let typed = (field.currentEditor() as? NSTextView)?.string ?? field.stringValue
        let shown = typed.isEmpty ? (field.placeholderString ?? "") : typed
        let h = min(max(one, height(shown)), one + 4 * line)
        guard abs(fieldHeight.constant - h) > 0.5 else { return }
        fieldHeight.constant = h
        if isVisible { relayout() }
    }

    /// 输入框放在问题下面（回答问题时：先看到问题和选项，再看到回答的框），平时放在最上面
    private func placeField(below: Bool) {
        guard below != fieldBelow else { return }
        fieldBelow = below
        for v in [fieldRow, filesRow] as [NSView] {
            stack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        let anchor: NSView = below ? choices : header
        let at = (stack.arrangedSubviews.firstIndex(of: anchor) ?? 0) + 1
        stack.insertArrangedSubview(fieldRow, at: at)
        stack.insertArrangedSubview(filesRow, at: at + 1)
        syncFilesRow()
    }

    /// focus：变成前台、光标放进框里（到时间的卡片不抢你正在用的窗口）
    func showAsking(on screen: NSScreen, mode: GuideMode, focus: Bool = true) {
        body.terminal = false
        screenRef = screen
        avoidRect = nil
        paused = false
        canPause = false
        stylePause()
        collapseTimer?.invalidate()
        collapsed = false
        busy = false
        working = false
        // 新问一个问题：你上一个任务里收起来的、放下来的都不算了，面板回到上边（和 Windows 0.6.4 的 ResetTuck 一样）
        tucked = .none
        userExpanded = false
        needsYouNow = false
        atBottom = false
        toast.orderOut(nil)
        stopCountdown()
        notch.hide()
        asked = false
        field.stringValue = ""
        messageRow.isHidden = true
        draftScroll.isHidden = true
        buttons.isHidden = true
        trustRow.isHidden = true
        answering = false
        setChoices([])
        placeField(below: false)
        leaveSetupLayout()
        setFieldPrompt(nil)
        // 最下面一行只写「双击 Control 开关 · 第二下按住说话 · Esc 结束 · 截图只发给你设好的 AI，不保存 · 版本」，全文在提示里
        privacyText = (ScreenGuide.autoVoice
            ? String(localized: "打开就在听：直接说，说完一停就去做，不用按回车；做的时候也在听，可以插话，说「停」「继续」「结束」也行。也可以打字（一打字就不听了，也不出声）。说的话只在这台 Mac 上转成文字。要看下一步时才截一张当前屏幕，和问题一起交给你设好的 AI 服务，不保存。")
            : String(localized: "打字按回车，或者双击 Control、第二下按住不放说，松开就问（说的话只在这台 Mac 上转成文字）。要看下一步时才截一张当前屏幕，和问题一起交给你设好的 AI 服务，不保存。"))
            + "\n" + Self.versionLine
        updateKeyHint()
        setMode(mode)
        relayout()
        appear()
        if focus { focusField() } else { orderFrontRegardless() }
    }

    /// 输入法正在提问框里拼字：这时的 Esc 留给输入法（取消拼字），不关向导
    var isComposing: Bool { (field.currentEditor() as? NSTextView)?.hasMarkedText() ?? false }

    /// 输入框里还什么都没有（也没在拼字）
    var fieldIsEmpty: Bool { field.stringValue.isEmpty && !isComposing }

    /// 开发用（--live-test）：问题是自动填的，提问框只摆出来、不变成前台，不抢你正在打字的窗口
    static var quiet = false

    /// 向导变成前台、光标放进提问框：输入法（包括 Typefly 自己）才能在里面正常打中文
    func focusField() {
        // 你收起来、隐藏了：不为了等你回答把面板打开、抢键盘（小条闪、右下角的卡片已经在提醒你；和 Windows 不一样，Windows 会打开）
        guard tucked == .none else { return }
        if Self.quiet { orderFrontRegardless(); return }
        NSApp.activate()
        makeKeyAndOrderFront(nil)
        makeFirstResponder(field)
    }

    func showBusy(_ text: String, pill: String? = nil) {
        setMessage(text, kind: .info, busy: true, pill: pill ?? String(localized: "向导在看…"))
        show(open: nil, follow: false, restart: false, next: false)
    }

    // MARK: 语音

    /// 开始听：麦克风变红，提示怎么说完、用的是哪个麦克风。clear：清空输入框（刚开始听的时候）
    func showListening(_ hint: String, mic: String? = nil, clear: Bool = true) {
        if clear { field.stringValue = ""; fitField() }
        if answering {
            // 在回答向导的问题：计划、问题留着不换，只换输入框里的提示
            field.placeholderString = hint
            fitField()
            micOn(true)
            return
        }
        var text = "🎙 " + hint
        if let mic, !mic.isEmpty { text += "\n" + String(localized: "用的麦克风：\(mic)") }
        setMessage(text, kind: .info, busy: false, pill: String(localized: "在听…"))
        showingListening = true
        buttons.isHidden = true
        micOn(true)
        relayout()
    }

    /// 边说边把听到的字放进输入框
    func showHeard(_ text: String) {
        writingHeard = true
        if text != field.stringValue { VoiceLight.shared.heardWords() }
        field.stringValue = text
        field.currentEditor()?.selectedRange = NSRange(location: (text as NSString).length, length: 0)
        writingHeard = false
        fitField()
    }

    /// 在做事的时候也在听：只把麦克风点亮，不换掉正在说的那一步
    func micOn(_ on: Bool) {
        let changed = VoiceLight.shared.listening != on
        VoiceLight.shared.listening = on
        micButton.refresh()
        if changed && collapsed && notch.isVisible { showNotch() }
    }
    /// 它开口、闭嘴了：图标跟着换样子
    func voiceChanged() { micButton.refresh() }
    var micFrameForTest: NSRect { micButton.frame }

    /// 声音越大，竖条跳得越高
    func showLevel(_ level: Float) {
        VoiceLight.shared.heard(CGFloat(level))
    }

    func listeningEnded() {
        micOn(false)
        if answering { setFieldPrompt(fieldPrompt) }      // 问题还留着：提示换回「在这里回答」
    }

    /// 不听了、也不问（你开始打字了、一直没人说话）：「在听…」那行拿掉，回到平时提问的样子；框里的字留着
    func listeningStopped() {
        listeningEnded()
        guard showingListening else { return }
        showingListening = false
        messageRow.isHidden = true
        relayout()
    }

    /// 测试用：输入框里的字、提示、麦克风是不是红的（在听）、选中的做法
    var fieldText: String { field.stringValue }
    var fieldPlaceholder: String { field.placeholderString ?? "" }
    var modeShown: GuideMode { modeButtons.first { $0.style == .segmentOn }.flatMap { GuideMode(rawValue: $0.tag) } ?? mode }
    /// 做法的说明全文（提示里的）、做法下面那一行短的
    var modeHintText: String { modeLong }
    var modeCaptionText: String { modeHint.stringValue }
    /// 测试用：和点了「开始」、点了那个做法一样
    func pressStartForTest() { startTapped() }
    func pickModeForTest(_ m: GuideMode) { modePicked(modeButtons[m.rawValue]) }
    var micIsOn: Bool { VoiceLight.shared.listening }
    func setFieldTextForTest(_ text: String) { field.stringValue = text; fitField() }
    /// 测试用：输入框多高、有几排选项按钮、点第几个问题的第几个选项、权限单子上写什么
    var fieldHeightForTest: CGFloat { fieldHeight.constant }
    var optionTitles: [[String]] { optionButtons.map { $0.map(\.title) } }
    /// 测试用：框里现在的提示（nil：平时的）
    var fieldPromptForTest: String? { fieldPrompt }
    func pickOptionForTest(_ q: Int, _ o: Int) { if q < optionButtons.count, o < optionButtons[q].count { optionTapped(optionButtons[q][o]) } }
    var choicesText: String {
        choices.isHidden ? "" : choices.arrangedSubviews.flatMap { v -> [String] in
            if let t = v as? NSTextField { return [t.stringValue] }
            if let row = v as? NSStackView {
                return row.arrangedSubviews.compactMap { ($0 as? NSTextField)?.stringValue ?? ($0 as? NSButton).map { "[\($0.title)]" } }
            }
            return []
        }.joined(separator: " ")
    }
    func pressSetupOpenForTest(_ i: Int) { onSetupOpen?(i) }
    var footnoteText: String { footnote.stringValue }
    /// 最下面一行放得下、版本号看得到（测试用）
    var footnoteFitsForTest: Bool {
        (footnote.stringValue as NSString).size(withAttributes: [.font: footnote.font ?? .systemFont(ofSize: 11)]).width <= inner
    }
    var footnoteTipForTest: String { footnote.toolTip ?? "" }
    var widthForTest: CGFloat { frame.width }
    /// 测试用：光标放进输入框，但不变成前台、不接收键盘（不抢你正在打字的窗口）
    func attachFieldForTest() { makeFirstResponder(field) }
    /// 测试用：和在输入框里按回车一样
    func pressEnterForTest() { onSubmit?(field.stringValue) }

    private static func symbol(_ name: String) -> NSImage {
        let config = NSImage.SymbolConfiguration(pointSize: 19, weight: .medium)
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config) ?? NSImage()
    }

    /// 向导正要自己点这一步
    /// 向导正要自己做这一步
    func showAuto(number: Int, text: String) {
        setMessage(String(localized: "第 \(number) 步（自动）：\(text)"), kind: .info, busy: true,
                   pill: String(localized: "第 \(number) 步 · 自动在做"))
        show(open: nil, follow: false, restart: false, next: false)
        Self.onAutoForTest?(stateLine)
    }

    /// 自测用：「第 N 步（自动）」一摆出来就告诉自测（很快的命令一下就跑完，定时去看会错过）
    static var onAutoForTest: ((String) -> Void)?

    /// 滚动这一步（不编号，不算在步数里）：auto 是向导正要自己滚；不然是请你自己滑，滑好点「下一步」
    func showScroll(say: String, dir: ScrollDirection, auto: Bool, pointing: Bool, note: String? = nil) {
        var text = auto ? String(localized: "滑动（自动）：\(say)") : String(localized: "滑动：\(say)")
        if !auto {
            text += "\n" + (pointing ? String(localized: "（在圈住的地方\(dir.zh)滑一下，滑好了点「下一步」）")
                                     : String(localized: "（\(dir.zh)滑一下，滑好了点「下一步」）"))
        }
        if let note { text += "\n" + note }
        setMessage(text, kind: .info, busy: auto, pill: auto ? String(localized: "自动在滑") : String(localized: "等你滑一下"))
        show(open: nil, follow: false, restart: false, next: !auto)
    }

    /// 改设置前问你
    func showConfirm(number: Int, question: String) {
        setMessage(String(localized: "第 \(number) 步：\(question)"), kind: .info, busy: false,
                   pill: String(localized: "第 \(number) 步 · 等你决定"))
        show(open: nil, follow: false, restart: false, next: false, confirm: true)
    }

    /// 「打字」这一步：AI 写好的字放在框里给你看；「填进去」替你填（不按发送），「复制」你自己粘贴
    func showType(number: Int, say: String, text: String, canFill: Bool, note: String? = nil, yours: Bool = false) {
        var msg = yours ? say : String(localized: "第 \(number) 步：\(say)")
        msg += "\n" + (note ?? (canFill ? String(localized: "（点「填进去」，向导替你填好，发送你自己按）")
                                        : String(localized: "（点「复制」，再到那个框里按 ⌘V 粘贴）")))
        setMessage(msg, kind: .info, busy: false, pill: yours ? Self.yoursPill : String(localized: "第 \(number) 步 · 字写好了"),
                   headline: yours ? Self.yoursHeadline(number) : nil)
        setDraft(text, code: false)
        show(open: nil, follow: false, restart: false, next: true, fill: canFill, copy: true)
    }

    /// 「运行命令」这一步：完整的命令放在框里给你看；「运行」在后台替你跑（不开「终端」窗口），「复制」你自己到「终端」里跑。
    /// canRun：向导肯不肯跑（删东西、装软件、sudo……这种不给「运行」）
    func showCommand(number: Int, say: String, command: String, canRun: Bool, note: String? = nil, yours: Bool = false) {
        var msg = yours ? say : String(localized: "第 \(number) 步：\(say)")
        msg += "\n" + (note ?? String(localized: "（点「运行」，向导在后台替你跑这条命令，不开窗口；跑出来的结果交给 AI 看下一步）"))
        setMessage(msg, kind: .info, busy: false, pill: yours ? Self.yoursPill : String(localized: "第 \(number) 步 · 等你运行"),
                   headline: yours ? Self.yoursHeadline(number) : nil)
        setDraft(command, code: true)
        show(open: nil, follow: false, restart: false, next: true, copy: true, run: canRun)
    }

    /// 框里放 AI 写好的字（code：是一条命令，用等宽字）
    private func setDraft(_ text: String, code: Bool) {
        draftView.string = text
        draftView.font = code ? .monospacedSystemFont(ofSize: 13, weight: .regular) : .systemFont(ofSize: 14)
        draftView.setAccessibilityLabel(code ? String(localized: "要运行的命令") : String(localized: "AI 写好的字"))
        draftView.setSelectedRange(NSRange(location: 0, length: 0))
        if let lm = draftView.layoutManager, let tc = draftView.textContainer {
            lm.ensureLayout(for: tc)
            draftHeight.constant = min(max(ceil(lm.usedRect(for: tc).height) + 14, 44), 150)
        }
        draftScroll.isHidden = false
    }

    static let answerPill = String(localized: "需要你回答")
    static let yoursPill = String(localized: "需要你自己做")
    static func yoursHeadline(_ number: Int) -> String {
        number > 0 ? String(localized: "需要你自己做（第 \(number) 步）") : String(localized: "需要你自己做")
    }

    /// 「帮我做」：最上面一行「需要你回答」，然后是计划、会改什么，每个问题下面一排可以点的回答，再下面是回答的框（可以打字、直接说）；
    /// 只有一个问题时点一个回答就答完了，好几个问题时都点好了才答完；回车或「开始」也是答完。答完了给你看计划，等你点「开始做」
    /// 计划里的问题：第一个回答是向导推荐的（有 2 个以上回答时标「（推荐）」），不回答就按它做（和 Windows 0.6.6 一样）
    static var recommendedMark: String { String(localized: "（推荐）") }
    static func shownOptions(_ options: [String]) -> [String] {
        options.count > 1 ? [options[0] + recommendedMark] + options.dropFirst() : options
    }
    /// 计划里的问题下面的按钮：有能点的回答是「不回答就按推荐的做」，没有是「不回答，直接开始」（倒计时也是这句）
    static func planStartTitle(_ questions: [PlanQuestion]) -> String {
        questions.contains { !$0.options.isEmpty } ? String(localized: "不回答就按推荐的做") : String(localized: "不回答，直接开始")
    }

    func showPlan(_ text: String, questions: [PlanQuestion]) {
        // 和 Windows 版一样：空着点按钮就开始，没回答的问题按推荐的（第一个回答）来，没有回答可点的按向导自己的判断来；打了字按回车就是回答
        startButton.title = Self.planStartTitle(questions)
        let many = questions.count > 1
        setMessage(text, kind: .info, busy: false, pill: Self.answerPill,
                   headline: many ? String(localized: "需要你回答：开始前有 \(questions.count) 个问题") : String(localized: "需要你回答：开始前有个问题"))
        setChoices(questions.enumerated().map { i, q in (many ? "\(i + 1). \(q.text)" : q.text, Self.shownOptions(q.options)) })
        let anyOptions = questions.contains { !$0.options.isEmpty }
        startAnswering(anyOptions ? String(localized: "点上面的回答，或者在这里打字、直接说")
                                  : String(localized: "在这里回答（可以直接说）"))
        show(open: nil, follow: false, restart: false, next: false, start: true)
        onVoiceQuestion?((many ? String(localized: "开始前问你 \(questions.count) 件事。") : "") + questions.map(\.text).joined(separator: "\n"))
    }

    /// 「帮我做」：计划列好了，等你点「开始做」（或者「改一下」重新说）。和 Windows 版一样
    func showPlanConfirm(_ plan: String) {
        setMessage((plan.isEmpty ? "" : plan + "\n\n") + String(localized: "点「开始做」，面板会收成小条，只在小条上显示进度；随时可以暂停或结束。"),
                   kind: .info, busy: false, pill: String(localized: "等你确认"))
        startButton.title = String(localized: "开始做")
        show(open: nil, follow: false, restart: false, next: false, start: true, revise: true)
    }

    /// 「改一下」：原来那句话放回输入框（全选），改完按回车重新列计划
    func editRequest(_ text: String, message: String? = nil) {
        setMessage(message ?? String(localized: "改一下要做的事，按回车重新列计划。"), kind: .info, busy: false, pill: String(localized: "等你改"))
        show(open: nil, follow: false, restart: false, next: false)
        field.stringValue = text
        fitField()
        focusField()
        field.currentEditor()?.selectAll(nil)
    }

    /// 框里放一段字（全选）、换个提示：给技能改名
    func editField(_ text: String, prompt: String) {
        setFieldPrompt(prompt)
        field.stringValue = text
        fitField()
        focusField()
        field.currentEditor()?.selectAll(nil)
    }

    /// 「帮我做」开始做了：马上收起来，只留最上面的控制条（「帮我做：第 k/N 步」「暂停」「结束」）
    func runQuietly(_ text: String) {
        setMessage(text, kind: .info, busy: true, pill: String(localized: "帮我做"))
        show(open: nil, follow: false, restart: false, next: false, present: false)
        pill = pendingPill
        guard asked else { return }
        collapse()
    }

    /// 测试用：下面那一排现在摆着的按钮上的字；点那个按钮（和你点一样）；它在屏幕上的哪里（测试真的去点它）
    var buttonTitlesForTest: [String] {
        buttons.isHidden ? [] : buttons.arrangedSubviews.compactMap { $0 as? NSButton }.filter { !$0.isHidden }.map(baseTitle)
    }
    /// 现在提问框里的整段话（「展开全部」看到的那样）
    var currentMessage: String { fullMessage }
    /// 按钮上的字（在倒计时的：去掉「（10 秒后自动）」）
    private func baseTitle(_ b: NSButton) -> String { b === countdownButton ? countdownTitle : b.title }
    private func shownButton(_ title: String) -> NSButton? {
        buttons.isHidden ? nil : buttons.arrangedSubviews.compactMap { $0 as? NSButton }.first { !$0.isHidden && baseTitle($0) == title }
    }
    func pressButtonForTest(_ title: String) { shownButton(title)?.performClick(nil) }
    /// 测试用：第 q 个问题的第 o 个回答按钮在屏幕上的位置（「为什么停？」那几个也是）
    func optionOnScreen(_ q: Int, _ o: Int) -> NSRect? {
        guard isVisible, !collapsed, q < optionButtons.count, o < optionButtons[q].count else { return nil }
        let b = optionButtons[q][o]
        return convertToScreen(b.convert(b.bounds, to: nil))
    }
    func buttonOnScreen(_ title: String) -> NSRect? {
        guard isVisible, !collapsed, let b = shownButton(title) else { return nil }
        return convertToScreen(b.convert(b.bounds, to: nil))
    }
    /// 测试用：在倒计时的按钮上现在写着什么（没在倒计时是 ""）
    var countdownForTest: String { countdownButton?.title ?? "" }
    /// 测试用：「展开全部」那一行（没有是 ""）、提问框里现在看得到的字（清单收起来的样子）
    var expandAllForTest: String { expandAllButton.isHidden ? "" : expandAllButton.title }
    var shownMessageForTest: String { message.stringValue }
    func toggleExpandAllForTest() { expandAllTapped() }
    var messageHeightForTest: CGFloat { messageHeight.constant }

    /// 做到一半，只有你能决定的事：最上面一行「需要你回答」，问题，可以点的回答，下面是回答的框（可以打字、直接说）
    func showQuestion(number: Int, question: String, options: [String] = []) {
        setMessage(question, kind: .info, busy: false, pill: Self.answerPill,
                   headline: number > 0 ? String(localized: "需要你回答（第 \(number) 步）") : String(localized: "需要你回答"))
        setChoices(options.isEmpty ? [] : [(nil, options)])
        startAnswering(options.isEmpty ? String(localized: "在这里回答（可以直接说）")
                                       : String(localized: "点上面的回答，或者在这里打字、直接说"))
        show(open: nil, follow: false, restart: false, next: false)
        onVoiceQuestion?(question + (options.isEmpty ? "" : " " + options.prefix(4).joined(separator: String(localized: "，还是"))))
    }

    private func startAnswering(_ prompt: String) {
        answering = true
        field.stringValue = ""
        placeField(below: true)
        setFieldPrompt(prompt)
        updateKeyHint()
    }

    /// 回答选项：每个问题一行字（可以没有），下面一排按钮（放不下就折到下一排）
    private func setChoices(_ rows: [(label: String?, options: [String])]) {
        for v in choices.arrangedSubviews { choices.removeArrangedSubview(v); v.removeFromSuperview() }
        optionButtons = []
        for (qi, row) in rows.enumerated() {
            if let l = row.label {
                let t = NSTextField(wrappingLabelWithString: l)
                t.font = .systemFont(ofSize: 15, weight: .medium)
                t.preferredMaxLayoutWidth = inner
                choices.addArrangedSubview(t)
            }
            let buttons: [PillButton] = row.options.enumerated().map { oi, o in
                let b = PillButton(title: o, target: self, action: #selector(optionTapped(_:)))
                b.tag = qi * 100 + oi
                // 和 Windows 0.6.5 一样：32 高、13 号字
                b.height = 32
                b.font = .systemFont(ofSize: 13, weight: .medium)
                b.style = .option
                b.setAccessibilityLabel(String(localized: "回答：\(o)"))
                return b
            }
            optionButtons.append(buttons)
            var line: [PillButton] = []
            var used: CGFloat = 0
            func flush() {
                guard !line.isEmpty else { return }
                let h = NSStackView(views: line)
                h.spacing = 8
                choices.addArrangedSubview(h)
                line = []
                used = 0
            }
            for b in buttons {
                let w = min(b.intrinsicContentSize.width, inner)
                if !line.isEmpty && used + 8 + w > inner { flush() }
                used += (line.isEmpty ? 0 : 8) + w
                line.append(b)
            }
            flush()
        }
        choices.isHidden = choices.arrangedSubviews.isEmpty
    }

    /// 好几个问题时：点过的那个回答是蓝底白字，同一题别的变回浅蓝底
    func markOption(_ q: Int, _ o: Int) {
        guard q < optionButtons.count else { return }
        for (i, b) in optionButtons[q].enumerated() { b.style = i == o ? .primary : .option }
    }

    // MARK: 第一次用：权限单子

    /// 一步一步打开权限：最上面「1/3 · 屏幕录制」、一排小点，为什么要它、现在点哪里，一个紫色按钮（麦克风那步还有「不用语音，跳过」）
    struct SetupCard {
        var headline: String
        var text: String
        var dots: [SetupDot]
        var primary: String?
        var primaryEnabled = true
        var secondary: String?
        var pill: String
        var done = false
        /// 下面要不要「先不管，开始用」
        var skipAll = true
    }

    /// 小点：好了（绿）、正在这一步（紫）、后面的（灰圈）、跳过的（虚圈）
    enum SetupDot { case done, current, later, skipped }

    func showSetupCard(_ c: SetupCard) {
        inSetup = true
        defer { inSetup = false }
        setupShown = true
        fieldRow.isHidden = true
        syncFilesRow()
        modeLine.isHidden = true
        hintRow.isHidden = true
        trustRow.isHidden = true
        setMessage(c.text, kind: c.done ? .done : .info, busy: false, pill: c.pill, headline: c.headline)
        for v in choices.arrangedSubviews { choices.removeArrangedSubview(v); v.removeFromSuperview() }
        optionButtons = []
        let dots = NSTextField(labelWithString: "")
        let line = NSMutableAttributedString()
        for (i, d) in c.dots.enumerated() {
            let (mark, color): (String, NSColor)
            switch d {
            case .done: (mark, color) = ("●", GuideTheme.green)
            case .current: (mark, color) = ("●", GuideTheme.accent)
            case .later: (mark, color) = ("○", .tertiaryLabelColor)
            case .skipped: (mark, color) = ("◌", .tertiaryLabelColor)
            }
            line.append(NSAttributedString(string: (i == 0 ? "" : " ") + mark,
                                           attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: color, .kern: 3]))
        }
        dots.attributedStringValue = line
        if let at = c.dots.firstIndex(of: .current) {
            dots.setAccessibilityLabel(String(localized: "第 \(at + 1) 步，共 \(c.dots.count) 步"))
        }
        choices.addArrangedSubview(dots)
        var row: [NSView] = []
        if let p = c.primary {
            let b = PillButton(title: p, target: self, action: #selector(setupPrimaryTapped))
            b.height = 30
            b.font = .systemFont(ofSize: 14, weight: .semibold)
            b.isEnabled = c.primaryEnabled
            if !c.primaryEnabled { b.alphaValue = 0.45 }
            row.append(b)
        }
        if let t = c.secondary {
            let b = PillButton(title: t, style: .secondary, target: self, action: #selector(setupSecondaryTapped))
            b.height = 30
            row.append(b)
        }
        if !row.isEmpty {
            let h = NSStackView(views: row)
            h.spacing = 10
            choices.addArrangedSubview(h)
        }
        choices.isHidden = false
        footnote.stringValue = Self.versionLine
        show(open: nil, follow: false, restart: false, next: false, recheck: false, skip: c.skipAll)
    }

    func pressSetupPrimaryForTest() { onSetupPrimary?() }
    func pressSetupSecondaryForTest() { onSetupSecondary?() }

    private var inSetup = false

    /// 权限单子收起来：输入框、做法按钮回来
    func leaveSetupLayout() {
        guard setupShown else { return }
        setupShown = false
        fieldRow.isHidden = false
        syncFilesRow()
        modeLine.isHidden = false
        hintRow.isHidden = false
        setChoices([])
    }

    /// 屏幕向导的版本（装好以后在提问框最下面、权限单子里看得到）
    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev" }
    static var versionLine: String { String(localized: "Typefly Desk \(version)") }

    /// 「帮我做」做完了：结果、改了哪些（改前 → 改后），留着等你看完（点「关闭」、按 Esc 或「结束」才关）
    func showResult(_ text: String) {
        setMessage(text, kind: .done, busy: false, pill: String(localized: "做完了 ✓"))
        show(open: nil, follow: false, restart: false, next: false, close: true)
    }

    // MARK: 自己带按钮的卡片（到时间的提醒、用技能做、存成技能、成果的「打开文件夹」）

    struct CardAction {
        var title: String
        var primary = false
        var run: () -> Void
    }
    private var cardButtons: [NSButton] = []
    private var cardActions: [CardAction] = []

    /// 一张卡片：一段话、最前面几个自己的按钮（第一个可以是紫色的），后面可以再跟「关闭」
    func showCard(_ text: String, pill: String, headline: String? = nil, kind: Kind = .info, actions: [CardAction], close: Bool = false, terminal: Bool = false) {
        setMessage(text, kind: kind, busy: false, pill: pill, headline: headline, terminal: terminal)
        show(open: nil, follow: false, restart: false, next: false, close: close, present: false)
        for (i, a) in actions.enumerated() {
            let b = PillButton(title: a.title, style: a.primary ? .primary : .secondary, target: self, action: #selector(cardTapped(_:)))
            b.tag = 7000 + i
            buttons.insertArrangedSubview(b, at: i)
            cardButtons.append(b)
        }
        cardActions = actions
        buttons.isHidden = buttons.arrangedSubviews.allSatisfy(\.isHidden)
        relayout()
        present()
    }

    private func clearCardButtons() {
        guard !cardButtons.isEmpty else { return }
        if let b = countdownButton, cardButtons.contains(b) { stopCountdown() }
        for b in cardButtons { buttons.removeArrangedSubview(b); b.removeFromSuperview() }
        cardButtons = []
        cardActions = []
    }

    @objc private func cardTapped(_ sender: NSButton) {
        let i = sender.tag - 7000
        guard i >= 0, i < cardActions.count else { return }
        stopCountdown()
        cardActions[i].run()
    }

    @objc private func recipesTapped() { onRecipes?() }
    @objc private func watchTapped() { onWatch?() }
    @objc private func historyTapped() { onHistory?() }
    func pressHistoryForTest() { historyTapped() }
    var historyShownForTest: Bool { isVisible && !historyButton.isHidden }
    var watchShownForTest: Bool { isVisible && !watchButton.isHidden }
    /// 测试用：卡片上自己的按钮、点其中一个
    var cardTitlesForTest: [String] { cardButtons.map(\.title) }
    @discardableResult
    func pressCardForTest(_ title: String) -> Bool {
        guard let b = cardButtons.first(where: { $0.title == title }) else { return false }
        cardTapped(b)
        return true
    }
    func pressRecipesForTest() { recipesTapped() }
    func pressWatchForTest() { watchTapped() }
    var recipesShownForTest: Bool { isVisible && !recipesButton.isHidden }

    /// yours：「一起做」「帮我做」停下来要你自己来的一步（发送、付款这类，或者向导做不了的）：最上面一行写「需要你自己做」
    func showStep(number: Int, say: String, done: Bool, openURL url: URL?, pointing: Bool, note: String? = nil, yours: Bool = false) {
        let mine = yours && !done
        var text = done ? String(localized: "找到了：\(say)") : mine ? say : String(localized: "第 \(number) 步：\(say)")
        if let note { text += "\n" + note }
        if !pointing { text += "\n" + String(localized: "（这一步圈不出来，照着做完点「下一步」）") }
        else if mine { text += "\n" + String(localized: "（做好了点「下一步」，向导接着做）") }
        setMessage(text, kind: done ? .done : .info, busy: false,
                   pill: done ? String(localized: "找到了 ✓") : mine ? Self.yoursPill : String(localized: "第 \(number) 步 · 等你"),
                   headline: mine ? Self.yoursHeadline(number) : nil, terminal: done)
        show(open: url.map { (String(localized: "直接打开这一页"), $0) }, follow: true, restart: false, next: !done)
    }

    /// next：要不要「下一步」（默认出错时有，好让你再看一次屏幕）
    func showMessage(_ text: String, kind: Kind, open: (String, URL)? = nil, restart: Bool = false, next: Bool? = nil, headline: String? = nil) {
        let pill: String
        switch kind {
        case .done: pill = String(localized: "好了 ✓")
        case .error: pill = String(localized: "出了点问题")
        case .info: pill = String(localized: "等你")
        }
        setMessage(text, kind: kind, busy: false, pill: pill, headline: headline)
        show(open: open, follow: false, restart: restart, next: next ?? (kind == .error))
    }

    /// 还没给「辅助功能」权限：先只指路，这里说一声去哪打开
    func showTrustHint() {
        trustLabel.stringValue = String(localized: "要向导替你点、填字：打开「辅助功能」里的「Typefly Desk」。打开之前先只指给你看。")
        trustRow.isHidden = false
        relayout()
    }

    func hideTrustHint() {
        guard !trustRow.isHidden else { return }
        trustRow.isHidden = true
        relayout()
    }

    /// 圈住的地方（屏幕坐标；nil 是没有圈）：提问框不能挡着它，贴着屏幕顶往旁边让。
    /// 两边都让不开时，不用你按按钮的那种就缩成小刘海（圈旁边写着这一步要做什么）
    func avoid(_ target: NSRect?) {
        guard avoidRect != target else { return }
        avoidRect = target
        guard isVisible, !collapsed else { return }
        relayout()
        if blocked && asked && !busy && !needsDecision && Date().timeIntervalSince(userOpenedAt) > 8 { collapse() }
    }

    /// 这一步有要你按的按钮（开始、改不改、填进去、运行、复制、打开），或者在等你回答：挡着圈也不缩起来
    private var needsDecision: Bool {
        answering || setupShown || !cardButtons.isEmpty
            || !buttons.isHidden && [goOnButton, otherWayButton, startButton, reviseButton, changeButton, fillButton, runButton, copyButton, openButton, nextButton, handOverButton,
                                     teachButton, closeButton].contains { !$0.isHidden }
    }

    // MARK: -

    /// pill：收成小刘海时上面写的那句
    /// headline：最上面那一行（黄色、粗）：「需要你回答」「需要你自己做」——向导停下来等你时，一眼看出该你做什么
    private func setMessage(_ text: String, kind: Kind, busy: Bool, pill: String, headline: String? = nil, terminal: Bool = false) {
        body.terminal = terminal
        showingListening = false
        if answering {
            answering = false
            placeField(below: false)
            setFieldPrompt(nil)
            updateKeyHint()
        }
        // 别的样子换上来了（比如按住 ⌃⌥G 说话）：权限单子收起来
        if setupShown && !inSetup { leaveSetupLayout() }
        if !setupShown { setChoices([]) }
        // 换了一段话：倒计时停下，清单先收起来
        stopCountdown()
        pendingPill = pill
        if text != fullMessage || headline != fullHeadline { showAll = false }
        fullMessage = text
        fullKind = kind
        fullHeadline = headline
        VoiceLight.shared.busy = busy
        renderMessage()
        spinner.isHidden = !busy
        if busy { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        messageRow.isHidden = false
        draftScroll.isHidden = true
        self.busy = busy
    }

    /// 把 fullMessage 摆上去：「1. … 2. …」超过 5 行只留最后 5 行（「展开全部」看全部）；长长一段的出错不整段标红
    private func renderMessage() {
        let text = fullMessage
        let short = Self.collapseList(text)
        let canExpand = short != text
        let shown = canExpand && !showAll ? short : text
        expandAllButton.isHidden = !canExpand
        if canExpand {
            expandAllButton.attributedTitle = NSAttributedString(
                string: showAll ? String(localized: "收起") : String(localized: "展开全部"),
                attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: GuideTheme.accent])
        }
        // 长长的一段（步骤清单）不整段标红：只有短的出错提示是红的
        let longText = text.filter { $0 == "\n" }.count > 6
        let color: NSColor = body.terminal ? .white : (fullKind == .error && !longText ? GuideTheme.red : (fullKind == .done ? GuideTheme.green : GuideTheme.text))
        message.font = .systemFont(ofSize: body.terminal ? 16 : 14.5)
        messageScroll.scrollerKnobStyle = body.terminal ? .light : .default
        message.textColor = color
        if let headline = fullHeadline {
            // 最上面一行（「需要你回答」「需要你自己做」）：粗一点、橙色，一眼看出该你了
            let a = NSMutableAttributedString(string: headline, attributes: [.font: NSFont.systemFont(ofSize: 15, weight: .bold),
                                                                             .foregroundColor: GuideTheme.headline])
            if !shown.isEmpty {
                a.append(NSAttributedString(string: "\n" + shown, attributes: [.font: NSFont.systemFont(ofSize: 14.5),
                                                                               .foregroundColor: color]))
            }
            message.attributedStringValue = a
        } else {
            message.stringValue = shown
        }
    }

    /// 「1. … 2. …」超过 5 行：只留最后 5 行，前面换成一句「前面还有 N 步」
    static func collapseList(_ text: String) -> String {
        var lines = text.components(separatedBy: "\n")
        func numbered(_ l: String) -> Bool { l.range(of: #"^\s*\d+\.\s"#, options: .regularExpression) != nil }
        var i = 0
        while i < lines.count {
            guard numbered(lines[i]) else { i += 1; continue }
            var j = i
            while j < lines.count && numbered(lines[j]) { j += 1 }
            let run = j - i
            if run > 5 {
                let hide = run - 5
                lines.removeSubrange(i..<(i + hide))
                lines.insert(String(localized: "…前面还有 \(hide) 步（点「展开全部」看）"), at: i)
                i += 6
            } else {
                i = j
            }
        }
        return lines.joined(separator: "\n")
    }

    /// 量好字有多高：最多占屏幕的 45%，再多就在这一块里滚（滚到最后，看到最新的）
    private func fitMessage() {
        let w = messageTextWidth
        message.preferredMaxLayoutWidth = w
        let need = ceil(message.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: w, height: 100_000)).height ?? 20)
        let screenHeight = (screenRef ?? NSScreen.main)?.visibleFrame.height ?? 900
        let cap = floor(screenHeight * 0.45)
        message.frame = NSRect(x: 0, y: 0, width: w, height: need)
        messageDoc.frame = NSRect(x: 0, y: 0, width: w, height: need)
        let h = min(need, cap)
        messageScrolls = need > cap
        if messageHeight.constant != h { messageHeight.constant = h }
        let y = messageScrolls && !body.terminal ? need - h : 0
        messageScroll.contentView.scroll(to: NSPoint(x: 0, y: y))
        messageScroll.reflectScrolledClipView(messageScroll.contentView)
    }

    private func show(open: (String, URL)?, follow: Bool, restart: Bool, next: Bool, confirm: Bool = false, fill: Bool = false, copy: Bool = false,
                      run: Bool = false, start: Bool = false, recheck: Bool = false, skip: Bool = false, close: Bool = false,
                      revise: Bool = false, teach: Bool = false, goOn: Bool = false, otherWay: Bool = false, present: Bool = true) {
        // 别的样子换上来了：权限单子收起来；上一张卡片自己的按钮拿掉
        if setupShown && !inSetup { leaveSetupLayout() }
        clearCardButtons()
        releaseWide()
        openURL = open?.1
        goOnButton.isHidden = !goOn
        otherWayButton.isHidden = !otherWay
        startButton.isHidden = !start
        recheckButton.isHidden = !recheck
        skipButton.isHidden = !skip
        openFollows = follow
        openButton.title = open?.0 ?? ""
        openButton.isHidden = open == nil
        changeButton.isHidden = !confirm
        keepButton.isHidden = !confirm
        fillButton.isHidden = !fill
        copyButton.isHidden = !copy
        runButton.isHidden = !run
        restartButton.isHidden = !restart
        nextButton.isHidden = !next
        // 等你做的这一步（有「下一步」）：「指给我看」「一起做」时多一个「剩下的你帮我做」
        handOverButton.isHidden = !(next && offerHandOver)
        reviseButton.isHidden = !revise
        teachButton.isHidden = !teach
        closeButton.isHidden = !close
        // 「结束」在右上角：下面这一排一个按钮都没有时不占地方
        buttons.isHidden = buttons.arrangedSubviews.allSatisfy(\.isHidden)
        relayout()
        if present { self.present() }
    }

    // MARK: 收成小条、放下来；拖、收起来、隐藏（和 Windows 0.6.4–0.6.6 的 GuidePanelTuck.cs 一样）

    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// ⌃⌥G（问过问题以后）：开着的收成小条，收着的（小条、隐藏）放下来
    func toggleNotch() {
        if collapsed || !isVisible { expand(byUser: true) } else { collapse() }
    }

    /// 收成小条：向导接着做，要你的时候再放下来（向导自己收的，不算你收起来的）。隐藏着的什么都不摆
    func collapse() {
        collapseTimer?.invalidate()
        let wasOpen = isVisible && !collapsed
        collapsed = true
        let finish = { [weak self] in
            guard let self, self.collapsed else { return }
            self.orderOut(nil)
            self.alphaValue = 1
            self.showNotch()
        }
        guard wasOpen else { finish(); return }
        fadeOut(then: finish)
    }

    /// 你收起来的（Windows 的 TuckByUser）：「—」、右键「收成小条」「隐藏」、拖到屏幕边上。也记成「做事的时候面板默认」
    func tuck(hide: Bool) {
        tucked = hide ? .hidden : .pill
        userExpanded = false
        PanelPrefs.look = tucked
        toast.orderOut(nil)
        needsYouNow = false
        guideLog.notice("panel: you \(hide ? "hid it" : "made it a pill", privacy: .public)")
        if hide {
            collapseTimer?.invalidate()
            collapsed = true
            notch.hide()
            orderOut(nil)
            alphaValue = 1
        } else {
            collapse()
        }
    }

    /// 你在任务窗口里点了一下（面板开着、你没在面板里打字）：收成小条让开，不记成设置；下一次要你看一眼时再放下来
    func stepAside() {
        guard isVisible, !collapsed, !typingInPanel else { return }
        guideLog.notice("panel: you are working in the task window, so it steps aside")
        collapse()
    }

    /// 你在面板里：在回答向导的问题、面板是键盘窗口（在里面打字）。和 Windows 一样：输入框里留着光标、面板已经不是键盘窗口的，不算
    var typingInPanel: Bool { answering || isKeyWindow }

    /// 你收起来、隐藏了（还没自己放下来）
    var isTucked: Bool { tucked != .none }

    /// 收着时的小条：向导在操作时是控制条（第几步、「暂停」「结束」），暂停了是「继续」「结束」，
    /// 别的时候在做任务就只有「结束」（随时停得下来），没在做任务只有一行字
    private var barControls: BarControls { paused ? .resume : busy && canPause ? .pause : working ? .endOnly : .none }
    private var barText: String {
        guard barControls == .pause && (stepNow > 0 || stepMax > 0) else {
            let p = pill.isEmpty ? pendingPill : pill
            return p.isEmpty ? titleLabel.stringValue : p
        }
        if !activityLabel.isEmpty {return activityLabel}
        if quietRun && !Self.quiet {
            if runTitle.hasPrefix("第") || runTitle=="独立浏览" || runTitle=="独立建模" {return runTitle}
            if percent >= 0 {return "正在处理 · 约 \(percent)%"}
            return runTitle=="后台做" ? "正在后台处理…" : "正在处理任务…"
        }
        // 「帮我做：第 12 步 · 已完成约 40%」：没有上限，只说做到第几步、大概做了多少（和 Windows 版一样）；
        // 任务窗口不在最前面时 runTitle 是「后台做」
        let k = Swift.max(1, stepNow)
        let at = percent >= 0 ? String(localized: "第 \(k) 步 · 已完成约 \(percent)%") : String(localized: "第 \(k) 步")
        return runTitle.isEmpty ? String(localized: "向导正在操作：\(at)…") : "\(runTitle)：\(at)"
    }

    /// 已完成约百分之几（AI 估的；-1：还不知道）
    var percent = -1 {
        didSet { if percent != oldValue && collapsed && notch.isVisible { showNotch() } }
    }

    private var currentScreen: NSScreen { screenRef ?? NSScreen.main ?? NSScreen.screens[0] }

    private func showNotch() {
        // 隐藏着：什么都不摆（要你看一眼时右下角冒小卡片）
        guard tucked != .hidden else { notch.hide(); return }
        notch.show(on: currentScreen, text: barText, busy: busy, controls: barControls, attention: needsYouNow)
    }

    /// 放下来（不抢前台）；你叫出来、还没问问题时把光标放进输入框。
    /// byUser：你点了小条、「看看」、右键「展开」、按了 ⌃⌥G。不是你、你又收起来了：只提醒你（needsYou）
    func expand(byUser: Bool) {
        if !byUser && tucked != .none { needsYou(); return }
        if byUser {
            if tucked != .none { userExpanded = true }
            tucked = .none
            toast.orderOut(nil)
            // 没拖过面板：小条在下边就在下边放下来，在上边就在上边（和 Windows 一样；放好以后马上重新摆，不会先在旧地方闪一下）
            if PanelPrefs.panelTopLeft(on: currentScreen) == nil { atBottom = PanelPrefs.pillSpot(on: currentScreen).bottom }
        }
        needsYouNow = false
        collapseTimer?.invalidate()
        let wasOpen = isVisible && !collapsed
        collapsed = false
        notch.hide()
        if byUser { userOpenedAt = Date() }
        relayout()
        if !wasOpen { appear() }
        if byUser && !asked {
            focusField()
        } else if byUser && busy {
            startCollapseTimer()
        }
    }

    /// 收着、要你看一眼（和 Windows 0.6.4 的 NeedsYou 一样）：面板不自己放下来，小条上的点变成橙色闪；
    /// 隐藏着的在右下角冒一张小卡片「向导：…」（看看 / 结束）
    private func needsYou() {
        collapseTimer?.invalidate()
        collapsed = true
        if isVisible { orderOut(nil); alphaValue = 1 }
        let label = pill.isEmpty ? String(localized: "要你看一下") : pill
        if tucked == .hidden {
            notch.hide()
            var line = fullMessage.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
            if line.count > 80 { line = String(line.prefix(80)) + "…" }
            toast.show(title: String(localized: "向导：\(label)"), line: line, canEnd: working, on: currentScreen)
        } else {
            needsYouNow = true
            showNotch()
        }
        guideLog.notice("panel: needs you (\(self.tucked == .hidden ? "card" : "pill", privacy: .public))")
    }

    /// 向导自己在忙（看、点、填）时：你收起来了（或者「做事的时候面板默认」是收起来），就不放下来、不提醒（和 Windows 的 ApplyLook 一样）
    @discardableResult
    private func applyLook() -> Bool {
        if tucked == .none && !userExpanded && working && PanelPrefs.look != .none {
            tucked = PanelPrefs.look
            guideLog.notice("panel: tucked by the default while working")
        }
        guard tucked != .none else { return false }
        needsYouNow = false
        toast.orderOut(nil)
        if tucked == .hidden {
            collapseTimer?.invalidate()
            collapsed = true
            if isVisible { orderOut(nil); alphaValue = 1 }
            notch.hide()
        } else if !collapsed || !isVisible && !notch.isVisible {
            collapse()
        } else {
            showNotch()
        }
        return true
    }

    /// 向导关掉：面板、小条、小卡片都收走
    func hideAll() {
        if let sheet = attachedSheet { endSheet(sheet, returnCode: .cancel) }
        collapseTimer?.invalidate()
        let wasOpen = isVisible && !collapsed
        collapsed = false
        busy = false
        paused = false
        canPause = false
        working = false
        needsYouNow = false
        stopCountdown()
        stylePause()
        avoidRect = nil
        notch.hide()
        toast.orderOut(nil)
        guard wasOpen else { orderOut(nil); return }
        hideToken += 1
        let token = hideToken
        fadeOut { [weak self] in
            guard let self, self.hideToken == token else { return }
            self.orderOut(nil)
            self.alphaValue = 1
        }
    }

    /// 摆出来：淡入（「减弱动态效果」开着就直接摆）
    private func appear() {
        hideToken += 1
        if !isVisible { alphaValue = reduceMotion ? 1 : 0 }
        orderFrontRegardless()
        invalidateShadow()
        guard !reduceMotion, alphaValue < 1 else { alphaValue = 1; return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.16
            animator().alphaValue = 1
        }
    }

    private func fadeOut(then: @escaping () -> Void) {
        guard !reduceMotion else { then(); return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.12
            animator().alphaValue = 0
        }, completionHandler: then)
    }

    /// 向导还在自己做、你没在看面板（鼠标不在上面、没在里面打字、不是刚叫出来的）：收成小条
    private func autoCollapse() {
        guard busy, !collapsed, isVisible else { return }
        let watching = frame.contains(NSEvent.mouseLocation) || isKeyWindow || Date().timeIntervalSince(userOpenedAt) < 8
        if watching {
            startCollapseTimer()
            return
        }
        collapse()
    }

    private func startCollapseTimer() {
        collapseTimer?.invalidate()
        let t = Timer(timeInterval: 1.5, repeats: false) { [weak self] _ in self?.autoCollapse() }
        RunLoop.main.add(t, forMode: .common)
        collapseTimer = t
    }

    /// 换了一个样子以后：要你决定、看结果的放下来（你收起来了就只提醒你）；向导自己在做的，开着的过一会儿收起来，收着的只换小条上的字
    private func present() {
        pill = pendingPill
        guard asked || body.terminal else { return }
        if body.terminal {
            toast.orderOut(nil)
            expand(byUser: false)
        } else if busy {
            if applyLook() { return }
            if collapsed {
                showNotch()
            } else if quietRun {
                // 「帮我做」在后台做：不讲解，马上收起来
                collapse()
            } else {
                if !isVisible { appear() }
                startCollapseTimer()
            }
        } else if tucked == .none && blocked && !needsDecision && Date().timeIntervalSince(userOpenedAt) > 8 {
            // 圈住的地方就在面板底下、两边都让不开：收成小条，圈旁边写着这一步要做什么
            collapse()
        } else {
            expand(byUser: false)
        }
    }

    /// 测试用：小条的窗口号（还没摆出来过是 0）
    var notchWindowNumber: Int { notch.windowNumber }

    /// 测试用：现在的样子（收起来没有、小条上写什么、面板里写什么）
    var stateLine: String {
        let place = collapsed ? (tucked == .hidden ? "tucked away" : "collapsed")
            : !isVisible ? "hidden" : blocked ? "open (covers the target)" : movedAside ? "open (moved aside)" : "open"
        let whole = (fullHeadline.map { $0 + (fullMessage.isEmpty ? "" : "\n") } ?? "") + fullMessage
        let shownMessage = messageRow.isHidden ? "" : whole.replacingOccurrences(of: "\n", with: " / ")
        var line = "\(place) · \(pill) · \(shownMessage)"
        if !choices.isHidden { line += " · {\(choicesText)}" }
        if !draftScroll.isHidden { line += " · «\(draftView.string.prefix(90))»" }
        let shown = buttons.arrangedSubviews.compactMap { $0 as? NSButton }.filter { !$0.isHidden }.map(\.title)
        if !buttons.isHidden && !shown.isEmpty { line += " · [\(shown.joined(separator: " "))]" }
        // 右上角：‹暂停 结束›；收着时是小条上的
        if collapsed {
            switch notch.controls {
            case .pause: line += " · ‹暂停 结束›"
            case .resume: line += " · ‹继续 结束›"
            case .endOnly: line += " · ‹结束›"
            case .none: break
            }
            if notch.attention { line += " · (needs you)" }
            if toast.isVisible { line += " · card «\(toast.text)»" }
        } else if isVisible {
            line += " · ‹" + (pauseButton.isHidden ? "" : pauseButton.title + " ") + stopButton.title + "›"
        }
        return line
    }

    /// 圈住的地方在面板底下，面板往旁边让开了
    private var movedAside = false
    /// 没拖过的面板放在屏幕下边（从下边的小条放下来的；和 Windows 的 atBottom 一样）
    private var atBottom = false
    /// 放在下边时离程序坞多远
    static let bottomGap: CGFloat = 36

    /// 拖过的（或者放在下边的）面板：四个角都是圆的；没拖过的贴着菜单栏下沿，上边是直的
    private var floating: Bool { atBottom || PanelPrefs.panelTopLeft(on: currentScreen) != nil }

    /// 量好高矮，摆好（和 Windows 的 Relayout 一样）：拖过的在你放的地方（左上角，拉回屏幕里），
    /// 没拖过的在屏幕上方正中间、贴着菜单栏下沿（从下边的小条放下来的在下边正中间）；
    /// 圈住的地方在它下面时往左、往右让开（让不开就挡着）
    private func relayout() {
        guard let screen = screenRef ?? NSScreen.main else { return }
        layoutHeader()
        if !messageRow.isHidden { fitMessage() }
        body.layoutSubtreeIfNeeded()
        let v = screen.visibleFrame
        let h = min(ceil(stack.fittingSize.height), v.height)
        let w = width
        let placed = PanelPrefs.panelTopLeft(on: screen)
        var x: CGFloat, top: CGFloat
        if let placed {
            x = min(max(placed.x, v.minX), max(v.minX, v.maxX - w))
            top = max(min(placed.y, v.maxY), min(v.maxY, v.minY + h))
        } else {
            x = round(v.midX - w / 2)
            top = atBottom ? v.minY + Self.bottomGap + h : v.maxY
        }
        body.flushTop = placed == nil && !atBottom
        blocked = false
        movedAside = false
        if let t = avoidRect?.insetBy(dx: -24, dy: -24), NSRect(x: x, y: top - h, width: w, height: h).intersects(t) {
            let sides = [t.minX - w, t.maxX].filter { $0 >= v.minX + 8 && $0 + w <= v.maxX - 8 }
            if let best = sides.min(by: { abs($0 - x) < abs($1 - x) }) { x = round(best); movedAside = true } else { blocked = true }
        }
        let r = NSRect(x: x, y: top - h, width: w, height: h)
        guard r != frame else { return }
        setFrame(r, display: true)
        invalidateShadow()
    }

    // MARK: 拖面板、右键菜单

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, canDrag(from: event.locationInWindow) {
            drag(from: event)
            return
        }
        super.sendEvent(event)
    }

    /// 按在这里能不能拖（和 Windows 一样）：标题那一行、空白的地方、说明、最下面那一行、面板里的那段话都能；
    /// 按钮、输入框、AI 写的字、滚动条上不能
    private func canDrag(from p: NSPoint) -> Bool {
        guard let hit = contentView?.hitTest(p) else { return false }
        var v: NSView? = hit
        while let x = v, x !== contentView {
            if x is NSButton || x is NSTextView || x is NSScroller { return false }
            if let t = x as? NSTextField, t.isEditable { return false }
            v = x.superview
        }
        return true
    }

    private func drag(from down: NSEvent) {
        let start = Self.pointForTest?(down) ?? NSEvent.mouseLocation
        var origin = frame.origin
        var moved = false
        var last = start
        while let e = nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: .distantFuture, inMode: .eventTracking, dequeue: true) {
            let p = Self.pointForTest?(e) ?? NSEvent.mouseLocation
            last = p
            if !moved && abs(p.x - start.x) + abs(p.y - start.y) >= 6 {
                moved = true
                collapseTimer?.invalidate()
                // 第一次挪：变成浮着的样子（四个角都圆），从这里开始跟着手走
                if !floating {
                    PanelPrefs.setPanelTopLeft(NSPoint(x: frame.minX, y: frame.maxY), on: currentScreen)
                    atBottom = false
                    body.flushTop = false
                    origin = frame.origin
                }
                guideLog.notice("panel: dragging")
            }
            if moved { setFrameOrigin(NSPoint(x: origin.x + p.x - start.x, y: origin.y + p.y - start.y)) }
            if e.type == .leftMouseUp { break }
        }
        if moved { dropped(at: last) } else if busy { startCollapseTimer() }
    }

    /// 测试用：拖的每一下在屏幕上的哪里（按事件的时间对上；nil：看真的光标在哪）
    static var pointForTest: ((NSEvent) -> NSPoint?)?
    private static var dragPoints: [TimeInterval: NSPoint] = [:]

    /// 测试用：在向导自己的窗口（面板、小条）里拖：在 from 按下，分 steps 下挪到 to，松手。
    /// 和 postClick 一样排进 App 的事件队列，光标不动
    @discardableResult
    static func postDragForTest(from: NSPoint, to: NSPoint, steps: Int = 12) -> Bool {
        guard let w = NSApp.windows.first(where: { $0.isVisible && $0.frame.contains(from) && ($0 is GuidePanel || $0 is GuideNotch) }) else { return false }
        let t0 = ProcessInfo.processInfo.systemUptime
        testClicks += 1
        let n = 9000 + testClicks
        var list: [NSEvent] = []
        func add(_ type: NSEvent.EventType, _ p: NSPoint, _ t: TimeInterval) {
            dragPoints[t] = p
            if let e = NSEvent.mouseEvent(with: type, location: w.convertPoint(fromScreen: p), modifierFlags: [], timestamp: t, windowNumber: w.windowNumber,
                                          context: nil, eventNumber: n, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) { list.append(e) }
        }
        add(.leftMouseDown, from, t0)
        for i in 1...max(1, steps) {
            let f = CGFloat(i) / CGFloat(max(1, steps))
            add(.leftMouseDragged, NSPoint(x: from.x + (to.x - from.x) * f, y: from.y + (to.y - from.y) * f), t0 + Double(i) * 0.01)
        }
        add(.leftMouseUp, to, t0 + Double(max(1, steps) + 1) * 0.01)
        // 按事件的时间对上（时间差一点点也算同一下）
        pointForTest = { e in
            if let p = dragPoints[e.timestamp] { return p }
            guard let near = dragPoints.min(by: { abs($0.key - e.timestamp) < abs($1.key - e.timestamp) }), abs(near.key - e.timestamp) < 0.004 else { return nil }
            return near.value
        }
        for e in list { NSApp.postEvent(e, atStart: false) }
        return true
    }

    /// 拖完松手（和 Windows 0.6.4 的 DragEnded 一样）：光标到了可用区域的上边、下边 4 点以内（或者面板推到了菜单栏上面），
    /// 收成那条边上的小条（也记成「做事的时候面板默认：收成小条」）；别的地方：拉回屏幕里，记下这块屏幕上的位置
    private func dropped(at c: NSPoint) {
        let screen = NSScreen.screens.first { NSMouseInRect(c, $0.frame, false) } ?? self.screen ?? currentScreen
        screenRef = screen
        let v = screen.visibleFrame
        if c.y >= v.maxY - 4 || frame.maxY > v.maxY + 4 || c.y <= v.minY + 4 {
            let bottom = c.y <= v.minY + 4
            let x = min(max(c.x - v.minX - 120, 0), max(0, v.width - 240))
            PanelPrefs.setPanelTopLeft(nil, on: screen)
            PanelPrefs.setPillSpot(bottom: bottom, x: x, on: screen)
            atBottom = bottom
            guideLog.notice("panel: dropped on the \(bottom ? "bottom" : "top", privacy: .public) edge, now a pill")
            relayout()
            tuck(hide: false)
            return
        }
        let left = min(max(frame.minX, v.minX), max(v.minX, v.maxX - frame.width))
        let top = max(min(frame.maxY, v.maxY), min(v.maxY, v.minY + min(frame.height, v.height)))
        PanelPrefs.setPanelTopLeft(NSPoint(x: left, y: top), on: screen)
        guideLog.notice("panel: moved (place remembered for this screen)")
        relayout()
        if busy { startCollapseTimer() }
    }

    /// 测试用：当成把面板拖到 topLeft（屏幕坐标，面板的左上角）、松手时光标在 cursor
    func dragForTest(topLeft to: NSPoint, cursor: NSPoint) {
        if !floating { PanelPrefs.setPanelTopLeft(NSPoint(x: frame.minX, y: frame.maxY), on: currentScreen); atBottom = false }
        setFrameOrigin(NSPoint(x: to.x, y: to.y - frame.height))
        dropped(at: cursor)
    }

    /// 右键「—」、小条（和 Windows 0.6.4 一样）：展开 / 收成小条、隐藏、放回屏幕顶上（拖过、在下边时才有）、做事的时候面板默认
    func showLookMenu(_ event: NSEvent, from view: NSView?) {
        guard let target = view ?? event.window?.contentView ?? contentView else { return }
        NSMenu.popUpContextMenu(lookMenu(), with: event, for: target)
    }

    private func lookMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func item(_ title: String, _ sel: Selector, tag: Int = 0, on: Bool = false) -> NSMenuItem {
            let it = NSMenuItem(title: title, action: sel, keyEquivalent: "")
            it.target = self
            it.tag = tag
            it.state = on ? .on : .off
            return it
        }
        let open = isVisible && !collapsed
        menu.addItem(open ? item(String(localized: "收成小条"), #selector(menuPill)) : item(String(localized: "展开"), #selector(menuExpand)))
        menu.addItem(item(String(localized: "隐藏（\(ScreenGuide.hotKeyLabel) 叫回来）"), #selector(menuHide)))
        if floating { menu.addItem(item(String(localized: "放回屏幕顶上"), #selector(menuTop))) }
        menu.addItem(item(String(localized: "设置…"), #selector(menuSettings)))
        menu.addItem(.separator())
        let head = NSMenuItem(title: String(localized: "做事的时候面板默认："), action: nil, keyEquivalent: "")
        head.isEnabled = false
        menu.addItem(head)
        for (i, name) in PanelTuckState.names.enumerated() {
            let it = item(name, #selector(menuDefault(_:)), tag: i, on: PanelPrefs.look.rawValue == i)
            it.indentationLevel = 1
            menu.addItem(it)
        }
        return menu
    }

    /// 测试用：右键菜单里有什么（打勾的前面写 ✓）；点其中一项（按标题）
    var lookMenuForTest: [String] {
        lookMenu().items.filter { !$0.isSeparatorItem }.map { ($0.state == .on ? "✓" : "") + $0.title }
    }
    @discardableResult
    func pickLookMenuForTest(_ title: String, last: Bool = false) -> Bool {
        let menu = lookMenu()
        let found = menu.items.indices.filter { menu.items[$0].title == title && menu.items[$0].action != nil }
        guard let i = last ? found.last : found.first else { return false }
        menu.performActionForItem(at: i)
        return true
    }

    @objc private func minusTapped() { tuck(hide: false) }
    @objc private func menuPill() { tuck(hide: false) }
    @objc private func menuExpand() { expand(byUser: true) }
    @objc private func menuHide() { tuck(hide: true) }
    /// 放回屏幕顶上：这块屏幕上记的位置不要了（回到屏幕上方正中间），小条也回到上边
    @objc private func menuTop() {
        PanelPrefs.resetPlace(on: currentScreen)
        atBottom = false
        guideLog.notice("panel: back at the top of the screen")
        relayout()
        if collapsed && notch.isVisible { showNotch() }
    }
    @objc private func menuDefault(_ item: NSMenuItem) {
        PanelPrefs.look = PanelTuckState(rawValue: item.tag) ?? .none
        guideLog.notice("panel: default while working is now \(["open", "pill", "hidden"][min(2, max(0, item.tag))], privacy: .public)")
    }

    /// 测试用：小条上的点在闪（要你看一眼）、右下角的小卡片上写什么、它的「看看」「结束」在哪
    var needsYouForTest: Bool { needsYouNow }
    var toastTextForTest: String { toast.text }
    var toastShownForTest: Bool { toast.isVisible }
    var toastLineForTest: String { toast.lineText }
    var toastLookOnScreen: NSRect? { toast.lookOnScreen }
    var toastEndOnScreen: NSRect? { toast.endOnScreen }
    var minusOnScreen: NSRect? {
        guard isVisible, !collapsed, !minusButton.isHidden else { return nil }
        return convertToScreen(minusButton.convert(minusButton.bounds, to: nil))
    }
    var titleOnScreen: NSRect? {
        guard isVisible, !collapsed else { return nil }
        return convertToScreen(titleLabel.convert(titleLabel.bounds, to: nil))
    }
    var footnoteOnScreen: NSRect? {
        guard isVisible, !collapsed, !footnote.isHidden else { return nil }
        return convertToScreen(footnote.convert(footnote.bounds, to: nil))
    }
    var pillLeftEdgeOnScreen: NSRect? { notch.leftEdgeOnScreen }
    var notchAtBottom: Bool { notch.atBottom }
    var placedForTest: NSPoint? { PanelPrefs.panelTopLeft(on: currentScreen) }
    var atBottomForTest: Bool { atBottom }
    var flushTopForTest: Bool { body.flushTop }

    func controlTextDidChange(_ obj: Notification) {
        fitField()
        if !writingHeard { onEdited?() }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.insertNewline(_:)) { onSubmit?(field.stringValue); return true }
        if sel == #selector(NSResponder.cancelOperation(_:)) { onEnd?(); return true }
        return false
    }

    @objc private func openTapped() { if let u = openURL { onOpen?(u, openFollows) } }
    @objc private func changeTapped() { onConfirm?(true) }
    @objc private func keepTapped() { onConfirm?(false) }
    @objc private func nextTapped() { onNext?() }
    @objc private func endTapped() { onEnd?() }
    @objc private func pauseTapped() { if paused { onResume?() } else { onPause?() } }
    @objc private func closeTapped() { onClose?() }
    @objc private func trustTapped() { onSetupOpen?(1) }
    @objc private func optionTapped(_ sender: NSButton) { onOption?(sender.tag / 100, sender.tag % 100) }
    @objc private func setupPrimaryTapped() { onSetupPrimary?() }
    @objc private func setupSecondaryTapped() { onSetupSecondary?() }
    @objc private func recheckTapped() { onRecheck?() }
    @objc private func skipTapped() { onSkipSetup?() }
    /// 只在提问前改。仅保存服务自己报告的 provider:model，不接收密钥或地址，也不自动装/开本机服务。
    @objc private func freefallSettings() {
        guard mode == .point, !asked, attachedSheet == nil else { return }
        onEdited?() // 和开始打字一样，停止自动听写
        focusField()
        showFreefallSettings(value: FreefallGuide.configuredProvider ?? "")
    }

    private func showFreefallSettings(value: String, invalid: Bool = false) {
        guard isVisible, mode == .point, !asked, attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = String(localized: "Freefall · 只指给我看")
        if ProcessInfo.processInfo.environment["TYPEFLY_FREEFALL_PROVIDER"] != nil {
            alert.informativeText = String(localized: "启动环境已指定 Freefall 配置。要在这里更改或停用，请先移除 TYPEFLY_FREEFALL_PROVIDER 并重启向导。")
            alert.addButton(withTitle: String(localized: "知道了"))
            alert.beginSheetModal(for: self)
            return
        }
        let warning = invalid ? String(localized: "格式不正确。请填写服务报告的「提供方:模型名」，不要填密钥或网址。") + "\n\n" : ""
        alert.informativeText = warning + String(localized: "请先自行运行可信的 Freefall 0.2 服务（127.0.0.1:8765）。本机直接定位未命中时，会把问题、任务窗口截图和控件名交给该服务。它可能转发到云端模型，处理方式和费用由你的服务决定。不可用时用你设好的 AI。\n\n只填写服务报告的「提供方:模型名」，不要填 API 密钥。")
        let model = NSTextField(frame: NSRect(x: 0, y: 0, width: 310, height: 24))
        model.stringValue = value
        model.placeholderString = "ollama:model-name"
        model.setAccessibilityLabel(String(localized: "Freefall 提供方和模型名"))
        alert.accessoryView = model
        alert.addButton(withTitle: String(localized: "启用 Freefall")).keyEquivalent = ""
        alert.addButton(withTitle: String(localized: "取消")).keyEquivalent = "\u{1b}"
        if FreefallGuide.configuredProvider != nil { alert.addButton(withTitle: String(localized: "关闭 Freefall")) }
        alert.window.initialFirstResponder = model
        alert.beginSheetModal(for: self) { [weak self] result in
            guard let self, self.isVisible, self.mode == .point, !self.asked else { return }
            if result == .alertThirdButtonReturn {
                UserDefaults.standard.removeObject(forKey: "FreefallGuideProvider")
            } else if result == .alertFirstButtonReturn {
                let value = model.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let provider = FreefallGuide.validProvider(value) else {
                    DispatchQueue.main.async { [weak self] in self?.showFreefallSettings(value: "", invalid: true) }
                    return
                }
                UserDefaults.standard.set(provider, forKey: "FreefallGuideProvider")
            } else { return }
            self.updateKeyHint()
            self.relayout()
        }
    }

    @objc private func modePicked(_ sender: NSButton) {
        guard let m = GuideMode(rawValue: sender.tag), m != mode else { return }
        setMode(m)
        onModeChanged?(m)
    }
    @objc private func startTapped() { onStart?(field.stringValue) }
    @objc private func goOnTapped() { onGoOn?() }
    @objc private func otherWayTapped() { onOtherWay?() }
    @objc private func expandAllTapped() {
        showAll.toggle()
        renderMessage()
        relayout()
    }
    @objc private func autoPickTapped(_ sender: NSButton) {
        let menu = NSMenu()
        for (i, name) in Self.autoWaitNames.enumerated() {
            let item = NSMenuItem(title: name, action: #selector(autoWaitPicked(_:)), keyEquivalent: "")
            item.target = self
            item.tag = i
            item.state = i == autoWait ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }
    @objc private func autoWaitPicked(_ item: NSMenuItem) { pickAutoWait(item.tag) }
    func pickAutoWait(_ k: Int) {
        autoWait = k
        relayout()
        onAutoWait?(k)
    }

    private func styleAutoPick() {
        let t = String(localized: "不回的时候：\(Self.autoWaitNames[min(2, max(0, autoWait))]) ▾")
        autoPickButton.attributedTitle = NSAttributedString(string: t, attributes: [.font: NSFont.systemFont(ofSize: 11),
                                                                                  .foregroundColor: GuideTheme.secondary])
        autoPickButton.setAccessibilityLabel(t)
    }
    var autoPickTitleForTest: String { autoPickButton.attributedTitle.string }
    var autoPickTipForTest: String { autoPickButton.toolTip ?? "" }
    var messageColorForTest: NSColor? { message.textColor }

    // MARK: 倒计时：默认按钮上写「开始做（10 秒后自动）」，到 0 就替你点；你动一下鼠标、按一下键就停（和 Windows 版一样）

    private var countdownButton: NSButton?
    private var countdownTitle = ""
    private var countdownStart = Date.distantPast
    private var countdownEnd = Date.distantPast
    private var countdownTimer: Timer?
    /// 倒计时的按钮一直按最长的字（「开始做（10 秒后自动）」）占位：秒数变少、倒数停下时按钮不缩，
    /// 旁边的「改一下」不会滑到你的鼠标底下（和 Windows 0.6.3 一样）。面板换上别的按钮时才放开
    private var wideConstraint: NSLayoutConstraint?
    private func releaseWide() {
        wideConstraint?.isActive = false
        wideConstraint = nil
    }
    /// 测试用：你多久没动鼠标、没按键了（秒）；nil 是问系统
    static var idleForTest: (() -> Double)?
    /// 测试用：你在不在面板这儿；nil 是看鼠标和焦点
    static var youAreHereForTest: (() -> Bool)?

    /// 你在面板这儿（和 Windows 0.6.6 的 YouAreHere 一样）：鼠标在面板上（四周再宽 24 点），或者面板、向导在最前面接着键盘
    private func youAreHere() -> Bool {
        if let f = Self.youAreHereForTest { return f() }
        if frame.insetBy(dx: -24, dy: -24).contains(NSEvent.mouseLocation) { return true }
        return isKeyWindow || NSApp.isActive
    }

    /// 默认按钮倒计时：seconds 秒后替你点它；你动一下鼠标或按一下键就停下，等你自己选
    func countDown(_ title: String, seconds: Int) {
        stopCountdown()
        guard let b = shownButton(title) else { return }
        countdownButton = b
        countdownTitle = title
        countdownStart = Date()
        countdownEnd = countdownStart.addingTimeInterval(Double(seconds))
        b.title = String(localized: "\(title)（\(seconds) 秒后自动）")
        releaseWide()
        let wide = b.widthAnchor.constraint(greaterThanOrEqualToConstant: ceil(b.intrinsicContentSize.width))
        wide.isActive = true
        wideConstraint = wide
        relayout()
        let t = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in self?.countdownTick() }
        RunLoop.main.add(t, forMode: .common)
        countdownTimer = t
    }

    func stopCountdown() {
        countdownTimer?.invalidate()
        countdownTimer = nil
        guard let b = countdownButton else { return }
        b.title = countdownTitle
        countdownButton = nil
        if isVisible && !collapsed { relayout() }
    }

    var countingDown: Bool { countdownButton != nil }

    private func countdownTick() {
        // 收着（小条、隐藏）也接着数（和 Windows 0.6.4 一样）；向导关掉了就不数了
        guard let b = countdownButton, !b.isHidden, !buttons.isHidden, isVisible || collapsed else { stopCountdown(); return }
        let now = Date()
        let since = now.timeIntervalSince(countdownStart)
        // 面板开着、开始倒计时以后你在面板这儿动过鼠标、按过键：不替你点了（和 Windows 0.6.6 一样：你在别的窗口里打字、干活不算，
        // 那正是「不回的时候」；收着的时候也不算）
        let open = isVisible && !collapsed
        let idle = Self.idleForTest?() ?? CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        if open && since > 0.4 && idle < since - 0.3 && youAreHere() { stopCountdown(); return }
        if now >= countdownEnd {
            stopCountdown()
            // 收着的时候按钮不在屏幕上：直接做它的事（Windows 在这里点不动，见移植说明的第 3 条）
            if open { b.performClick(nil) } else if let a = b.action { NSApp.sendAction(a, to: b.target, from: b) }
            return
        }
        let left = Int(ceil(countdownEnd.timeIntervalSince(now)))
        let t = String(localized: "\(countdownTitle)（\(left) 秒后自动）")
        if b.title != t { b.title = t; relayout() }
    }
    @objc private func reviseTapped() { onRevise?() }
    @objc private func teachTapped() { onTeach?() }
    @objc private func handOverTapped() { onHandOver?() }
    @objc private func micTapped() { onMic?() }
    @objc private func attachTapped() { onAttach?() }

    /// 输入框下面那一排：放进来的文件（📎 名字 ✕），名字太长的中间省掉；每块点一下就去掉
    func setFiles(_ labels: [String]) {
        func short(_ s: String) -> String { s.count > 32 ? String(s.prefix(15)) + "…" + String(s.suffix(15)) : s }
        filesRow.set(labels.map { "📎 " + short($0) + "  ✕" }, tips: labels.map { $0 + "\n" + String(localized: "点一下去掉这个文件") })
        syncFilesRow()
        if isVisible { relayout() }
    }

    /// 有文件、输入框在：文件小块紧贴在输入框下面（空 6）；没有就不占地方
    private func syncFilesRow() {
        filesRow.isHidden = filesRow.isEmpty || fieldRow.isHidden
        stack.setCustomSpacing(filesRow.isHidden ? NSStackView.useDefaultSpacing : 6, after: fieldRow)
    }

    var fileChipsForTest: [String] { filesRow.titles }
    /// 测试用：📎、第 i 个文件小块在屏幕上的位置（真的点用）
    var attachOnScreen: NSRect? {
        guard isVisible, !collapsed, !fieldRow.isHidden else { return nil }
        return convertToScreen(attachButton.convert(attachButton.bounds, to: nil))
    }
    func fileChipOnScreen(_ i: Int) -> NSRect? {
        guard isVisible, !collapsed, !filesRow.isHidden, let b = filesRow.chip(i) else { return nil }
        return convertToScreen(b.convert(b.bounds, to: nil))
    }
    /// 测试用：文件能拖到面板上；在打字的框不收文件（不会变成一串路径填进框里）
    var takesFileDropsForTest: Bool {
        let editor = (field.currentEditor() as? NSTextView)?.registeredDraggedTypes ?? []
        return body.registeredDraggedTypes.contains(.fileURL) && field.currentEditor() != nil && !editor.contains(.fileURL)
    }
    func removeFileChipForTest(_ i: Int) { filesRow.pressForTest(i) }
    func attachForTest() { attachTapped() }
    var filesRowShownForTest: Bool { !filesRow.isHidden && filesRow.superview != nil }
    func dropForTest(_ urls: [URL]) { body.dropForTest(urls) }
    /// 测试用：拖进来，走面板自己的拖放方法（和从访达拖一样：拖动板上是文件的网址；text：拖的是一段字）。
    /// 拖动板是单独起名的那块，不碰你的剪贴板
    func dragForTest(_ urls: [URL], text: String? = nil) -> (accepted: Bool, highlighted: Bool, dropped: Bool) {
        let d = TestDrag(urls: urls, text: text)
        defer { d.draggingPasteboard.releaseGlobally() }
        let op = body.draggingEntered(d)
        let lit = body.droppingForTest
        let dropped = op == .copy && body.performDragOperation(d)
        body.draggingEnded(d)
        return (op == .copy, lit, dropped)
    }
    @objc private func fillTapped() { onFill?() }
    @objc private func copyTapped() { onCopy?() }
    @objc private func runTapped() { onRun?() }

    /// 「重启向导」：退出，1 秒后系统再把这一个向导打开（打开后直接弹出提问框）
    @objc private func restartTapped() {
        orderOut(nil)
        SetupGuide.relaunch(resume: false)
    }
}

/// 字从上往下排的一块（滚动区里的那段话）
final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// 面板里的圆角按钮：自己画，面板不是前台窗口时也是这个颜色（系统的按钮在不是前台的窗口里会变灰，而面板平时都不是前台）。
/// 点它不抢键盘。样子（和 Windows 0.6.5 一样）：
/// 主要的（开始做、改、填进去、继续做……）蓝底白字；别的灰底；回答的选项浅蓝底、蓝字；做法是一个分段按钮里的一段；「结束」浅红底、红字
final class PillButton: NSButton {
    enum Style { case primary, secondary, option, danger, segment, segmentOn, plain }
    var style = Style.primary { didSet { needsDisplay = true } }
    var height: CGFloat = 30 { didSet { invalidateIntrinsicContentSize() } }
    private var hovering = false

    convenience init(title: String, style: Style = .primary, target: AnyObject?, action: Selector?) {
        self.init(frame: .zero)
        self.title = title
        self.style = style
        self.target = target
        self.action = action
        isBordered = false
        font = .systemFont(ofSize: 13, weight: .medium)
    }

    override var needsPanelToBecomeKey: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// 底色、字的颜色（和 Windows 0.6.5 的 RoundButton 一样）
    var colors: (fill: NSColor, ink: NSColor) { Self.colors(style) }
    static func colors(_ style: Style) -> (fill: NSColor, ink: NSColor) {
        switch style {
        case .primary: return (GuideTheme.accent, .white)
        case .secondary: return (GuideTheme.button, GuideTheme.text)
        case .option: return (GuideTheme.accentTint, GuideTheme.accent)
        case .danger: return (GuideTheme.redTint, GuideTheme.red)
        case .segment: return (.clear, GuideTheme.secondary)
        case .segmentOn: return (GuideTheme.segment, GuideTheme.text)
        case .plain: return (.clear, GuideTheme.secondary)
        }
    }

    private var attributes: [NSAttributedString.Key: Any] {
        let ink = colors.ink
        return [.font: font ?? NSFont.systemFont(ofSize: 13), .foregroundColor: isEnabled ? ink : ink.withAlphaComponent(120 / 255)]
    }

    override var intrinsicContentSize: NSSize {
        let s = (title as NSString).size(withAttributes: attributes)
        return NSSize(width: ceil(s.width) + (style == .segment || style == .segmentOn ? 26 : 30), height: height)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for t in trackingAreas { removeTrackingArea(t) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        let (fill, _) = colors
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let radius = 0.3 * r.height
        let path = NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius)
        if fill.alphaComponent > 0 {
            fill.setFill()
            path.fill()
        }
        if style == .segmentOn {
            // 选中的那一段：白的，浅色模式下一圈 1 点的细边
            GuideTheme.segmentEdge.setStroke()
            let edge = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: radius, yRadius: radius)
            edge.lineWidth = 1
            edge.stroke()
        }
        Self.overlay(path, in: self, hover: hovering && isEnabled, pressed: isHighlighted, fill: fill)
        let s = (title as NSString).size(withAttributes: attributes)
        (title as NSString).draw(at: NSPoint(x: (bounds.width - s.width) / 2, y: (bounds.height - s.height) / 2), withAttributes: attributes)
    }

    /// 鼠标移上去、按下去（和 Windows 一样）：浅色的底上蒙一层黑（18 / 34），深色上蒙一层白（24 / 40）
    static func overlay(_ path: NSBezierPath, in view: NSView, hover: Bool, pressed: Bool, fill: NSColor) {
        guard hover || pressed else { return }
        let dark = view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        var bright: CGFloat = 1
        if fill.alphaComponent > 0, let c = fill.usingColorSpace(.sRGB) { bright = 0.299 * c.redComponent + 0.587 * c.greenComponent + 0.114 * c.blueComponent }
        if fill.alphaComponent == 0 {
            // 只有字的按钮：移上去才有底色
            (dark ? NSColor.white.withAlphaComponent(pressed ? 40 / 255 : 24 / 255) : NSColor.black.withAlphaComponent(pressed ? 34 / 255 : 18 / 255)).setFill()
        } else if !dark && bright >= 0.45 {
            NSColor.black.withAlphaComponent(pressed ? 34 / 255 : 18 / 255).setFill()
        } else {
            NSColor.white.withAlphaComponent(pressed ? 40 / 255 : 24 / 255).setFill()
        }
        path.fill()
    }
}

/// 右上角的「—」（只有灰字，26×26）、「暂停 / 继续」（灰底两条竖杠 / 蓝底白字三角）、「结束」（浅红底、红字、红色小方块）：
/// 自己画，面板不是前台窗口时也是这个颜色；点它不抢键盘。和 Windows 0.6.5 一样：高 26，宽 = 字 + 9 + 22
final class ControlButton: NSButton {
    var glyph = ControlGlyph.stop { didSet { needsDisplay = true; invalidateIntrinsicContentSize() } }
    var style = PillButton.Style.secondary { didSet { needsDisplay = true } }
    /// 方的（「—」）
    var square = false { didSet { invalidateIntrinsicContentSize() } }
    /// 右键（「—」：展开 / 收成小条、隐藏……）
    var onRightClick: ((NSEvent) -> Void)?
    private var hovering = false
    private static let height: CGFloat = 26

    convenience init(title: String, glyph: ControlGlyph, target: AnyObject?, action: Selector?) {
        self.init(frame: .zero)
        self.title = title
        self.glyph = glyph
        self.target = target
        self.action = action
        isBordered = false
        font = .systemFont(ofSize: 12, weight: .medium)
        refusesFirstResponder = true
    }

    override var needsPanelToBecomeKey: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func rightMouseDown(with event: NSEvent) {
        if let onRightClick { onRightClick(event) } else { super.rightMouseDown(with: event) }
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control), let onRightClick { onRightClick(event); return }
        super.mouseDown(with: event)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for t in trackingAreas { removeTrackingArea(t) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }

    /// 小图标多大：结束的小方块 9，暂停 / 继续 11
    private var glyphSize: CGFloat { glyph == .stop ? 9 : 11 }

    override var intrinsicContentSize: NSSize {
        if square { return NSSize(width: Self.height, height: Self.height) }
        let f = font ?? .systemFont(ofSize: 12)
        let w = ceil((title as NSString).size(withAttributes: [.font: f]).width) + (glyph == .none ? 0 : 9) + 22
        return NSSize(width: w, height: Self.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        let (fill, ink) = PillButton.colors(style)
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let radius = 0.3 * r.height
        let path = NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius)
        if fill.alphaComponent > 0 {
            fill.setFill()
            path.fill()
        }
        PillButton.overlay(path, in: self, hover: hovering, pressed: isHighlighted, fill: fill)
        ControlGlyph.drawButton(bounds, title: title, font: font ?? .systemFont(ofSize: 12, weight: .medium), fill: .clear, ink: ink,
                                glyph: glyph, size: glyphSize, pad: 8.5, gap: 5, radius: radius)
    }
}

/// 输入框右边的小喇叭：灰色的图标，按下去才有底色（语音按钮是 VoiceOrb）
final class MicButton: NSButton {
    override var needsPanelToBecomeKey: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        if isHighlighted {
            NSColor.black.withAlphaComponent(34 / 255).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 9, yRadius: 9).fill()
        }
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

/// 面板里的输入框：点进去时让向导变成前台 App，输入法才能在里面正常打字
final class GuideField: NSTextField {
    override func becomeFirstResponder() -> Bool {
        if !NSApp.isActive && !GuidePanel.quiet { NSApp.activate() }
        let ok = super.becomeFirstResponder()
        // 打字时拖文件进来：不要把文件的路径填进框里，交给面板（放入文件）
        if ok, let ed = currentEditor() as? NSTextView {
            let files: Set<NSPasteboard.PasteboardType> = [.fileURL, .URL, NSPasteboard.PasteboardType("NSFilenamesPboardType")]
            let keep = ed.registeredDraggedTypes.filter { !files.contains($0) }
            if keep.count != ed.registeredDraggedTypes.count {
                ed.unregisterDraggedTypes()
                ed.registerForDraggedTypes(keep)
            }
        }
        return ok
    }
}

/// 输入框下面放进来的文件：一块一块（📎 名字 ✕），放不下就折到下一行；点一块就去掉那个文件
final class ChipFlow: NSView {
    var width: CGFloat = 400 { didSet { invalidateIntrinsicContentSize() } }
    var onRemove: ((Int) -> Void)?
    private var chips: [PillButton] = []
    override var isFlipped: Bool { true }
    var isEmpty: Bool { chips.isEmpty }
    var titles: [String] { chips.map(\.title) }

    func set(_ titles: [String], tips: [String]) {
        for c in chips { c.removeFromSuperview() }
        chips = titles.enumerated().map { i, t in
            let b = PillButton(title: t, style: .secondary, target: self, action: #selector(tapped(_:)))
            b.tag = i
            b.height = 26
            b.font = .systemFont(ofSize: 12)
            b.toolTip = i < tips.count ? tips[i] : nil
            b.setAccessibilityLabel(String(localized: "去掉文件：\(t)"))
            addSubview(b)
            return b
        }
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    @objc private func tapped(_ b: NSButton) { onRemove?(b.tag) }
    func chip(_ i: Int) -> NSButton? { chips.indices.contains(i) ? chips[i] : nil }
    func pressForTest(_ i: Int) { if chips.indices.contains(i) { tapped(chips[i]) } }

    override var intrinsicContentSize: NSSize { NSSize(width: width, height: place(apply: false)) }
    override func layout() {
        super.layout()
        _ = place(apply: true)
    }

    private func place(apply: Bool) -> CGFloat {
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0
        for c in chips {
            let s = c.intrinsicContentSize
            let w = min(s.width, width)
            if x > 0 && x + w > width { x = 0; y += rowH + 6; rowH = 0 }
            if apply { c.frame = NSRect(x: x, y: y, width: w, height: s.height) }
            x += w + 6
            rowH = max(rowH, s.height)
        }
        return chips.isEmpty ? 0 : y + rowH
    }
}

/// 输入框的底：灰色圆角、没有边框；麦克风在里面靠右
final class FieldBox: NSStackView {
    convenience init(views: [NSView]) {
        self.init(frame: .zero)
        for v in views { addArrangedSubview(v) }
        orientation = .horizontal
        alignment = .centerY
        spacing = 6
        edgeInsets = NSEdgeInsets(top: 4, left: 12, bottom: 4, right: 5)
        wantsLayer = true
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = GuideTheme.cg(GuideTheme.track, in: self)
        layer?.cornerRadius = 10
    }
}

/// 三种做法的分段按钮：灰色的底，选中的那一段是白的
final class SegmentTrack: NSStackView {
    convenience init(views: [NSView]) {
        self.init(frame: .zero)
        for v in views { addArrangedSubview(v) }
        orientation = .horizontal
        spacing = 0
        edgeInsets = NSEdgeInsets(top: 2, left: 2, bottom: 2, right: 2)
        wantsLayer = true
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = GuideTheme.cg(GuideTheme.track, in: self)
        layer?.cornerRadius = 8
    }
}

/// 测试用的一次拖动：拖动板上放文件的网址（或一段字），别的都是空的（只在主线程上用）
final class TestDrag: NSObject, NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    init(urls: [URL], text: String?) {
        draggingPasteboard = NSPasteboard(name: NSPasteboard.Name("com.tank.Typefly.Guide.testDrag.\(ProcessInfo.processInfo.processIdentifier)"))
        draggingPasteboard.clearContents()
        if !urls.isEmpty { draggingPasteboard.writeObjects(urls.map { $0 as NSURL }) }
        if let text { draggingPasteboard.setString(text, forType: .string) }
    }
    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation { .copy }
    var draggingLocation: NSPoint { .zero }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?, classes classArray: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
                                using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func resetSpringLoading() {}
}

/// 面板的底：浅色（深色模式是深灰）的圆角卡片，1.5 点的细边；影子是窗口自己的（系统画）。
/// 贴着菜单栏下沿的（没拖过）上边是直的，下面两个圆角；拖过的、放在下边的四个角都是圆的（和 Windows 一样）
final class CardBody: NSView {
    var radius: CGFloat = GuideTheme.radius { didSet { needsDisplay = true } }
    var terminal = false {
        didSet {
            guard terminal != oldValue else { return }
            appearance = terminal ? NSAppearance(named: .darkAqua) : nil
            needsDisplay = true
        }
    }
    /// 文件拖到面板上（放入文件）：拖着经过时边框变蓝
    var onDropFiles: (([URL]) -> Void)? { didSet { if onDropFiles == nil { unregisterDraggedTypes() } else { registerForDraggedTypes([.fileURL]) } } }
    private var dropping = false { didSet { if dropping != oldValue { needsDisplay = true } } }

    private func fileURLs(_ info: NSDraggingInfo) -> [URL] {
        (info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard onDropFiles != nil, !fileURLs(sender).isEmpty else { return [] }
        dropping = true
        return .copy
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { dropping ? .copy : [] }
    override func draggingExited(_ sender: NSDraggingInfo?) { dropping = false }
    override func draggingEnded(_ sender: NSDraggingInfo) { dropping = false }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        dropping = false
        let urls = fileURLs(sender)
        guard !urls.isEmpty, let onDropFiles else { return false }
        onDropFiles(urls)
        return true
    }
    func dropForTest(_ urls: [URL]) { onDropFiles?(urls) }
    var droppingForTest: Bool { dropping }
    var flushTop = false { didSet { if flushTop != oldValue { needsDisplay = true; window?.invalidateShadow() } } }

    override func draw(_ dirtyRect: NSRect) {
        let w = GuideTheme.borderWidth
        var r = bounds.insetBy(dx: w / 2, dy: w / 2)
        // 上边直的：把上面的圆角推到窗口外面去（上边那条线也在外面，只剩左右和下面的边）
        if flushTop { r.size.height += radius + w }
        let path = NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius)
        (terminal ? NSColor.black : GuideTheme.card).setFill()
        path.fill()
        (dropping ? GuideTheme.accent : GuideTheme.border).setStroke()
        path.lineWidth = dropping ? max(w, 2.5) : w
        path.stroke()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
        window?.invalidateShadow()
    }
}

// MARK: - 正在做的窗口的小图

/// 圆角小图 + 下面一行小字（「在做：Safari · 点一下打开」）；整块能点
final class WindowPeek: NSView {
    static let size = NSSize(width: 132, height: 98)
    var onClick: (() -> Void)?
    private let imageView = NSImageView()
    private let caption = NSTextField(labelWithString: "")

    init() {
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        translatesAutoresizingMaskIntoConstraints = false
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.wantsLayer = true
        imageView.layer?.cornerRadius = 6
        imageView.layer?.masksToBounds = true
        imageView.layer?.borderWidth = 1
        imageView.layer?.borderColor = NSColor.separatorColor.cgColor
        imageView.layer?.backgroundColor = GuideTheme.track.cgColor
        caption.font = .systemFont(ofSize: 11)
        caption.textColor = .secondaryLabelColor
        caption.alignment = .center
        caption.lineBreakMode = .byTruncatingMiddle
        for v in [imageView, caption] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Self.size.width),
            heightAnchor.constraint(equalToConstant: Self.size.height),
            imageView.topAnchor.constraint(equalTo: topAnchor),
            imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: trailingAnchor),
            imageView.heightAnchor.constraint(equalToConstant: 80),
            caption.topAnchor.constraint(equalTo: imageView.bottomAnchor, constant: 3),
            caption.leadingAnchor.constraint(equalTo: leadingAnchor),
            caption.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        setAccessibilityRole(.button)
        toolTip = String(localized: "小飞正在这个窗口里做事。点一下把它拿到最前面。")
    }
    required init?(coder: NSCoder) { fatalError() }

    func set(_ image: CGImage, app: String) {
        imageView.image = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        caption.stringValue = String(localized: "在做：\(app) · 点开")
        setAccessibilityLabel(caption.stringValue)
    }

    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func accessibilityPerformPress() -> Bool { onClick?(); return true }
}
