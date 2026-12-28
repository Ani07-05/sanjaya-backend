#!/usr/bin/env bash
set -euo pipefail

iface="${SANJAYA_IFACE:-wlan1}"

if ! ip link show "$iface" >/dev/null 2>&1; then
  echo "$iface not found, is the ALFA card plugged in?" >&2
  exit 1
fi

rfkill unblock wifi
command -v nmcli >/dev/null && nmcli dev set "$iface" managed no || true
ip link set "$iface" down
iw dev "$iface" set type monitor
ip link set "$iface" up
