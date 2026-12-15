#!/usr/bin/env bash
# Builds boid.app (universal), ad-hoc signs it, and makes the .dmg (download)
# and .zip (Sparkle update) archives in dist/.
#   usage: scripts/package-app.sh <version> <build-number>
set -euo pipefail
version="${1:?version}"
build="${2:?build number}"
root="$(cd "$(dirname "$0")/.." && pwd)"
dist="$root/dist"
app="$dist/boid.app"

cd "$root/App"
archs=(--arch arm64 --arch x86_64)
# Xcode 26's multi-architecture build drops SwiftTerm's build-tool plugin.
# Build each slice separately. Some SwiftPM versions reuse the output path.
slices="$(mktemp -d)"
trap 'rm -rf "$slices"' EXIT
for arch in arm64 x86_64; do
  swift build -c release --arch "$arch" --product BoidApp
  bin="$(swift build -c release --arch "$arch" --show-bin-path)"
  cp "$bin/BoidApp" "$slices/$arch"
done

rm -rf "$dist" && mkdir -p "$app/Contents/MacOS" "$app/Contents/Frameworks" "$app/Contents/Resources"
lipo -create "$slices/arm64" "$slices/x86_64" -output "$app/Contents/MacOS/boid"
# boidctl rides along: bots call it to open sessions.
(cd "$root" && swift build -c release "${archs[@]}" --product boidctl)
cp "$(cd "$root" && swift build -c release "${archs[@]}" --show-bin-path)/boidctl" "$app/Contents/MacOS/boidctl"
# fakeagent powers demo mode (`boid.app/Contents/MacOS/boid --demo`): fake claude/codex/agy.
(cd "$root" && swift build -c release "${archs[@]}" --product fakeagent)
cp "$(cd "$root" && swift build -c release "${archs[@]}" --show-bin-path)/fakeagent" "$app/Contents/MacOS/fakeagent"
# Preserve the original universal framework, including Sparkle's helper tools.
ditto "$root/App/.build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework" \
  "$app/Contents/Frameworks/Sparkle.framework"
# Resource bundles produced by SwiftPM, if any.
for bundle in "$bin"/*.bundle; do
  [ -e "$bundle" ] && ditto "$bundle" "$app/Contents/Resources/$(basename "$bundle")"
done
cp "$root/App/Resources/Boid.icns" "$app/Contents/Resources/"
cp "$root/App/.build/checkouts/SwiftTerm/LICENSE" "$app/Contents/Resources/SwiftTerm-LICENSE.txt"
# UI translations (English is the base; keys are the English strings).
for lproj in "$root/App/Resources/"*.lproj; do
  ditto "$lproj" "$app/Contents/Resources/$(basename "$lproj")"
  plutil -lint "$app/Contents/Resources/$(basename "$lproj")/Localizable.strings"
done
sed -e "s/__VERSION__/$version/" -e "s/__BUILD__/$build/" "$root/App/Info.plist" > "$app/Contents/Info.plist"
plutil -lint "$app/Contents/Info.plist"

# Ad-hoc signature (no Apple Developer ID). Sparkle verifies updates with EdDSA.
codesign --force --deep --sign - "$app"
codesign --verify --deep --strict "$app"
for binary in "$app/Contents/MacOS/"* "$app/Contents/Frameworks/Sparkle.framework/Sparkle"; do
  lipo "$binary" -verify_arch arm64
  lipo "$binary" -verify_arch x86_64
  lipo -info "$binary"
done

# Download: a .dmg with an Applications shortcut.
staging="$dist/dmg"
mkdir -p "$staging"
ditto "$app" "$staging/boid.app"
ln -s /Applications "$staging/Applications"
hdiutil create -volname "boid $version" -srcfolder "$staging" -ov -format UDZO "$dist/boid-$version.dmg"
rm -rf "$staging"

# Update archive for Sparkle.
ditto -c -k --sequesterRsrc --keepParent "$app" "$dist/boid-$version.zip"
ls -la "$dist"
