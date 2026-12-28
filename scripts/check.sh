#!/usr/bin/env bash
# Pre-flight check: is every radio, service and data path working?
# Exit 0 when nothing FAILed (WARNs are allowed), 1 otherwise. Run on the Pi, no sudo needed.
fails=0
warns=0

if [[ -t 1 ]]; then GRN=$'\e[32m'; YEL=$'\e[33m'; RED=$'\e[31m'; RST=$'\e[0m'; else GRN=; YEL=; RED=; RST=; fi
ok()   { printf '  %s[ OK ]%s %s\n' "$GRN" "$RST" "$1"; }
warn() { printf '  %s[WARN]%s %s\n' "$YEL" "$RST" "$1"; warns=$((warns + 1)); }
fail() { printf '  %s[FAIL]%s %s\n' "$RED" "$RST" "$1"; fails=$((fails + 1)); }
info() { printf '         %s\n' "$1"; }
section() { printf '\n== %s\n' "$1"; }

[[ -f /etc/default/sanjaya ]] && . /etc/default/sanjaya
[[ -r /run/sanjaya/env ]] && . /run/sanjaya/env
cap="${SANJAYA_IFACE:-wlan1}"
db="${SANJAYA_DB:-/home/pi/sanjaya-data/sanjaya.db}"

section "power and temperature"
if command -v vcgencmd >/dev/null; then
  thr="$(vcgencmd get_throttled | cut -d= -f2)"
  bits=$((thr))
  if (( bits == 0 )); then
    ok "no throttling ($thr)"
  elif (( bits & 0x1 )); then
    fail "undervoltage right now ($thr): weak PSU or cable"
  elif (( bits & 0x2 )); then
    fail "ARM frequency capped ($thr)"
  else
    warn "throttled since boot ($thr, bit 16 = undervoltage happened earlier)"
  fi
  temp="$(vcgencmd measure_temp | sed "s/temp=//; s/'C//")"
  if (( ${temp%.*} >= 80 )); then fail "CPU ${temp}C, too hot"; else ok "CPU ${temp}C"; fi
else
  warn "vcgencmd not found, cannot read power state"
fi

section "USB hardware"
if lsusb | grep -q '0cf3:9271'; then ok "ALFA AR9271 WiFi adapter on USB"; else fail "ALFA AR9271 not on USB (plug it in, try another port)"; fi
if lsusb | grep -q '1915:522a'; then ok "nRF BLE sniffer on USB"; else warn "nRF BLE sniffer not on USB (capture does not use it)"; fi

section "capture radio ($cap)"
if ! ip link show "$cap" >/dev/null 2>&1; then
  fail "$cap does not exist"
else
  mode="$(iw dev "$cap" info 2>/dev/null | awk '/type/{print $2}')"
  if [[ $mode == monitor ]]; then ok "$cap in monitor mode"; else fail "$cap mode is '${mode:-unknown}', expected monitor (check sanjaya-wifi)"; fi
  if ip link show "$cap" | grep -Eq '<([^>]*,)?UP(,[^>]*)?>'; then ok "$cap is up"; else fail "$cap is down"; fi
fi

section "WiFi client (wlan0)"
if ! ip link show wlan0 >/dev/null 2>&1; then
  fail "wlan0 does not exist"
else
  ssid="$(nmcli -t -f DEVICE,STATE,CONNECTION dev | awk -F: '$1=="wlan0" && $2=="connected"{print $3}')"
  ip4="$(ip -4 -br addr show wlan0 | awk '{print $3}')"
  if [[ -n $ssid && -n $ip4 ]]; then
    ok "wlan0 joined '$ssid' as $ip4"
    sig="$(nmcli -t -f IN-USE,SIGNAL dev wifi list ifname wlan0 2>/dev/null | awk -F: '$1=="*"{print $2}')"
    [[ -n $sig ]] && info "signal ${sig}%"
    gw="$(ip route show dev wlan0 default 2>/dev/null | awk '{print $3; exit}')"
    if [[ -n $gw ]] && ping -c 2 -W 2 -I wlan0 "$gw" >/dev/null 2>&1; then ok "gateway $gw reachable"; else warn "gateway not reachable"; fi
    if ping -c 2 -W 3 -I wlan0 1.1.1.1 >/dev/null 2>&1; then ok "internet reachable"; else warn "no internet (hotspot data off, or router has no uplink)"; fi
  else
    warn "wlan0 not connected (normal in the car with no hotspot)"
  fi
  info "saved WiFi networks (higher priority wins):"
  nmcli -t -f NAME,TYPE,AUTOCONNECT-PRIORITY connection show | awk -F: '$2 ~ /wireless/ {printf "           %s (priority %s)\n", $1, $3}'
fi

section "bluetooth"
if systemctl is-active --quiet bluetooth; then ok "bluetooth service active"; else fail "bluetooth service not active"; fi
if [[ -d /sys/class/bluetooth/hci0 ]]; then ok "hci0 adapter present"; else fail "no hci0 adapter"; fi
if rfkill list bluetooth 2>/dev/null | grep -q 'Soft blocked: yes\|Hard blocked: yes'; then fail "bluetooth is rfkill-blocked"; else ok "bluetooth not blocked"; fi

section "storage"
if mountpoint -q /mnt/sanjaya; then
  ok "external drive mounted: $(df -h /mnt/sanjaya | awk 'NR==2{print $4" free of "$2}')"
else
  ok "no external drive, using SD card: $(df -h / | awk 'NR==2{print $4" free of "$2}')"
fi
dir="$(dirname "$db")"
if [[ -w $dir ]]; then ok "data dir writable: $dir"; else fail "data dir not writable: $dir"; fi
free_mb="$(df -Pm "$dir" 2>/dev/null | awk 'NR==2{print $4}')"
if [[ -n $free_mb ]] && (( free_mb < 1024 )); then warn "under 1 GB free"; fi

section "services"
for s in sanjaya-prepare sanjaya-wifi sanjaya-ble; do
  if systemctl is-active --quiet "$s"; then ok "$s active"; else fail "$s $(systemctl is-active "$s") (sudo journalctl -u $s -n 30)"; fi
  systemctl is-enabled --quiet "$s" || warn "$s not enabled at boot"
done
if pgrep -x airodump-ng >/dev/null; then ok "airodump-ng running"; else fail "airodump-ng not running"; fi
if /opt/sanjaya/venv/bin/python -c 'import bleak' 2>/dev/null; then ok "bleak installed"; else fail "bleak missing from /opt/sanjaya/venv"; fi

section "live data ($db)"
if [[ ! -f $db ]]; then
  fail "database does not exist yet"
else
  age() {
    sqlite3 "$db" "SELECT CAST(strftime('%s','now','localtime') - strftime('%s', replace(max(last_seen),'T',' ')) AS INTEGER) FROM $1" 2>/dev/null
  }
  for t in aps stations ble_devices; do
    n="$(sqlite3 "$db" "SELECT count(*) FROM $t" 2>/dev/null)"
    a="$(age "$t")"
    if [[ -z $n ]]; then fail "$t table missing"; continue; fi
    if (( n == 0 )); then warn "$t empty"; continue; fi
    if [[ -n $a ]] && (( a <= 30 )); then ok "$t: $n rows, newest ${a}s ago"; else warn "$t: $n rows, newest ${a:-?}s ago (nothing new in range, or capture stalled)"; fi
  done
fi

section "clock"
if [[ "$(timedatectl show -p NTPSynchronized --value)" == yes ]]; then ok "clock synced by NTP: $(date)"; else warn "clock not NTP-synced, timestamps may be off: $(date)"; fi
if (( $(date +%Y) < 2025 )); then fail "system year is $(date +%Y), clock is wrong"; fi

printf '\n'
if (( fails > 0 )); then
  printf '%sRESULT: %d FAIL, %d WARN. Not ready.%s\n' "$RED" "$fails" "$warns" "$RST"
  exit 1
fi
printf '%sRESULT: ready. %d warning(s).%s\n' "$GRN" "$warns" "$RST"
