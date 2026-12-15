# boid

[English](README.md) | **简体中文**

一个原生 macOS 工作台。可以直接与 Claude Code、Codex 或 Antigravity 对话，也可以让 Bot 协调多个会话。每个 Agent 继续使用自己的 CLI 和登录账号。

**下载**：[最新版本](https://github.com/littlemoon-zh/boid/releases/latest)（下载 `boid-<版本>.dmg`）。每次合并到 main 都会自动发一个新版本，装好之后 App 会通过 Sparkle 自动更新。第一次打开时 macOS 会因为没有公证而拦截，去「系统设置 → 隐私与安全性」点「仍要打开」即可（只需一次）。

## 使用方式

- 按 ⌘O 添加项目，按 ⌘N 直接进入新会话。输入框旁可以切换 Agent、模型、推理强度和权限。未发送的文字在退出前保留在侧栏。首次发送才启动 CLI，并按需创建独立工作树。
- 输入 / 或按 ⌘/ 打开命令列表，↑ ↓ 选择，回车确认，Esc 收起。**/permissions**、**/model**、**/effort** 和 **/cost** 在本地执行，不发送消息。选中 Claude Code 提供的命令后，可以补充参数再发送。发送原生命令时会跳过记忆前缀，确保命令以 / 开头。
- 在 Claude Code 会话中点「计划模式 → 手动授权」或输入 **/manual** 可退出规划，保留手动授权。**/plan** 切换计划模式，**/edit** 允许自动编辑文件。更改从当前会话的下一条消息生效。聊天中可能跳过需要交互确认的操作。
- 需要原生命令菜单或交互授权时，点「终端」（⇧⌘T）。从当前文件夹的新会话进入终端时，草稿会留在聊天里。已有的 Claude Code 和 Codex 会话在同一目录打开对话副本，终端消息留在副本中，文件改动共享。Antigravity 继续原会话，退出终端后可在聊天里继续发送。
- 默认会话独立运行。可以指定向哪个 Bot 汇报，或直接请 Bot 分派任务。Bot 会在自己的目录里使用 CLI 的完全权限，项目分配只限制它通过 boidctl 分派任务的范围。请只使用可信项目和指令。
- 点击“交接”可把原始请求和最近的回复摘要带到同目录的新会话，默认只读，发送前可编辑。点击“+/−”查看当前目录的未提交改动。
- 按 ⇧⌘M 管理全局、项目和 Bot 的记忆。右键点击回复可以保存到记忆。记忆保存在本地，调用时会作为上下文发送给选定的服务，请勿保存密钥。
- 输入框上方显示会话累计 token 数和 API 等价费用。点击金额可切换到上一轮，查看普通输入、缓存读写和输出明细。优先使用 CLI 返回的费用，其余按内置单价估算。Codex 会读取对应会话的本地用量记录，逐次计算。≈ 表示明细不全，— 表示无法计算完整价格。订阅扣费以服务商账单为准。底栏显示各 CLI 当前登录账号的剩余额度，点击可看重置时间和模型组明细。演示版使用示例数据。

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

数据放在 `~/Library/Application Support/boid/`（可用 `BOID_HOME` 改）：`boid.sqlite` 是运行时状态，`runs/<会话id>/` 是没指定目录时会话的工作目录。

## 三家 CLI 的调用方式

| Agent | 命令 | 续接 | 账号隔离 |
| --- | --- | --- | --- |
| Claude Code | `claude -p <任务> --output-format stream-json --verbose` | `--resume <session_id>` | `CLAUDE_CONFIG_DIR` |
| Codex | `codex exec --json --skip-git-repo-check --sandbox workspace-write <任务>` | `codex exec --json … resume <thread_id> <任务>` | `CODEX_HOME` |
| Antigravity | `agy --output-format stream-json -p <任务>` | `--conversation <id>` | 待实测（可选：按账号换 HOME） |

所有 CLI 的 stdin 都接 `/dev/null`（`agy -p` 在非终端下不关 stdin 可能卡住）。插话 = 用同一个 session id 续接一次新的运行。

## CI 和发布

- `ci.yml`：每次推送在 Linux（BoidCore、boidctl）和 macOS（核心 + 打包 App）上编译和测试，编译错误以 annotation 形式挂在 check 上。
- `release.yml`：每次合并到 main，打包并发布 `v0.1.<序号>` 到 GitHub Releases，附 `.dmg`、`.zip` 和 `appcast.xml`。
- 自动更新签名：更新包用 EdDSA 私钥签名，私钥放在仓库 Actions secret `SPARKLE_ED_PRIVATE_KEY`，公钥写在 `App/Info.plist`。没有这个 secret 时仍会发布 dmg，只是不生成 appcast。
- App 只做了 ad-hoc 签名，没有 Apple 公证。

## 界面语言

App 默认跟随系统语言（英文或简体中文），也可以在「设置 → 通用 → 语言」里手动切换，重启后生效。翻译在 `App/Resources/<语言>.lproj/Localizable.strings`，键就是英文原文；加一种语言只需新建一个 `.lproj` 并在 `App/Info.plist` 的 `CFBundleLocalizations` 里加上它。
