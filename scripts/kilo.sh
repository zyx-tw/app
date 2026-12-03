#!/bin/sh
# Builds and signs .build/dist/kilo.app, kilo on the Mac. `scripts/kilo.sh install` also copies it to
# /Applications and opens it; `scripts/kilo.sh run` starts the build in place, and extra environment passes through.
set -eu
cd "$(dirname "$0")/.."
version=$(cat version.txt)
build=$(git rev-list --count HEAD 2>/dev/null || echo 1)
args="-c release --product Kilo"
swift build $args
bin=$(swift build $args --show-bin-path)

# Outside iCloud: its extended attributes break code signing.
app=.build/dist/kilo.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/Kilo" "$app/Contents/MacOS/Kilo"
sed -e "s/__VERSION__/$version/" -e "s/__BUILD__/$build/" Resources/Kilo.plist > "$app/Contents/Info.plist"
# The phone app's icon, the word kilo, compiled for the Mac.
xcrun actool KiloApp/AppIcon.icon --compile "$app/Contents/Resources" --platform macosx \
  --minimum-deployment-target 26.0 --app-icon AppIcon --include-all-app-icons \
  --output-partial-info-plist "$(mktemp -d)/icon.plist" >/dev/null
plutil -lint "$app/Contents/Info.plist" >/dev/null
scripts/sign.sh "$app"
echo "$app: $version ($build)"

case "${1:-}" in
install)
  pkill -f "kilo.app/Contents/MacOS/Kilo" || true
  rm -rf /Applications/kilo.app
  ditto "$app" /Applications/kilo.app
  open /Applications/kilo.app
  ;;
run)
  pkill -f "kilo.app/Contents/MacOS/Kilo" || true
  "$app/Contents/MacOS/Kilo" >/dev/null 2>&1 &
  ;;
esac
