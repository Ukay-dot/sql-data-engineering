/* Step 4: load dimensions. Runs inside the batch transaction. */

CREATE OR ALTER PROCEDURE etl.usp_load_reference_dimensions
    @batch_id INT
AS
BEGIN
    SET NOCOUNT ON;

    -- Type 1: overwrite changed attributes, add new members.
    UPDATE d SET branch_name = r.branch_name, region = r.region, opened_date = r.opened_date
    FROM dw.dim_branch AS d JOIN ref.branch AS r ON r.branch_code = d.branch_code
    WHERE d.branch_name <> r.branch_name OR d.region <> r.region OR d.opened_date <> r.opened_date;
    INSERT dw.dim_branch (branch_code, branch_name, region, opened_date)
    SELECT r.branch_code, r.branch_name, r.region, r.opened_date FROM ref.branch AS r
    WHERE NOT EXISTS (SELECT 1 FROM dw.dim_branch AS d WHERE d.branch_code = r.branch_code);

    UPDATE d SET product_name = r.product_name, product_type = r.product_type, is_lending = r.is_lending
    FROM dw.dim_product AS d JOIN ref.product AS r ON r.product_code = d.product_code
    WHERE d.product_name <> r.product_name OR d.product_type <> r.product_type OR d.is_lending <> r.is_lending;
    INSERT dw.dim_product (product_code, product_name, product_type, is_lending)
    SELECT r.product_code, r.product_name, r.product_type, r.is_lending FROM ref.product AS r
    WHERE NOT EXISTS (SELECT 1 FROM dw.dim_product AS d WHERE d.product_code = r.product_code);

    UPDATE d SET channel_name = r.channel_name, is_digital = r.is_digital
    FROM dw.dim_channel AS d JOIN ref.channel AS r ON r.channel_code = d.channel_code
    WHERE d.channel_name <> r.channel_name OR d.is_digital <> r.is_digital;
    INSERT dw.dim_channel (channel_code, channel_name, is_digital)
    SELECT r.channel_code, r.channel_name, r.is_digital FROM ref.channel AS r
    WHERE NOT EXISTS (SELECT 1 FROM dw.dim_channel AS d WHERE d.channel_code = r.channel_code);

    UPDATE d SET description = r.description, direction = r.direction
    FROM dw.dim_transaction_type AS d JOIN ref.transaction_type AS r ON r.transaction_type_code = d.transaction_type_code
    WHERE d.description <> r.description OR d.direction <> r.direction;
    INSERT dw.dim_transaction_type (transaction_type_code, description, direction)
    SELECT r.transaction_type_code, r.description, r.direction FROM ref.transaction_type AS r
    WHERE NOT EXISTS (SELECT 1 FROM dw.dim_transaction_type AS d WHERE d.transaction_type_code = r.transaction_type_code);

    EXEC etl.usp_log_step @batch_id, N'Load reference dimensions';
END;
GO

/*
    Type 2 load of dw.dim_customer.

    Tracked attributes: customer_type, segment, home branch, risk_rating, status.
    A SHA-256 hash of them detects change without comparing column by column.
      - New customer: first version valid from the onboarding date.
      - Changed customer: current version closed the day before the business date;
        new version valid from the business date.
      - Unchanged customer: nothing happens.
    onboarding_date is a Type 1 attribute: a correction is applied to every version.
    Customers missing from the snapshot (or rejected by a rule today) are left as
    they are; a missing row is not treated as a deletion.
*/
CREATE OR ALTER PROCEDURE etl.usp_load_dim_customer
    @batch_id      INT,
    @business_date DATE
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @open_ended DATE = '9999-12-31', @rows INT;

    CREATE TABLE #source
    (
        customer_id     VARCHAR(20)   NOT NULL PRIMARY KEY,
        customer_type   VARCHAR(20)   NOT NULL,
        segment         VARCHAR(20)   NOT NULL,
        home_branch_key INT           NOT NULL,
        risk_rating     VARCHAR(10)   NOT NULL,
        status          VARCHAR(10)   NOT NULL,
        onboarding_date DATE          NOT NULL,
        row_hash        VARBINARY(32) NOT NULL
    );

    INSERT #source
    SELECT s.customer_id, s.customer_type, s.segment, b.branch_key, s.risk_rating, s.status, s.onboarding_date,
           HASHBYTES('SHA2_256', CONCAT_WS('|', s.customer_type, s.segment, s.home_branch_code, s.risk_rating, s.status))
    FROM stg.customer_valid AS s
    JOIN dw.dim_branch AS b ON b.branch_code = s.home_branch_code;

    -- Type 1 correction.
    UPDATE d SET onboarding_date = s.onboarding_date, updated_batch_id = @batch_id
    FROM dw.dim_customer AS d
    JOIN #source AS s ON s.customer_id = d.customer_id
    WHERE d.onboarding_date <> s.onboarding_date;

    -- Type 2: close the current version of customers whose tracked attributes changed.
    UPDATE d
    SET valid_to = DATEADD(DAY, -1, @business_date), is_current = 0, updated_batch_id = @batch_id
    FROM dw.dim_customer AS d
    JOIN #source AS s ON s.customer_id = d.customer_id
    WHERE d.is_current = 1 AND d.row_hash <> s.row_hash;
    SET @rows = @@ROWCOUNT;
    EXEC etl.usp_log_step @batch_id, N'dim_customer: versions closed', @rows;

    -- Open a version for new customers and for those just closed.
    INSERT dw.dim_customer (customer_id, customer_type, segment, home_branch_key, risk_rating, status,
                            onboarding_date, row_hash, valid_from, valid_to, is_current, inserted_batch_id)
    SELECT s.customer_id, s.customer_type, s.segment, s.home_branch_key, s.risk_rating, s.status,
           s.onboarding_date, s.row_hash,
           CASE WHEN EXISTS (SELECT 1 FROM dw.dim_customer AS h WHERE h.customer_id = s.customer_id)
                THEN @business_date ELSE s.onboarding_date END,
           @open_ended, 1, @batch_id
    FROM #source AS s
    WHERE NOT EXISTS (SELECT 1 FROM dw.dim_customer AS d WHERE d.customer_id = s.customer_id AND d.is_current = 1);
    SET @rows = @@ROWCOUNT;
    EXEC etl.usp_log_step @batch_id, N'dim_customer: versions opened', @rows;
END;
GO

/* Type 1 load of dw.dim_account: insert new accounts, overwrite changed ones. */
CREATE OR ALTER PROCEDURE etl.usp_load_dim_account
    @batch_id INT
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @rows INT;

    CREATE TABLE #source
    (
        account_id  VARCHAR(20)   NOT NULL PRIMARY KEY,
        customer_id VARCHAR(20)   NOT NULL,
        product_key INT           NOT NULL,
        branch_key  INT           NOT NULL,
        open_date   DATE          NOT NULL,
        close_date  DATE          NULL,
        status      VARCHAR(10)   NOT NULL,
        row_hash    VARBINARY(32) NOT NULL
    );

    INSERT #source
    SELECT s.account_id, s.customer_id, p.product_key, b.branch_key, s.open_date, s.close_date, s.status,
           HASHBYTES('SHA2_256', CONCAT_WS('|', s.customer_id, s.product_code, s.branch_code,
                     CONVERT(CHAR(10), s.open_date, 23), CONVERT(CHAR(10), s.close_date, 23), s.status))
    FROM stg.account_valid AS s
    JOIN dw.dim_product AS p ON p.product_code = s.product_code
    JOIN dw.dim_branch AS b ON b.branch_code = s.branch_code;

    UPDATE d
    SET customer_id = s.customer_id, product_key = s.product_key, branch_key = s.branch_key,
        open_date = s.open_date, close_date = s.close_date, status = s.status,
        row_hash = s.row_hash, updated_batch_id = @batch_id
    FROM dw.dim_account AS d
    JOIN #source AS s ON s.account_id = d.account_id
    WHERE d.row_hash <> s.row_hash;
    SET @rows = @@ROWCOUNT;
    EXEC etl.usp_log_step @batch_id, N'dim_account: accounts updated', @rows;

    INSERT dw.dim_account (account_id, customer_id, product_key, branch_key, open_date, close_date,
                           status, row_hash, inserted_batch_id)
    SELECT s.account_id, s.customer_id, s.product_key, s.branch_key, s.open_date, s.close_date,
           s.status, s.row_hash, @batch_id
    FROM #source AS s
    WHERE NOT EXISTS (SELECT 1 FROM dw.dim_account AS d WHERE d.account_id = s.account_id);
    SET @rows = @@ROWCOUNT;
    EXEC etl.usp_log_step @batch_id, N'dim_account: accounts inserted', @rows;
END;
GO
