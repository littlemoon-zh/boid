# boid

**English** | [简体中文](README.zh-CN.md)

A local macOS app for running many coding agents at once. You talk to one Bot; it opens, tracks and wraps up Claude Code, Codex and Antigravity sessions for you, grouped by goal on a single board.

**Download:** [latest release](https://github.com/littlemoon-zh/boid/releases/latest) (get `boid-<version>.dmg`). Every merge to `main` ships a new version, and the installed app updates itself through Sparkle. boid is not notarized by Apple, so the first launch is blocked once: open **System Settings → Privacy & Security** and click **Open Anyway**.

Status: **M0 skeleton + M1 core** (three CLI adapters, session management, board data). The Bot (M2), shared memory (M3) and automatic account switching (M4) are not built yet.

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

Requires Xcode 16 or later (Swift 6) and macOS 14+.

```sh
swift test                      # run the tests
(cd App && swift run BoidApp)   # run the app unpackaged (auto-update is off this way)
scripts/package-app.sh 0.0.1 1  # package into dist/
swift run boidctl run claude "What's in this folder?" --cwd ~/some/project
swift run boidctl board         # the board, in the terminal
swift run boidctl parse codex recorded.jsonl   # check a recorded stream against the parser
```

Data lives in `~/Library/Application Support/boid/` (override with `BOID_HOME`): `boid.sqlite` holds runtime state, and `runs/<session-id>/` is the working folder of sessions that weren't given one.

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

- How a change ships: tests pass → a **beta** of the pull request is published → you try it → merge → release.
- `ci.yml`: every push builds and tests on Linux (BoidCore, boidctl) and macOS (core + packaged app), including end-to-end tests against `fakeagent` (a stand-in for claude / codex / agy) and a smoke test that launches the packaged app in demo mode (`boid --demo`). Compiler errors show up as annotations on the check.
- Beta builds: every pull request publishes a prerelease `pr-<number>` with `boid-Beta.dmg` (link: `releases/download/pr-<number>/boid-Beta.dmg`, always the PR's newest build). **boid Beta** installs next to boid, keeps its own data (`~/Library/Application Support/boid-beta`) and does not auto-update. The prerelease is removed when the PR is merged or closed (`beta-cleanup.yml`).
- `release.yml`: every merge to `main` runs the tests and the demo smoke test, then publishes `v0.1.<n>` to GitHub Releases with a `.dmg`, an update `.zip` and `appcast.xml`, and checks that the live appcast lists the new build.
- Update signing: updates are signed with an EdDSA key. The private key is the Actions secret `SPARKLE_ED_PRIVATE_KEY`; the public key is in `App/Info.plist`. A release fails without it.
- The app is ad-hoc signed only, not notarized.
