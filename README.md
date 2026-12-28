# sanjaya-backend

Raspberry Pi field sensor. Passively logs nearby WiFi access points, WiFi client devices (with the SSIDs they probe for) and BLE devices into SQLite. Built for drive tests: power the box in a car, it starts capturing on boot and writes to an external drive. No laptop needed while driving.

## Hardware and data flow

```mermaid
flowchart LR
    PSU["Power supply<br/>(car 12V to 5V PSU)"] --> PI
    subgraph BOX["Sensor box"]
        PI["Raspberry Pi<br/>Debian 13 trixie"]
        ALFA["ALFA AR9271<br/>wlan1, monitor mode"]
        BLE["Onboard Bluetooth<br/>hci0"]
        DRIVE[("External drive<br/>/mnt/sanjaya/data/sanjaya.db")]
        SD[("SD card fallback<br/>~/sanjaya-data/sanjaya.db")]
        WLAN0["Built-in WiFi<br/>wlan0, client mode"]
    end
    ALFA -->|"airodump-ng CSV every 2s"| AIR["sanjaya-wifi.service<br/>capture/see_air.py"]
    BLE -->|"bleak advertisements"| BLES["sanjaya-ble.service<br/>capture/see_ble.py"]
    AIR -->|"aps, stations"| DRIVE
    BLES -->|"ble_devices"| DRIVE
    AIR -.->|"drive missing"| SD
    BLES -.->|"drive missing"| SD
    WLAN0 <-->|"SSH, rsync, NTP"| LAN["Home / office WiFi<br/>or phone hotspot"]
    LAN <--> MAC["Mac"]
```

Two radios, two jobs. `wlan0` (built-in) joins your WiFi so you can SSH in. `wlan1` (ALFA, AR9271, 2.4 GHz only) is dedicated to capture and never connects to anything. Do not point `setup_wifi.sh` at `wlan1`.

## Repo layout

| Path | What |
|------|------|
| `capture/see_air.py` | airodump-ng wrapper. Fills `aps`, `stations`, view `station_view` |
| `capture/see_ble.py` | bleak scanner. Fills `ble_devices` |
| `scripts/setup_wifi.sh` | Join `wlan0` to a WiFi network (NetworkManager) |
| `scripts/setup_storage.sh` | Mount external drive at `/mnt/sanjaya` |
| `scripts/install.sh` | Install packages, venv, systemd services |
| `scripts/resolve_storage.sh` | Boot step: pick drive or SD for the db |
| `scripts/monitor_mode.sh` | Boot step: put `wlan1` in monitor mode |
| `scripts/status.sh` | Health check, installed as `sanjaya-status` |
| `systemd/` | `sanjaya-prepare`, `sanjaya-wifi`, `sanjaya-ble` units |

## Setup

The Pi is currently reached over Ethernet (`pi@192.168.2.2`, Mac Internet Sharing). Do steps 1 to 3 once on the bench, then the Ethernet cable can go.

### 1. Copy the repo to the Pi (from the Mac)

The Pi has no GitHub credentials, so push files from the Mac:

```bash
rsync -av --exclude .git ~/Projects/sanjaya-backend/ pi@192.168.2.2:~/sanjaya-backend/
```

### 2. Join WiFi (on the Pi)

```bash
ssh pi@192.168.2.2
cd ~/sanjaya-backend
sudo ./scripts/setup_wifi.sh
```

It asks for the SSID and password (typed, never stored in git). Defaults: interface `wlan0`, country `IN`. Override with `COUNTRY=US sudo -E ./scripts/setup_wifi.sh`. It marks the connection autoconnect, so the Pi rejoins on every boot.

Check it:

```bash
ip -4 -br addr show wlan0        # should show an IP
ping -c 3 -I wlan0 1.1.1.1
```

Unplug Ethernet. On the Mac, join the same WiFi and reconnect:

```bash
ssh pi@sanjaya-pi.local          # or ssh pi@<wlan0 IP>
```

Add a phone hotspot as a second network later by running the script again with that SSID. Re-run it any time to add more networks.

### 3. External drive (on the Pi)

Plug the drive in. Use a powered USB hub or a drive with its own supply if it is a spinning HDD, the Pi cannot power one reliably. Find it:

```bash
lsblk -f
```

If it is already ext4:

```bash
sudo ./scripts/setup_storage.sh /dev/sda1
```

If it is NTFS/exFAT/FAT (SQLite is not safe there, so ext4 is required). This ERASES the drive and asks you to type the device path to confirm:

```bash
sudo ./scripts/setup_storage.sh /dev/sda1 --format
```

It mounts by UUID with `nofail`, so the Pi still boots if the drive is absent. The database lives at `/mnt/sanjaya/data/sanjaya.db`.

### 4. Install and start capture (on the Pi)

```bash
sudo ./scripts/install.sh
```

This installs `aircrack-ng`, `bleak` (in `/opt/sanjaya/venv`), copies code to `/opt/sanjaya`, and enables three services that start on every boot. Settings live in `/etc/default/sanjaya` (`SANJAYA_IFACE`, `SANJAYA_BAND`).

### 5. Verify

```bash
sanjaya-status
```

Healthy output: all three services `active`, `wlan1 monitor`, drive mounted, `aps` / `stations` / `ble_devices` counts growing when you run it again 30 seconds later, `throttled=0x0`.

Live logs:

```bash
sudo journalctl -u sanjaya-wifi -u sanjaya-ble -f
```

## Drive test checklist

1. Join WiFi at home or the office. Wait until `sanjaya-status` says `ntp synced: yes`. The Pi has **no real-time clock**: with no network in the car, timestamps resume from the last saved time. Syncing right before leaving keeps them close. A phone hotspot in the car fixes it fully, or fit a DS3231 RTC module.
2. Confirm the drive is mounted and the services are `active`.
3. Power the box from the car supply. Capture starts on its own about a minute after boot.
4. When back: either power the box off normally (`sudo poweroff`, wait for the green LED to stop), or SSH in and stop capture cleanly first:

```bash
sudo systemctl stop sanjaya-wifi sanjaya-ble
```

Hard power cuts are survivable (SQLite WAL mode, commits every 2 to 3 seconds), but you can lose the last few seconds.

## Getting the data

Stop capture first so the WAL is flushed into the main file, then copy from the Mac:

```bash
ssh pi@sanjaya-pi.local 'sudo systemctl stop sanjaya-wifi sanjaya-ble'
rsync -av pi@sanjaya-pi.local:/mnt/sanjaya/data/sanjaya.db ~/sanjaya-pi/
ssh pi@sanjaya-pi.local 'sudo systemctl start sanjaya-wifi sanjaya-ble'
```

Or unplug the drive and mount it on any Linux machine. If the drive was missing at boot, the db is at `/home/pi/sanjaya-data/sanjaya.db` instead.

Never commit `*.db`. It is git-ignored: the data is a record of people's devices.

## Schema

| Table | Key | Content |
|-------|-----|---------|
| `aps` | `bssid` | essid, channel, privacy, power, beacons, first/last seen |
| `stations` | `mac` | randomized flag, power, packets, associated bssid, probed SSIDs, first/last seen |
| `ble_devices` | `mac` | addr_type, name, manufacturer ids, hits, rssi last/max, first/last seen |
| `station_view` | | `stations` joined to `aps`, so you see which AP a device is connected to |

Rows are upserted, so one row per device per run. Randomized MACs (locally administered bit set) change over time, so counts overstate unique people.

## Useful queries

```bash
sqlite3 /mnt/sanjaya/data/sanjaya.db
```

```sql
SELECT essid, channel, power FROM aps WHERE essid <> '' ORDER BY power DESC LIMIT 20;
SELECT mac, connected_to, probes FROM station_view WHERE probes <> '' LIMIT 20;
SELECT name, mac, rssi_max FROM ble_devices WHERE name <> '' ORDER BY rssi_max DESC;
SELECT count(*), sum(randomized) FROM stations;
```

## Troubleshooting

| Symptom | Fix |
|---------|-----|
| `wlan0` not connecting | `nmcli dev wifi list ifname wlan0`, check the country code, 5 GHz-only networks are fine on the built-in radio but the ALFA is 2.4 GHz only |
| `sanjaya-wifi` keeps restarting | ALFA unplugged. `sudo journalctl -u sanjaya-wifi -n 30`, then `lsusb \| grep AR9271` |
| Drive not mounted after boot | `lsblk -f`, `sudo mount /mnt/sanjaya`, then `sudo systemctl restart sanjaya-prepare sanjaya-wifi sanjaya-ble` |
| `throttled` not `0x0` | Undervoltage. Use a better PSU or shorter cable, especially with a drive on USB |
| No BLE rows | `bluetoothctl show`, `sudo rfkill unblock bluetooth`. The nRF Sniffer dongle is not an HCI adapter, capture uses the onboard Bluetooth |
| Timestamps wrong | Pi has no RTC, see the drive test checklist |
