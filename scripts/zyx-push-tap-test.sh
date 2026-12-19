#!/usr/bin/env bash
# Runs ZyxUITests on a simulator and answers each notification it asks for with `xcrun simctl push`, the same
# payload kilod sends. Runs where simulators are: CI's Mac, asked for with
#   gh workflow run ci.yml -R zyx-tw/app --ref <branch> -f push_tap=true
# or any Mac with one: SIM=<simulator udid> scripts/zyx-push-tap-test.sh. The MacBook keeps none (issue #377).
set -euo pipefail
cd "$(dirname "$0")/../iOS"
sim=${SIM:-}
if [ -z "$sim" ] || ! xcrun simctl list devices -j | grep -q "\"$sim\""; then
  echo "zyx-push-tap-test: no simulator ${sim:-named} here; run it on CI's Mac:" >&2
  echo "  gh workflow run ci.yml -R zyx-tw/app --ref \"\$(git branch --show-current)\" -f push_tap=true" >&2
  exit 2
fi
ask=$(mktemp -d)
payload="$ask/payload.apns"
printf '%s' '{"Simulator Target Bundle":"tw.zyx.app","aps":{"alert":{"title":"Kilo","body":"測試通知：點我"},"sound":"default","thread-id":"kilo"}}' > "$payload"
# The host side: one push for each file the test writes.
( while true; do
    for f in "$ask"/background "$ask"/cold; do
      [ -e "$f" ] || continue
      rm -f "$f"; sleep 1
      xcrun simctl push "$sim" tw.zyx.app "$payload" && echo "pushed for $(basename "$f")"
    done
    sleep 0.5
  done ) &
watcher=$!
trap 'kill $watcher 2>/dev/null; rm -rf "$ask"' EXIT
xcodegen generate --quiet
TEST_RUNNER_ZYX_PUSH_ASK="$ask" xcodebuild -project Zyx.xcodeproj -scheme ZyxUITests -destination "id=$sim" \
  -derivedDataPath "${ZYX_UITEST_DD:-$HOME/Library/Caches/zyx-ios-uitest}" test
