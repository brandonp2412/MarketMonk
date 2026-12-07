#!/usr/bin/env bash
# Install the MarketMonk IBKR bridge on Pi. Run by deploy/app.sh as root.
set -euo pipefail

stage=${1:?stage directory required}
bin=/opt/market-monk-ibkr/market-monk-ibkr-flex
units=(market-monk-ibkr.service market-monk-ibkr-bot.service)

install -o root -g market-monk-ibkr -m 0750 "$stage/${bin##*/}" "$bin.new"
if [[ -e $bin ]]; then
  cp -a "$bin" "$bin.previous"
fi
mv -f "$bin.new" "$bin"

# A crash loop shows up as an inactive unit or a new main PID.
healthy() {
  local unit pids=()
  systemctl restart "${units[@]}" || return 1
  for unit in "${units[@]}"; do pids+=("$(systemctl show "$unit" -p MainPID --value)"); done
  sleep 20
  for unit in "${units[@]}"; do
    systemctl is-active --quiet "$unit" || return 1
    [[ $(systemctl show "$unit" -p MainPID --value) == "${pids[0]}" ]] || return 1
    pids=("${pids[@]:1}")
  done
}

if ! healthy; then
  echo "New binary is unhealthy; rolling back." >&2
  journalctl -u "${units[0]}" -n 40 --no-pager >&2 || true
  if [[ -e $bin.previous ]]; then
    mv -f "$bin.previous" "$bin"
    systemctl restart "${units[@]}"
  fi
  exit 1
fi
echo "Installed $bin"
