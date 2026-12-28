# sanjaya-backend

Raspberry Pi field sensor. Passively logs nearby WiFi access points, WiFi client devices (with the SSIDs they probe for) and BLE devices into SQLite. Built for drive tests: power the box in a car, it starts capturing on boot and writes to the SD card. No laptop and no network needed while driving.

## Hardware and data flow

```mermaid
flowchart LR
    PSU["Power supply<br/>(car 12V to 5V PSU)"] --> PI
    subgraph BOX["Sensor box"]
        PI["Raspberry Pi 4<br/>Debian 13 trixie"]
        ALFA["ALFA AR9271<br/>wlan1, monitor mode"]
        BLE["Onboard Bluetooth<br/>hci0"]
        SD[("SD card<br/>/home/pi/sanjaya-data/sanjaya.db")]
        DRIVE[("Optional USB flash or SSD<br/>/mnt/sanjaya/data/sanjaya.db")]
        WLAN0["Built-in WiFi<br/>wlan0, client mode"]
    end
    ALFA -->|"airodump-ng CSV every 2s"| AIR["sanjaya-wifi.service<br/>capture/see_air.py"]
    BLE -->|"bleak advertisements"| BLES["sanjaya-ble.service<br/>capture/see_ble.py"]
    AIR -->|"aps, stations"| SD
    BLES -->|"ble_devices"| SD
    AIR -.->|"only if drive mounted"| DRIVE
    BLES -.->|"only if drive mounted"| DRIVE
    WLAN0 <-->|"SSH, rsync, clock sync"| NET["Home WiFi<br/>or phone hotspot"]
    NET <--> MAC["Mac or phone"]
```

Two radios, two jobs. `wlan0` (built-in) joins your WiFi or phone hotspot so you can SSH in and the clock can sync. `wlan1` (ALFA, AR9271, 2.4 GHz only) is dedicated to capture and never connects to anything. Do not point `setup_wifi.sh` at `wlan1`.

Capture does not need WiFi, a hotspot or a laptop. Those are only for setup, checking on it, and copying data off.

## Repo layout

| Path | What |
|------|------|
| `capture/see_air.py` | airodump-ng wrapper. Fills `aps`, `stations`, view `station_view` |
| `capture/see_ble.py` | bleak scanner. Fills `ble_devices` |
| `scripts/setup_wifi.sh` | Join `wlan0` to a WiFi network or hotspot (NetworkManager) |
| `scripts/install.sh` | Install packages, venv, systemd services |
| `scripts/setup_storage.sh` | Optional: mount a USB drive at `/mnt/sanjaya` |
| `scripts/resolve_storage.sh` | Boot step: use the drive if mounted, else the SD card |
| `scripts/monitor_mode.sh` | Boot step: put `wlan1` in monitor mode |
| `scripts/check.sh` | Pre-flight pass/fail check of all hardware and services, installed as `sanjaya-check` |
| `scripts/status.sh` | Quick numbers dump, installed as `sanjaya-status` |
| `systemd/` | `sanjaya-prepare`, `sanjaya-wifi`, `sanjaya-ble` units |

## Setup

Do this once on the bench. The Pi is first reached over Ethernet (`pi@192.168.2.2`, Mac Internet Sharing), then over WiFi.

### 1. Copy the repo to the Pi (from the Mac)

The Pi has no GitHub credentials, so push the files from the Mac:

```bash
rsync -av --exclude .git ~/Projects/sanjaya-backend/ pi@192.168.2.2:~/sanjaya-backend/
```

### 2. Join your home or office WiFi (on the Pi)

```bash
ssh pi@192.168.2.2
cd ~/sanjaya-backend
sudo ./scripts/setup_wifi.sh
```

Type the SSID and password at the prompts (do not paste, and never put them in git). Quotes are not needed, apostrophes and spaces are fine. Check the exact SSID first, it is easy to mistake a space for an underscore:

```bash
nmcli dev wifi list ifname wlan0
```

Defaults: interface `wlan0`, country `IN`. Override with `COUNTRY=US sudo -E ./scripts/setup_wifi.sh`. The connection autoconnects on every boot.

Check it:

```bash
ip -4 -br addr show wlan0        # should show an IP
ping -c 3 -I wlan0 1.1.1.1
```

### 3. Add your phone hotspot (on the Pi)

This is what makes the drive test usable: in the car the Pi joins your phone, so you can check on it with the phone and the clock stays correct.

**Phone settings**

- iPhone: Settings > Personal Hotspot > Allow Others to Join. Keep that screen open until the Pi has joined the first time. Turn on "Maximize Compatibility" if the Pi cannot see it.
- Android: Settings > Hotspot > turn on. Set the band to 2.4 GHz if the Pi cannot see it.
- Set a short, plain hotspot name and a WPA2 password.

**Add it to the Pi.** Running the script switches `wlan0` onto the hotspot right away, which would drop an SSH session that is running over WiFi. So **run this over the Ethernet cable**, with the hotspot on and the phone next to the Pi:

```bash
ssh pi@192.168.2.2
cd ~/sanjaya-backend
nmcli dev wifi list ifname wlan0 --rescan yes     # confirm the hotspot SSID appears
sudo PRIORITY=20 ./scripts/setup_wifi.sh
```

`PRIORITY=20` makes the hotspot win over the home WiFi (priority 10) when both are in range. Confirm:

```bash
nmcli -t -f NAME,AUTOCONNECT,AUTOCONNECT-PRIORITY connection show
ip -4 -br addr show wlan0
```

You now have two saved networks. The Pi picks whichever is in range, hotspot first. Re-run the script any time to add another one.

**Using it in the car**

1. Turn the hotspot on before or right after powering the box. The Pi joins within about a minute of boot.
2. Find its IP in the phone's hotspot "connected devices" list, or from a laptop on the same hotspot run `ssh pi@sanjaya-pi.local` (some phones do not resolve `.local`, then use the IP).
3. From the phone, an SSH app (Termius, Blink) works: `ssh pi@<ip>`, then `sanjaya-status`.
4. Leave the hotspot off if you do not need it. Capture does not depend on it. It only costs a little phone battery, the data used is negligible.

### 4. Install and start capture (on the Pi)

```bash
sudo ./scripts/install.sh
```

This installs `aircrack-ng`, `bleak` (in `/opt/sanjaya/venv`), copies code to `/opt/sanjaya`, and enables three services that start on every boot. Settings live in `/etc/default/sanjaya` (`SANJAYA_IFACE`, `SANJAYA_BAND`).

### 5. Verify

```bash
sanjaya-status
```

Healthy output: all three services `active`, `wlan1 monitor`, `wlan0 managed`, `aps` / `stations` / `ble_devices` counts growing when you run it again 30 seconds later, `ntp synced: yes`, `throttled=0x0`. The storage line says `external drive NOT mounted (using SD fallback)`. That is the normal, intended state.

Live logs:

```bash
sudo journalctl -u sanjaya-wifi -u sanjaya-ble -f
```

### Pre-flight check

`sanjaya-check` tests every piece and prints `[ OK ]`, `[WARN]` or `[FAIL]` per line. Exit code is 0 unless something FAILed, so you can script around it. Run it before every drive:

```bash
sanjaya-check
```

| Section | What it proves |
|---------|----------------|
| power and temperature | No undervoltage or throttling, CPU not too hot |
| USB hardware | ALFA AR9271 and nRF BLE sniffer are on the USB bus |
| capture radio | `wlan1` exists, is up, is in monitor mode |
| WiFi client | `wlan0` joined a network, has an IP, gateway and internet answer, lists saved networks |
| bluetooth | service active, `hci0` present, not rfkill-blocked |
| storage | drive or SD card, free space, data dir writable |
| services | three services active and enabled, `airodump-ng` running, `bleak` installed |
| live data | `aps`, `stations`, `ble_devices` have rows and were updated in the last 30 seconds |
| clock | NTP synced, year sane |

Reading the result:
- **FAIL** means capture is broken or hardware is missing. Fix it before driving. The line says what to look at.
- **WARN** is allowed. `wlan0` not connected is normal in the car with no hotspot, and a `nothing new` data warning is normal when no devices are in range, for example in an empty car park.

From the Mac over SSH, no login needed on the Pi:

```bash
ssh pi@sanjaya-pi.local sanjaya-check
```

If you have just run `install.sh`, wait about 30 seconds before checking. The first rows take a moment to appear.

Test that it survives a reboot: `sudo reboot`, wait a minute, `sanjaya-status` should show everything `active` with no manual steps.

### Optional: external drive

The SD card has tens of GB free and the database holds one row per device, so a day of driving is a few MB. A drive is not needed. If you still want one, use a **USB flash drive or SSD**. A spinning HDD is a bad fit for a car: bumps can crash the heads, and a bus-powered one can brown out the Pi. The drive must be **ext4**, SQLite is not safe on NTFS or exFAT.

```bash
lsblk -f
sudo ./scripts/setup_storage.sh /dev/sda1             # already ext4
sudo ./scripts/setup_storage.sh /dev/sda1 --format    # ERASES the drive, asks to confirm
sudo systemctl restart sanjaya-prepare sanjaya-wifi sanjaya-ble
```

It mounts by UUID with `nofail`, so the Pi still boots without it. While it is mounted, the database is `/mnt/sanjaya/data/sanjaya.db` instead of the SD card path.

## Drive test checklist

1. At home, on WiFi: run `sanjaya-check` and wait for the clock line to say `synced by NTP`. The Pi has **no real-time clock**. With no network, timestamps resume from the last saved time, so syncing right before you leave (or using the hotspot in the car) keeps them correct. A DS3231 RTC module fixes it permanently.
2. Run `sanjaya-check`. It must end with `RESULT: ready` and no FAIL lines.
3. Power the box from the car supply. Capture starts on its own about a minute after boot. Turn the phone hotspot on if you want to check in.
4. When back, stop capture cleanly before cutting power:

```bash
sudo systemctl stop sanjaya-wifi sanjaya-ble
sudo poweroff
```

Hard power cuts are survivable (SQLite WAL mode, commits every 2 to 3 seconds), but you can lose the last few seconds, and an SD card can corrupt on repeated hard cuts. Prefer a clean shutdown.

## Getting the data

Stop capture first so the WAL is flushed into the main file, then copy from the Mac (on the same WiFi or hotspot, or over Ethernet):

```bash
ssh pi@sanjaya-pi.local 'sudo systemctl stop sanjaya-wifi sanjaya-ble'
rsync -av pi@sanjaya-pi.local:/home/pi/sanjaya-data/sanjaya.db ~/sanjaya-pi/
ssh pi@sanjaya-pi.local 'sudo systemctl start sanjaya-wifi sanjaya-ble'
```

If a drive is mounted, the path is `/mnt/sanjaya/data/sanjaya.db`. `sanjaya-status` prints the active path on its `db:` line.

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
sqlite3 /home/pi/sanjaya-data/sanjaya.db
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
| `No network with SSID ... found` | Wrong SSID. `nmcli dev wifi list ifname wlan0` and copy it exactly, watch spaces vs underscores |
| Pi does not join the hotspot | Hotspot must be on and visible. Try 2.4 GHz / "Maximize Compatibility", then `sudo nmcli connection up "<hotspot name>"` |
| SSH to the Pi died after running `setup_wifi.sh` | It switched networks. Reconnect on the new network, or run it over Ethernet |
| `sanjaya-wifi` keeps restarting | ALFA unplugged. `sudo journalctl -u sanjaya-wifi -n 30`, then `lsusb \| grep AR9271` |
| `throttled` not `0x0` | Undervoltage. Use a better PSU or shorter cable, especially with a drive on USB |
| No BLE rows | `bluetoothctl show`, `sudo rfkill unblock bluetooth`. The nRF Sniffer dongle is not an HCI adapter, capture uses the onboard Bluetooth |
| Timestamps wrong | Pi has no RTC, see the drive test checklist |
| Drive not mounted after boot | `lsblk -f`, `sudo mount /mnt/sanjaya`, then `sudo systemctl restart sanjaya-prepare sanjaya-wifi sanjaya-ble` |
