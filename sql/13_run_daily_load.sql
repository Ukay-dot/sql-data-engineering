/*
    Orchestrates one business day's load. This is the only procedure a scheduler
    (SQL Server Agent, SSIS Execute SQL Task, Airflow, ...) needs to call:

        EXEC etl.usp_run_daily_load @business_date = '2026-01-05';

    Guarantees
      - A business date that already loaded successfully cannot be loaded again,
        and dates must be loaded in order (Type 2 history depends on it).
      - Files that do not match their control totals stop the batch before any
        warehouse table is touched.
      - All warehouse changes for the day commit together or not at all.
      - Every run leaves an audit trail in etl.batch_run, etl.step_log,
        etl.reconciliation_result and dq.rejected_record, including failed runs.
*/
CREATE OR ALTER PROCEDURE etl.usp_run_daily_load
    @business_date DATE,
    @landing_root  NVARCHAR(400) = N'/data/landing'
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF EXISTS (SELECT 1 FROM etl.batch_run WHERE business_date = @business_date AND status = 'SUCCEEDED')
        THROW 50001, N'This business date has already been loaded successfully.', 1;

    IF @business_date < (SELECT MAX(business_date) FROM etl.batch_run WHERE status = 'SUCCEEDED')
        THROW 50002, N'A later business date has already been loaded. Business dates must be loaded in order.', 1;

    DECLARE @batch_id INT,
            @landing_path NVARCHAR(400) = @landing_root + N'/' + CONVERT(CHAR(10), @business_date, 23);

    DECLARE @post_load_checks TABLE
    (
        check_stage    VARCHAR(10),
        entity         VARCHAR(20),
        check_name     NVARCHAR(200),
        expected_value DECIMAL(18, 2),
        actual_value   DECIMAL(18, 2)
    );

    INSERT etl.batch_run (business_date, status) VALUES (@business_date, 'RUNNING');
    SET @batch_id = SCOPE_IDENTITY();

    BEGIN TRY
        EXEC etl.usp_stage_files @batch_id, @landing_path;
        EXEC etl.usp_check_control_totals @batch_id;

        EXEC etl.usp_validate_customers @batch_id, @business_date;
        EXEC etl.usp_validate_accounts @batch_id, @business_date;
        EXEC etl.usp_validate_transactions @batch_id, @business_date;

        BEGIN TRANSACTION;

        EXEC etl.usp_load_reference_dimensions @batch_id;
        EXEC etl.usp_load_dim_customer @batch_id, @business_date;
        EXEC etl.usp_load_dim_account @batch_id;
        EXEC etl.usp_load_fact_transaction @batch_id;

        INSERT @post_load_checks EXEC etl.usp_reconcile_post_load @batch_id;

        IF EXISTS (SELECT 1 FROM @post_load_checks
                   WHERE expected_value IS NULL OR actual_value IS NULL OR expected_value <> actual_value)
            THROW 50020, N'Post-load reconciliation failed. All warehouse changes for this batch were rolled back; see etl.reconciliation_result.', 1;

        COMMIT TRANSACTION;

        INSERT etl.reconciliation_result (batch_id, check_stage, entity, check_name, expected_value, actual_value)
        SELECT @batch_id, check_stage, entity, check_name, expected_value, actual_value FROM @post_load_checks;

        UPDATE etl.batch_run SET status = 'SUCCEEDED', ended_at = SYSUTCDATETIME() WHERE batch_id = @batch_id;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;

        -- Table variables are not affected by rollback, so failed checks are still recorded.
        INSERT etl.reconciliation_result (batch_id, check_stage, entity, check_name, expected_value, actual_value)
        SELECT @batch_id, check_stage, entity, check_name, expected_value, actual_value FROM @post_load_checks;

        UPDATE etl.batch_run
        SET status = 'FAILED', ended_at = SYSUTCDATETIME(), error_message = ERROR_MESSAGE()
        WHERE batch_id = @batch_id;

        THROW;
    END CATCH;
END;
GO
