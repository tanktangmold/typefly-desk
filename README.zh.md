# Typefly Desk · 会动手的桌面助手小飞

**Skydive 的开源平替。** 实测比 Freefall 更准：同一个 AI 模型，9 次桌面任务做成 7 次，Freefall 4 次（[测试报告](BENCHMARK.zh.md)）。

**网站：https://tanktangmold.github.io/typefly-desk/**

**找不到在哪点？看不懂外文界面？不想一步一步点？说一句，小飞替你在电脑上做完。**

[English](README.md)

[▶ **观看小飞实测 · 斗地主残局（57 秒）**](https://tanktangmold.github.io/typefly-desk/#doudizhu)

[![观看小飞实测 · 斗地主残局（57 秒）](docs/doudizhu.jpg)](https://tanktangmold.github.io/typefly-desk/#doudizhu)

> 「呼叫小飞，帮我把声音调小一点。」
> 它点开屏幕右上角的控制中心，拉动音量，然后告诉你调到了多少。

Typefly Desk 是一个开源的桌面助手，支持 Mac 和 Windows。你说一句，它看你的屏幕，找到该点的地方，替你点、打字、滚动。在 Mac 上，它做事的时候，你可以接着用别的窗口。

<!-- human-benchmark -->
## 反应时间 57 毫秒，就在你自己的 Mac 上

OpenAI 的 Skydive 让「实时操作电脑」火了。小飞把其中「反应快」这一块做成了开源版：AI 先写好一条规则，比如「一变绿就点」，之后由你的 Mac 每秒看 60 次窗口，自己点。规则在跑的时候，画面不离开 Mac，也不花 token。

我们用 [Human Benchmark](https://humanbenchmark.com)（很多人拿来比反应和记忆力的网站）测了 8 项：

![小飞在 Human Benchmark 8 项测试里的成绩](docs/human-benchmark.png)

| 测试 | 小飞（Mac 0.19.25） |
|---|---|
| 反应时间 | **57 毫秒**，5 次平均（网站上人的中位数是 273 毫秒） |
| 瞄准 | 每个靶 **119 毫秒**，共 30 个 |
| 打字 | 每分钟 **817 个词**，共 498 个字符 |
| 黑猩猩测试 | **41 分**：4 到 40 个数字每关都对 |
| 顺序记忆 | **14 关，没有错** |
| 图像记忆 | **17 关，3 条命都在** |
| 单词记忆 | **144 个词，3 条命都在** |
| 数字记忆 | **22 位，没有错** |

看和点全部走小飞自己的 MCP 接口，你接上的任何 AI 都能这样用。这些成绩说明它看得快、点得快，不代表 AI 模型有多聪明：规则是我们事先写好的。[做法和细节（英文）](BENCHMARK.md#human-benchmark)。小飞是独立项目，和 OpenAI、Freefall、Human Benchmark 都没有关系。新规则要 Mac 0.19.25 或更新的版本，现在下载的就是。
<!-- /human-benchmark -->

## 它替你解决什么

| 你的麻烦 | 你只要说 |
|---|---|
| 找不到某个设置 | 「怎么关掉通知预览？」它圈出来给你看，也可以直接替你关 |
| 软件、网站是外文，看不懂 | 用自己的话说要做什么，它看屏幕替你做 |
| 填表、改数、点来点去 | 「把库存改成二十，然后保存。」做完给你一张改动清单：改前、改后 |
| 一大段要求、好几个页面来回 | 「照这个公告参加活动。」它先把页面读到底，拆成一条条清单给你看，再一条条做完 |
| 每周都做一样的事 | 自己做一遍，存成技能，以后让它照着做，还能设定时任务 |

## 怎么和你配合

- **不用碰键盘（Mac）。** 说「呼叫小飞，帮我……」，一口气说完就行，不用按回车。随时可以插话：「停」「不对，是另一个」。
- **默认安静做事（Mac）。** 不逐步播报。用语音发起任务且开启语音回复时，只在结束后读一次结果摘要；黑底白字的结果卡显示同一句摘要，详细信息在下方。确实需要你回答的问题、安全确认或权限提示仍会出现。
- **做完弹出大字（Mac）。** 任务做完、或者要你动手的时候，屏幕上弹出一块透明底的白色大字：要做的事、结果、还要你做什么。点一下就到那个窗口去处理。还有事等你做，它就一直留着；没有了，它自己淡出。不想要可以在「设置 → 通用」里关掉。
- **Windows 可选本机结果朗读。** 在「设置 → 声音」开启，只对你用语音发起的任务生效；结束时使用已安装的 Windows 语音读一次黑底结果卡上的状态，详细内容只显示。打字任务静默；这不代表支持连续麦克风或屏幕流。
- **看得见它点了哪里。** 小飞的光标飞过去，点的地方有一圈水波纹。你自己的鼠标不会被抢走。
- **长任务先读后做。** 给它文件、公告、网页要求时，先读完、拆成清单（去哪里、做什么、做成什么样），再一条一条做；页面之间来回切、前一步复制的编号后一步填进去、上传文件，都按清单走。中途关了可以接着做。
- **你用什么语言问，它就用什么语言答。** 页面是日文、英文也一样：用中文问就一直用中文回答、朗读，外文按钮名照原文写给你找，但不会念成外语；你换成日语或英语说话，它才跟着换。
- **不会做一步问一步。** 真的要你决定的时候才问。
- **做完自己检查**，改了什么都列出来。
- **付款和密码留给你自己来。**

随时按 Esc 就停。

## 下载

在 [Releases](https://github.com/tanktangmold/typefly-desk/releases/latest) 里：

- [Windows 0.10.0 稳定版](https://github.com/tanktangmold/typefly-desk/releases/download/v2026.12.18/Typefly-Desk-Windows-0.10.0.zip)
- [Windows 0.11.0 RC1](https://github.com/tanktangmold/typefly-desk/releases/tag/v0.11.0-windows-rc.1) — 未签名测试版，仅供隔离测试。安装及桌面操作尚未通过 Windows 实机验收。
- **Mac**（Apple Silicon，macOS 26.4 及以上）请下载最新发布页的 Typefly-Desk-Installer 安装包。退出 Typefly Desk，解压后双击 **Install Typefly Desk**，选择「安装并替换」。

## 让别的 AI 动手（MCP）

截图式的电脑控制要一张张发截图、再猜像素坐标。Typefly Desk 同时是一个 MCP 服务：桌面 AI 调 `read_window`，拿到窗口里按钮、输入框、开关的编号清单（纯文字，读一个窗口约 0.05–0.6 秒），再用 `click`、`set_text`、`choose`、`toggle`、`press_key`、`type_text`、`scroll`、`open`、`menu` 按编号动手。窗口在后面也能做，每做一步把新的清单带回去。画布、游戏这类读不到控件的，用 `screenshot`。会动的、截图跟不上的东西（游戏、反应和追踪测试）用 `react`：只给规则，比如「环的缺口朝哪边就按哪个方向键」「这个颜色的东西一出来就点」，Mac 自己每秒看约 60 次、自己动手（Mac 0.19.23 起）。Mac 0.19.24 起，平时做事也用这双眼睛：每做一步，本机看着哪里变了、什么时候停下来；AI 想的时候东西挪了位置，就跟过去点；一闪而过的提示也会告诉 AI。`react` 可以同时给几条规则 `rules`（「一直点下一步，直到完成」「一出现跳过就点」「点长得一样的那个按钮」）；`wait` 等某个字出现，或者窗口变了又停下来，马上就回。Mac 0.19.25 新加：规则 `lights` → `repeat` 会记住窗口里哪几块亮过、按什么顺序，再照样点一遍；画布上没有编号的地方，`click` 可以直接给位置 `at: [x, y]`；同一个控件只要还在屏幕上，编号就一直不变。用来盯着看的画面只留在这台 Mac 上，不花 token。网页被别的窗口整个盖住时看不到，露出一角就行。

在 **设置 › 接入其他 AI** 里打开，然后：

```sh
claude mcp add typefly-desk -- "/Applications/Typefly Desk.app/Contents/MacOS/TypeflyGuide" --mcp            # Claude Code
codex mcp add typefly-desk -- "/Applications/Typefly Desk.app/Contents/MacOS/TypeflyGuide" --mcp             # ChatGPT 桌面版和 Codex（同一份配置）
gemini mcp add -s user typefly-desk "/Applications/Typefly Desk.app/Contents/MacOS/TypeflyGuide" --mcp        # Gemini CLI
qwen mcp add typefly-desk "/Applications/Typefly Desk.app/Contents/MacOS/TypeflyGuide" --mcp                  # 千问 Qwen Code
```

- **Claude Desktop**，以及通过 Cherry Studio、ChatWise 用的 **DeepSeek**（DeepSeek 官方没有能接 MCP 的桌面程序）：加上 `{"mcpServers": {"typefly-desk": {"command": "/Applications/Typefly Desk.app/Contents/MacOS/TypeflyGuide", "args": ["--mcp"]}}}`。
- **网页版 ChatGPT** 连不到本机。
- **Windows**：把上面的命令换成 `"%LOCALAPPDATA%\Programs\Typefly\Guide\TypeflyGuide.exe" --mcp`，设置里「接入其他 AI」那一页有每家现成的命令，点「拷贝」就行。
- **其他 AI**：给它上面带 `--mcp` 的命令，或者网址 `http://127.0.0.1:47821/mcp` 加设置里显示的请求头 `Authorization: Bearer 令牌`。

`--mcp` 只是把请求转给正在运行的 Typefly Desk，系统权限还是算在 Typefly Desk 头上。只在 127.0.0.1 上开放，网页发来的请求一律拒绝；付款、删除、发送按钮和密码框照样不替它按、不填。

## 隐私

- AI 由你选：ChatGPT 订阅（官方登录）、Claude 的 API Key，或者别家 OpenAI 兼容的接口。要能看图的模型才能替你操作。
- 做事的时候，任务窗口的截图和你说的话从你的电脑直接发给你选的 AI 服务，中间没有我们的服务器。
- Key 存在 Mac 的钥匙串里；Windows 上按你的账户加密。
- 说的话只在本机认字（Mac 用系统的本机识别，Windows 用和 Typefly AI 电脑输入法同一个本机 whisper 模型）。「呼叫小飞」默认关着，你打开了才听；没叫到它的话不上传、不保存。

## 现在做到哪了

| | Mac | Windows |
|---|---|---|
| 现在能下载的 | 0.19.27 | 0.10.0（另有 0.11.0 RC1 未签名测试版） |
| 这份源码 | 0.19.27 | 0.10.0 |
| 让 Claude / ChatGPT / Gemini 操作电脑（MCP） | ✓ | ✓ |
| 长任务：先读完、拆清单、一条条做、能接着做 | ✓ | ✓ |
| 说话提问（本机识别） | ✓ | ✓ |
| 替你做、指给你看、技能、历史记录 | ✓ | ✓ |
| 「呼叫小飞」、开口回答、在屏幕上画 | ✓ | 还没有 |
| 做完或要你动手时，屏幕上弹出大字 | ✓ | 还没有 |
| 界面语言 | 12 种（简体中文、繁体中文、英、日、韩、越、泰、西、法、德、俄、葡），跟着系统语言 | 同样 12 种，可在设置里换 |

Mac 要 macOS 26.4 以上、Apple 芯片；Windows 要 Windows 11 x64。还是早期版本，会有看错屏幕的时候，重要的事请看着它做。

## 自己编译

**Mac**（Xcode 26.4 以上）

```sh
cd mac
./build.sh --install     # 编译、签名、装到 ~/Applications
```

第一次打开会要「屏幕录制」「辅助功能」，用语音还要「麦克风」。有自己的 Apple Development 证书就用它签名，这样重新编译后不用再给一次权限。

**Windows**（在 Mac 上用 .NET SDK 编译）

```sh
cd windows
./build.sh               # 得到 build/Typefly-Desk-Windows-<版本>.zip
```

## 同一家的输入法

- [Typefly AI 电脑输入法](https://github.com/tanktangmold/typefly-keyboard)（Mac / Windows，免费）：用母语打字，按一个键就译成外文上屏。和小飞是两个东西：输入法管打字，小飞管替你点按办事。
- [Typefly AI 键盘](https://apps.apple.com/app/apple-store/id6838579900?pt=129798777&ct=github-desk&mt=8)（iPhone）：用母语打字，发出去就是对方的语言。

## 许可

MIT。用到的别人的东西见 [THIRD_PARTY.md](THIRD_PARTY.md)。
