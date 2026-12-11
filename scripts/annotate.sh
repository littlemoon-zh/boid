#!/usr/bin/env bash
# Runs a command, tees its output, and turns compiler / XCTest errors into
# GitHub annotations so failures show up on the check run itself.
#   usage: scripts/annotate.sh <label> <command...>
set -o pipefail
label="$1"; shift
log="$(mktemp)"
"$@" 2>&1 | tee "$log"
status=${PIPESTATUS[0]}
if [ "$status" -ne 0 ]; then
  root="${GITHUB_WORKSPACE:-$PWD}/"
  # file:line:col: error: message   (swiftc)
  # file:line: error: -[Suite test] : message   (XCTest)
  grep -E '^[^ :]+\.swift:[0-9]+(:[0-9]+)?: (error|fatal error):' "$log" | sort -u | head -40 | while IFS= read -r line; do
    file="${line%%:*}"; rest="${line#*:}"
    lineno="${rest%%:*}"
    msg="${line#*: error: }"
    msg="${msg//'%'/'%25'}"
    echo "::error file=${file#"$root"},line=${lineno},title=${label}::${msg}"
  done
  # Linker and other errors without a file.
  grep -E '^(error|ld: |clang: error|.*: error: (link|undefined))' "$log" | sort -u | head -10 | while IFS= read -r line; do
    echo "::error title=${label}::${line//'%'/'%25'}"
  done
  tail -40 "$log" | sed 's/%/%25/g' | awk -v t="$label" 'BEGIN{ORS="%0A"} {print} END{}' | { read -r tailtext; echo "::error title=${label} (log tail)::${tailtext}"; }
fi
exit "$status"
