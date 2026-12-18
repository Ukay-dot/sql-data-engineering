/*
    Step 3: apply the data-quality rules in dq.rule.

    Each procedure records every rule a row breaks in dq.rejected_record and
    copies the rows that break none, converted to proper data types, into the
    matching stg.*_valid table. Rule checks are computed as flags in one pass over
    the raw table and then unpivoted with CROSS APPLY (VALUES ...), which keeps
    each rule on one readable line.
*/
CREATE OR ALTER PROCEDURE etl.usp_validate_customers
    @batch_id      INT,
    @business_date DATE
AS
BEGIN
    SET NOCOUNT ON;

    CREATE TABLE #failure (row_id INT NOT NULL, rule_code CHAR(3) NOT NULL);

    WITH src AS
    (
        SELECT r.row_id,
               k.customer_id,
               COUNT(*) OVER (PARTITION BY k.customer_id) AS id_count,
               CASE WHEN EXISTS (SELECT 1 FROM ref.domain_value AS d WHERE d.domain_name = 'CUSTOMER_TYPE' AND d.domain_value = TRIM(r.customer_type))
                     AND EXISTS (SELECT 1 FROM ref.domain_value AS d WHERE d.domain_name = 'CUSTOMER_SEGMENT' AND d.domain_value = TRIM(r.segment))
                     AND EXISTS (SELECT 1 FROM ref.domain_value AS d WHERE d.domain_name = 'RISK_RATING' AND d.domain_value = TRIM(r.risk_rating))
                     AND EXISTS (SELECT 1 FROM ref.domain_value AS d WHERE d.domain_name = 'CUSTOMER_STATUS' AND d.domain_value = TRIM(r.status))
                    THEN 1 ELSE 0 END AS codes_ok,
               CASE WHEN EXISTS (SELECT 1 FROM ref.branch AS b WHERE b.branch_code = TRIM(r.home_branch_code))
                    THEN 1 ELSE 0 END AS branch_ok,
               TRY_CONVERT(DATE, r.onboarding_date, 23) AS onboarding_date,
               TRY_CONVERT(DATETIME2(0), r.last_updated_ts, 120) AS last_updated_ts
        FROM stg.customer_raw AS r
        CROSS APPLY (SELECT NULLIF(TRIM(r.customer_id), N'') AS customer_id) AS k
    )
    INSERT #failure (row_id, rule_code)
    SELECT src.row_id, rule_check.rule_code
    FROM src
    CROSS APPLY (VALUES
        ('C01', CASE WHEN src.customer_id IS NULL THEN 1 ELSE 0 END),
        ('C02', CASE WHEN src.customer_id IS NOT NULL AND src.id_count > 1 THEN 1 ELSE 0 END),
        ('C03', CASE WHEN src.codes_ok = 0 THEN 1 ELSE 0 END),
        ('C04', CASE WHEN src.branch_ok = 0 THEN 1 ELSE 0 END),
        ('C05', CASE WHEN src.onboarding_date IS NULL OR src.onboarding_date > @business_date
                       OR src.last_updated_ts IS NULL THEN 1 ELSE 0 END)
    ) AS rule_check (rule_code, failed)
    WHERE rule_check.failed = 1;

    INSERT dq.rejected_record (batch_id, entity, source_row_id, natural_key, rule_code, raw_record)
    SELECT @batch_id, 'customer', f.row_id, r.customer_id, f.rule_code,
           (SELECT r.customer_id, r.customer_type, r.segment, r.home_branch_code, r.risk_rating,
                   r.status, r.onboarding_date, r.last_updated_ts
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES)
    FROM #failure AS f
    JOIN stg.customer_raw AS r ON r.row_id = f.row_id;

    INSERT stg.customer_valid (customer_id, customer_type, segment, home_branch_code, risk_rating,
                               status, onboarding_date, last_updated_ts)
    SELECT TRIM(r.customer_id), TRIM(r.customer_type), TRIM(r.segment), TRIM(r.home_branch_code),
           TRIM(r.risk_rating), TRIM(r.status),
           TRY_CONVERT(DATE, r.onboarding_date, 23), TRY_CONVERT(DATETIME2(0), r.last_updated_ts, 120)
    FROM stg.customer_raw AS r
    WHERE NOT EXISTS (SELECT 1 FROM #failure AS f WHERE f.row_id = r.row_id);

    DECLARE @valid INT = @@ROWCOUNT;
    EXEC etl.usp_log_step @batch_id, N'Validate customers: valid rows', @valid;
END;
GO

CREATE OR ALTER PROCEDURE etl.usp_validate_accounts
    @batch_id      INT,
    @business_date DATE
AS
BEGIN
    SET NOCOUNT ON;

    CREATE TABLE #failure (row_id INT NOT NULL, rule_code CHAR(3) NOT NULL);

    WITH src AS
    (
        SELECT r.row_id,
               k.account_id,
               COUNT(*) OVER (PARTITION BY k.account_id) AS id_count,
               CASE WHEN EXISTS (SELECT 1 FROM stg.customer_valid AS c WHERE c.customer_id = TRIM(r.customer_id))
                      OR EXISTS (SELECT 1 FROM dw.dim_customer AS c WHERE c.customer_id = TRIM(r.customer_id))
                    THEN 1 ELSE 0 END AS customer_ok,
               CASE WHEN EXISTS (SELECT 1 FROM ref.product AS p WHERE p.product_code = TRIM(r.product_code))
                    THEN 1 ELSE 0 END AS product_ok,
               CASE WHEN EXISTS (SELECT 1 FROM ref.branch AS b WHERE b.branch_code = TRIM(r.branch_code))
                    THEN 1 ELSE 0 END AS branch_ok,
               CASE WHEN EXISTS (SELECT 1 FROM ref.domain_value AS d WHERE d.domain_name = 'ACCOUNT_STATUS' AND d.domain_value = TRIM(r.status))
                    THEN 1 ELSE 0 END AS status_ok,
               TRIM(r.status) AS status,
               TRY_CONVERT(DATE, r.open_date, 23) AS open_date,
               NULLIF(TRIM(r.close_date), N'') AS close_date_text,
               TRY_CONVERT(DATE, NULLIF(TRIM(r.close_date), N''), 23) AS close_date
        FROM stg.account_raw AS r
        CROSS APPLY (SELECT NULLIF(TRIM(r.account_id), N'') AS account_id) AS k
    )
    INSERT #failure (row_id, rule_code)
    SELECT src.row_id, rule_check.rule_code
    FROM src
    CROSS APPLY (VALUES
        ('A01', CASE WHEN src.account_id IS NULL THEN 1 ELSE 0 END),
        ('A02', CASE WHEN src.account_id IS NOT NULL AND src.id_count > 1 THEN 1 ELSE 0 END),
        ('A03', CASE WHEN src.customer_ok = 0 THEN 1 ELSE 0 END),
        ('A04', CASE WHEN src.product_ok = 0 THEN 1 ELSE 0 END),
        ('A05', CASE WHEN src.branch_ok = 0 THEN 1 ELSE 0 END),
        ('A06', CASE WHEN src.status_ok = 0 THEN 1 ELSE 0 END),
        ('A07', CASE WHEN src.open_date IS NULL OR src.open_date > @business_date
                       OR (src.close_date_text IS NOT NULL
                           AND (src.close_date IS NULL OR src.close_date < src.open_date OR src.close_date > @business_date))
                       OR (src.status = 'CLOSED' AND src.close_date_text IS NULL)
                       OR (src.status <> 'CLOSED' AND src.close_date_text IS NOT NULL)
                     THEN 1 ELSE 0 END)
    ) AS rule_check (rule_code, failed)
    WHERE rule_check.failed = 1;

    INSERT dq.rejected_record (batch_id, entity, source_row_id, natural_key, rule_code, raw_record)
    SELECT @batch_id, 'account', f.row_id, r.account_id, f.rule_code,
           (SELECT r.account_id, r.customer_id, r.product_code, r.branch_code, r.open_date,
                   r.close_date, r.status
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES)
    FROM #failure AS f
    JOIN stg.account_raw AS r ON r.row_id = f.row_id;

    INSERT stg.account_valid (account_id, customer_id, product_code, branch_code, open_date, close_date, status)
    SELECT TRIM(r.account_id), TRIM(r.customer_id), TRIM(r.product_code), TRIM(r.branch_code),
           TRY_CONVERT(DATE, r.open_date, 23), TRY_CONVERT(DATE, NULLIF(TRIM(r.close_date), N''), 23),
           TRIM(r.status)
    FROM stg.account_raw AS r
    WHERE NOT EXISTS (SELECT 1 FROM #failure AS f WHERE f.row_id = r.row_id);

    DECLARE @valid INT = @@ROWCOUNT;
    EXEC etl.usp_log_step @batch_id, N'Validate accounts: valid rows', @valid;
END;
GO

CREATE OR ALTER PROCEDURE etl.usp_validate_transactions
    @batch_id      INT,
    @business_date DATE
AS
BEGIN
    SET NOCOUNT ON;

    CREATE TABLE #failure (row_id INT NOT NULL, rule_code CHAR(3) NOT NULL);

    WITH src AS
    (
        SELECT r.row_id,
               k.transaction_id,
               COUNT(*) OVER (PARTITION BY k.transaction_id) AS id_count,
               CASE WHEN EXISTS (SELECT 1 FROM stg.account_valid AS a WHERE a.account_id = TRIM(r.account_id))
                      OR EXISTS (SELECT 1 FROM dw.dim_account AS a WHERE a.account_id = TRIM(r.account_id))
                    THEN 1 ELSE 0 END AS account_ok,
               CASE WHEN EXISTS (SELECT 1 FROM ref.transaction_type AS t WHERE t.transaction_type_code = TRIM(r.transaction_type_code))
                     AND EXISTS (SELECT 1 FROM ref.channel AS c WHERE c.channel_code = TRIM(r.channel_code))
                    THEN 1 ELSE 0 END AS codes_ok,
               CASE WHEN EXISTS (SELECT 1 FROM dw.fact_transaction AS f WHERE f.transaction_id = k.transaction_id)
                    THEN 1 ELSE 0 END AS already_loaded,
               TRY_CONVERT(DECIMAL(18, 2), r.amount) AS amount,
               TRY_CONVERT(DATETIME2(0), r.transaction_ts, 120) AS transaction_ts,
               TRY_CONVERT(DATE, r.value_date, 23) AS value_date
        FROM stg.transaction_raw AS r
        CROSS APPLY (SELECT NULLIF(TRIM(r.transaction_id), N'') AS transaction_id) AS k
    )
    INSERT #failure (row_id, rule_code)
    SELECT src.row_id, rule_check.rule_code
    FROM src
    CROSS APPLY (VALUES
        ('T01', CASE WHEN src.transaction_id IS NULL THEN 1 ELSE 0 END),
        ('T02', CASE WHEN src.transaction_id IS NOT NULL AND src.id_count > 1 THEN 1 ELSE 0 END),
        ('T03', CASE WHEN src.account_ok = 0 THEN 1 ELSE 0 END),
        ('T04', CASE WHEN src.amount IS NULL OR src.amount <= 0 THEN 1 ELSE 0 END),
        ('T05', CASE WHEN src.codes_ok = 0 THEN 1 ELSE 0 END),
        ('T06', CASE WHEN src.transaction_ts IS NULL OR CAST(src.transaction_ts AS DATE) <> @business_date
                       OR src.value_date IS NULL THEN 1 ELSE 0 END),
        ('T07', CASE WHEN src.already_loaded = 1 THEN 1 ELSE 0 END)
    ) AS rule_check (rule_code, failed)
    WHERE rule_check.failed = 1;

    INSERT dq.rejected_record (batch_id, entity, source_row_id, natural_key, rule_code, raw_record)
    SELECT @batch_id, 'transaction', f.row_id, r.transaction_id, f.rule_code,
           (SELECT r.transaction_id, r.account_id, r.transaction_ts, r.value_date,
                   r.transaction_type_code, r.channel_code, r.amount, r.reference
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES)
    FROM #failure AS f
    JOIN stg.transaction_raw AS r ON r.row_id = f.row_id;

    INSERT stg.transaction_valid (transaction_id, account_id, transaction_ts, value_date,
                                  transaction_type_code, channel_code, amount, reference)
    SELECT TRIM(r.transaction_id), TRIM(r.account_id), TRY_CONVERT(DATETIME2(0), r.transaction_ts, 120),
           TRY_CONVERT(DATE, r.value_date, 23), TRIM(r.transaction_type_code), TRIM(r.channel_code),
           TRY_CONVERT(DECIMAL(18, 2), r.amount), NULLIF(TRIM(r.reference), N'')
    FROM stg.transaction_raw AS r
    WHERE NOT EXISTS (SELECT 1 FROM #failure AS f WHERE f.row_id = r.row_id);

    DECLARE @valid INT = @@ROWCOUNT;
    EXEC etl.usp_log_step @batch_id, N'Validate transactions: valid rows', @valid;
END;
GO
