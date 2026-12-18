/*
    Batch audit trail. Every run of etl.usp_run_daily_load creates one batch_run
    row, logs its steps and records every reconciliation check it performed.
*/
CREATE TABLE etl.batch_run
(
    batch_id      INT IDENTITY(1, 1) NOT NULL CONSTRAINT pk_etl_batch_run PRIMARY KEY,
    business_date DATE           NOT NULL,
    status        VARCHAR(10)    NOT NULL
        CONSTRAINT ck_etl_batch_run_status CHECK (status IN ('RUNNING', 'SUCCEEDED', 'FAILED')),
    started_at    DATETIME2(3)   NOT NULL CONSTRAINT df_etl_batch_run_started_at DEFAULT SYSUTCDATETIME(),
    ended_at      DATETIME2(3)   NULL,
    error_message NVARCHAR(4000) NULL
);

CREATE INDEX ix_etl_batch_run_business_date ON etl.batch_run (business_date, status);

CREATE TABLE etl.step_log
(
    step_log_id BIGINT IDENTITY(1, 1) NOT NULL CONSTRAINT pk_etl_step_log PRIMARY KEY,
    batch_id    INT           NOT NULL CONSTRAINT fk_etl_step_log_batch REFERENCES etl.batch_run (batch_id),
    step_name   NVARCHAR(200) NOT NULL,
    row_count   INT           NULL,
    logged_at   DATETIME2(3)  NOT NULL CONSTRAINT df_etl_step_log_logged_at DEFAULT SYSUTCDATETIME()
);

CREATE TABLE etl.reconciliation_result
(
    reconciliation_result_id BIGINT IDENTITY(1, 1) NOT NULL CONSTRAINT pk_etl_reconciliation_result PRIMARY KEY,
    batch_id       INT            NOT NULL CONSTRAINT fk_etl_reconciliation_result_batch REFERENCES etl.batch_run (batch_id),
    check_stage    VARCHAR(10)    NOT NULL
        CONSTRAINT ck_etl_reconciliation_result_stage CHECK (check_stage IN ('PRE_LOAD', 'POST_LOAD')),
    entity         VARCHAR(20)    NOT NULL,
    check_name     NVARCHAR(200)  NOT NULL,
    expected_value DECIMAL(18, 2) NULL,
    actual_value   DECIMAL(18, 2) NULL,
    passed AS CAST(CASE WHEN expected_value = actual_value THEN 1 ELSE 0 END AS BIT)
);
GO
