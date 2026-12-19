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
# The host side, for each file a test writes (`ZyxUITestCase.askHost`): a push for `background` and `cold`; the sample
# kept on in the app's defaults for a launch with no arguments (`sample-on`, `sample-off`); a document in Files'
# On My iPhone (`report-file`). Each but a push answers `<name>.done`.
defaults=(xcrun simctl spawn "$sim" defaults)
( while true; do
    for f in "$ask"/background "$ask"/cold; do
      [ -e "$f" ] || continue
      rm -f "$f"; sleep 1
      xcrun simctl push "$sim" tw.zyx.app "$payload" && echo "pushed for $(basename "$f")"
    done
    if [ -e "$ask/sample-on" ]; then
      rm -f "$ask/sample-on"
      "${defaults[@]}" write tw.zyx.app remoteSample -bool YES
      "${defaults[@]}" write tw.zyx.app remoteSampleLate -float 8
      touch "$ask/sample-on.done"; echo "sample on"
    fi
    if [ -e "$ask/sample-off" ]; then
      rm -f "$ask/sample-off"
      "${defaults[@]}" delete tw.zyx.app remoteSample || true
      "${defaults[@]}" delete tw.zyx.app remoteSampleLate || true
      touch "$ask/sample-off.done"; echo "sample off"
    fi
    if [ -e "$ask/report-file" ]; then
      rm -f "$ask/report-file"
      # The app group's folder, found by its metadata when Files does not name it.
      store=$(xcrun simctl get_app_container "$sim" com.apple.DocumentsApp groups 2>/dev/null |
        awk '$1 == "group.com.apple.FileProvider.LocalStorage" { print $2 }')
      [ -n "$store" ] || store=$(dirname "$(grep -l group.com.apple.FileProvider.LocalStorage \
        ~/Library/Developer/CoreSimulator/Devices/"$sim"/data/Containers/Shared/AppGroup/*/.com.apple.mobile_container_manager.metadata.plist \
        2>/dev/null | head -1)")
      if [ -n "$store" ] && [ "$store" != . ]; then
        mkdir -p "$store/File Provider Storage"
        printf 'test: a made-up report\n' > "$store/File Provider Storage/report.docx"
        touch "$ask/report-file.done"; echo "report.docx in Files"
      fi
    fi
    sleep 0.5
  done ) &
watcher=$!
# Keep the status: bash 3.2 left a failed expansion's exit as the trap's 0.
trap 'status=$?; kill $watcher 2>/dev/null; rm -rf "$ask"; exit $status' EXIT
xcodegen generate --quiet
# ZYX_UITEST_ONLY: tests to run, as `Class` or `Class/testName`, apart by spaces (all of them when empty).
# ZYX_UITEST_RESULT: where to keep the result bundle, with each failure's screenshot and element tree.
# An empty array is unbound to the Mac's bash 3.2 under `set -u`, hence ${a[@]+"${a[@]}"}.
only=()
for t in ${ZYX_UITEST_ONLY:-}; do only+=("-only-testing:ZyxUITests/$t"); done
result=()
[ -n "${ZYX_UITEST_RESULT:-}" ] && result=(-resultBundlePath "$ZYX_UITEST_RESULT")
TEST_RUNNER_ZYX_PUSH_ASK="$ask" xcodebuild -project Zyx.xcodeproj -scheme ZyxUITests -destination "id=$sim" \
  -derivedDataPath "${ZYX_UITEST_DD:-$HOME/Library/Caches/zyx-ios-uitest}" ${result[@]+"${result[@]}"} ${only[@]+"${only[@]}"} test
