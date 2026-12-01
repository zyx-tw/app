#!/bin/sh
# Builds Desk into .build/dist/Desk.app and starts it. The bundle gives it an identity, which notices need.
# Environment passes through, e.g.
#   ZYX_DESK_HOST=sandbox scripts/desk-run.sh
set -eu
cd "$(dirname "$0")/.."
swift build --product Desk
bin=$(swift build --show-bin-path)
app=.build/dist/Desk.app
mkdir -p "$app/Contents/MacOS"
cp "$bin/Desk" "$app/Contents/MacOS/Desk"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleExecutable</key><string>Desk</string>
	<key>CFBundleIdentifier</key><string>tw.zyx.desk</string>
	<key>CFBundleName</key><string>Desk</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>CFBundleShortVersionString</key><string>$(cat version.txt)</string>
	<key>LSMinimumSystemVersion</key><string>26.0</string>
	<key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
codesign --force --sign - "$app" >/dev/null 2>&1
pkill -x Desk || true
"$app/Contents/MacOS/Desk" >/tmp/desk.log 2>&1 &
