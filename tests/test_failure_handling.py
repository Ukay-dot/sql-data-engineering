"""The pipeline fails safely: bad batches never leave partial data in the warehouse.

These tests build on each other's state and run in file order: the extra business
date (2026-01-08) is first rejected in several ways and finally loaded successfully.
"""

from __future__ import annotations

import shutil
import subprocess
import sys
from datetime import date

import pymssql
import pytest

from bankdw.db import REPO_ROOT, SERVER_DATA_ROOT, SQL_DIR, query, scalar, split_batches
from bankdw.run import run_daily_load

TEST_RUNS = REPO_ROOT / "data" / "test_runs"
SERVER_TEST_RUNS = f"{SERVER_DATA_ROOT}/test_runs"
EXTRA_DAY = date(2026, 1, 8)
TRUNCATED_ROWS = 50


@pytest.fixture(scope="module")
def extra_day_files():
    """Day 4 from the same seed, plus a copy whose transaction file lost its last rows in transit."""
    shutil.rmtree(TEST_RUNS, ignore_errors=True)
    subprocess.run([sys.executable, "generator/generate_data.py", "--days", "4",
                    "--output", str(TEST_RUNS / "landing")], check=True, cwd=REPO_ROOT, capture_output=True)
    good = TEST_RUNS / "landing" / EXTRA_DAY.isoformat()
    truncated = TEST_RUNS / "truncated" / EXTRA_DAY.isoformat()
    shutil.copytree(good, truncated)
    lines = (truncated / "transactions.csv").read_text().splitlines(keepends=True)
    (truncated / "transactions.csv").write_text("".join(lines[:-TRUNCATED_ROWS]))
    yield
    shutil.rmtree(TEST_RUNS, ignore_errors=True)


def warehouse_row_counts(conn) -> dict:
    return query(conn, """
        SELECT (SELECT COUNT(*) FROM dw.dim_customer) AS customers,
               (SELECT COUNT(*) FROM dw.dim_account) AS accounts,
               (SELECT COUNT(*) FROM dw.fact_transaction) AS transactions,
               (SELECT CHECKSUM_AGG(CHECKSUM(*)) FROM dw.dim_account) AS account_checksum,
               (SELECT CHECKSUM_AGG(CHECKSUM(*)) FROM dw.dim_customer) AS customer_checksum""")[0]


def latest_batch(conn) -> dict:
    return query(conn, "SELECT TOP (1) * FROM etl.batch_run ORDER BY batch_id DESC")[0]


def test_reloading_a_loaded_date_is_refused(warehouse):
    batches_before = scalar(warehouse, "SELECT COUNT(*) FROM etl.batch_run")
    with pytest.raises(pymssql.Error, match="already been loaded successfully"):
        run_daily_load(warehouse, date(2026, 1, 5))
    assert scalar(warehouse, "SELECT COUNT(*) FROM etl.batch_run") == batches_before


def test_loading_dates_out_of_order_is_refused(warehouse):
    with pytest.raises(pymssql.Error, match="must be loaded in order"):
        run_daily_load(warehouse, date(2026, 1, 4))


def test_missing_files_fail_the_batch(warehouse):
    before = warehouse_row_counts(warehouse)
    with pytest.raises(pymssql.Error):
        run_daily_load(warehouse, EXTRA_DAY, landing_root=f"{SERVER_TEST_RUNS}/does_not_exist")
    batch = latest_batch(warehouse)
    assert batch["status"] == "FAILED" and batch["error_message"]
    assert warehouse_row_counts(warehouse) == before


def test_truncated_file_stops_the_batch_before_loading(warehouse, extra_day_files):
    before = warehouse_row_counts(warehouse)
    with pytest.raises(pymssql.Error, match="do not match the control totals"):
        run_daily_load(warehouse, EXTRA_DAY, landing_root=f"{SERVER_TEST_RUNS}/truncated")

    batch = latest_batch(warehouse)
    assert batch["status"] == "FAILED"
    count_check = query(warehouse, """
        SELECT expected_value, actual_value FROM etl.reconciliation_result
        WHERE batch_id = %s AND entity = 'transaction' AND check_name LIKE 'Control record count%%'""",
        (batch["batch_id"],))[0]
    assert count_check["expected_value"] - count_check["actual_value"] == TRUNCATED_ROWS
    assert scalar(warehouse, "SELECT COUNT(*) FROM dq.rejected_record WHERE batch_id = %s",
                  (batch["batch_id"],)) == 0, "validation must not run on an incomplete file"
    assert warehouse_row_counts(warehouse) == before


def test_post_load_failure_rolls_back_every_warehouse_change(warehouse, extra_day_files):
    """Inject a fault (the fact load silently loads nothing) and check the batch is undone."""
    before = warehouse_row_counts(warehouse)
    with warehouse.cursor() as cursor:
        cursor.execute("""
            CREATE OR ALTER PROCEDURE etl.usp_load_fact_transaction @batch_id INT
            AS
            BEGIN
                SET NOCOUNT ON;  -- fault injected by test: loads nothing
            END""")
    try:
        with pytest.raises(pymssql.Error, match="Post-load reconciliation failed"):
            run_daily_load(warehouse, EXTRA_DAY, landing_root=f"{SERVER_TEST_RUNS}/landing")
    finally:
        with warehouse.cursor() as cursor:
            for batch in split_batches((SQL_DIR / "11_fact_load_procedure.sql").read_text()):
                cursor.execute(batch)

    batch = latest_batch(warehouse)
    assert batch["status"] == "FAILED"
    # Customer versions were opened and accounts changed inside the transaction; all undone.
    assert warehouse_row_counts(warehouse) == before
    failed_checks = query(warehouse, """
        SELECT check_name FROM etl.reconciliation_result
        WHERE batch_id = %s AND check_stage = 'POST_LOAD' AND passed = 0""", (batch["batch_id"],))
    assert {r["check_name"] for r in failed_checks} == {
        "Rows loaded to fact = rows accepted", "Amount received = loaded + rejected"}


def test_failed_date_loads_cleanly_once_fixed(warehouse, extra_day_files):
    run_daily_load(warehouse, EXTRA_DAY, landing_root=f"{SERVER_TEST_RUNS}/landing")
    assert latest_batch(warehouse)["status"] == "SUCCEEDED"
    assert scalar(warehouse, "SELECT COUNT(*) FROM etl.reconciliation_result WHERE batch_id = %s AND passed = 0",
                  (latest_batch(warehouse)["batch_id"],)) == 0
