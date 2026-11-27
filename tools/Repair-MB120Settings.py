"""Build a checked settings recovery file locally; never write to a live TV DB."""

from __future__ import annotations

import argparse
import sqlite3
from pathlib import Path


NETWORK_FIELDS = (
    "m_wifi_profiles", "m_ip_config", "m_wifi_profile_num",
    "m_wifi_enabled", "m_selected_network_device",
)


def read_only(path: Path) -> sqlite3.Connection:
    return sqlite3.connect(path.resolve().as_uri() + "?mode=ro", uri=True)


def check_database(connection: sqlite3.Connection) -> None:
    result = connection.execute("PRAGMA integrity_check").fetchall()
    if result != [("ok",)]:
        raise RuntimeError("The recovery database failed its integrity check")
    if connection.execute("SELECT count(*) FROM Settings").fetchone() != (1,):
        raise RuntimeError("Expected exactly one TV Settings record")


def build_recovery(healthy: Path, network_source: Path, output: Path) -> None:
    if output.exists():
        raise FileExistsError("Refusing to overwrite an existing recovery file")
    with read_only(healthy) as source:
        check_database(source)
        with read_only(network_source) as network:
            rows = network.execute(
                "SELECT " + ",".join(NETWORK_FIELDS) + " FROM Settings"
            ).fetchall()
            if len(rows) != 1:
                raise RuntimeError("The saved network configuration is missing")
            values = rows[0]
            if not isinstance(values[0], bytes) or len(values[0]) != 620:
                raise RuntimeError("Unexpected MB120 Wi-Fi profile format")
            if not isinstance(values[1], bytes) or len(values[1]) != 336:
                raise RuntimeError("Unexpected MB120 IP configuration format")
            if values[2] not in range(1, 6) or values[3:] != (1, 1):
                raise RuntimeError("Expected an enabled Wi-Fi configuration")
        output.parent.mkdir(parents=True, exist_ok=True)
        with sqlite3.connect(output) as destination:
            source.backup(destination)
            destination.execute(
                "UPDATE Settings SET " + ",".join(field + "=?" for field in NETWORK_FIELDS),
                values,
            )
            destination.commit()
            check_database(destination)
            if destination.execute(
                "SELECT " + ",".join(NETWORK_FIELDS) + " FROM Settings"
            ).fetchone() != values:
                raise RuntimeError("The recovered network configuration did not match")
    print("Recovery file verified: database integrity OK, one Settings record, Wi-Fi retained.")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("healthy", type=Path)
    parser.add_argument("network_source", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    build_recovery(args.healthy, args.network_source, args.output)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
