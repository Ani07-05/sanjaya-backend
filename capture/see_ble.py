import argparse
import asyncio
import sqlite3
from datetime import datetime

from bleak import BleakScanner

SCHEMA = """
CREATE TABLE IF NOT EXISTS ble_devices (
    mac TEXT PRIMARY KEY,
    addr_type TEXT,
    name TEXT NOT NULL DEFAULT '',
    first_seen TEXT NOT NULL,
    last_seen TEXT NOT NULL,
    hits INTEGER NOT NULL,
    rssi_last INTEGER,
    rssi_max INTEGER,
    manufacturer TEXT NOT NULL DEFAULT ''
)
"""

UPSERT = """
INSERT INTO ble_devices (mac, addr_type, name, first_seen, last_seen, hits, rssi_last, rssi_max, manufacturer)
VALUES (:mac, :addr_type, :name, :now, :now, 1, :rssi, :rssi, :mfr)
ON CONFLICT(mac) DO UPDATE SET
    last_seen = :now,
    hits = hits + 1,
    rssi_last = :rssi,
    rssi_max = MAX(COALESCE(rssi_max, :rssi), COALESCE(:rssi, rssi_max)),
    name = CASE WHEN :name <> '' THEN :name ELSE name END,
    addr_type = COALESCE(:addr_type, addr_type),
    manufacturer = CASE WHEN :mfr <> '' THEN :mfr ELSE manufacturer END
"""


async def run(db_path, seconds):
    db = sqlite3.connect(db_path, timeout=10)
    db.execute("PRAGMA journal_mode=WAL")
    db.execute("PRAGMA synchronous=NORMAL")
    db.execute(SCHEMA)

    def on_adv(device, adv):
        props = (getattr(device, "details", None) or {}).get("props", {})
        row = {
            "mac": device.address.upper(),
            "addr_type": props.get("AddressType"),
            "name": adv.local_name or device.name or "",
            "now": datetime.now().isoformat(timespec="seconds"),
            "rssi": adv.rssi,
            "mfr": ",".join(f"{cid:04x}" for cid in adv.manufacturer_data),
        }
        db.execute(UPSERT, row)

    async with BleakScanner(on_adv):
        waited = 0
        while seconds == 0 or waited < seconds:
            await asyncio.sleep(2)
            waited += 2
            db.commit()
            total, rnd = db.execute(
                "SELECT count(*), COALESCE(sum(addr_type = 'random'), 0) FROM ble_devices"
            ).fetchone()
            print(f"{datetime.now():%H:%M:%S} ble_devices={total} random={rnd}", flush=True)
    db.commit()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--db", default="sanjaya.db")
    ap.add_argument("--seconds", type=int, default=0)
    a = ap.parse_args()
    asyncio.run(run(a.db, a.seconds))


if __name__ == "__main__":
    main()
