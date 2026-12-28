#!/usr/bin/env bash
# Mount an external drive at /mnt/sanjaya (ext4, by UUID, nofail) and create /mnt/sanjaya/data.
# usage: sudo setup_storage.sh /dev/sda1 [--format]
set -euo pipefail

MNT=/mnt/sanjaya
dev="${1:-}"
fmt="${2:-}"
owner="${SUDO_USER:-pi}"

[[ $EUID -eq 0 ]] || { echo "run with sudo" >&2; exit 1; }
if [[ ! -b $dev ]]; then
  echo "usage: sudo $0 /dev/sdXN [--format]" >&2
  lsblk -o NAME,SIZE,FSTYPE,LABEL,MODEL,MOUNTPOINTS
  exit 1
fi

fstype="$(lsblk -no FSTYPE "$dev")"
if [[ $fstype != ext4 ]]; then
  [[ $fmt == --format ]] || { echo "$dev is '${fstype:-empty}', not ext4. Re-run with --format to ERASE it." >&2; exit 1; }
  lsblk -o NAME,SIZE,FSTYPE,LABEL,MODEL "$dev"
  read -rp "ERASE $dev? type the device path to confirm: " answer
  [[ $answer == "$dev" ]] || { echo "aborted" >&2; exit 1; }
  umount "$dev" 2>/dev/null || true
  mkfs.ext4 -F -m 1 -L SANJAYA "$dev"
fi

uuid="$(blkid -s UUID -o value "$dev")"
mkdir -p "$MNT"
grep -v " $MNT " /etc/fstab > /etc/fstab.new || true
echo "UUID=$uuid $MNT ext4 defaults,noatime,nofail,x-systemd.device-timeout=5 0 2" >> /etc/fstab.new
mv /etc/fstab.new /etc/fstab
systemctl daemon-reload
mountpoint -q "$MNT" || mount "$MNT"
mkdir -p "$MNT/data"
chown -R "$owner:$owner" "$MNT/data"
chmod 0777 "$MNT/data"
df -h "$MNT"
