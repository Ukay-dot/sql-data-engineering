/*
    Step 6: prove that every row received is accounted for.

    Returns one row per check instead of writing to a table: it runs inside the
    batch transaction, and results written there would be lost on rollback. The
    orchestrator captures them in a table variable, which survives a rollback.

    Checks
      - rows received = rows accepted + rows rejected  (for each file)
      - every accepted customer/account is in its dimension with today's values
      - transactions loaded = transactions accepted
      - amount received = amount loaded + amount rejected (numeric amounts only)
*/
CREATE OR ALTER PROCEDURE etl.usp_reconcile_post_load
    @batch_id INT
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @customer_raw DECIMAL(18, 2) = (SELECT COUNT(*) FROM stg.customer_raw),
            @customer_valid DECIMAL(18, 2) = (SELECT COUNT(*) FROM stg.customer_valid),
            @customer_rejected DECIMAL(18, 2) = (SELECT COUNT(DISTINCT source_row_id) FROM dq.rejected_record
                                                 WHERE batch_id = @batch_id AND entity = 'customer'),
            @customer_in_dim DECIMAL(18, 2) =
            (
                SELECT COUNT(*)
                FROM stg.customer_valid AS s
                JOIN dw.dim_branch AS b ON b.branch_code = s.home_branch_code
                JOIN dw.dim_customer AS d
                  ON d.customer_id = s.customer_id AND d.is_current = 1
                 AND d.customer_type = s.customer_type AND d.segment = s.segment
                 AND d.home_branch_key = b.branch_key AND d.risk_rating = s.risk_rating
                 AND d.status = s.status AND d.onboarding_date = s.onboarding_date
            ),
            @account_raw DECIMAL(18, 2) = (SELECT COUNT(*) FROM stg.account_raw),
            @account_valid DECIMAL(18, 2) = (SELECT COUNT(*) FROM stg.account_valid),
            @account_rejected DECIMAL(18, 2) = (SELECT COUNT(DISTINCT source_row_id) FROM dq.rejected_record
                                                WHERE batch_id = @batch_id AND entity = 'account'),
            @account_in_dim DECIMAL(18, 2) =
            (
                SELECT COUNT(*)
                FROM stg.account_valid AS s
                JOIN dw.dim_account AS d ON d.account_id = s.account_id
                JOIN dw.dim_product AS p ON p.product_key = d.product_key AND p.product_code = s.product_code
                JOIN dw.dim_branch AS b ON b.branch_key = d.branch_key AND b.branch_code = s.branch_code
                WHERE d.customer_id = s.customer_id AND d.status = s.status AND d.open_date = s.open_date
                  AND EXISTS (SELECT d.close_date INTERSECT SELECT s.close_date)  -- NULL-safe equality
            ),
            @txn_raw DECIMAL(18, 2) = (SELECT COUNT(*) FROM stg.transaction_raw),
            @txn_valid DECIMAL(18, 2) = (SELECT COUNT(*) FROM stg.transaction_valid),
            @txn_rejected DECIMAL(18, 2) = (SELECT COUNT(DISTINCT source_row_id) FROM dq.rejected_record
                                            WHERE batch_id = @batch_id AND entity = 'transaction'),
            @txn_loaded DECIMAL(18, 2) = (SELECT COUNT(*) FROM dw.fact_transaction WHERE batch_id = @batch_id),
            @amount_raw DECIMAL(18, 2) = (SELECT ISNULL(SUM(TRY_CONVERT(DECIMAL(18, 2), amount)), 0) FROM stg.transaction_raw),
            @amount_loaded DECIMAL(18, 2) = (SELECT ISNULL(SUM(amount), 0) FROM dw.fact_transaction WHERE batch_id = @batch_id),
            @amount_rejected DECIMAL(18, 2) =
            (
                SELECT ISNULL(SUM(TRY_CONVERT(DECIMAL(18, 2), r.amount)), 0)
                FROM stg.transaction_raw AS r
                WHERE EXISTS (SELECT 1 FROM dq.rejected_record AS x
                              WHERE x.batch_id = @batch_id AND x.entity = 'transaction' AND x.source_row_id = r.row_id)
            );

    SELECT check_stage = 'POST_LOAD', entity, check_name, expected_value, actual_value
    FROM (VALUES
        ('customer', N'Rows received = accepted + rejected', @customer_raw, @customer_valid + @customer_rejected),
        ('customer', N'Accepted rows match current dim_customer version', @customer_valid, @customer_in_dim),
        ('account', N'Rows received = accepted + rejected', @account_raw, @account_valid + @account_rejected),
        ('account', N'Accepted rows match dim_account', @account_valid, @account_in_dim),
        ('transaction', N'Rows received = accepted + rejected', @txn_raw, @txn_valid + @txn_rejected),
        ('transaction', N'Rows loaded to fact = rows accepted', @txn_valid, @txn_loaded),
        ('transaction', N'Amount received = loaded + rejected', @amount_raw, @amount_loaded + @amount_rejected)
    ) AS checks (entity, check_name, expected_value, actual_value);
END;
GO
