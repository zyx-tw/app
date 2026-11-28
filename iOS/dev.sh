#!/usr/bin/env bash
# Build, sign and install zyx on the connected iPhone, then launch it.
# Signs with the App Store Connect API key in the keychain; Xcode needs no signed-in account.
set -euo pipefail
cd "$(dirname "$0")"
device=${DEVICE:-00008150-001939C81A08401C}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
key="$work/AuthKey_4KFABSU3DP.p8"
security find-generic-password -s kilo/app-store-connect -w | base64 -d > "$key"
auth=(-allowProvisioningUpdates -allowProvisioningDeviceRegistration -authenticationKeyPath "$key" -authenticationKeyID 4KFABSU3DP -authenticationKeyIssuerID 4a0639be-4155-4032-9288-988394504474)
# trip.zyx.tw's read-only token, kept on the sandbox next to the server's test setup.
token=$(ssh sandbox cat p/zyx-tw/trip/kit/read-token)
printf 'TRIP_READ_TOKEN = %s\n' "$token" > Secrets.xcconfig
# The bundled trip, fetched at build time: a personal itinerary stays out of this public repo.
curl -fsS -H "Authorization: Bearer $token" "https://trip.zyx.tw/api/trips/${TRIP:-2027-tokyo}" -o ../Trip/Resources/sample-trip.json
xcodegen generate --quiet
# Build products stay out of iCloud: its extended attributes break code signing.
build="$HOME/Library/Caches/zyx-ios-build"
xcodebuild -project Zyx.xcodeproj -scheme Zyx -destination "id=$device" -derivedDataPath "$build" "${auth[@]}" -quiet build
xcrun devicectl device install app --device "$device" "$build/Build/Products/Debug-iphoneos/Zyx.app"
xcrun devicectl device process launch --device "$device" tw.zyx.app
