#!/usr/bin/env bash
# Build, sign and install zyx on the connected iPhone, then launch it (LAUNCH=0 skips the launch).
# SCHEME=Trip does the same for the trip app on its own.
# Signs with the App Store Connect API key in the keychain; Xcode needs no signed-in account.
set -euo pipefail
cd "$(dirname "$0")"
device=${DEVICE:-00008150-001939C81A08401C}
scheme=${SCHEME:-Zyx}
case $scheme in Trip) bundle=tw.zyx.trip ;; Kilo) bundle=tw.zyx.kilo ;; *) bundle=tw.zyx.app ;; esac
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
key="$work/AuthKey_4KFABSU3DP.p8"
security find-generic-password -s kilo/app-store-connect -w | base64 -d > "$key"
auth=(-allowProvisioningUpdates -allowProvisioningDeviceRegistration -authenticationKeyPath "$key" -authenticationKeyID 4KFABSU3DP -authenticationKeyIssuerID 4a0639be-4155-4032-9288-988394504474)
# trip.zyx.tw's read-only token, kept on the sandbox next to the server's test setup.
token=$(ssh sandbox cat p/zyx-tw/trip/kit/read-token)
printf 'TRIP_READ_TOKEN = %s\n' "$token" > Secrets.xcconfig
# The remote: this Mac's tailnet address and the token zyx made. Without them the build has no remote.
remote_token="$HOME/Library/Application Support/zyx/remote-token"
remote_host=$(/Applications/Tailscale.app/Contents/MacOS/Tailscale ip -4 2>/dev/null | head -1 || true)
if [ -n "$remote_host" ] && [ -f "$remote_token" ]; then
  printf 'REMOTE_HOST = %s\nREMOTE_TOKEN = %s\n' "$remote_host" "$(cat "$remote_token")" >> Secrets.xcconfig
fi
# kilo, the VM that runs Claude Code all day: its tailnet address and the token its zyx-remote made.
kilo_token=$(ssh -o ConnectTimeout=5 kilo cat .local/share/zyx/remote-token 2>/dev/null || true)
if [ -n "$kilo_token" ]; then
  printf 'KILO_HOST = 100.100.1.108\nKILO_TOKEN = %s\n' "$kilo_token" >> Secrets.xcconfig
fi
# The bundled trip, fetched at build time: a personal itinerary stays out of this public repo.
curl -fsS -H "Authorization: Bearer $token" "https://trip.zyx.tw/api/trips/${TRIP:-2027-tokyo}" -o ../Trip/Resources/sample-trip.json
xcodegen generate --quiet
# Build products stay out of iCloud: its extended attributes break code signing.
build="$HOME/Library/Caches/zyx-ios-build"
xcodebuild -project Zyx.xcodeproj -scheme "$scheme" -destination "id=$device" -derivedDataPath "$build" "${auth[@]}" -quiet build
xcrun devicectl device install app --device "$device" "$build/Build/Products/Debug-iphoneos/$scheme.app"
# LAUNCH=0 installs without opening the app, for when the person is using the phone.
if [ "${LAUNCH:-1}" = 1 ]; then xcrun devicectl device process launch --device "$device" "$bundle"; fi
