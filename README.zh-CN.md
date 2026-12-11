# boid

[English](README.md) | **简体中文**

一个本地 macOS App：你只跟一个 Bot 说话，由它替你开、管、收 Claude Code / Codex / Antigravity 的 agent 会话。

**下载**：[最新版本](https://github.com/littlemoon-zh/boid/releases/latest)（下载 `boid-<版本>.dmg`）。每次合并到 main 都会自动发一个新版本，装好之后 App 会通过 Sparkle 自动更新。第一次打开时 macOS 会因为没有公证而拦截，去「系统设置 → 隐私与安全性」点「仍要打开」即可（只需一次）。

当前进度：**M0 骨架 + M1 核心**（三家适配器、会话管理、看板数据）。Bot（M2）、记忆（M3）、账号池自动换号（M4）还没做。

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

需要 Xcode 16 或更新（Swift 6），macOS 14+。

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

- 改动上线的流程：测试通过 → 发布这个 PR 的**测试版** → 你试用 → 合并 → 正式发布。
- `ci.yml`：每次推送在 Linux（BoidCore、boidctl）和 macOS（核心 + 打包 App）上编译和测试，包括用 `fakeagent`（冒充 claude / codex / agy）跑的端到端测试，以及用演示模式（`boid --demo`）启动打包好的 App 的冒烟测试。编译错误以 annotation 形式挂在 check 上。
- 测试版：每个 PR 会发一个预发布版本 `pr-<编号>`，附 `boid-Beta.dmg`（链接 `releases/download/pr-<编号>/boid-Beta.dmg`，永远是这个 PR 最新的构建）。**boid Beta** 和正式版并排安装，用自己的数据目录（`~/Library/Application Support/boid-beta`），不自动更新。PR 合并或关闭后预发布会被删掉（`beta-cleanup.yml`）。
- `release.yml`：每次合并到 main，先跑测试和演示冒烟测试，再发布 `v0.1.<序号>` 到 GitHub Releases，附 `.dmg`、`.zip` 和 `appcast.xml`，并检查线上 appcast 已列出新版本。
- 自动更新签名：更新包用 EdDSA 私钥签名，私钥放在仓库 Actions secret `SPARKLE_ED_PRIVATE_KEY`，公钥写在 `App/Info.plist`。没有这个 secret 时发布会失败。
- App 只做了 ad-hoc 签名，没有 Apple 公证。

## 界面语言

App 默认跟随系统语言（英文或简体中文），也可以在「设置 → 通用 → 语言」里手动切换，重启后生效。翻译在 `App/Resources/<语言>.lproj/Localizable.strings`，键就是英文原文；加一种语言只需新建一个 `.lproj` 并在 `App/Info.plist` 的 `CFBundleLocalizations` 里加上它。
