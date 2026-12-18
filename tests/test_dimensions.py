"""Type 2 customer history and Type 1 account updates behave as designed."""

from __future__ import annotations

from datetime import timedelta

from bankdw.db import query, scalar


def test_one_current_version_per_customer(warehouse):
    assert scalar(warehouse, """
        SELECT COUNT(*) FROM (SELECT customer_id FROM dw.dim_customer
                              GROUP BY customer_id HAVING SUM(CAST(is_current AS INT)) <> 1) AS x""") == 0


def test_customer_history_has_no_gaps_or_overlaps(warehouse):
    rows = query(warehouse, """
        SELECT customer_id, valid_from, valid_to,
               LEAD(valid_from) OVER (PARTITION BY customer_id ORDER BY valid_from) AS next_valid_from
        FROM dw.dim_customer""")
    for r in rows:
        if r["next_valid_from"] is None:
            assert str(r["valid_to"]) == "9999-12-31", r
        else:
            assert r["valid_to"] + timedelta(days=1) == r["next_valid_from"], r


def test_versions_opened_and_closed_per_day(warehouse, expected):
    for business_date, manifest in expected.items():
        batch_id = scalar(warehouse, "SELECT batch_id FROM etl.batch_run WHERE business_date = %s", (business_date,))
        opened = scalar(warehouse, "SELECT COUNT(*) FROM dw.dim_customer WHERE inserted_batch_id = %s", (batch_id,))
        closed = scalar(warehouse, """
            SELECT COUNT(*) FROM dw.dim_customer WHERE updated_batch_id = %s AND is_current = 0""", (batch_id,))
        customers = manifest["customers"]
        assert opened == customers["new_customers"] + customers["changed_customers"], business_date
        assert closed == customers["changed_customers"], business_date


def test_changed_customer_keeps_previous_values(warehouse):
    change = query(warehouse, "SELECT TOP (1) * FROM rpt.v_customer_attribute_changes ORDER BY customer_id")[0]
    versions = query(warehouse, """
        SELECT valid_from, valid_to, is_current FROM dw.dim_customer
        WHERE customer_id = %s ORDER BY valid_from""", (change["customer_id"],))
    assert len(versions) == 2
    assert versions[0]["valid_to"] == change["changed_on"] - timedelta(days=1)
    assert versions[1]["valid_from"] == change["changed_on"] and versions[1]["is_current"]


def test_transactions_link_to_customer_version_valid_on_transaction_date(warehouse):
    """Point-in-time correctness: no transaction points at a version outside its date range."""
    assert scalar(warehouse, """
        SELECT COUNT(*) FROM dw.fact_transaction AS f
        JOIN dw.dim_customer AS c ON c.customer_key = f.customer_key
        WHERE CAST(f.transaction_ts AS DATE) NOT BETWEEN c.valid_from AND c.valid_to""") == 0
    # And customers that changed have transactions on both sides of the change.
    assert scalar(warehouse, """
        SELECT COUNT(DISTINCT c.customer_id) FROM dw.fact_transaction AS f
        JOIN dw.dim_customer AS c ON c.customer_key = f.customer_key
        WHERE c.customer_id IN (SELECT customer_id FROM dw.dim_customer GROUP BY customer_id HAVING COUNT(*) > 1)
          AND c.is_current = 0""") > 0


def test_closed_accounts_are_updated_in_place(warehouse, expected):
    last_day, manifest = list(expected.items())[-1]
    closed_today = scalar(warehouse, "SELECT COUNT(*) FROM dw.dim_account WHERE close_date = %s", (last_day,))
    assert closed_today == manifest["accounts"]["closed_accounts"]
    assert scalar(warehouse, "SELECT COUNT(*) - COUNT(DISTINCT account_id) FROM dw.dim_account") == 0
