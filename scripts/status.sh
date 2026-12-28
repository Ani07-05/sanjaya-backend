#!/usr/bin/env bash
# Quick health check: services, radios, storage, db counts, clock, power.
[[ -r /run/sanjaya/env ]] && . /run/sanjaya/env
db="${SANJAYA_DB:-/home/pi/sanjaya-data/sanjaya.db}"

echo "== services"
for s in sanjaya-prepare sanjaya-wifi sanjaya-ble; do
  printf '%-18s %s\n' "$s" "$(systemctl is-active $s)"
done

echo "== network"
nmcli -t -f DEVICE,TYPE,STATE,CONNECTION dev | grep -v '^lo'
ip -4 -br addr | grep -v '^lo'
iw dev 2>/dev/null | awk '/Interface/{i=$2} /type/{print i, $2}'

echo "== storage"
if mountpoint -q /mnt/sanjaya; then df -h /mnt/sanjaya | tail -1; else echo "external drive NOT mounted (using SD fallback)"; fi
echo "db: $db"

echo "== data"
if [[ -f $db ]]; then
  ls -lh "$db" | awk '{print $5, $6, $7, $8}'
  for t in aps stations ble_devices; do
    printf '%-12s %s\n' "$t" "$(sqlite3 "$db" "select count(*) from $t" 2>/dev/null || echo n/a)"
  done
  printf '%-12s %s\n' "last wifi" "$(sqlite3 "$db" 'select max(last_seen) from stations' 2>/dev/null)"
  printf '%-12s %s\n' "last ble" "$(sqlite3 "$db" 'select max(last_seen) from ble_devices' 2>/dev/null)"
else
  echo "no db yet"
fi

echo "== clock"
date
timedatectl show -p NTPSynchronized --value | sed 's/^/ntp synced: /'

echo "== power"
command -v vcgencmd >/dev/null && { vcgencmd measure_temp; vcgencmd get_throttled; }
echo "(throttled=0x0 is healthy, bit 0 = undervoltage now, bit 16 = undervoltage since boot)"
