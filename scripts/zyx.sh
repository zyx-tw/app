#!/bin/sh
# Builds and signs .build/dist/zyx.app, zyx on the Mac. `scripts/zyx.sh install` also copies it to
# /Applications and opens it; `scripts/zyx.sh run` starts the build in place, and extra environment passes through.
set -eu
cd "$(dirname "$0")/.."
version=$(cat version.txt)
build=$(git rev-list --count HEAD 2>/dev/null || echo 1)
args="-c release --product Zyx"
swift build $args
bin=$(swift build $args --show-bin-path)

# Outside iCloud: its extended attributes break code signing.
app=.build/dist/zyx.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/Zyx" "$app/Contents/MacOS/Zyx"
sed -e "s/__VERSION__/$version/" -e "s/__BUILD__/$build/" Resources/Zyx.plist > "$app/Contents/Info.plist"
# The zyx iPhone app's icon, the zyx mark, compiled for the Mac.
xcrun actool ZyxApp/AppIcon.icon --compile "$app/Contents/Resources" --platform macosx \
  --minimum-deployment-target 26.0 --app-icon AppIcon --include-all-app-icons \
  --output-partial-info-plist "$(mktemp -d)/icon.plist" >/dev/null
plutil -lint "$app/Contents/Info.plist" >/dev/null
scripts/sign.sh "$app"
echo "$app: $version ($build)"

case "${1:-}" in
install)
  pkill -f "zyx.app/Contents/MacOS/Zyx" || true
  # kilo.app was this app before it became zyx: it holds port 9877 for stickd, so it goes.
  pkill -f "kilo.app/Contents/MacOS/Kilo" || true
  rm -rf /Applications/kilo.app /Applications/zyx.app
  ditto "$app" /Applications/zyx.app
  open /Applications/zyx.app
  ;;
run)
  pkill -f "zyx.app/Contents/MacOS/Zyx" || true
  "$app/Contents/MacOS/Zyx" >/dev/null 2>&1 &
  ;;
esac
