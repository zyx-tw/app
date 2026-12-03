#!/bin/bash
# Builds kilod on kilo and installs it as kilo.service, in place of the older zyx-remote.service.
# Run on kilo from the repository: scripts/kilo-install.sh. Restarting stops every session; the tabs come back.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release --product kilod -j 3
install -m 755 .build/release/kilod ~/.local/bin/kilod.new
mv ~/.local/bin/kilod.new ~/.local/bin/kilod
sudo install -m 644 scripts/kilo.service /etc/systemd/system/kilo.service

old=~/.local/share/zyx
if systemctl list-unit-files zyx-remote.service >/dev/null 2>&1 && [ -f /etc/systemd/system/zyx-remote.service ]; then
  # The tabs to start from: what zyx-remote runs now. What was picked for each conversation comes along.
  sudo install -d -m 700 -o "$USER" -g "$USER" /var/lib/kilo
  if [ ! -f /var/lib/kilo/tabs.json ]; then
    now=$(date +%s%3N)
    ids=$(ps -eo args | grep -oE -- '--(resume|session-id) [0-9a-f-]{36}' | awk '{print $2}' | sort -u || true)
    printf '%s\n' $ids | jq -R --argjson now "$now" 'select(length > 0) | {id: ., opened: $now}' | jq -s . > /var/lib/kilo/tabs.json
  fi
  [ -f "$old/picked.json" ] && [ ! -f /var/lib/kilo/picked.json ] && cp "$old/picked.json" /var/lib/kilo/picked.json
  sudo systemctl disable --now zyx-remote.service
  sudo rm /etc/systemd/system/zyx-remote.service
  rm -f ~/.local/bin/zyx-remote "$old/attach.sock" "$old/closed.json" "$old/picked.json"
fi
sudo systemctl daemon-reload
sudo systemctl enable kilo.service
sudo systemctl restart kilo.service
systemctl --no-pager --lines=5 status kilo.service
