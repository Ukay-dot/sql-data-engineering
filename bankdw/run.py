"""Run the daily load for one or more business dates and print the batch summary.

    python -m bankdw.run                       # every date folder in data/landing, in order
    python -m bankdw.run --date 2026-01-05     # a single business date
"""

from __future__ import annotations

import argparse
from datetime import date

from bankdw.db import REPO_ROOT, SERVER_DATA_ROOT, connect, query

LANDING_DIR = REPO_ROOT / "data" / "landing"


def run_daily_load(conn, business_date: date, landing_root: str = f"{SERVER_DATA_ROOT}/landing") -> None:
    with conn.cursor() as cursor:
        cursor.execute("EXEC etl.usp_run_daily_load @business_date = %s, @landing_root = %s",
                       (business_date, landing_root))


def available_dates() -> list[date]:
    return sorted(date.fromisoformat(p.name) for p in LANDING_DIR.iterdir() if p.is_dir())


def print_table(rows: list[dict]) -> None:
    if not rows:
        print("(no rows)")
        return
    columns = list(rows[0])
    widths = {c: max(len(c), *(len(str(r[c])) for r in rows)) for c in columns}
    print("  ".join(c.ljust(widths[c]) for c in columns))
    print("  ".join("-" * widths[c] for c in columns))
    for row in rows:
        print("  ".join(str(row[c]).ljust(widths[c]) for c in columns))


def main() -> None:
    parser = argparse.ArgumentParser(description="Run the BankDW daily load.")
    parser.add_argument("--date", type=date.fromisoformat, help="business date (default: all landing folders)")
    args = parser.parse_args()

    with connect() as conn:
        for business_date in [args.date] if args.date else available_dates():
            print(f"loading {business_date} ...")
            run_daily_load(conn, business_date)
        print()
        print_table(query(conn, """
            SELECT batch_id, business_date, status, transactions_loaded, rows_rejected, failed_checks
            FROM rpt.v_batch_summary ORDER BY batch_id"""))


if __name__ == "__main__":
    main()
