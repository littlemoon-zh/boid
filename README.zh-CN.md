# boid

[English](README.md) | **简体中文**

一个原生 macOS 工作台。可以直接与 Claude Code、Codex 或 Antigravity 对话，也可以让 Bot 协调多个会话。每个 Agent 继续使用自己的 CLI 和登录账号。

**下载**：[最新版本](https://github.com/littlemoon-zh/boid/releases/latest)（下载 `boid-<版本>.dmg`）。手动发版后，已安装的 App 通过 Sparkle 自动更新。第一次打开时 macOS 会因为没有公证而拦截，去「系统设置 → 隐私与安全性」点「仍要打开」即可（只需一次）。

## 使用方式

- 按 ⌘N 直接进入新会话。从“全部会话”开始时默认不关联项目。首次发送前可以在输入框下方选择项目，也可以按 ⌘O 添加项目。输入框旁可以切换 Agent、模型、推理强度和权限。未发送的文字在退出前保留在侧栏。首次发送才启动 CLI，并按需创建独立工作树。
- 在 Session 或 Bot 里输入 **/** 或按 **⌘/** 打开命令列表。用 ↑ ↓ 选择，点击或按 Tab 补全命令后可加参数。完整命令按回车执行，部分匹配按回车补全，Esc 关闭。运行中按回车可将命令排队，Steer 用于普通消息。
- Claude Code 和 Antigravity 提供各自的命令列表。Codex 会读取当前目录和账号已启用的 Skill，另支持 **/compact**、**/review**（审查未提交的改动或按指定要求审查）和 **/plan 任务**（仅本轮规划）。与内置命令重名的 Codex Skill 可用 **/skill:review** 等名称调用。安装新 Skill 后可以点刷新。聊天不支持的命令会保留在草稿里，部分交互命令需要使用终端。
- 在 Session 输入 **/boid:** 筛选本地操作，例如 **/boid:model**、**/boid:effort**、**/boid:permissions**、**/boid:cost**。没有原生同名命令时，也可以用简写。在 Claude Code 中，**/boid:manual** 退出规划并保留手动授权，**/boid:plan** 切换规划模式，**/boid:edit** 允许自动编辑文件。从下一条消息起生效。
- 需要原生命令菜单或交互授权时，点「终端」（⇧⌘T）。从当前文件夹的新会话进入终端时，草稿会留在聊天里。已有的 Claude Code 和 Codex 会话在同一目录打开对话副本，终端消息留在副本中，文件改动共享。Antigravity 继续原会话，退出终端后可在聊天里继续发送。
- 点侧栏里的 Bot 继续主对话。点右上角的**任务线程**（⌥⌘B）可查看它分派的工作，也可以直接点回复里的任务卡。点顶部的 Bot 名称或按 ⌘[ 返回主对话。“全部会话”和项目列表里仍可找到这些任务。
- 回复支持 Markdown 排版。点击本地 Markdown 报告链接可直接预览，其他本地文件会在访达中显示。右键点回复可复制 Markdown 原文。
- 研究、写作等任务可以直接交给 Bot。无需绑定项目，每个独立会话都有单独的工作目录，并使用全局记忆。需要使用项目文件时，再授权对应项目。Bot 会在自己的目录里使用 CLI 的完全权限，项目分配只限制它通过 boidctl 分派任务的范围。请只使用可信项目和指令。
- 点击“交接”可把原始请求和最近的回复摘要带到同目录的新会话，默认只读，发送前可编辑。点击“+/−”查看当前目录的未提交改动。
- 按 ⇧⌘M 打开**全局记忆**。左侧可切换项目和 Bot，右键点击项目也可直接打开**项目记忆**。点击底部的路径可复制它或在访达中打开。

- 输入框上方显示会话累计 token 数和 API 等价费用。点击金额可切换到上一轮，查看普通输入、缓存读写和输出明细。优先使用 CLI 返回的费用，其余按内置单价估算。Codex 会读取对应会话的本地用量记录，逐次计算。≈ 表示明细不全，— 表示无法计算完整价格。订阅扣费以服务商账单为准。底栏显示当前会话或下一次新会话所用账号的剩余额度，点击可看重置时间和模型组明细。演示版使用示例数据。

### 后台运行、账号与交接

- 打开 Boid 时，系统按需启动当前用户的后台服务 `boidd`。退出或更新 App 后，聊天会话、队列和 Bot 继续工作。重新打开会接回原来的进程和对话。任务结束后再切换新版服务。没有客户端和任务时，服务约两分钟后退出。用 `boidctl runtime status` 查看状态，用 `boidctl queue <id> "消息"`、`steer <id> "消息"`、`stop <id>` 或 `resume-queue <id>` 控制会话。
- 想停止任务请先点停止。交互终端仍跟随窗口。注销 macOS、重启或后台服务崩溃可能中断任务。此时请检查文件和暂停的会话队列，再决定是否继续。Bot 在内存中等待投递的消息可能丢失。
- 在设置中添加已登录的 Claude Code 或 Codex 配置目录。新会话优先使用空闲的可用账号，已有会话保留原账号。自动接力默认关闭，启用后只有首次请求因额度被拒、且尚未执行工作时才会尝试另一个账号一次。仅在账号间允许共享任务内容时开启。Antigravity 使用当前 CLI 登录。
- 交接时可以选择复核或继续，选择接手的 Agent，编辑或移除摘录后发送。新会话共用原目录，默认只读。请自行检查隐私信息，避免多个 Agent 同时修改相同的文件。

每个数据目录的 `daemon-host.noindex` 存放配套的后台服务和命令行工具。临时系统任务只在当前登录期间有效。打包时可通过 `BOID_SIGN_IDENTITY` 指定 Developer ID。临时签名版升级后可能需要重新授权 macOS 权限。Sparkle 单独验证更新包的签名。

### 项目默认设置

在项目会话中，你可以让 Agent 查看设置、按要求修改，再读回确认。例如，让今后的新会话使用 Claude Code、Opus 和高思考强度，Agent 可以运行以下命令。

```sh
"$BOIDCTL" project config
"$BOIDCTL" project set --agent claude --model opus --effort high
"$BOIDCTL" project config
```

Bot 需要用 `--project <名称、ID 或路径>` 指定已分配的项目。普通会话只能操作自己的项目。只读会话无法使用 `project set`。这些限制适用于命令，文件访问权限由 CLI 和操作系统控制。

项目设置界面和命令共用 `~/.boid/projects/<项目 ID>/defaults.json`，Boid Local 使用 `~/.boid/local/projects/`。也可以直接编辑文件，例如 `{"agent":"claude","model":"opus","effort":"high"}`。只有 `agent` 必填。文件不能修改权限或 Bot 的项目授权。没有此文件或格式无效时，Boid 读取项目最初的默认值。

界面会在几秒内刷新。改动对新建会话生效，已有草稿和正在运行的会话保留原选择。用 `--model default --effort default` 取消指定。没有指定模型时，输入框会优先沿用上次使用该 Agent 时的模型和思考强度。

### 共享记忆

Boid 告诉 Agent 哪些目录可用、谁会读到。Agent 用各自的文件工具决定何时读取、保留或整理哪些内容。Boid 不预先注入记忆正文，也不要求统一的文件名、索引或格式。设计参考了 [Anthropic 关于记忆文件夹的案例](https://claude.com/resources/articles/harnessing-claudes-intelligence)。

正式版使用 `~/.boid/memory/`，Boid Local 使用 `~/.boid/local/memory/`。

- `global/` 供所有会话和 Bot 共享。
- `projects/<项目 ID>/` 供项目及其工作树中的会话共享。
- `bots/<Bot ID>/` 留给 Bot 自己。它分派的会话只获得普通会话对应的目录。

编辑模式会把适用的记忆目录加入 CLI 工作范围。只读模式不会为记忆增加可写目录。具体的文件访问、规则加载和授权仍由 CLI 控制。Boid 不改动各 CLI 的私有记忆。Agent 读到的信息可能会发送给模型服务商，请勿保存密钥。

## 结构

```
Package.swift
Sources/
  BoidCore/            纯 Swift，macOS 和 Linux 都能编译和测试
    Storage/           SQLite 封装（无第三方依赖）、表结构迁移、BoidStore（actor）
    Model/             Goal / Session / Account / MailMessage、会话状态机、看板排序
    Agents/            统一事件 AgentEvent；Claude Code / Codex / Antigravity 三个适配器和流解析器
    Runtime/           ProcessRunner（起进程、逐行解析）、SessionManager（开会话、续接、停止）、
                       Instructions（写 CLAUDE.md / AGENTS.md / GEMINI.md）、BoidPaths
  CSQLite/             Linux 上链接系统 libsqlite3 用
  boidctl/             命令行工具，不开 App 也能开会话、看看板
Tests/BoidCoreTests/   单元测试 + 三家 CLI 的录制事件样本（Fixtures/）
App/                   macOS App（单独的 package，依赖上层的 BoidCore 和 Sparkle）
  Sources/BoidApp/     SwiftUI 界面、Sparkle 自动更新、设置
  Resources/*.lproj/   界面翻译（英文为基准，另有简体中文）
  Info.plist           打包时用的模板（版本号、更新源、更新签名公钥）
scripts/
  package-app.sh       打包 boid.app（universal）、.dmg、.zip
  sparkle-sign.swift   用 EdDSA 私钥给更新包签名
  make-appcast.sh      生成 Sparkle 的 appcast.xml
```

## 在 Mac 上跑

构建 App 需要 Swift 6.2 或更高版本（Xcode 26+），运行需要 macOS 14+。核心包支持 Swift 6.0。

```sh
swift test                      # 跑测试
(cd App && swift run BoidApp)   # 不打包直接跑 App（这种方式不启用自动更新）
scripts/package-app.sh 0.0.1 1  # 打包到 dist/
swift run boidctl run claude "看看这个目录里有什么" --cwd ~/some/project
swift run boidctl board         # 命令行看看板
swift run boidctl parse codex recorded.jsonl   # 用录下来的事件流检查解析器
```

首次启动时，Boid 会复制旧目录里的记忆，保留原件和新目录里的同名文件。演示版及自定义 `BOID_HOME` 的环境仍使用各自独立的 `memory/` 子目录。

运行数据放在 `~/Library/Application Support/boid/`（可用 `BOID_HOME` 改）。`boid.sqlite` 是运行时状态，`runs/<会话id>/` 是没指定目录时会话的工作目录。

## 三家 CLI 的调用方式

| Agent | 命令 | 续接 | 账号隔离 |
| --- | --- | --- | --- |
| Claude Code | `claude --input-format stream-json --output-format stream-json --verbose --replay-user-messages` | `--resume <session_id>` | `CLAUDE_CONFIG_DIR` |
| Codex | `codex app-server --listen stdio://` | `thread/resume` → `turn/start` | `CODEX_HOME` |
| Antigravity | `agy acp` | `session/resume` or `session/load` → `session/prompt` | CLI 当前登录账号 |

对话通过各 CLI 的标准输入和输出双向通信。用户消息通过 JSON 发送，记忆目录说明单独传递。收到一轮结束事件后，Boid 最多保留 6 个空闲连接，每个保留 2 分钟。断开或更改配置后，用原会话 ID 恢复。发送途中断线会标记出错，不自动重发。

会话和 Bot 工作时，点「排队」可在本轮结束后发送，点「立即补充」可向当前任务追加指令。两个按钮都显示快捷键，默认回车排队、⌘回车立即补充。可以在「设置 → 智能体运行时按回车」中交换两者。对话记录会标注发送方式，不影响消息正文。当前工具可能先执行完。停止或出错后，会话里尚未发送的消息会暂停，可以继续或移除。交互审批和完整 CLI 菜单可在终端使用。

`BOID_LIVE_DAEMON_TESTS=1 swift test --filter RuntimeServiceTests` 使用本机账号，验证重连、运行中补充指令、消息排队和 Claude 向 Codex 的交接，会消耗额度。

`BOID_LIVE_TESTS=1 swift test --filter NativeLiveTests` 会使用本机三个 CLI 的账号，各发三轮消息并测试重连，会消耗额度。常规测试使用模拟 Agent。

## 在 Mac 上发布

推送代码不会触发构建或发版。Mac 需要安装 Xcode、Swift 和 GitHub CLI，并使用仓库所有者的账号登录。选一个大于当前发布序号的整数 N，新版本号为 `0.1.N`。

1. 在干净的工作区运行 `scripts/release-local.sh prepare N`，本地测试核心和 App、打包通用 ZIP 和 DMG，再用隔离的模拟智能体验证 App。在安装了 Rosetta 的 Apple Silicon 上也会测试 Intel 版本。产物位于 `dist/release-0.1.N`。
2. 把测过的提交推送到 `main`，运行 `scripts/release-local.sh publish N /path/to/notes.md`，上传草稿。只有这一步手动调用 GitHub 的 `sign-update.yml`，校验 ZIP 摘要并用现有的 `SPARKLE_ED_PRIVATE_KEY` 签名。私钥保留在 GitHub。
3. 本机用 `App/Info.plist` 的公钥验签，生成 `appcast.xml`，核对上传文件后发布。签名失败时保留草稿，可用相同的提交和产物重试发布。

默认构建使用 ad hoc 代码签名，没有 Apple 公证。

## 界面语言

App 默认跟随系统语言（英文或简体中文），也可以在「设置 → 通用 → 语言」里手动切换，重启后生效。翻译在 `App/Resources/<语言>.lproj/Localizable.strings`，键就是英文原文；加一种语言只需新建一个 `.lproj` 并在 `App/Info.plist` 的 `CFBundleLocalizations` 里加上它。
