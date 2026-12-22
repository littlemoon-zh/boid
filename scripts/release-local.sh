#!/usr/bin/env bash
# Prepare and test a release locally. Only the signature comes from Actions.
set -euo pipefail
cd "$(dirname "$0")/.."
repo=littlemoon-zh/boid
action="${1:-}"
build="${2:-}"
[[ "$build" =~ ^[1-9][0-9]*$ && ("$action" == prepare || "$action" == publish) ]] ||
  { echo "usage: $0 prepare BUILD | publish BUILD NOTES_FILE" >&2; exit 1; }
version="0.1.$build"
tag="v$version"
commit=$(git rev-parse HEAD)
dir="$PWD/dist/release-$version"
archive="boid-$version.zip"
image="boid-$version.dmg"
feed=appcast.xml
fail() { echo "$*" >&2; exit 1; }
[[ -z "$(git status --porcelain)" ]] || fail "Commit the release source first."
if [[ "$action" == prepare ]]; then
  mkdir -p "$dir"
  rm -f "$dir/tested"
  swift test
  swift test --package-path App
  BOID_DIST_DIR="$dir" scripts/package-app.sh "$version" "$build"
  scripts/smoke-demo.sh "$dir/boid.app" "$dir/smoke"
  if [[ "$(uname -m)" == arm64 ]] && /usr/bin/arch -x86_64 /usr/bin/true 2>/dev/null; then
    BOID_SMOKE_ARCH=x86_64 scripts/smoke-demo.sh "$dir/boid.app" "$dir/smoke-intel"
  fi
  hdiutil verify -quiet "$dir/$image"
  [[ "$(git rev-parse HEAD)" == "$commit" && -z "$(git status --porcelain)" ]] || fail "Source changed during build."
  (cd "$dir" && shasum -a 256 "$archive" "$image" > SHA256SUMS)
  echo "$commit" > "$dir/tested"
  echo "Ready for review in $dir"
  exit 0
fi

notes="${3:?Provide a release notes file}"
[[ -s "$notes" && -f "$dir/tested" && "$(cat "$dir/tested")" == "$commit" ]] || fail "Prepare this revision first."
(cd "$dir" && shasum -a 256 -c SHA256SUMS)
[[ "$(gh api user -q .login)" == "${repo%/*}" ]] || fail "Use the personal GitHub login for $repo."
[[ "$(gh api "repos/$repo/commits/main" -q .sha)" == "$commit" ]] || fail "Push the tested commit to main first."
latest=$(gh api "repos/$repo/releases/latest" -q .tag_name)
[[ "$latest" =~ ^v0\.1\.[0-9]+$ && "$build" -gt "${latest##*.}" ]] || fail "Build number must exceed $latest."

# A signing failure leaves a private draft. Resume only if its target and
# assets still match exactly. Never replace an existing published release.
if ! gh release view "$tag" -R "$repo" >/dev/null 2>&1; then
  gh release create "$tag" -R "$repo" --draft --target "$commit" --title "boid $version" \
    --notes-file "$notes" "$dir/$archive" "$dir/$image"
fi
draft() { gh release view "$tag" -R "$repo" --json isDraft,targetCommitish,assets --jq "$1"; }
check_draft() {
  [[ "$(draft '.isDraft')" == true && "$(draft '.targetCommitish')" == "$commit" ]] || fail "Unexpected release target."
  for name in "$archive" "$image"; do
    digest=$(shasum -a 256 "$dir/$name" | cut -d' ' -f1)
    [[ "$(draft ".assets[] | select(.name == \"$name\") | .digest")" == "sha256:$digest" ]] ||
      fail "Unexpected draft asset: $name"
  done
}
check_draft
asset=$(draft ".assets[] | select(.name == \"$archive\") | .apiUrl" | awk -F/ '{print $NF}')
[[ "$asset" =~ ^[0-9]+$ ]] || fail "Missing ZIP asset ID"
digest=$(shasum -a 256 "$dir/$archive" | cut -d' ' -f1)
find_signer() {
  gh run list -R "$repo" --workflow sign-update.yml --commit "$commit" --limit 30 \
    --json displayTitle,databaseId --jq "map(select(.displayTitle == \"Sign Boid asset $asset\"))[0].databaseId // empty"
}
previous=$(find_signer)
gh workflow run sign-update.yml -R "$repo" --ref main -f asset="$asset" -f sha256="$digest"
for attempt in {1..30}; do
  run=$(find_signer)
  if [[ -n "$run" && "$run" != "$previous" ]]; then break; fi
  sleep 3
done
[[ -n "$run" && "$run" != "$previous" ]] || fail "No new signing run found."
gh run watch "$run" -R "$repo" --exit-status --interval 10
gh run download "$run" -R "$repo" --name signature --dir "$dir/sign-$run"
signature=$(cat "$dir/sign-$run/signature.txt")
key=$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' App/Info.plist)
swift scripts/verify-update.swift "$dir/$archive" "$key" "$signature"
url="https://github.com/$repo/releases/download/$tag/$archive"
scripts/make-appcast.sh "$version" "$build" "$dir/$archive" "$signature" "$url" > "$dir/$feed"
check_draft
gh release upload "$tag" -R "$repo" "$dir/$feed" --clobber
[[ "$(draft '.assets[] | select(.name == "appcast.xml") | .digest')" == "sha256:$(shasum -a 256 "$dir/$feed" | cut -d' ' -f1)" ]] ||
  fail "Could not verify the uploaded appcast."
gh release edit "$tag" -R "$repo" --draft=false --latest
