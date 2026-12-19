# TypeFly Desk 与 Skydive：源码核查与云端候选改动

基线：[TypeFly Desk `0d3df53f`](https://github.com/tanktangmold/typefly-desk/tree/0d3df53fed036fe3fa6d81a3f2251c88b38da016)（README 中 Mac 0.18.0、Windows 0.10.0）。Skydive 的公开依据是 [Meet Skydive](https://openai.com/index/meet-skydive/)、[使用指南](https://help.openai.com/en/articles/20001745-using-skydive-on-mac-and-windows)和[系统卡](https://deploymentsafety.openai.com/gpt-6-1-terra/skydive)。没有访问 Skydive 的源码，也没有拿用户电脑作测试。下表区分「TypeFly 代码路径已验证」「Skydive 文档没说明」和「还需真机验证」。

| 能力 | Skydive 官方确认 | TypeFly Desk 源码与边界 |
| --- | --- | --- |
| 点击、输入、滚动 | 可在桌面应用内执行和指引；用户输入可抢回控制 | Mac 优先 AX；Windows 优先 UI Automation；两端都有屏幕取样、OCR、指引和后台执行路径。发送点击事件不等于界面已执行；后台、被盖住的窗口和画布并非都兼容。见 `AXActions.swift`、`UiaActions.cs`、`GuideFlow.swift`、`Guide.cs`。 |
| 连续屏幕流 | 整个桌面的实时画面，动作期间仍可观察 | **源码确认不同**：`ScreenReading.swift`、`ScreenReading.cs` 按次截图；Mac `LiveSteps.swift` 从单帧发起请求、逐行接收模型输出的动作。可选 `FreefallGuide.swift` 属于指引路径，不是实时桌面执行流。原有窗口级取样保留；未加入默认全屏推流。 |
| 连续语音、边说边执行、临时改变 | 流式音频直达模型，可以在完整请求说完前开始；同一会话可切换文字、语音和修正方向 | **部分已有**：Mac 本机听写、回声过滤、局部识别打断播报，完整句子后执行或把新版要求加到当前任务。Windows 录完再识别。见 `Talk.swift`、`VoiceInput.swift`、`GuideFlow.swift`、`Voice.cs`。这次 Mac 窄名单停令可提前暂停，但不会根据未说完的文字执行、取消或恢复任务；不是直传音频或对未完成请求执行动作。 |
| 屏幕文字、标注、绘图 | 可在屏幕上显示文字、指针、标注和绘图，也可调整呈现 | **都有但实现不同**：TypeFly 有指引圈、步骤文字和 OCR；Mac 另有 `DrawBoard.swift` 的绘图区及 PNG 输出，不等同于在另一个应用内编辑对象或自由放置注释。Windows 无同一 Mac 绘图板实现。 |
| Keynote / 幻灯片 | 使用指南演示修改幻灯片中的图表及图例；没披露私有编辑接口或所有应用的兼容清单 | 原本的 `OfficeWriter.swift` 是标题和要点 PPTX；Mac/Windows 的通用拖拽步骤目前是带路，不替用户拖。这轮给可编辑 PPTX 增加版式和明确的 Keynote 打开入口；未证明已有 `.key` 文件的任意对象可自动修改。下一步应在独立测试稿上按 [Apple 的排列/X/Y 面板](https://support.apple.com/guide/keynote/tanb46504b79/mac) 验证，不采用无目标约束的全局拖拽。 |
| 鼠标与速度 | 用户可选动作速度，另有模型速度 | TypeFly 原先有独立动画指示器且不移动系统鼠标。此次 Mac 与 Windows 都可调指示器动画速度（0.65 / 0.30 / 0.15 秒），标准档保持不变；动画时长不是任务耗时，不影响系统鼠标速度。已有 [Freefall 测试报告](https://github.com/tanktangmold/typefly-desk/blob/0d3df53fed036fe3fa6d81a3f2251c88b38da016/BENCHMARK.zh.md) 不是同任务 Skydive 对照。 |
| 安全确认 | 官方描述发送消息、永久删除等操作的审阅等待，以及实时安全检查 | TypeFly 有密码/付款/风险控件判断、停手/继续；不同平台及自动模式的策略原本不完全一致。这轮明确不可逆删除留给用户，强化 Mac PID/窗口一致性及用户介入。没有复制 Skydive 的安全栈，也没有声称所有第三方应用动作都会识别或弹出同样的确认。 |
| 长任务、MCP、配置、隐私 | 公开资料确认可持续交互；这几页**未说明**是否有与 TypeFly 等价的长清单跨重启恢复、本地 MCP 服务、多模型选择、技能录制、历史接口。不能据此推定 Skydive 没有 | TypeFly 已有清单、恢复、MCP、本地技能和历史，以及自己的 AI 服务选择和本机语音处理。基线检查到指向窗口/页面时可能歧义或恢复失败后仍做下一步；这轮修正并保留原接口和默认隐私策略。 |

## 真机验收边界

- macOS：让测试窗口移位、变前后、关闭、换同名文件；核实操作只在正确窗口，用户点击/滚动和说“暂停”能阻止后续动作。按次测「用户说完到停止」、「截图到首次有效操作」及「一次完整任务」，不要用动画时长代替。
- Keynote：在单独的试验稿中打开生成的 PPTX，验证内容可改、重新保存成功；另用 Arrange 验证现有试验稿里一个明确对象的坐标和尺寸，重新打开确认。两者是不同验收项。
- Windows：初步编译与模拟长任务不能代替交互桌面、显示缩放、多窗口、国内外输入法及权限的验收。
- 未来如果加实时流，须先有独立的明确开启、可见范围、采集/留存说明和一键止流；不把原来局部截图和本机语音识别悄悄改成默认上传。读取/绘图层的速度提升也不能证明模型执行速度相同。

## 已执行的云端检查

- Windows：.NET 10 Release 交叉编译；从生成的程序集读取三档动画配置并验证默认及无效值回退。交叉编译不是 Windows 桌面验收。
- 长任务：Swift 与 .NET 测试直接调用生产逻辑，用假窗口、假网页和假打开器隔离原生 UI；覆盖同号标签、错误窗口、打开后 URL 未变化、异步取消、检查点、正确返回等。两端原生自测中也加入回归用例。
- Mac：Swift 源码语法解析；窗口身份和事件配对合成测试；19 个语音停令/永久操作策略断言。不是 AppKit 链接或实际按钮投递验收。
- 演示文档：生产 PPTX 写入器的六页夹具在 LibreOffice 打开并渲染，检查标题、双栏、CJK 和分页。八项打开入口的文件判定测试通过，没有声称在 Keynote 应用内成功编辑。
- 译文：Mac 与 Windows 的 11 份额外语种校验通过；MCP、模型配置、技能、历史和语音/屏幕权限没有改接口或扩大默认范围。
