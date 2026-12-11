#!/usr/bin/env bash
# Builds boid.app (universal), ad-hoc signs it, and makes the .dmg (download)
# and .zip (Sparkle update) archives in dist/.
#   usage: scripts/package-app.sh <version> <build-number>
# BOID_CHANNEL=beta builds "boid Beta.app" instead: its own bundle id and data
# folder (so it installs next to the release app without touching its data),
# no auto-update, and dist/boid-Beta.dmg.
set -euo pipefail
version="${1:?version}"
build="${2:?build number}"
channel="${BOID_CHANNEL:-release}"
root="$(cd "$(dirname "$0")/.." && pwd)"
dist="$root/dist"
if [ "$channel" = beta ]; then name="boid Beta"; else name="boid"; fi
app="$dist/$name.app"

cd "$root/App"
archs=(--arch arm64 --arch x86_64)
swift build -c release "${archs[@]}" --product BoidApp
bin="$(swift build -c release "${archs[@]}" --show-bin-path)"

rm -rf "$dist" && mkdir -p "$app/Contents/MacOS" "$app/Contents/Frameworks" "$app/Contents/Resources"
cp "$bin/BoidApp" "$app/Contents/MacOS/boid"
# boidctl rides along: bots call it to open sessions.
(cd "$root" && swift build -c release "${archs[@]}" --product boidctl)
cp "$(cd "$root" && swift build -c release "${archs[@]}" --show-bin-path)/boidctl" "$app/Contents/MacOS/boidctl"
# fakeagent powers demo mode (`boid.app/Contents/MacOS/boid --demo`): fake claude/codex/agy.
(cd "$root" && swift build -c release "${archs[@]}" --product fakeagent)
cp "$(cd "$root" && swift build -c release "${archs[@]}" --show-bin-path)/fakeagent" "$app/Contents/MacOS/fakeagent"
ditto "$bin/Sparkle.framework" "$app/Contents/Frameworks/Sparkle.framework"
# Resource bundles produced by SwiftPM, if any.
for bundle in "$bin"/*.bundle; do
  [ -e "$bundle" ] && ditto "$bundle" "$app/Contents/Resources/$(basename "$bundle")"
done
# UI translations (English is the base; keys are the English strings).
for lproj in "$root/App/Resources/"*.lproj; do
  ditto "$lproj" "$app/Contents/Resources/$(basename "$lproj")"
  plutil -lint "$app/Contents/Resources/$(basename "$lproj")/Localizable.strings"
done
sed -e "s/__VERSION__/$version/" -e "s/__BUILD__/$build/" "$root/App/Info.plist" > "$app/Contents/Info.plist"
if [ "$channel" = beta ]; then
  plist="$app/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier io.github.littlemoon-zh.boid.beta" "$plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleName boid Beta" "$plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName boid Beta" "$plist"
  /usr/libexec/PlistBuddy -c "Add :BoidDataFolder string boid-beta" "$plist"
  for key in SUFeedURL SUEnableAutomaticChecks SUAutomaticallyUpdate SUScheduledCheckInterval; do
    /usr/libexec/PlistBuddy -c "Delete :$key" "$plist"
  done
fi
plutil -lint "$app/Contents/Info.plist"

# Ad-hoc signature (no Apple Developer ID). Sparkle verifies updates with EdDSA.
codesign --force --deep --sign - "$app"
codesign --verify --deep --strict "$app"
lipo -info "$app/Contents/MacOS/boid"

# Download: a .dmg with an Applications shortcut.
staging="$dist/dmg"
mkdir -p "$staging"
ditto "$app" "$staging/$name.app"
ln -s /Applications "$staging/Applications"
if [ "$channel" = beta ]; then
  hdiutil create -volname "boid Beta $version" -srcfolder "$staging" -ov -format UDZO "$dist/boid-Beta.dmg"
  rm -rf "$staging"
  ls -la "$dist"
  exit 0
fi
hdiutil create -volname "boid $version" -srcfolder "$staging" -ov -format UDZO "$dist/boid-$version.dmg"
rm -rf "$staging"

# Update archive for Sparkle.
ditto -c -k --sequesterRsrc --keepParent "$app" "$dist/boid-$version.zip"
ls -la "$dist"
