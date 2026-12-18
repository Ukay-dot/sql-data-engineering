"""Create the BankDW database, deploy every script in sql/ and load reference data.

    python -m bankdw.deploy --recreate
"""

from __future__ import annotations

import argparse
from datetime import date

from bankdw.db import DATABASE, SERVER_DATA_ROOT, SQL_DIR, connect, split_batches

CALENDAR_START = date(2015, 1, 1)
CALENDAR_END = date(2030, 12, 31)


def drop_database() -> None:
    with connect("master") as conn, conn.cursor() as cursor:
        cursor.execute(f"""
            IF DB_ID(N'{DATABASE}') IS NOT NULL
            BEGIN
                ALTER DATABASE {DATABASE} SET SINGLE_USER WITH ROLLBACK IMMEDIATE;
                DROP DATABASE {DATABASE};
            END""")


def deploy(recreate: bool = False) -> None:
    scripts = sorted(SQL_DIR.glob("*.sql"))
    create_db, objects = scripts[0], scripts[1:]

    with connect("master") as conn, conn.cursor() as cursor:
        cursor.execute("SELECT DB_ID(%s)", (DATABASE,))
        exists = cursor.fetchone()[0] is not None
    if exists and not recreate:
        raise SystemExit(f"{DATABASE} already exists. Use --recreate to drop and rebuild it.")
    if exists:
        drop_database()

    with connect("master") as conn, conn.cursor() as cursor:
        for batch in split_batches(create_db.read_text()):
            cursor.execute(batch)

    with connect() as conn, conn.cursor() as cursor:
        for script in objects:
            for batch in split_batches(script.read_text()):
                try:
                    cursor.execute(batch)
                except Exception as error:
                    raise SystemExit(f"{script.name} failed: {error}") from error
            print(f"deployed {script.name}")
        cursor.execute("EXEC etl.usp_populate_dim_date %s, %s", (CALENDAR_START, CALENDAR_END))
        cursor.execute("EXEC etl.usp_load_reference %s", (f"{SERVER_DATA_ROOT}/reference",))
    print("loaded calendar and reference data")


def main() -> None:
    parser = argparse.ArgumentParser(description="Deploy the BankDW database.")
    parser.add_argument("--recreate", action="store_true", help="drop the database first if it exists")
    deploy(parser.parse_args().recreate)


if __name__ == "__main__":
    main()
