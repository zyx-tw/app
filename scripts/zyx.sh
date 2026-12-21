#!/bin/sh
# Builds and signs .build/dist/Kilo.app, Kilo on the Mac (bundle id tw.zyx.app). `scripts/zyx.sh install` also copies it to
# /Applications and opens it; `scripts/zyx.sh run` starts the build in place, and extra environment passes through.
# `--ad-hoc` (after install or run) signs ad hoc, for a build from source without our Developer ID: README, "Install
# without a Developer ID".
set -eu
cd "$(dirname "$0")/.."
mode=${1:-}
adhoc=
case "${2:-}" in
--ad-hoc) adhoc=1 ;;
"") ;;
*) echo "usage: scripts/zyx.sh [install|run] [--ad-hoc]" >&2; exit 2 ;;
esac
installed=/Applications/Kilo.app
# An ad hoc build never replaces one signed with Developer ID: that would drop its Screen Recording and Accessibility
# grants. Checked before the build, so nothing is built for nothing.
if [ -n "$adhoc" ] && [ "$mode" = install ] && [ -d "$installed" ] \
   && codesign -dvv "$installed" 2>&1 | grep -q '^Authority=Developer ID Application:'; then
  echo "$installed is signed with Developer ID; an ad hoc build does not replace it. Remove it first to switch." >&2
  exit 1
fi
version=$(cat version.txt)
build=$(git rev-list --count HEAD 2>/dev/null || echo 1)
args="-c release --product Zyx"
scripts/stamp.sh
swift build $args
bin=$(swift build $args --show-bin-path)

# Outside iCloud: its extended attributes break code signing.
app=.build/dist/Kilo.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/Zyx" "$app/Contents/MacOS/Kilo"
sed -e "s/__VERSION__/$version/" -e "s/__BUILD__/$build/" Resources/Zyx.plist > "$app/Contents/Info.plist"
# The zyx iPhone app's icon, the zyx mark, compiled for the Mac.
xcrun actool ZyxApp/AppIcon.icon --compile "$app/Contents/Resources" --platform macosx \
  --minimum-deployment-target 26.0 --app-icon AppIcon --include-all-app-icons \
  --output-partial-info-plist "$(mktemp -d)/icon.plist" >/dev/null
plutil -lint "$app/Contents/Info.plist" >/dev/null
if [ -n "$adhoc" ]; then SIGN_IDENTITY=- scripts/sign.sh "$app"; else scripts/sign.sh "$app"; fi
echo "$app: $version ($build)"

case "$mode" in
install)
  if [ -n "$adhoc" ]; then
    cat >&2 <<'NOTE'
Ad hoc signature: the system sees every build as a new app.
- After each install, macOS asks again for Screen Recording and Accessibility, the first time stick uses them.
- System Settings may still show the old grants as on, though they no longer match. Clear them once per update:
    tccutil reset ScreenCapture tw.zyx.app
    tccutil reset Accessibility tw.zyx.app
NOTE
  # Screen Recording and Accessibility belong to the signature's designated requirement: bundle id and team, with
  # Developer ID. Any other signature (ad hoc, Apple Development) is a new app to the system, and the person would
  # have to grant both again, so without --ad-hoc it never lands in /Applications.
  elif ! codesign -dvv "$app" 2>&1 | grep -q '^Authority=Developer ID Application:' \
     || ! codesign -dr - "$app" 2>&1 | grep -q 'designated => identifier "tw.zyx.app" and anchor apple generic'; then
    echo "$app is not signed with Developer ID as tw.zyx.app; not installed. Without it: scripts/zyx.sh install --ad-hoc" >&2
    exit 1
  fi
  # zyx.app was this app before it took the name Kilo; either holds port 9877 for stickd, so both stop. `-a`: an
  # install run through stickd is a child of the app, and pkill on macOS spares its own ancestors without it.
  pkill -a -f "zyx.app/Contents/MacOS/Zyx" || true
  pkill -a -f "Kilo.app/Contents/MacOS/Kilo" || true
  rm -rf /Applications/zyx.app "$installed"
  ditto "$app" "$installed"
  # A Dock item kept for zyx.app would point at nothing: it points at Kilo.app instead.
  if defaults export com.apple.dock - | grep -q 'file:///Applications/zyx.app/'; then
    defaults export com.apple.dock - | sed 's|file:///Applications/zyx.app/|file:///Applications/Kilo.app/|g' | defaults import com.apple.dock -
    killall Dock || true
  fi
  # In the background: an install never brings the app in front of the owner (AGENTS.md, Testing on the Mac).
  open -g "$installed"
  ;;
run)
  pkill -a -f "Kilo.app/Contents/MacOS/Kilo" || true
  "$app/Contents/MacOS/Kilo" >/dev/null 2>&1 &
  ;;
esac
