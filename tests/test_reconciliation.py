"""Every row and every amount received is accounted for."""

from __future__ import annotations

from decimal import Decimal

from bankdw.db import query, scalar


def test_all_batches_succeeded(warehouse, expected):
    rows = query(warehouse, "SELECT business_date, status FROM etl.batch_run ORDER BY batch_id")
    assert [(r["business_date"], r["status"]) for r in rows] == [(d, "SUCCEEDED") for d in expected]


def test_every_reconciliation_check_passed(warehouse):
    failed = query(warehouse, "SELECT * FROM etl.reconciliation_result WHERE passed = 0")
    assert failed == []
    stages = query(warehouse, "SELECT DISTINCT check_stage FROM etl.reconciliation_result")
    assert {r["check_stage"] for r in stages} == {"PRE_LOAD", "POST_LOAD"}


def test_fact_rows_and_amounts_match_generated_source(warehouse, expected):
    for business_date, manifest in expected.items():
        row = query(warehouse, """
            SELECT COUNT(*) AS n, SUM(f.amount) AS total
            FROM dw.fact_transaction AS f JOIN dw.dim_date AS d ON d.date_key = f.date_key
            WHERE d.full_date = %s""", (business_date,))[0]
        assert row["n"] == manifest["transactions"]["expected_valid"]
        assert row["total"] == Decimal(manifest["transactions"]["expected_valid_amount_total"])


def test_signed_amount_follows_transaction_direction(warehouse):
    wrong = scalar(warehouse, """
        SELECT COUNT(*) FROM dw.fact_transaction AS f
        JOIN dw.dim_transaction_type AS t ON t.transaction_type_key = f.transaction_type_key
        WHERE (t.direction = 'CR' AND f.signed_amount <> f.amount)
           OR (t.direction = 'DR' AND f.signed_amount <> -f.amount)""")
    assert wrong == 0


def test_transaction_ids_are_unique_across_batches(warehouse):
    assert scalar(warehouse, """
        SELECT COUNT(*) - COUNT(DISTINCT transaction_id) FROM dw.fact_transaction""") == 0
