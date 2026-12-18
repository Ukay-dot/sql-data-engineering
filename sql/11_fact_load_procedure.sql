/*
    Step 5: load dw.fact_transaction. Runs inside the batch transaction.

    Each transaction is linked to the customer version valid on the transaction
    date (point-in-time lookup on valid_from / valid_to). Inner joins are safe
    because validation guarantees every key exists; if one ever did not, the
    post-load reconciliation would catch the missing rows and roll back the batch.
*/
CREATE OR ALTER PROCEDURE etl.usp_load_fact_transaction
    @batch_id INT
AS
BEGIN
    SET NOCOUNT ON;

    INSERT dw.fact_transaction (transaction_id, date_key, transaction_ts, value_date, account_key,
                                customer_key, branch_key, product_key, channel_key, transaction_type_key,
                                amount, signed_amount, reference, batch_id)
    SELECT t.transaction_id,
           CONVERT(INT, CONVERT(CHAR(8), t.transaction_ts, 112)),
           t.transaction_ts,
           t.value_date,
           a.account_key,
           c.customer_key,
           a.branch_key,
           a.product_key,
           ch.channel_key,
           tt.transaction_type_key,
           t.amount,
           CASE tt.direction WHEN 'CR' THEN t.amount ELSE -t.amount END,
           t.reference,
           @batch_id
    FROM stg.transaction_valid AS t
    JOIN dw.dim_account AS a ON a.account_id = t.account_id
    JOIN dw.dim_customer AS c
      ON c.customer_id = a.customer_id
     AND CAST(t.transaction_ts AS DATE) BETWEEN c.valid_from AND c.valid_to
    JOIN dw.dim_channel AS ch ON ch.channel_code = t.channel_code
    JOIN dw.dim_transaction_type AS tt ON tt.transaction_type_code = t.transaction_type_code;

    DECLARE @rows INT = @@ROWCOUNT;
    EXEC etl.usp_log_step @batch_id, N'fact_transaction: rows inserted', @rows;
END;
GO
