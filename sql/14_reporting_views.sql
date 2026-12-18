/* Views for operations, data-quality monitoring and downstream reporting. */

-- One row per batch: outcome, duration, volumes.
CREATE OR ALTER VIEW rpt.v_batch_summary
AS
SELECT b.batch_id,
       b.business_date,
       b.status,
       DATEDIFF(MILLISECOND, b.started_at, b.ended_at) / 1000.0 AS duration_seconds,
       (SELECT COUNT(*) FROM dw.fact_transaction AS f WHERE f.batch_id = b.batch_id) AS transactions_loaded,
       (SELECT COUNT(DISTINCT CONCAT(r.entity, ':', r.source_row_id))
          FROM dq.rejected_record AS r WHERE r.batch_id = b.batch_id) AS rows_rejected,
       (SELECT COUNT(*) FROM etl.reconciliation_result AS c WHERE c.batch_id = b.batch_id AND c.passed = 0) AS failed_checks,
       b.error_message
FROM etl.batch_run AS b;
GO

-- Rejections by batch and rule, for data-quality trend reporting.
CREATE OR ALTER VIEW rpt.v_dq_rejections_by_rule
AS
SELECT r.batch_id,
       b.business_date,
       r.entity,
       r.rule_code,
       q.rule_name,
       COUNT(*) AS rows_rejected
FROM dq.rejected_record AS r
JOIN etl.batch_run AS b ON b.batch_id = r.batch_id
JOIN dq.[rule] AS q ON q.rule_code = r.rule_code
GROUP BY r.batch_id, b.business_date, r.entity, r.rule_code, q.rule_name;
GO

-- Daily volumes and values by channel and transaction type.
CREATE OR ALTER VIEW rpt.v_daily_transaction_summary
AS
SELECT d.full_date AS business_date,
       ch.channel_name,
       ch.is_digital,
       tt.transaction_type_code,
       tt.direction,
       COUNT(*) AS transaction_count,
       SUM(f.amount) AS total_amount,
       SUM(f.signed_amount) AS net_amount
FROM dw.fact_transaction AS f
JOIN dw.dim_date AS d ON d.date_key = f.date_key
JOIN dw.dim_channel AS ch ON ch.channel_key = f.channel_key
JOIN dw.dim_transaction_type AS tt ON tt.transaction_type_key = f.transaction_type_key
GROUP BY d.full_date, ch.channel_name, ch.is_digital, tt.transaction_type_code, tt.direction;
GO

-- Every change to a customer's tracked attributes, with the previous value.
CREATE OR ALTER VIEW rpt.v_customer_attribute_changes
AS
WITH history AS
(
    SELECT c.customer_id,
           c.valid_from,
           c.segment,
           b.branch_code AS home_branch_code,
           c.risk_rating,
           c.status,
           LAG(c.segment) OVER (PARTITION BY c.customer_id ORDER BY c.valid_from) AS previous_segment,
           LAG(b.branch_code) OVER (PARTITION BY c.customer_id ORDER BY c.valid_from) AS previous_home_branch_code,
           LAG(c.risk_rating) OVER (PARTITION BY c.customer_id ORDER BY c.valid_from) AS previous_risk_rating,
           LAG(c.status) OVER (PARTITION BY c.customer_id ORDER BY c.valid_from) AS previous_status
    FROM dw.dim_customer AS c
    JOIN dw.dim_branch AS b ON b.branch_key = c.home_branch_key
)
SELECT h.customer_id, h.valid_from AS changed_on, change.attribute, change.old_value, change.new_value
FROM history AS h
CROSS APPLY (VALUES
    ('segment', h.previous_segment, h.segment),
    ('home_branch_code', h.previous_home_branch_code, h.home_branch_code),
    ('risk_rating', h.previous_risk_rating, h.risk_rating),
    ('status', h.previous_status, h.status)
) AS change (attribute, old_value, new_value)
WHERE change.old_value <> change.new_value;
GO
