# boid

**English** | [简体中文](README.zh-CN.md)

A native macOS workspace for Claude Code, Codex and Antigravity. Run sessions directly or delegate work to a bot. Each agent uses its own installed CLI and login.

**Download:** [latest release](https://github.com/littlemoon-zh/boid/releases/latest) (get `boid-<version>.dmg`). Releases are manual. Installed copies check for signed updates through Sparkle. boid is not notarized by Apple, so the first launch is blocked once: open **System Settings → Privacy & Security** and click **Open Anyway**.

## Working in boid

- Press ⌘N or ⇧⌘N to open a blank session. From All Sessions, it starts with **No Project**. Use the folder menu to switch before sending, or press ⌘O to add a project. Type immediately or change the agent, model, reasoning effort and permissions inline. Unsent drafts with text stay in the sidebar until you quit. Only the first send starts the CLI and creates a worktree if selected. Leave **Report To** at **Nobody** for an independent conversation. Use separate Git worktrees for parallel edits.
- Type **/** or press **⌘/** in a session or bot. Use ↑ and ↓ to navigate. Click or press Tab to fill a command and add arguments. Return runs an exact command or completes a partial match. Esc closes the picker. During a turn, Return queues a command. Steer is for ordinary messages.
- Claude Code and Antigravity supply their own command lists. Codex uses enabled skills from the current folder and account plus **/compact**, **/review** (uncommitted changes or custom instructions) and **/plan task** (one planning turn). A same-named Codex skill is available as **/skill:review**, for example. Use the refresh icon after installing a skill. Commands unavailable in chat stay in the draft. Some terminal-only commands need the interactive CLI.
- In sessions, **/boid:** filters local actions like **/boid:model**, **/boid:effort**, **/boid:permissions** and **/boid:cost**. Short names work when the provider has no command with that name. In Claude Code, use **/boid:manual** to exit Plan Mode with manual approval, **/boid:plan** to toggle planning or **/boid:edit** to accept edits automatically. These settings apply to the next message.
- For interactive approvals and the full CLI menus, choose **Terminal** (⇧⌘T). From a blank session in the current folder this opens a fresh CLI and leaves your unsent text in chat. Existing Claude Code and Codex sessions open as conversation copies in the same directory. Terminal messages stay in those copies, while file changes affect the same workspace. Antigravity resumes the original conversation, so sending in chat pauses until the terminal exits.
- Select a bot to continue its main chat. Open **Threads** (⌥⌘B) to see the work it coordinates, or click a task in a reply. Click the bot's name at the top or press ⌘[ to return. All Sessions and project boards still include delegated work.
- In long sessions and bot chats, hover over a tick in the left margin to preview a turn. Click to jump or use the bookmark to mark it locally. Scroll over the ticks to browse older turns. While you read, new replies stay below. Click the down arrow to catch up.
- Replies render Markdown. Click a local Markdown report to preview it in Boid, or use the context menu to copy the original reply. Other local file links reveal the file in Finder.
- Click the model name in the composer to search by name or ID. The same picker is available in project settings and bot settings. Codex supplies its visible models through `model/list`, Claude Code supplies versioned choices at initialization and Antigravity lists models with `agy models`. Variants for different effort levels appear under one model name. Use the refresh button after changing CLI logins, or **Other Model…** to enter an ID directly.
- Create a bot with the **+** beside **Bots**. Choose its model and effort. A bot can delegate research, writing and other standalone tasks immediately. Give it project access when a task needs that project's files. Selecting its name shows the sessions that report to it. Turn off **Wake on task updates** for local notifications in chat without a follow-up model call. Open Boid once to start the background service.
- The footer shows **remaining** plan quota for each installed CLI. Click a provider for usage, local reset times and model groups. The bar follows the selected conversation’s profile or the one proposed for a new session. It refreshes every five minutes and on request. Demo quotas are examples.
- Click **API** above the composer to compare session totals and the last turn in USD. Boid uses the CLI's reported cost when available and otherwise applies bundled token rates. For Codex it reads the matching local thread's usage and settings, prices each request separately and excludes cached tokens from ordinary input. **≈** marks incomplete usage details and **—** means a complete price is unavailable. API estimates do not measure subscription charges.
- Search with ⌘F. Review uncommitted changes with **+/−**. **Hand Off** starts a linked conversation in the same folder with read-only access selected by default. Review the editable excerpt before sending it to another agent.
- Open **Global Memory** with ⇧⌘M. Pick a project or bot in the sidebar, or open **Project Memory** from the project’s context menu. Click the path at the bottom to copy it or open the location in Finder. Right-click a reply to review it and choose where to save it.

### Background work and handoff

- The Mac app starts `boidd` on demand under the current login. It owns the native CLI pipes, bot deliveries and session queues. Quit or update the app and reopen it to reconnect. A newer build takes over after active work finishes. Without clients, the service exits after about two idle minutes. Run `boidctl runtime status` to inspect it. In the same data directory, use `boidctl queue <id> "…"`, `steer <id> "…"`, `stop <id>` or `resume-queue <id>`.
- Stop work explicitly before quitting if you want it to end. Detached execution covers chat sessions and bots. Interactive Terminal tabs stay in the UI process. Logging out, restarting the Mac or killing the service can interrupt work. After an unexpected stop, check the files and paused session queue before continuing. Bot deliveries waiting in service memory can be lost.
- In **Settings → Accounts**, add existing signed-in Claude Code or Codex configuration folders. The CLI owns authentication. New sessions use an available, least busy profile. Existing sessions stay with their login. **Retry with another profile** is off by default. With two or more profiles it can retry a first prompt once after a quota rejection before work begins. Only enable it for accounts allowed to share the prompt and project context. Antigravity uses its current CLI login.
- **Hand Off** opens a draft for review or continuation. Select the receiving agent, inspect or remove the excerpt, and send when ready. The original session stays intact. The new conversation shares its folder, so use care granting write access while other agents are editing. Credential filters are incomplete. Check the text for private information.

The helper and matching `boidctl` live under the profile’s `daemon-host.noindex` folder. The login job is temporary. For a Developer ID build, set `BOID_SIGN_IDENTITY` to the signing identity when packaging. Ad hoc builds can prompt for macOS permissions again after upgrades. Sparkle’s update signature is independent of macOS app signing.

### Project defaults

In a project session an agent can inspect settings, apply a requested change and check the result. The executable path is available as `$BOIDCTL`. For example, to pin Claude Code with Opus and high effort for new sessions, run

```sh
"$BOIDCTL" project config
"$BOIDCTL" project set --agent claude --model opus --effort high
"$BOIDCTL" project config
```

Bots must specify an assigned project with `--project <name|id|path>`. Workers can only target their own project. Read-only sessions cannot use `project set`. These checks govern the command. The CLI and operating system determine filesystem access.

Project Settings and the command share `~/.boid/projects/<project-id>/defaults.json` (Boid Local uses `~/.boid/local/projects/`). You can also edit this file directly. It accepts `{"agent":"claude","model":"opus","effort":"high"}`. Only the agent is required. The file cannot grant permissions or change bot access. Boid reads the original project defaults if the override is missing or invalid.

The app refreshes within a few seconds. Changes apply to new sessions. Existing drafts and running sessions keep their choices. Use `--model default --effort default` to clear the pins. Without a pinned model the composer prefers your last model and effort for that agent.

### Shared memory

Boid supplies folder locations and their audiences. Agents use their native file tools to decide what to read, keep, reorganize or revise. Boid does not preload file contents or require a particular filename, index or format. This follows the [memory folder example in Anthropic’s harness design article](https://claude.com/resources/articles/harnessing-claudes-intelligence).

Personal memory lives in `~/.boid/memory/`, with a separate `~/.boid/local/memory/` for Boid Local.

- `global/` is shared across agents and bots.
- `projects/<project-id>/` is shared by sessions in that project, including worktrees.
- `bots/<bot-id>/` is for the bot itself. Its delegated sessions get the normal session folders.

In Edit mode Boid adds just the applicable memory folders to the CLI workspace. Read-only launches receive no additional writable memory folders. The CLI controls rule discovery, approvals and file access. Boid leaves CLI-private memories alone. Agents may send information they read to a provider, so keep secrets out of these folders.

Bots use the CLI's full-access mode from their own working directory. Standalone workers get separate folders under `$BOID_HOME/runs/` and receive global memory. Project assignments govern project delegation through boidctl. They do not sandbox the bot's shell. Use trusted projects and instructions.

## Layout

```
Package.swift          Core package: no dependencies, builds and tests on macOS and Linux
Sources/
  BoidCore/
    Daemon/            Local socket, commands, live snapshots and crash recovery
    Storage/           SQLite wrapper, schema migrations, BoidStore (actor)
    Model/             Goal / Session / Account / MailMessage, session state machine, board ordering
    Agents/            AgentEvent; adapters and stream parsers for Claude Code, Codex, Antigravity
    Runtime/           ProcessRunner, SessionManager (start, resume, stop), Instructions
                       (writes CLAUDE.md / AGENTS.md / GEMINI.md), login-shell environment, BoidPaths
  CSQLite/             Links the system libsqlite3 on Linux
  boidd/               Per-profile background service for chat sessions and bots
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
# Queue a standalone session for Boid Local
BOID_HOME="$HOME/Library/Application Support/boid-local" \
  swift run boidctl session new --agent claude "Research color science in photography"
swift run boidctl run claude "What's in this folder?" --cwd ~/some/project
swift run boidctl board         # the board, in the terminal
swift run boidctl parse codex recorded.jsonl   # check a recorded stream against the parser
```

The two local test bundles disable automatic updates. Open them using Finder or `open` so macOS applies their environment settings.

On first use, Boid copies existing notes from the old runtime directory without replacing any newer files. Demos and custom `BOID_HOME` directories keep their own isolated `memory/` subfolder.

The regular app stores runtime data in `~/Library/Application Support/boid/` (override with `BOID_HOME`). `boid.sqlite` holds runtime state, and `runs/<session-id>/` is the working folder of sessions that weren't given one.

## How each CLI is driven

| Agent | Command | Resume | Account isolation |
| --- | --- | --- | --- |
| Claude Code | `claude --input-format stream-json --output-format stream-json --verbose --replay-user-messages` | `--resume <session_id>` | `CLAUDE_CONFIG_DIR` |
| Codex | `codex app-server --listen stdio://` | `thread/resume` → `turn/start` | `CODEX_HOME` |
| Antigravity | `agy acp` | `session/resume` or `session/load` → `session/prompt` | Current CLI login |

Chat uses each CLI's bidirectional protocol over standard input and output. User messages travel as JSON, with memory guidance in a separate instruction channel. A provider's completion message ends one turn. Boid keeps up to six idle connections for two minutes. After a disconnect or a change of settings it resumes the saved provider session. A disconnect during delivery fails the turn without automatically retrying it.

While an agent is working, click **Queue** to send a follow-up after this turn or **Steer** to add instructions now. Both actions show their shortcuts in bot and session chats. Return defaults to Queue and ⌘Return to Steer. Swap them in **Settings → Return while an agent is running**. The transcript keeps the delivery label separate from your prompt. Steer uses another Claude input, a Codex `turn/steer` for the current turn ID, or an Antigravity `session/prompt` in the same ACP session. A running tool or an answer already being generated may finish first. Boid never silently retries a rejected or uncertain steer.

Session queues run in order after successful completion. Remove pending messages above the composer. Stop and errors leave undispatched messages paused in SQLite until you resume or remove them. Use Terminal for interactive approvals and the full CLI interface.

Run `BOID_LIVE_DAEMON_TESTS=1 swift test --filter RuntimeServiceTests` for real client reconnects, steering, queues and a Claude-to-Codex handoff. This consumes provider quota.

Run `BOID_LIVE_SLASH_TESTS=1 swift test --filter SlashLiveTests` to test temporary project skills in real sessions and bots, Codex compaction, planning and inline review. This uses your CLI accounts and consumes quota. `BOID_LIVE_SLASH_TESTS=1 swift test --package-path App --filter SlashComposerTests` checks command discovery without sending a prompt.

Run `BOID_LIVE_TESTS=1 swift test --filter SteeringLiveTests` to check a steering input and two queued follow-ups per provider. Add `BOID_LIVE_BURST=1` for two consecutive steering inputs. Use `BOID_LIVE_BOT_TESTS=1 swift test --filter BotSteeringLiveTests` to exercise the bot delivery path in temporary folders with the app's normal bot permissions. These tests use real CLI accounts and consume quota.

Run `BOID_LIVE_TESTS=1 swift test --filter NativeLiveTests` to exercise three turns per installed provider, including a forced reconnect. This uses your CLI accounts and consumes quota. Ordinary tests use simulated agents.

## Languages

The app follows the system language (English or Simplified Chinese). You can override it in **Settings → General → Language**; it applies after a restart. Translations live in `App/Resources/<lang>.lproj/Localizable.strings`, keyed by the English text. To add a language, add a `.lproj` folder and list it under `CFBundleLocalizations` in `App/Info.plist`.

## Releases from a Mac

Pushes do not start builds or publish updates. The release Mac needs Xcode, Swift and GitHub CLI authenticated as the repository owner. Choose a new integer build number N above the latest release. The version will be `0.1.N`.

1. From a clean checkout, run `scripts/release-local.sh prepare N`. It tests the core and app, builds the universal ZIP and DMG, then runs the packaged app against isolated simulated agents. On Apple Silicon with Rosetta it also tests the Intel slice. Review the files in `dist/release-0.1.N`.
2. Push the tested commit to `main`. Run `scripts/release-local.sh publish N /path/to/notes.md` to upload a draft and request a signature. Only this step invokes the manual `sign-update.yml` workflow. It checks the ZIP digest and signs it with the existing `SPARKLE_ED_PRIVATE_KEY` secret. The private key stays on GitHub.
3. The local script verifies the signature against `App/Info.plist`, generates `appcast.xml`, checks the uploaded assets and publishes the release. A failed signing step leaves a draft. Retry publish with the same tested files and commit.

The default build uses ad hoc code signing and has no Apple notarization.

## Plan data

The app asks each CLI for plan status without sending a model prompt. It uses Claude Code's stream control request `get_usage` with `skip_behaviors`, Codex's `account/rateLimits/read` over stdio, and `agy usage --json`. These interfaces vary by version and account. Missing limits stay unavailable. The app does not read provider credentials or persist quota responses.

## Agent icons

The icons identify the CLI you select. They retain their original colors and belong to their respective owners.

- [Claude](https://claude.com/icon.png) from Anthropic
- [Codex](https://marketplace.visualstudio.com/items?itemName=openai.chatgpt) from OpenAI's official IDE extension (26.818.61809, codex-app-ga-logo)
- [Antigravity](https://antigravity.google/press/) from Google's full-color press assets
