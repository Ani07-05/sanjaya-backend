#!/usr/bin/env bash
# Run on the Pi from the synced repo: sudo ./scripts/install.sh
set -euo pipefail

[[ $EUID -eq 0 ]] || { echo "run with sudo" >&2; exit 1; }
src="$(cd "$(dirname "$0")/.." && pwd)"
dst=/opt/sanjaya

apt-get update
apt-get install -y aircrack-ng iw rfkill sqlite3 bluez python3-venv rsync

mkdir -p "$dst"
rsync -a --delete "$src/capture" "$src/scripts" "$dst/"
chmod +x "$dst"/scripts/*.sh

[[ -d $dst/venv ]] || python3 -m venv "$dst/venv"
"$dst/venv/bin/pip" install --quiet bleak

[[ -f /etc/default/sanjaya ]] || cat > /etc/default/sanjaya <<'CONF'
SANJAYA_IFACE=wlan1
SANJAYA_BAND=bg
CONF

install -m 0644 "$src"/systemd/*.service /etc/systemd/system/
ln -sf "$dst/scripts/status.sh" /usr/local/bin/sanjaya-status
ln -sf "$dst/scripts/check.sh" /usr/local/bin/sanjaya-check
systemctl daemon-reload
systemctl enable --now sanjaya-prepare.service sanjaya-wifi.service sanjaya-ble.service
sleep 3
sanjaya-status
