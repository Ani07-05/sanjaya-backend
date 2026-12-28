#!/usr/bin/env bash
set -euo pipefail

MNT=/mnt/sanjaya
FALLBACK=/home/pi/sanjaya-data
[[ -f /etc/default/sanjaya ]] && . /etc/default/sanjaya

if mountpoint -q "$MNT" && [[ -w "$MNT/data" ]]; then
  dir="$MNT/data"
else
  echo "external drive not mounted at $MNT, falling back to $FALLBACK" >&2
  mkdir -p "$FALLBACK"
  chmod 0777 "$FALLBACK"
  dir="$FALLBACK"
fi

mkdir -p /run/sanjaya
cat > /run/sanjaya/env <<ENV
SANJAYA_DB=$dir/sanjaya.db
SANJAYA_IFACE=${SANJAYA_IFACE:-wlan1}
SANJAYA_BAND=${SANJAYA_BAND:-bg}
ENV
echo "data dir: $dir"
