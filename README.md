# QuotaIsland（额度岛）

在 Mac 屏幕顶部的灵动岛 / 刘海上监视 AI 额度用量的 macOS 软件。支持 Claude Code、Codex 和 Antigravity：剩余额度和重置倒计时就挂在屏幕顶部，有 agent 在跑时，每家一只像素吉祥物出来按它正在做的事演动画。

A macOS app that shows your Claude Code, Codex and Antigravity quota on the Dynamic Island / notch, with a pixel mascot per agent that acts out what the agent is doing.

> 工程里的目标名、安装路径和 bundle id 仍是 `IslandPals`（`/Applications/IslandPals.app`、`com.keao.islandpals`），只有用户看到的名字是 QuotaIsland。

## 功能

- **额度**：每家的 5 小时 / 每周等官方窗口剩多少、什么时候重置；额度偏低、快用完、刚重置时吉祥物的心情会变。
- **会话**：同时在跑几个会话就排几只吉祥物；显示用时，需要你批准、出错、完成时展开提醒，点一下跳回对应的会话。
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
| 搜索 | 拿放大镜找 |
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

## 安装

需要 macOS 14 以上和 Xcode 命令行工具（Swift 6）。

```bash
scripts/build.sh --install                     # 编译、装到 /Applications/IslandPals.app 并打开
scripts/build.sh --dmg                         # 另外生成 DMG 安装镜像
```

钩子（让 App 知道各家 agent 在做什么）：

```bash
/usr/bin/python3 -I scripts/install_hooks.py              # 装 Claude Code 和 Antigravity 的钩子
/usr/bin/python3 -I scripts/install_hooks.py --codex      # 另外装 Codex（要在 Codex 里信任一次）
/usr/bin/python3 -I scripts/install_hooks.py --status     # 看装了没有
/usr/bin/python3 -I scripts/install_hooks.py --uninstall  # 卸掉全部钩子
/Applications/IslandPals.app/Contents/MacOS/islandpals-hook demo all   # 演示整套动画
```

钩子脚本只在各家配置里加自己那一组，不动别人的；每次改之前都在同目录留一份 `.bak-islandpals-时间` 备份。

## 额度从哪来

App 自己不联网，也不需要任何账号令牌，只读本机文件（跳转会话时会连本机 `127.0.0.1` 上的调试端口）：

- **Claude**：`~/.claude.json` 里 Claude Code 自己缓存的用量（Claude Code 查过一次用量时才会更新）。
- **三家都可以来自 [cross-ai](https://github.com/wucurtis91-del/cross-ai)**：装了的话，读它在后台整理好的 `~/AI-Shared/quota/{claude,codex,agy}.json`。Codex 的额度目前只走这条路。
- **Antigravity**：cross-ai 很久没更新时，自己跑一次 `agy usage`（这一步由 agy 去联网）。
- **Token 统计**：读 `~/.claude/projects`、`~/.codex/sessions`、`~/.gemini/antigravity` 下的对话记录，在本机计算。

## 结构

- `Sources/PalsCore`：钩子、App 和小组件共用的私有通道与快照格式。事件走 `~/Library/Application Support/IslandPals/events.sock`，权限 0600，带 token，服务端还会核对连过来的进程是不是同一个用户。
- `Sources/islandpals-hook`：钩子小工具。读那家钩子的 JSON，只摘会话号、工具名、提示词开头几个字这类小字段发给 App，然后马上退出，任何情况下都是 0 退出。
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
