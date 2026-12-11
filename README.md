# QuotaIsland（额度岛）

在 Mac 屏幕顶部的灵动岛 / 刘海上监视 AI 额度用量的 macOS 软件。支持 Claude Code、Codex 和 Antigravity：剩余额度和重置倒计时就挂在屏幕顶部，有 agent 在跑时，每家一只像素吉祥物出来按它正在做的事演动画。

A macOS app that shows your Claude Code, Codex and Antigravity quota on the Dynamic Island / notch, with a pixel mascot per agent that acts out what the agent is doing.

> 工程里的目标名、安装路径和 bundle id 仍是 `IslandPals`（`/Applications/IslandPals.app`、`com.keao.islandpals`），只有用户看到的名字是 QuotaIsland。

## 功能

- **额度**：每家的 5 小时 / 每周等官方窗口剩多少、什么时候重置；额度偏低、快用完、刚重置时吉祥物的心情会变。
- **会话**：同时在跑几个会话就排几只吉祥物；显示用时，需要你批准、出错、完成时展开提醒，点一下跳回对应的会话。
- **在岛上批准**：agent 要运行命令、改文件、开网页时，岛上直接弹出卡片，写明它要做什么：命令全文、改动前后的对比、在哪个目录。删库、强推、`rm -rf` 这类高风险命令会标红，默认按钮换成「拒绝」。可以「允许本次」、「总是允许」或「拒绝」，拒绝时可以附一句话告诉它该怎么改。卡片在岛上时直接按快捷键：⌥⌘↩ 允许本次、⌥⌘− 拒绝，鼠标不用移过去，也不会把你正在用的应用切走。带 ⌥ 是为了不跟别的应用抢 ⌘↩（发送）和 ⌘−（缩小）。高风险命令没有快捷键允许，要点按钮。几个请求同时来时按顺序排队；你在终端里先处理了，卡片会自己消失。你正看着那个会话时岛上不弹（Claude 桌面版看窗口里显示的是不是这个会话，在 Claude 里看别的会话也会弹）；换到别的会话、应用或桌面时它的问题、批准还没答，就弹到岛上，在哪边答都行。提问卡片也能直接按键：⌥⌘1~4 选第几项、⌥⌘↩ 提交（什么都没选时用第一项，和 Claude 自己的提问框一样）、⌥⌘− 跳过。
  - Claude Code：全部支持。「总是允许」用的是 Claude Code 自己给出的规则（比如本项目以后都允许 `npm test`）。它问你问题时也能直接在岛上点选项回答。
  - Codex：允许本次和拒绝（附话）。Codex 的钩子不支持「总是允许」。Plan 模式里它问你问题（request_user_input）时也能在岛上选、跳过；钩子只能把提问拦下，你的回答会写在拦下的理由里交给它。分不出 Codex 窗口里开着的是哪段对话，所以只看 Codex 在不在最前面。
  - Antigravity：允许本次、总是允许和拒绝（附话）。「总是允许」由 QuotaIsland 记住这类命令的开头（比如 `npm run`），带 `&&`、管道、重定向等符号的命令，以及强推、硬重置这类参数，都不会自动放行；记住的规则在 偏好设置 › AI 里能看到、一条条删掉。只有 Antigravity 按它自己的设置本来就要问你时（权限预设是「需要审核」或自动执行关闭）才拦，Turbo 等模式下不插手。它问你问题（ask_question）时也能在岛上选、跳过，回答同样写在拦下的理由里。看 Antigravity 窗口里开着的是不是这段对话（读它本机的调试端口），在首页或别的对话里也会弹。
  - Codex 和 Antigravity 的钩子会卡住它们自己的框：卡片弹到岛上以后，你又打开了那段对话，卡片就交回给它，在它自己的框里答。
- **鼠标停在岛的两头**会展开，列出全部会话和额度。窗口不挡点击。
- **桌面小组件**：「额度」「AI 状态」「Token 活动」（最近几周的 Token 热力图、用量统计和成本估算）。
- **偏好设置**：选显示哪几家、样式、尺寸、提示音、开机自启等。

## 两种样式

- **灵动岛**（屏幕顶部开孔较小的机型自动选它）：黑色胶囊和系统灵动岛一样高、比它宽，系统灵动岛正好嵌在中间。左边是吉祥物，右边是用时。
- **刘海**：贴着屏幕顶边，从刘海往两边长出「耳朵」。

## 和系统灵动岛共处

系统自己的实时活动（播放音乐、视频时的「播放中」等）画在任何窗口都盖不住的叠加层上，所以：

- 默认 QuotaIsland 优先：岛出来时请系统把它的实时活动先藏起来（相当于替你点它右键菜单里的「隐藏实时活动」）。
- 在岛上用触控板或滚轮**划一下**，切成系统优先：QuotaIsland 让到系统胶囊左边，并把藏起来的系统活动放回来。再划一下切回来。
- 任务都结束、岛收起后，会自动把藏起来的系统活动放回来。
- 需要在「系统设置 › 隐私与安全性 › 辅助功能」里给 QuotaIsland 打开权限。它只操作系统实时活动自己的那个菜单，不碰别的菜单。
- 看每次藏、放回的记录：`/usr/bin/log stream --predicate 'subsystem == "IslandPals"'`

## 吉祥物动画

| 时机 | 动画 |
|---|---|
| 开始一轮对话 | 从开孔里滑出来 |
| 还没调工具 | 想事情，头上冒点点 |
| 执行命令 | 敲小电脑 |
| 读文件、读网页 | 看书 |
| 改文件 | 拿铅笔写字 |
| 搜索 | 各找各的：螃蟹翻石头，机器人扫描，星星打着光四处照 |
| 浏览器、电脑操作 | 在小窗口里点鼠标 |
| 计划、待办 | 在清单上打勾 |
| 子代理 | 冒出两只迷你分身 |
| 一段时间没新事件 | 待机、散步、玩耍 |
| 完成 | 展开、跳起来、撒彩纸，显示标题和用时 |
| 等你批准 / 提问 | 着急地跳，旁边一个红色「!」，一直停到你处理 |
| 出错 | 头上转晕星 |
| 压缩上下文 | 被压扁又弹回来 |
| git push / commit | 发射小火箭 / 金币 |
| 额度偏低 / 快用完 / 刚重置 | 冒汗 / 打呼 / 冒星星 |

三只吉祥物各有自己的庆祝、等候和轻点动作。螃蟹出岛后会抛石子，机器人会玩磁盘，四角星会绕着光点转圈。打开「偏好设置 → 交互 → 出岛与鼠标互动」，可以分别设置回岛后隔多久再次出发（1–120 分钟）、每次停留多久（5–300 秒）；两项都可选「自动」。

「用量」页根据各个额度窗口最近两小时的变化估算能否撑到重置。至少需要三次不同分钟的读数，且覆盖半小时。「偏好设置 → AI → 最近会话事件」可以查看任务开始、完成、最后一次信号和提醒结果。

## 安装

菜单栏显示正在运行的版本和构建号。点「检查更新」可以查看 GitHub 正式发布的新版，读取发行说明并安装支持验证的更新包。

需要 macOS 14 以上和 Xcode 命令行工具（Swift 6）。

```bash
scripts/build.sh --install                     # 编译、装到 /Applications/IslandPals.app 并打开
scripts/build.sh --dmg                         # 另外生成 DMG 安装镜像
```

### ChatGPT 连接器授权提醒

在「偏好设置 → AI → ChatGPT 应用授权」查看识别状态。开启后，QuotaIsland 借助 macOS 辅助功能读取 ChatGPT 窗口中的授权标题和允许、拒绝按钮。遇到 GitHub 等连接器请求时，岛会显示连接器名以及客户端提供的工具名。点击卡片可回到 ChatGPT 作出选择。授权卡消失后，岛会收起提醒。若设置页提示需要权限，请在「系统设置 → 隐私与安全性 → 辅助功能」中启用 QuotaIsland。

### 接入各家 AI

App 要靠钩子（hooks）知道各家 agent 在做什么、什么时候等你批准。最简单的办法是在 App 里点：**偏好设置 › AI › 接入**，每家一行，显示接入了没有，点「接入」或右上角「一键接入全部」就行。

- 只在各家配置文件里加 QuotaIsland 自己那一组，不动别人的钩子；每次改之前都在同目录留一份 `.bak-islandpals-时间` 备份。配置文件不是有效 JSON 时一个字都不改。
- App 要先拖进「应用程序」文件夹再接入。直接从 DMG 里打开时不让接入，免得钩子指向一个过会儿就不存在的位置。
- App 挪了位置（钩子指向的旧程序已经不在了），而条目还是 App 当初写的样子时，启动时会自动改成指向新位置。别的情况，比如你删过或改过其中几条、新版本改了钩子的写法、或者还有条目指向一份还在的 App，启动时都不动，设置页显示「需要更新」，点「更新」才改。你没接入的不会被自动接入。
- Codex Work Mode 在本机执行时，部分版本只在桌面日志里留下回合事件。接入 Codex 后，QuotaIsland 也会用这些事件显示进行中的会话。连续追问会结合同一次启动的辅助进程回执和主进程的结束通知，按会话配对。桌面日志格式变化、纯云端会话或缺少本机事件时可能无法显示。
- **Codex 接入或更新后都要重新信任一次**：命令行里输入 `/hooks`，桌面版在 设置 › Hooks。Codex 按钩子的内容和位置记信任，一改就得重新信任，不信任的话 Codex 不会调用这些钩子。断开 QuotaIsland 时，要是排在它后面的别家钩子因此挪了位置，那几条也得重新信任一次，App 会提示。

从源码装的也可以用脚本，效果一样：

```bash
/usr/bin/python3 -I scripts/install_hooks.py              # 装 Claude Code 和 Antigravity 的钩子
/usr/bin/python3 -I scripts/install_hooks.py --codex      # 另外装 Codex（要在 Codex 里信任一次）
/usr/bin/python3 -I scripts/install_hooks.py --status     # 看装了没有
/usr/bin/python3 -I scripts/install_hooks.py --uninstall  # 卸掉全部钩子
/Applications/IslandPals.app/Contents/MacOS/islandpals-hook demo all   # 演示整套动画
```

## 额度从哪来

不用装别的工具，各家的额度都直接从它们自己的官方客户端拿。App 会联网，但只做下面这几件事；不注册账号，自己不续期也不改任何登录（Claude 的登录过期时请官方 `claude` 命令行自己续，见下），不往外发对话内容：

- **Claude**：读 Claude Code 自己存在钥匙串里的登录（「Claude Code-credentials」，用系统自带的 `/usr/bin/security` 只读，和 Claude Code 存它时用的是同一个命令，所以不会弹授权框）。钥匙串锁着时那一轮不读；万一读的时候弹了框、被拒绝或取消，App 就不再读（重启也不读），直到你手动点「刷新额度」。只取其中的访问令牌，大约每 2 分钟带着它向 `https://api.anthropic.com/api/oauth/usage` 问一次用量（只发到这个地址，不跟随跳转）。令牌只在内存里用，不写日志、不存盘、不发去别处；令牌大约 8 小时过期：只用桌面版 Claude 时，命令行那份登录没人续，所以令牌过期（或你点「刷新额度」时它已过期）时，App 会跑一次 `claude -p /cost`。这是 Claude Code 的本地命令，不调模型、不花额度；Claude Code 启动时会用它自己的 refresh token 把登录续好、写回钥匙串，App 再读一次就能接着问。App 自己不碰 refresh token。这次运行关掉钩子、不存对话、不连 MCP 服务器、不自动更新，万一 `/cost` 被当成提问发给了模型，就停用这一步。续不上（比如要重新登录）时隔 10 分钟起每次翻倍再试，最长 6 小时，手动刷新马上再试。思路和 [CodexBar](https://github.com/steipete/CodexBar) 一样：让 claude 自己续，不替它轮换登录。Claude Code 刚问过（`~/.claude.json` 里它自己的用量缓存够新）就不重复问；被限流或出错时隔 10 分钟以上再试，登录被拒（401/403）或服务器出错（5xx）连着发生时间隔每次翻倍，最长 6 小时，成功一次或手动刷新就恢复。
- **Codex**：读 Codex 自己的对话记录 `~/.codex/sessions/**/rollout-*.jsonl`（只看最近改过的几个文件的末尾），里面每轮对话都记着当时的额度。Codex 闲着、记录里的主额度（5 小时 / 每周）旧了的时候，大约每 5 分钟起一次 Codex 自带的 `codex app-server`，问一次额度就关掉；登录由 Codex 自己处理，App 不读也不发 `~/.codex/auth.json`。Codex 没登录或用的是 API key 时问不到额度，间隔每次翻倍，最长 6 小时。用 npm 装的 `codex` 要 node，App 会在 codex 所在的文件夹和 Homebrew 的文件夹里找。
- **Antigravity**：自己跑 `agy usage`（由 agy 去联网），大约 5 分钟一次。
- **[cross-ai](https://github.com/wucurtis91-del/cross-ai)（可选）**：装了的话也读它在后台整理好的 `~/AI-Shared/quota/{claude,codex,agy}.json`，Antigravity 就交给它去跑。
- 同一个窗口有好几个来源时，用测得最新的那条。
- **Token 统计**：读 `~/.claude/projects`、`~/.codex/sessions`、`~/.gemini/antigravity` 下的对话记录，在本机计算，不联网。
- 跳转会话时会连本机 `127.0.0.1` 上的调试端口。

不想让 App 自己去问 Claude 或 Codex，可以关掉（关掉后 Claude 只看 `~/.claude.json` 的缓存，Codex 只看对话记录）：

```sh
defaults write com.keao.islandpals monitor.claudeLive -bool false
defaults write com.keao.islandpals monitor.codexAppServer -bool false
```

## 结构

- `Sources/PalsCore`：钩子、App 和小组件共用的私有通道与快照格式。事件走 `~/Library/Application Support/IslandPals/events.sock`，权限 0600，带 token，服务端还会核对连过来的进程是不是同一个用户。
- `Sources/islandpals-hook`：钩子小工具。读那家钩子的 JSON，只摘会话号、工具名、提示词开头几个字这类小字段发给 App，然后马上退出，任何情况下都是 0 退出。要你批准时，它还会把要批准的命令、改动内容带给 App，好在卡片上给你看，然后等你在岛上点完再把结果交回给那家 AI。这些内容只走上面那条本机私有通道，不写进任何文件。
- `Sources/IslandPals/Island`：窗口、屏幕几何、灵动岛 / 刘海形状、展开，以及和系统灵动岛的共处。
- `Sources/IslandPals/Stage`、`Mascot`、`Design`：吉祥物的舞台、动作播放和界面样式。动作数据在 `Resources/Mascots/*.json`。
- `Sources/IslandPals/Sessions`：会话状态。
- `Sources/IslandPals/Bridge`：事件服务端、会话跳转、Claude 桌面版会话文件监视（只读）。
- `Sources/IslandPals/Monitor`：额度读取、合并和吉祥物心情。
- `Sources/IslandPals/App`：菜单栏、偏好设置、Token 统计、小组件快照。
- `Sources/IslandPalsWidget`：桌面小组件。
- `Tools/monitor-check`、`Tools/mascot-check`：检查脚本（`sh Tools/monitor-check/run.sh`，最后一行 `ALL PASS`）。

## 说明

个人项目，和 Anthropic、OpenAI、Google 没有关系。Claude、Claude Code、Codex、Antigravity、Gemini 是各自公司的商标。

[MIT License](LICENSE)

离线时，小组件保留全彩模式下的原色和正常亮度，用睡姿和时间提示表示离线。仅打开第二份应用不会改变主实例的在线状态。

### Work Mode 并行子任务

任务卡上的子任务按钮可查看各个助手的状态。本机 Codex 按线程关系和子会话的开始、结束记录识别助手。云端 Work Mode 只把部分运行事件同步到 Mac。父任务在创建、完成、失败或停止助手后，可以用仓库里的脚本上报一份完整快照；脚本从父会话环境读取 `CODEX_THREAD_ID`。安装版的脚本位于 `/Applications/IslandPals.app/Contents/Resources/report_work_children.py`。仓库中可这样运行：

```sh
python3 scripts/report_work_children.py --run 20261211060000 --revision 1 --child animation=running --child tests=running
python3 scripts/report_work_children.py --run 20261211060000 --revision 2 --child animation=done --child tests=running
python3 scripts/report_work_children.py --run 20261211060000 --revision 3 --end
```

`--run` 是每轮递增的编号，`--revision` 每次递增。状态支持 `running`、`done`、`failed`、`stopped`、`unknown`。只写简短的任务名称。快照保存在当前 macOS 用户专用的临时目录，15 分钟未更新即失效。长任务可在确认状态后发送新快照。未收到可核对的父会话路由时，岛上单独列出这个上报组。
