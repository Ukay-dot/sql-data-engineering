"""Every injected data-quality problem is caught, and nothing else is rejected."""

from __future__ import annotations

import pytest

from bankdw.db import query, scalar

ENTITIES = {"customer": "customers", "account": "accounts", "transaction": "transactions"}


def batch_id_for(conn, business_date) -> int:
    return scalar(conn, "SELECT batch_id FROM etl.batch_run WHERE business_date = %s AND status = 'SUCCEEDED'",
                  (business_date,))


@pytest.mark.parametrize("entity", ENTITIES)
def test_rejections_by_rule_match_injected_issues(warehouse, expected, entity):
    for business_date, manifest in expected.items():
        rows = query(warehouse, """
            SELECT rule_code, COUNT(*) AS n FROM dq.rejected_record
            WHERE batch_id = %s AND entity = %s GROUP BY rule_code""",
            (batch_id_for(warehouse, business_date), entity))
        actual = {r["rule_code"]: r["n"] for r in rows}
        assert actual == manifest[ENTITIES[entity]]["expected_rejected_by_rule"], business_date


@pytest.mark.parametrize("entity", ENTITIES)
def test_rejected_row_count_matches_injected_rows(warehouse, expected, entity):
    for business_date, manifest in expected.items():
        rejected_rows = scalar(warehouse, """
            SELECT COUNT(DISTINCT source_row_id) FROM dq.rejected_record WHERE batch_id = %s AND entity = %s""",
            (batch_id_for(warehouse, business_date), entity))
        assert rejected_rows == manifest[ENTITIES[entity]]["expected_rejected_rows"], business_date


def test_resent_transactions_break_two_rules(warehouse):
    """A record re-sent from an earlier day is outside the business date AND already loaded."""
    rows = query(warehouse, """
        SELECT source_row_id, batch_id, STRING_AGG(rule_code, ',') WITHIN GROUP (ORDER BY rule_code) AS rules
        FROM dq.rejected_record
        WHERE entity = 'transaction'
          AND source_row_id IN (SELECT source_row_id FROM dq.rejected_record r2
                                WHERE r2.rule_code = 'T07' AND r2.batch_id = dq.rejected_record.batch_id)
        GROUP BY batch_id, source_row_id""")
    assert rows, "expected re-sent transactions in the sample data"
    assert {r["rules"] for r in rows} == {"T06,T07"}


def test_rejected_record_keeps_original_values(warehouse):
    raw = scalar(warehouse, """
        SELECT TOP (1) JSON_VALUE(raw_record, '$.amount') FROM dq.rejected_record
        WHERE rule_code = 'T04' AND JSON_VALUE(raw_record, '$.amount') = 'N/A'""")
    assert raw == "N/A"


def test_duplicate_ids_reject_every_copy(warehouse):
    rows = query(warehouse, """
        SELECT batch_id, natural_key, COUNT(*) AS copies FROM dq.rejected_record
        WHERE rule_code IN ('C02', 'A02', 'T02') GROUP BY batch_id, natural_key""")
    assert rows and all(r["copies"] == 2 for r in rows)
    for r in rows:
        assert scalar(warehouse, "SELECT COUNT(*) FROM dw.fact_transaction WHERE transaction_id = %s",
                      (r["natural_key"],)) == 0
