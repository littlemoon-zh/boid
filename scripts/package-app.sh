#!/usr/bin/env bash
# Builds boid.app (universal), signs it, and makes the .dmg and Sparkle .zip.
# Set BOID_SIGN_IDENTITY to a Developer ID Application identity for a matching
# signed background helper. With no identity this builds the local ad hoc app.
#   usage: scripts/package-app.sh <version> <build-number>
set -euo pipefail
version="${1:?version}"
build="${2:?build number}"
root="$(cd "$(dirname "$0")/.." && pwd)"
dist="${BOID_DIST_DIR:-$root/dist}"
[[ "$dist" = /* ]] || { echo "BOID_DIST_DIR must be absolute" >&2; exit 1; }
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

rm -rf "$app" && mkdir -p "$app/Contents/MacOS" "$app/Contents/Frameworks" "$app/Contents/Resources"
lipo -create "$slices/arm64" "$slices/x86_64" -output "$app/Contents/MacOS/boid"
# The background service and its CLI must ship together. Demo stays in process.
tools="$(cd "$root" && swift build -c release "${archs[@]}" --show-bin-path)"
for tool in boidd boidctl fakeagent; do
  (cd "$root" && swift build -c release "${archs[@]}" --product "$tool")
  cp "$tools/$tool" "$app/Contents/MacOS/$tool"
done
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
usage_descriptions() {
  plutil -insert NSDesktopFolderUsageDescription -string "Boid agents access your selected work folders on the Desktop." "$1"
  plutil -insert NSDocumentsFolderUsageDescription -string "Boid agents access your selected work folders in Documents." "$1"
  plutil -insert NSDownloadsFolderUsageDescription -string "Boid agents access your selected work folders in Downloads." "$1"
  plutil -insert NSLocalNetworkUsageDescription -string "Boid agents connect to local development servers for your tasks." "$1"
}
usage_descriptions "$app/Contents/Info.plist"
plutil -lint "$app/Contents/Info.plist"

# Sparkle verifies update archives separately with EdDSA.
if [[ -n "${BOID_SIGN_IDENTITY:-}" && "$BOID_SIGN_IDENTITY" != "-" ]]; then
  # The helper's identifier and team must match the app's designated
  # requirement across updates. It has no documents or URL associations.
  host="$app/Contents/Helpers/Boid Agents.app"
  mkdir -p "$host/Contents/MacOS"
  mv "$app/Contents/MacOS/boidd" "$host/Contents/MacOS/boidd"
  cp "$app/Contents/MacOS/boidctl" "$host/Contents/MacOS/boidctl"
  info="$host/Contents/Info.plist"
  plutil -create xml1 "$info"
  plutil -insert CFBundleIdentifier -string "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" "$info"
  plutil -insert CFBundleExecutable -string boidd "$info"
  plutil -insert CFBundleName -string "Boid Agents" "$info"
  plutil -insert CFBundlePackageType -string APPL "$info"
  plutil -insert CFBundleVersion -string 0 "$info"
  plutil -insert LSUIElement -bool true "$info"
  usage_descriptions "$info"
  sparkle="$app/Contents/Frameworks/Sparkle.framework"
  sign=(codesign --force --options runtime --timestamp --sign "$BOID_SIGN_IDENTITY")
  for item in "$sparkle"/Versions/Current/{Autoupdate,Updater.app,XPCServices/*.xpc} "$sparkle" \
              "$app"/Contents/MacOS/{boidctl,fakeagent} "$host/Contents/MacOS/boidctl" "$host" "$app"; do
    "${sign[@]}" "$item"
  done
  requirement="$(codesign -d -r- "$app" 2>&1 | sed -n 's/^designated => //p')"
  [[ -n "$requirement" ]]
  codesign --verify --strict -R "=$requirement" "$host"
  lipo "$host/Contents/MacOS/boidd" -verify_arch arm64
  lipo "$host/Contents/MacOS/boidd" -verify_arch x86_64
else
  codesign --force --deep --sign - "$app"
fi
codesign --verify --deep --strict "$app"
for binary in "$app/Contents/MacOS/"* "$app/Contents/Frameworks/Sparkle.framework/Sparkle"; do
  lipo "$binary" -verify_arch arm64
  lipo "$binary" -verify_arch x86_64
  lipo -info "$binary"
done

# Download: a .dmg with an Applications shortcut.
staging="$slices/dmg"
mkdir -p "$staging"
ditto "$app" "$staging/boid.app"
ln -s /Applications "$staging/Applications"
hdiutil create -volname "boid $version" -srcfolder "$staging" -ov -format UDZO "$dist/boid-$version.dmg"
rm -rf "$staging"

# Update archive for Sparkle.
ditto -c -k --sequesterRsrc --keepParent "$app" "$dist/boid-$version.zip"
ls -la "$dist"
