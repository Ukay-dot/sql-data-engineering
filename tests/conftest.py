"""Shared fixtures.

Database tests need the SQL Server container from docker-compose.yml. Without it
they are skipped locally; in CI (REQUIRE_DATABASE=1) they fail instead, so a
broken database can never be reported as a green build.
"""

from __future__ import annotations

import json
import os
from datetime import date

import pytest

from bankdw.db import REPO_ROOT, connect
from bankdw.deploy import deploy
from bankdw.run import available_dates, run_daily_load

LANDING_DIR = REPO_ROOT / "data" / "landing"


def _database_available() -> bool:
    try:
        connect("master").close()
        return True
    except Exception:
        return False


@pytest.fixture(scope="session")
def database_required():
    if not _database_available():
        if os.environ.get("REQUIRE_DATABASE") == "1":
            pytest.fail("SQL Server is not reachable and REQUIRE_DATABASE=1")
        pytest.skip("SQL Server is not reachable; start it with `docker compose up -d`")


@pytest.fixture(scope="module")
def warehouse(database_required):
    """A freshly deployed warehouse with every sample business date loaded."""
    deploy(recreate=True)
    conn = connect()
    for business_date in available_dates():
        run_daily_load(conn, business_date)
    yield conn
    conn.close()


@pytest.fixture(scope="session")
def expected() -> dict[date, dict]:
    """What the generator says each day's files contain, keyed by business date."""
    return {
        business_date: json.loads((LANDING_DIR / business_date.isoformat() / "expected_results.json").read_text())
        for business_date in available_dates()
    }
