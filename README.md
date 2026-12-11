# boid

一个本地 macOS App：你只跟一个 Bot 说话，由它替你开、管、收 Claude Code / Codex / Antigravity 的 agent 会话。设计文档见项目里的《个人多智能体协作框架设计提案》。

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
  BoidApp/             SwiftUI 外壳（只在 macOS 上编译）
Tests/BoidCoreTests/   单元测试 + 三家 CLI 的录制事件样本（Fixtures/）
```

## 在 Mac 上跑

需要 Xcode 16 或更新（Swift 6），macOS 14+。

```sh
swift test                      # 跑测试
swift run BoidApp               # 打开 App（两栏：左边开会话，右边按目标分组的看板）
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

## CI

`.github/workflows/ci.yml` 在 Linux（只跑 BoidCore 和 boidctl）和 macOS（全部，包括 SwiftUI App）上编译和测试。编译错误会以 annotation 的形式挂在 check 上。
