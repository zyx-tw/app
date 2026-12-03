#!/usr/bin/env bash
# Archives a scheme (Trip by default) and uploads it to TestFlight with the App Store Connect
# API key in the keychain (kilo/app-store-connect). The build number goes up by itself.
set -euo pipefail
cd "$(dirname "$0")"
scheme=${SCHEME:-Trip}
team=$(grep -m1 'DEVELOPMENT_TEAM:' project.yml | awk '{print $2}')
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
key="$work/AuthKey_4KFABSU3DP.p8"
# The key from the environment (secret-mod run), else from the keychain.
if [ -n "${APP_STORE_CONNECT:-}" ]; then printf %s "$APP_STORE_CONNECT" | base64 -d > "$key"
else security find-generic-password -s kilo/app-store-connect -w | base64 -d > "$key"; fi
auth=(-allowProvisioningUpdates -authenticationKeyPath "$key" -authenticationKeyID 4KFABSU3DP -authenticationKeyIssuerID 4a0639be-4155-4032-9288-988394504474)
cat > "$work/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>method</key><string>app-store-connect</string>
<key>destination</key><string>upload</string>
<key>teamID</key><string>$team</string>
<key>signingStyle</key><string>automatic</string>
<key>manageAppVersionAndBuildNumber</key><true/>
</dict></plist>
PLIST
# Kilo's targets name Secrets.xcconfig, which dev.sh writes; a fresh clone has none.
[ -f Secrets.xcconfig ] || touch Secrets.xcconfig
xcodegen generate --quiet
# SemVer from the repo root, the same number kilo.app on the Mac reads.
version=$(cat ../version.txt)
xcodebuild -project Zyx.xcodeproj -scheme "$scheme" MARKETING_VERSION="$version" -configuration Release -destination 'generic/platform=iOS' \
  -archivePath "$work/app.xcarchive" -derivedDataPath ~/Library/Caches/zyx-ios-build/archive archive "${auth[@]}" -quiet
[ -n "${ARCHIVE_ONLY:-}" ] && { cp -R "$work/app.xcarchive" "$ARCHIVE_ONLY"; exit 0; }
xcodebuild -exportArchive -archivePath "$work/app.xcarchive" -exportOptionsPlist "$work/ExportOptions.plist" -exportPath "$work/export" "${auth[@]}"
