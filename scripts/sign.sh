#!/bin/sh
# Signs Kilo.app with the hardened runtime. `SIGN_IDENTITY=-` signs ad hoc, for a build without our Developer ID
# (`scripts/zyx.sh install --ad-hoc`): no timestamp, since only a certificate can carry one.
set -eu
app=$1
id=${SIGN_IDENTITY:-"Developer ID Application: YongXiang Zhan ([kilo/apple-mapkit-meta])"}
xattr -cr "$app"
if [ "$id" = - ]; then
  codesign --force --options runtime --sign - "$app"
else
  if ! security find-identity -v -p codesigning 2>/dev/null | grep -qF "\"$id\""; then
    echo "sign: no signing identity \"$id\" in the keychain." >&2
    echo "sign: to build and install without it, run: scripts/zyx.sh install --ad-hoc" >&2
    exit 1
  fi
  codesign --force --timestamp --options runtime --sign "$id" "$app"
fi
codesign --verify --strict "$app"
echo "$app: signed by $id"
