"""SQL Server connection settings, read from environment variables."""

from __future__ import annotations

import os
import re
from pathlib import Path

import pymssql

REPO_ROOT = Path(__file__).resolve().parents[1]
SQL_DIR = REPO_ROOT / "sql"
DATABASE = "BankDW"

# Paths as seen by SQL Server inside the container (see docker-compose.yml).
SERVER_DATA_ROOT = os.environ.get("BANKDW_SERVER_DATA_ROOT", "/data")

_GO_SEPARATOR = re.compile(r"^\s*GO\s*$", re.IGNORECASE | re.MULTILINE)


def connect(database: str = DATABASE) -> pymssql.Connection:
    """Open an autocommit connection; the stored procedures manage their own transactions."""
    return pymssql.connect(
        server=os.environ.get("MSSQL_HOST", "localhost"),
        port=os.environ.get("MSSQL_PORT", "1433"),
        user=os.environ.get("MSSQL_USER", "sa"),
        password=os.environ.get("MSSQL_SA_PASSWORD", "LocalDev#Passw0rd"),
        database=database,
        autocommit=True,
    )


def split_batches(script: str) -> list[str]:
    """Split a T-SQL script on GO lines, as sqlcmd and SSMS do."""
    return [batch.strip() for batch in _GO_SEPARATOR.split(script) if batch.strip()]


def query(conn: pymssql.Connection, sql: str, params: tuple = ()) -> list[dict]:
    with conn.cursor(as_dict=True) as cursor:
        cursor.execute(sql, params)
        return cursor.fetchall()


def scalar(conn: pymssql.Connection, sql: str, params: tuple = ()):
    with conn.cursor() as cursor:
        cursor.execute(sql, params)
        return cursor.fetchone()[0]
