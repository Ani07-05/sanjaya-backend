#!/usr/bin/env bash
# Join the Pi's built-in radio (wlan0) to a WiFi network. Leaves the ALFA card (wlan1) alone.
# Higher PRIORITY wins when several saved networks are in range (default 10).
set -euo pipefail

IFACE="${IFACE:-wlan0}"
COUNTRY="${COUNTRY:-IN}"
PRIORITY="${PRIORITY:-10}"

[[ $EUID -eq 0 ]] || { echo "run with sudo" >&2; exit 1; }
command -v nmcli >/dev/null || { echo "NetworkManager (nmcli) not found" >&2; exit 1; }
ip link show "$IFACE" >/dev/null 2>&1 || { echo "$IFACE not found" >&2; exit 1; }
if iw dev "$IFACE" info 2>/dev/null | grep -q 'type monitor'; then
  echo "$IFACE is in monitor mode, refusing" >&2
  exit 1
fi

read -rp "SSID: " ssid
read -rsp "Password (empty for open network): " pass
echo

if command -v raspi-config >/dev/null; then
  raspi-config nonint do_wifi_country "$COUNTRY"
else
  iw reg set "$COUNTRY"
fi
rfkill unblock wifi
nmcli radio wifi on
nmcli dev set "$IFACE" managed yes
nmcli dev wifi rescan ifname "$IFACE" || true
sleep 4

args=(dev wifi connect "$ssid" ifname "$IFACE")
[[ -n $pass ]] && args+=(password "$pass")
nmcli "${args[@]}"
nmcli connection modify "$ssid" connection.autoconnect yes connection.autoconnect-priority "$PRIORITY"

echo
ip -4 -br addr show "$IFACE"
echo "ssh pi@$(hostname).local from a machine on the same network"
