#!/usr/bin/env bash
# Launches the packaged boid.app in demo mode (fake CLIs, throwaway data),
# lets the demo bot and sessions run, then checks the app is alive, the bot
# answered, the sessions reached their expected states, and takes a screenshot.
#   usage: scripts/smoke-demo.sh [path/to/boid.app] [output dir]
set -uo pipefail
app="${1:-dist/boid.app}"
out="${2:-dist/smoke}"
mkdir -p "$out"
home="$(mktemp -d)/demo"
db="$home/boid.sqlite"

BOID_DEMO_HOME="$home" "$app/Contents/MacOS/boid" --demo >"$out/app.log" 2>&1 &
pid=$!
fail() { echo "::error title=demo smoke test::$1"; cat "$out/app.log"; kill "$pid" 2>/dev/null; exit 1; }
q() { sqlite3 "$db" "$1" 2>/dev/null; }

# Wait up to 60 s for the bot's answer and the finished sessions.
for _ in $(seq 60); do
  sleep 1
  kill -0 "$pid" 2>/dev/null || fail "boid quit (crashed?) during the demo"
  answers=$(q "SELECT COUNT(*) FROM messages WHERE sender LIKE 'bot:%' AND recipient = 'human';")
  finished=$(q "SELECT COUNT(*) FROM sessions WHERE kind != 'bot' AND status IN ('done','failed');")
  [ "${answers:-0}" -ge 1 ] && [ "${finished:-0}" -ge 4 ] && break
done
sleep 3  # let the UI settle before the screenshot
screencapture -x "$out/demo.png" || echo "::warning::screencapture failed"
kill -0 "$pid" 2>/dev/null || fail "boid quit (crashed?) during the demo"

echo "--- sessions"; q "SELECT title, agent, status, summary FROM sessions;"
echo "--- bot chat"; q "SELECT sender, kind, substr(body,1,120) FROM messages WHERE sender LIKE 'bot:%' OR recipient LIKE 'bot:%';"
[ "${answers:-0}" -ge 1 ] || fail "the demo bot never answered"
[ "${finished:-0}" -ge 4 ] || fail "demo sessions did not finish (got ${finished:-0} of 4)"
# What the UI shows: the bot answered, so it must not still say "Thinking…".
echo "--- ui state"; cat "$home/ui-state.json" 2>/dev/null || echo "(none)"; echo
grep -q '"thinkingBots":\[\]' "$home/ui-state.json" 2>/dev/null \
  || fail "the bot answered but the UI still shows it as Thinking: $(cat "$home/ui-state.json" 2>/dev/null)"
# A small copy of a screenshot, printed into the log so it can be viewed
# without downloading the artifact (decode between the markers with base64 -d).
print_shot() {  # file, marker suffix
  [ -f "$1" ] || return 0
  sips -Z 1400 -s format jpeg -s formatOptions 70 "$1" --out "${1%.png}-small.jpg" >/dev/null 2>&1 \
    && { echo "BEGIN-SCREENSHOT$2-BASE64"; base64 -i "${1%.png}-small.jpg" | fold -w 4000; echo "END-SCREENSHOT$2-BASE64"; }
}
print_shot "$out/demo.png" ""
running=$(q "SELECT COUNT(*) FROM sessions WHERE kind != 'bot' AND status = 'running';")
[ "${running:-0}" -eq 1 ] || fail "expected exactly the hanging demo session to still run, got ${running:-0}"
kill "$pid" 2>/dev/null

# A second look in the dark theme, on a session page. It only has to stay up.
home="$(mktemp -d)/demo"
db="$home/boid.sqlite"
BOID_DEMO_HOME="$home" BOID_APPEARANCE=dark BOID_DEMO_OPEN=session \
  "$app/Contents/MacOS/boid" --demo >"$out/app-dark.log" 2>&1 &
pid=$!
for _ in $(seq 40); do
  sleep 1
  kill -0 "$pid" 2>/dev/null || fail "boid quit (crashed?) in the dark theme"
  first=$(q "SELECT COUNT(*) FROM sessions WHERE title = 'Fix the login bug' AND status = 'done';")
  [ "${first:-0}" -ge 1 ] && break
done
sleep 3
screencapture -x "$out/demo-dark.png" || echo "::warning::screencapture failed"
kill -0 "$pid" 2>/dev/null || fail "boid quit (crashed?) in the dark theme"
print_shot "$out/demo-dark.png" "-DARK"
kill "$pid" 2>/dev/null
echo "demo smoke test passed"
