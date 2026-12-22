#!/usr/bin/env bash
# Make two side-by-side builds from the universal app on this Mac. Keep the
# installed app, its Sparkle preferences and its data directory untouched.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ ! -x dist/boid.app/Contents/MacOS/boid ]]; then
    echo "Run scripts/package-app.sh 0.0.0 0 first." >&2
    exit 1
fi

make_local_copy() {
    local name="$1" suffix="$2"
    local app="dist/$name.app"
    local plist="$app/Contents/Info.plist"
    ditto dist/boid.app "$app"
    # Local copies use ad hoc signatures and cannot share a signed helper's
    # designated requirement. Use the standalone executable instead.
    local host="$app/Contents/Helpers/Boid Agents.app"
    if [[ -f "$host/Contents/MacOS/boidd" ]]; then
        cp "$host/Contents/MacOS/boidd" "$app/Contents/MacOS/boidd"
        rm -rf "$host"
    fi
    plutil -replace CFBundleIdentifier -string "io.github.littlemoon-zh.boid.$suffix" "$plist"
    plutil -replace CFBundleDisplayName -string "$name" "$plist"
    plutil -replace CFBundleName -string "$name" "$plist"
    plutil -remove SUFeedURL "$plist"
    plutil -insert LSEnvironment -json '{}' "$plist"
    plutil -insert LSEnvironment.BOID_HOME -string "$HOME/Library/Application Support/boid-local" "$plist"
    if [[ "$suffix" == localdemo ]]; then
        plutil -insert LSEnvironment.BOID_DEMO -string 1 "$plist"
    fi
    codesign --force --deep --sign - "$app"
    codesign --verify --deep --strict "$app"
}

make_local_copy "Boid Local" local
make_local_copy "Boid Demo" localdemo
