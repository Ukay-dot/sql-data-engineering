/*
    Step 1: load the day's files into the raw staging tables.
    Step 2: compare them with the control totals sent by the source system.

    If a file arrived truncated or was loaded twice, the counts or amounts will
    not match the control file. The batch stops before anything is validated or
    loaded, so a partial file can never reach the warehouse or the reports.
*/
CREATE OR ALTER PROCEDURE etl.usp_stage_files
    @batch_id      INT,
    @landing_path  NVARCHAR(400)   -- folder holding one business date's files
AS
BEGIN
    SET NOCOUNT ON;

    TRUNCATE TABLE stg.customer_raw;
    TRUNCATE TABLE stg.account_raw;
    TRUNCATE TABLE stg.transaction_raw;
    TRUNCATE TABLE stg.control_raw;
    TRUNCATE TABLE stg.customer_valid;
    TRUNCATE TABLE stg.account_valid;
    TRUNCATE TABLE stg.transaction_valid;

    DECLARE @rows INT, @file NVARCHAR(400);

    SET @file = @landing_path + N'/control.csv';
    EXEC etl.usp_bulk_insert_csv @file_path = @file, @target = N'stg.control_raw';

    SET @file = @landing_path + N'/customers.csv';
    EXEC etl.usp_bulk_insert_csv @file_path = @file, @target = N'stg.customer_load';
    SELECT @rows = COUNT(*) FROM stg.customer_raw;
    EXEC etl.usp_log_step @batch_id, N'Stage customers.csv', @rows;

    SET @file = @landing_path + N'/accounts.csv';
    EXEC etl.usp_bulk_insert_csv @file_path = @file, @target = N'stg.account_load';
    SELECT @rows = COUNT(*) FROM stg.account_raw;
    EXEC etl.usp_log_step @batch_id, N'Stage accounts.csv', @rows;

    SET @file = @landing_path + N'/transactions.csv';
    EXEC etl.usp_bulk_insert_csv @file_path = @file, @target = N'stg.transaction_load';
    SELECT @rows = COUNT(*) FROM stg.transaction_raw;
    EXEC etl.usp_log_step @batch_id, N'Stage transactions.csv', @rows;
END;
GO

CREATE OR ALTER PROCEDURE etl.usp_check_control_totals
    @batch_id INT
AS
BEGIN
    SET NOCOUNT ON;

    WITH staged AS
    (
        SELECT 'customer' AS entity, N'customers.csv' AS file_name,
               CAST(COUNT(*) AS DECIMAL(18, 2)) AS row_count, CAST(NULL AS DECIMAL(18, 2)) AS amount_total
        FROM stg.customer_raw
        UNION ALL
        SELECT 'account', N'accounts.csv', COUNT(*), NULL
        FROM stg.account_raw
        UNION ALL
        SELECT 'transaction', N'transactions.csv', COUNT(*),
               ISNULL(SUM(TRY_CONVERT(DECIMAL(18, 2), amount)), 0)
        FROM stg.transaction_raw
    )
    INSERT etl.reconciliation_result (batch_id, check_stage, entity, check_name, expected_value, actual_value)
    SELECT @batch_id, 'PRE_LOAD', s.entity, checks.check_name, checks.expected_value, checks.actual_value
    FROM staged AS s
    LEFT JOIN stg.control_raw AS c ON TRIM(c.file_name) = s.file_name
    CROSS APPLY
    (
        SELECT N'Control record count = rows staged',
               TRY_CONVERT(DECIMAL(18, 2), c.record_count), s.row_count
        UNION ALL
        SELECT N'Control amount total = amount staged',
               TRY_CONVERT(DECIMAL(18, 2), c.amount_total), s.amount_total
        WHERE s.entity = 'transaction'
    ) AS checks (check_name, expected_value, actual_value);

    DECLARE @failed INT =
    (
        SELECT COUNT(*) FROM etl.reconciliation_result
        WHERE batch_id = @batch_id AND check_stage = 'PRE_LOAD' AND passed = 0
    );

    EXEC etl.usp_log_step @batch_id, N'Control total checks failed', @failed;

    IF @failed > 0
        THROW 50010, N'Staged files do not match the control totals. The batch was stopped before loading; see etl.reconciliation_result.', 1;
END;
GO
