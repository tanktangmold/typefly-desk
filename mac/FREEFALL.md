# Typefly 屏幕向导 × Freefall

适用：Mac 的「指给我看」，对接 [walidboulanouar/freefall v0.2.0](https://github.com/walidboulanouar/freefall/releases/tag/v0.2.0) 的 [Guide v1 协议](https://github.com/walidboulanouar/freefall/blob/v0.2.0/protocol/freefall-protocol.v1.json)。不是把第三方 App 装到输入法里。

**不装服务时也能用。** 简短、明确的找控件请求先走本机匹配。只在对应窗口和控件仍可验证时指示，重名等含糊请求不猜。另有本机 OCR 缓存。以下开关只控制额外的 Freefall 模型请求，不关闭本机优化或原有 Typefly AI。

## 可选：启用本机 Freefall 服务

1. 确认自己已配置受信任的 Freefall v0.2.0 和支持看图的模型。没有运行服务时保持关闭即可。若自己管理服务，可以用以下命令启动（把示例模型名换成实际可用的名称）：

   ```sh
   freefall serve --host 127.0.0.1 --port 8765 --provider 'ollama:YOUR_VISION_MODEL' --decider local
   ```

2. 在 Typefly 屏幕向导提问前选「指给我看」，点「Freefall…」，输入服务声明的完整模型名，如 `ollama:YOUR_VISION_MODEL`，确认数据范围后点「启用 Freefall」。这里**不填 API 密钥或网址**。支持的服务名前缀：`ollama`、`lmstudio`、`vllm`、`openai-compatible`、`openai`、`anthropic`、`gemini`、`openrouter`。
3. 关闭：在「指给我看」点「Freefall 已启用…」→「关闭 Freefall」。开发者：偏好域 `com.tank.Typefly.Guide` 的 `FreefallGuideProvider` 默认未设置；进程环境变量 `TYPEFLY_FREEFALL_PROVIDER` 优先（如有，移除后重启向导并检查偏好）。向导不会安装、启动、更改或停止服务。

## 数据、速度和回退

- 只连 `ws://127.0.0.1:8765/v1/session`，拒绝跳转。握手包含应用名；先核对版本、模型名和 `decider=local` 再发图。这个核对能防止接错配置，**不是对端身份认证**；只在信任本机服务时开启。
- **连本机不等于离线**：服务器可能将问题、窗口图、控件名等交给云模型并产生费用。即使模型名写着本机服务，也要核对它的实际地址、下游处理及日志设置。这里没有替用户更改 Freefall 或模型服务的日志、存储和保留策略。
- 每次一点一问，只传已有截图中任务窗口的可见裁图（最长边 1024）、原生控件表（最多 150 个）、单行问题及步骤序号。不另取屏幕、麦克风或剪贴板；不发送历史正文、文件附件、应用备注（`app_notes=false`）、密钥或 AX 输入值。检测到敏感字段时跳过；截图里的可见文字仍可能含敏感信息，处理敏感内容前应关闭该通道。
- 用独立的 Guide 会话，只接收已验帧号的 `say` 和 `point`，首个完整指示到达即结束。只显示经窗口和辅助功能复核的目标，不代点、不输入、不运行命令。「一起做」「帮我做」不走这里。定位依据：[上游元素表](https://github.com/walidboulanouar/freefall/blob/v0.2.0/src/freefall/elements.py)和 [Guide 落点规则](https://github.com/walidboulanouar/freefall/blob/v0.2.0/src/freefall/brain/loop.py#L670-L699)。
- 无服务、握手不符、超时（握手 0.7 秒，之后 3.5 秒）、目标失效或遇到不支持的命令时，不采用该指示，保留原有向导流程。**原来的 Typefly AI 仍可能按原设置接收问题和截图**；开启 Freefall 不等于只用本地 AI。取消任务时停止等待，不继续请求。

## 上游许可

[Freefall v0.2.0 LICENSE](https://github.com/walidboulanouar/freefall/blob/v0.2.0/LICENSE)

```text
MIT License

Copyright (c) 2026 Freefall contributors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```
