import argparse
import csv
import glob
import os
import sqlite3
import subprocess
import time
from datetime import datetime

PREFIX = "/tmp/sanjaya-ad"

SCHEMA = """
CREATE TABLE IF NOT EXISTS aps (
    bssid TEXT PRIMARY KEY,
    essid TEXT NOT NULL DEFAULT '',
    channel INTEGER,
    privacy TEXT,
    power INTEGER,
    beacons INTEGER,
    first_seen TEXT NOT NULL,
    last_seen TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS stations (
    mac TEXT PRIMARY KEY,
    randomized INTEGER NOT NULL,
    power INTEGER,
    packets INTEGER,
    bssid TEXT,
    probes TEXT NOT NULL DEFAULT '',
    first_seen TEXT NOT NULL,
    last_seen TEXT NOT NULL
);
CREATE VIEW IF NOT EXISTS station_view AS
SELECT s.mac, s.randomized AS rnd, s.packets, s.power, s.bssid,
       a.essid AS connected_to, s.probes
FROM stations s LEFT JOIN aps a ON a.bssid = s.bssid;
"""

UPSERT_AP = """
INSERT INTO aps (bssid, essid, channel, privacy, power, beacons, first_seen, last_seen)
VALUES (:bssid, :essid, :channel, :privacy, :power, :beacons, :first, :last)
ON CONFLICT(bssid) DO UPDATE SET
    essid = CASE WHEN :essid <> '' THEN :essid ELSE essid END,
    channel = :channel, privacy = :privacy, power = :power,
    beacons = MAX(beacons, :beacons), last_seen = :last
"""

UPSERT_STA = """
INSERT INTO stations (mac, randomized, power, packets, bssid, probes, first_seen, last_seen)
VALUES (:mac, :rand, :power, :packets, :bssid, :probes, :first, :last)
ON CONFLICT(mac) DO UPDATE SET
    power = :power, packets = MAX(packets, :packets), bssid = :bssid,
    probes = CASE
        WHEN :probes = '' THEN probes
        WHEN probes = '' THEN :probes
        ELSE probes || ',' || :probes
    END,
    last_seen = :last
"""


def to_int(value):
    try:
        return int(value.strip())
    except ValueError:
        return None


def parse(path):
    aps, stations = [], []
    section = None
    with open(path, newline="", errors="ignore") as f:
        for row in csv.reader(f):
            if not row or not "".join(row).strip():
                continue
            head = row[0].strip()
            if head == "BSSID":
                section = "ap"
                continue
            if head == "Station MAC":
                section = "sta"
                continue
            row = [c.strip() for c in row]
            if section == "ap" and len(row) >= 14:
                aps.append(row)
            elif section == "sta" and len(row) >= 6:
                stations.append(row)
    return aps, stations


def load(db, path, known_probes):
    aps, stations = parse(path)
    for r in aps:
        db.execute(UPSERT_AP, {
            "bssid": r[0].upper(), "essid": r[13], "channel": to_int(r[3]),
            "privacy": r[5], "power": to_int(r[8]), "beacons": to_int(r[9]) or 0,
            "first": r[1], "last": r[2],
        })
    for r in stations:
        mac = r[0].upper()
        probes = set(p for p in ",".join(r[6:]).split(",") if p)
        new = ",".join(sorted(probes - known_probes.setdefault(mac, set())))
        known_probes[mac] |= probes
        bssid = "" if r[5].startswith("(") else r[5].upper()
        db.execute(UPSERT_STA, {
            "mac": mac, "rand": int(int(mac.split(":")[0], 16) & 0x02 != 0),
            "power": to_int(r[3]), "packets": to_int(r[4]) or 0, "bssid": bssid,
            "probes": new, "first": r[1], "last": r[2],
        })
    db.commit()
    return len(aps), len(stations)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--iface", default="wlan1")
    ap.add_argument("--db", default="sanjaya.db")
    ap.add_argument("--band", default="bg")
    a = ap.parse_args()

    for old in glob.glob(PREFIX + "*"):
        os.remove(old)

    db = sqlite3.connect(a.db, timeout=10)
    db.execute("PRAGMA journal_mode=WAL")
    db.execute("PRAGMA synchronous=NORMAL")
    db.executescript(SCHEMA)
    known_probes = {}

    proc = subprocess.Popen(
        ["airodump-ng", "--band", a.band, "--write", PREFIX, "--output-format", "csv",
         "--write-interval", "2", a.iface],
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    )
    try:
        while proc.poll() is None:
            time.sleep(3)
            path = PREFIX + "-01.csv"
            if not os.path.exists(path):
                continue
            n_ap, n_sta = load(db, path, known_probes)
            total_sta, rnd = db.execute(
                "SELECT count(*), COALESCE(sum(randomized), 0) FROM stations"
            ).fetchone()
            total_ap = db.execute("SELECT count(*) FROM aps").fetchone()[0]
            print(f"{datetime.now():%H:%M:%S} aps={total_ap} stations={total_sta} randomized={rnd}", flush=True)
    finally:
        proc.terminate()
        proc.wait()


if __name__ == "__main__":
    main()
