# boid

**English** | [简体中文](README.zh-CN.md)

A native macOS workspace for Claude Code, Codex and Antigravity. Run sessions directly or delegate work to a bot. Each agent uses its own installed CLI and login.

**Download:** [latest release](https://github.com/littlemoon-zh/boid/releases/latest) (get `boid-<version>.dmg`). Every merge to `main` ships a new version, and the installed app updates itself through Sparkle. boid is not notarized by Apple, so the first launch is blocked once: open **System Settings → Privacy & Security** and click **Open Anyway**.

## Working in boid

- Add a project with ⌘O. Press ⌘N or ⇧⌘N to open a blank session. Type immediately or change the agent, model, reasoning effort and permissions inline. Unsent drafts with text stay in the sidebar until you quit. Only the first send starts the CLI and creates a worktree if selected. Leave **Report To** at **Nobody** for an independent conversation. Use separate Git worktrees for parallel edits.
- Type / or press ⌘/ to browse commands. Use ↑ and ↓ to navigate, Return to select and Esc to dismiss. Local controls such as **/permissions**, **/model**, **/effort** and **/cost** do not send a prompt. Claude Code also offers commands from the installed CLI. Selecting one fills the composer so you can add arguments before sending. Boid omits the memory prefix on native commands to keep the slash first.
- In a Claude Code session, click **Plan Mode → Manual** or type **/manual** to leave planning without automatically approving file edits. **/plan** toggles planning. **/edit** lets Claude accept edits automatically. The change applies to the next message in this session. Some tools that require interactive approval may be skipped in chat.
- For interactive approvals and the full CLI menus, choose **Terminal** (⇧⌘T). From a blank session in the current folder this opens a fresh CLI and leaves your unsent text in chat. Existing Claude Code and Codex sessions open as conversation copies in the same directory. Terminal messages stay in those copies, while file changes affect the same workspace. Antigravity resumes the original conversation, so sending in chat pauses until the terminal exits.
- Click the model name in the composer to search by name or ID. The same picker is available in project settings and bot settings. Codex supplies its visible models through `model/list`, Claude Code supplies versioned choices at initialization and Antigravity lists models with `agy models`. Variants for different effort levels appear under one model name. Use the refresh button after changing CLI logins, or **Other Model…** to enter an ID directly.
- Create a bot with the **+** beside **Bots**. Give it projects and choose its own model and effort. Selecting its name shows the sessions that report to it. Turn off **Wake on task updates** for local notifications in chat without a follow-up model call. The app must be running to process queued work.
- The footer shows **remaining** plan quota for each installed CLI. Click a provider for usage, local reset times and model groups. The bar follows the active CLI logins, even when a particular session has a separate account. It refreshes every five minutes and on request. Demo quotas are examples.
- Click **API** above the composer to compare session totals and the last turn in USD. Boid uses the CLI's reported cost when available and otherwise applies bundled token rates. For Codex it reads the matching local thread's usage and settings, prices each request separately and excludes cached tokens from ordinary input. **≈** marks incomplete usage details and **—** means a complete price is unavailable. API estimates do not measure subscription charges.
- Search with ⌘F. Review uncommitted changes with **+/−**. **Hand Off** starts a linked conversation in the same folder with read-only access selected by default. Review the editable excerpt before sending it to another agent.
- Open **Memory** with ⇧⌘M. Global notes are shared with all agents. Project notes apply to workers across that project's worktrees. A bot's notes are included in its own instructions. Right-click a reply to review it before saving. Notes are local Markdown files and may be sent to the selected provider as context. Avoid secrets.

Bots use the CLI's full-access mode from their own working directory. Project assignments govern delegation through boidctl. They do not sandbox the bot's shell. Use trusted projects and instructions.

## Layout

```
Package.swift          Core package: no dependencies, builds and tests on macOS and Linux
Sources/
  BoidCore/
    Storage/           SQLite wrapper, schema migrations, BoidStore (actor)
    Model/             Goal / Session / Account / MailMessage, session state machine, board ordering
    Agents/            AgentEvent; adapters and stream parsers for Claude Code, Codex, Antigravity
    Runtime/           ProcessRunner, SessionManager (start, resume, stop), Instructions
                       (writes CLAUDE.md / AGENTS.md / GEMINI.md), login-shell environment, BoidPaths
  CSQLite/             Links the system libsqlite3 on Linux
  boidctl/             Command-line tool: start sessions and view the board without the app
Tests/BoidCoreTests/   Unit tests plus recorded event streams from the three CLIs (Fixtures/)
App/                   The macOS app (its own package; depends on BoidCore and Sparkle)
  Sources/BoidApp/     SwiftUI UI, Sparkle updater, Settings
  Resources/*.lproj/   UI translations (English base, Simplified Chinese)
  Info.plist           Bundle template (version, update feed, update signing public key)
scripts/
  package-app.sh       Builds a universal boid.app, .dmg and update .zip
  sparkle-sign.swift   Signs an update with the EdDSA private key
  make-appcast.sh      Writes Sparkle's appcast.xml
```

## Running on a Mac

The app requires Swift 6.2 or later (Xcode 26+) to build and macOS 14+ to run. The core package supports Swift 6.0.

```sh
swift test                      # run the tests
(cd App && swift run BoidApp)   # run the app unpackaged (auto-update is off this way)
scripts/package-app.sh 0.0.1 1  # package into dist/
scripts/make-local-apps.sh      # optional copies for testing on this Mac
open "dist/Boid Demo.app"       # throwaway data and simulated CLIs
open "dist/Boid Local.app"      # real CLIs, separate boid-local data directory
swift run boidctl run claude "What's in this folder?" --cwd ~/some/project
swift run boidctl board         # the board, in the terminal
swift run boidctl parse codex recorded.jsonl   # check a recorded stream against the parser
```

The two local test bundles disable automatic updates. Open them using Finder or `open` so macOS applies their environment settings.

The regular app stores data in `~/Library/Application Support/boid/` (override with `BOID_HOME`). `boid.sqlite` holds runtime state, and `runs/<session-id>/` is the working folder of sessions that weren't given one.

## How each CLI is driven

| Agent | Command | Resume | Account isolation |
| --- | --- | --- | --- |
| Claude Code | `claude -p <task> --output-format stream-json --verbose` | `--resume <session_id>` | `CLAUDE_CONFIG_DIR` |
| Codex | `codex exec --json --skip-git-repo-check --sandbox workspace-write <task>` | `codex exec --json … resume <thread_id> <task>` | `CODEX_HOME` |
| Antigravity | `agy --output-format stream-json -p <task>` | `--conversation <id>` | to be verified (optional: a HOME per account) |

Every CLI gets `/dev/null` as stdin (`agy -p` can hang otherwise when not on a terminal), and runs with the login shell's environment so that a Finder-launched app finds the CLIs on your PATH. Sending a message to a session starts a new run that resumes the same CLI session.

## Languages

The app follows the system language (English or Simplified Chinese). You can override it in **Settings → General → Language**; it applies after a restart. Translations live in `App/Resources/<lang>.lproj/Localizable.strings`, keyed by the English text. To add a language, add a `.lproj` folder and list it under `CFBundleLocalizations` in `App/Info.plist`.

## CI and releases

- `ci.yml`: every push builds and tests on Linux (BoidCore, boidctl) and macOS (core + packaged app). Compiler errors show up as annotations on the check.
- `release.yml`: every merge to `main` publishes `v0.1.<n>` to GitHub Releases with a `.dmg`, an update `.zip` and `appcast.xml`.
- Update signing: updates are signed with an EdDSA key. The private key is the Actions secret `SPARKLE_ED_PRIVATE_KEY`; the public key is in `App/Info.plist`. Without the secret, releases still ship the `.dmg` but no appcast.
- The app is ad-hoc signed only, not notarized.

## Plan data

The app asks each CLI for plan status without sending a model prompt. It uses Claude Code's stream control request `get_usage` with `skip_behaviors`, Codex's `account/rateLimits/read` over stdio, and `agy usage --json`. These interfaces vary by version and account. Missing limits stay unavailable. The app does not read provider credentials or persist quota responses.

## Agent icons

The icons identify the CLI you select. They retain their original colors and belong to their respective owners.

- [Claude](https://claude.com/icon.png) from Anthropic
- [Codex](https://marketplace.visualstudio.com/items?itemName=openai.chatgpt) from OpenAI's official IDE extension (26.818.61809, codex-app-ga-logo)
- [Antigravity](https://antigravity.google/press/) from Google's full-color press assets
