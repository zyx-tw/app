#!/bin/sh
# Writes the version (version.txt), the git commit and the build time into Sources/Stamp/stamp.gen.h, for
# `kilod --version` and Kilo.app's About. Run it before each `swift build` of kilod, kilo-tui or Kilo.app; the
# install and app scripts and CI run it themselves. A commit with changes not yet committed ends in "-dirty".
set -eu
cd "$(dirname "$0")/.."
version=$(cat version.txt)
commit=$(git rev-parse --short=12 HEAD 2>/dev/null || echo unknown)
# Package.resolved is left out: SwiftPM writes it again as it resolves, before any build.
changed=$(git status --porcelain --untracked-files=no -- . ':!Package.resolved' 2>/dev/null || true)
if [ "$commit" != unknown ] && [ -n "$changed" ]; then
  commit="$commit-dirty"
  printf 'stamp: not committed:\n%s\n' "$changed" >&2
fi
built=$(date -u +%Y-%m-%dT%H:%M:%SZ)
out=Sources/Stamp/stamp.gen.h
printf '#define STAMP_VERSION "%s"\n#define STAMP_COMMIT "%s"\n#define STAMP_BUILT "%s"\n' \
  "$version" "$commit" "$built" > "$out.new"
mv "$out.new" "$out"
# A build that ran before the header existed has no record of it: the source is touched, so it is read again.
touch Sources/Stamp/stamp.c
echo "stamp: $version $commit $built"
