# Typefly Guide Bridge（浏览器扩展，试验版，12-17 结束）

屏幕向导（Mac 的 MacIME/Guide、Windows 的 WindowsIME/guide）共用的 Chrome/Edge 扩展（MV3）。
扩展只在测试用的浏览器配置里加载，不上架、不装进用户自己的浏览器配置。
它只和同一台电脑上的向导通信（`ws://127.0.0.1:47831/typefly-guide`），不连接任何外部服务器，不带第三方 SDK 或 ID。

## 文件

- `manifest.json`
  - `key` 固定了扩展编号 `gpcbpjmnalnlalpgpkmokdfadceimaml`。
  - 向导只接受 `Origin: chrome-extension://gpcbpjmnalnlalpgpkmokdfadceimaml` 的连接，网页和其他扩展都连不进来。
- `sw.js`：后台脚本。
  - 连接向导，收到命令后在标签页里执行，再把结果回给向导。
  - 断开后每 1.5 秒重连一次；另外每 30 秒醒一次，检查向导在不在。
- `page.js`：注入到网页里运行，所在的隔离环境网页脚本碰不到。负责读元素清单和按编号操作。

## 怎么加载（只用测试用的浏览器配置）

- **Windows Edge 142**：`msedge --user-data-dir=<测试配置> --load-extension=<扩展文件夹> ...`（不能加 `--inprivate`，无痕窗口里扩展不运行）。
- **Mac Chrome 137 及以上**：已经不支持 `--load-extension`，要走调试管道：
  1. 用 `--remote-debugging-pipe --enable-unsafe-extension-debugging --user-data-dir=<测试配置>` 启动；
  2. 通过管道发 CDP `Extensions.loadUnpacked {path}`。
- **Brave**：`--load-extension` 仍然能用。
- **测试网页要用 http 提供**：`file://` 网页扩展默认读不了。Windows 向导自带 `TypeflyGuide.exe --serve <文件夹> 8799`。

## 协议

消息都是 JSON 文本帧。

**扩展发给向导**
- 连上后先发：`{"hello":"typefly-bridge","version":"0.1.0","ua":"..."}`
- 向导每 20 秒发 `{"ping":n}`，扩展回 `{"pong":n}`。这样后台脚本不会被休眠。

**向导发命令，扩展回结果**
- 向导发：`{"id":1,"cmd":"...","args":{...}}`
- 扩展回：`{"id":1,"ok":true,"result":...}`，出错时回 `{"id":1,"ok":false,"error":"..."}`

### 命令

- **`tabs`**：列出所有标签页。返回 `[{id, windowId, active, url, title, status}]`。
  - 向导用窗口标题去匹配活动标签页的标题，判断任务窗口对应哪个标签页。
- **`open {url, tabId?|windowId?, timeout?}`**：打开网页。
  - 给了 `tabId`：在这个标签页里换网址。
  - 给了 `windowId`：在这个窗口里新开一个标签页。
  - 都没给：新开一个不抢焦点的窗口。
  - 等标签页加载完再返回，返回 `{tabId, windowId, status}`。
- **`wait {tabId, ms?, quietTimeout?}`**：等标签页加载完，再等页面安静 `ms` 毫秒（期间没有增删内容）。
- **`snapshot {tabId}`**：返回看得到的东西：`{url, title, vp:{w,h,dpr,sx,sy,dh,dw}, frames, items:[...]}`。
  - 每一项：`{n, frameId, kind, name, value, state, control, x, y, w, h}`。
  - 位置是相对网页显示区的 CSS 像素，iframe 里的已经加上了 iframe 的位置。
  - `n` 是这一页里不变的编号；页面换了会重新编号。
  - `kind` 的取值：`button`、`link`、`text box`、`check box`、`switch`、`radio button`、`drop-down`、`file picker`、`date field`、`slider`、`tab`、`menu item`、`list item`、`tree item`、`clickable`（有点击事件的一块）、`heading`、`text`、`label`、`cell`。
  - 只有图标、没有文字的链接或按钮，名字写成「(icon in: 它所在那一块的文字)」。
  - 密码框：值只显示 `•••`，`state` 里带 `password`。
- **`act {tabId, frameId, n, action, value}`**：对第 n 个元素做一件事。

  | action | 做什么 |
  | --- | --- |
  | `click` | 像真人一样点：pointer、mouse 事件加 `click()`。点的是一块（卡片、行）时，改点里面真正能点的链接或按钮。`file picker` 不点，因为会弹出系统的打开文件窗口。 |
  | `fill` | 选中原来的字，用 `insertText` 换成新的；不行再用原生的 value setter 加 input、change 事件。不填密码框。 |
  | `select` | 原生 `<select>` 按文字或值选中；自己画的下拉框先点开，下一步再点选项。 |
  | `check` | `value` 为 `"on"` 或 `"off"` 时，状态不一样才点。 |
  | `scroll` | `value` 为 `up`、`down`、`left`、`right`。滚最近的能滚的那一层，没有就滚整页。返回 `moved`，以及 `at`（滚到了百分之几）。 |
  | `key` | `value` 为 `Enter`、`Escape`、`Tab`、`ArrowDown`、`ArrowUp`、`Space`。在表单输入框里按 Enter，会和真人一样提交这个表单。 |
  | `files` | `value` 为 `[{name, type, data(base64)}]`。直接把文件交给 `<input type=file>`，不按上传或提交。 |
  | `read` | 返回 `{value, state, name}`。 |
  | `focus` | 把焦点放到这个元素上。 |
- **`text {tabId, limit}`**：每个框架的整页文字，返回 `[{frameId, url, title, text, length}]`。
- **`capture {tabId}`**：返回 JPEG（`captureVisibleTab`，标签页要是它所在窗口的活动标签页）。
- **`activate {tabId}`**、**`close {tabId}`**：切到、关掉这个标签页。

## 规则（和向导一致）

- 发送、付款、删除、提交、登录这几个最后的按钮，由向导判断，永远留给用户自己点。扩展这一侧再加两道保护：密码框不读不填；不打开系统的选文件窗口。
- 网页内容只在内存里交给 AI，不保存、不写日志。日志里只记命令名、条数和用时。
- 不动鼠标、不抢前台：所有操作都在标签页里完成，向导的窗口在后面、被挡住也照样能做。
