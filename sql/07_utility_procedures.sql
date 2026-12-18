/* Shared helpers: step logging, file loading, calendar and reference data. */

CREATE OR ALTER PROCEDURE etl.usp_log_step
    @batch_id  INT,
    @step_name NVARCHAR(200),
    @row_count INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    INSERT etl.step_log (batch_id, step_name, row_count) VALUES (@batch_id, @step_name, @row_count);
END;
GO

/*
    Loads a CSV file (header row, comma separated, optional double quotes) into a
    table or view. BULK INSERT does not accept variables, so the statement is
    built dynamically; the target is quoted and quotes in the path are escaped.
*/
CREATE OR ALTER PROCEDURE etl.usp_bulk_insert_csv
    @file_path NVARCHAR(400),
    @target    NVARCHAR(256)   -- schema.object, or #temp_table
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @quoted_target NVARCHAR(600) =
        CASE WHEN PARSENAME(@target, 2) IS NULL THEN QUOTENAME(PARSENAME(@target, 1))
             ELSE QUOTENAME(PARSENAME(@target, 2)) + N'.' + QUOTENAME(PARSENAME(@target, 1))
        END;

    DECLARE @sql NVARCHAR(MAX) =
        N'BULK INSERT ' + @quoted_target +
        N' FROM ''' + REPLACE(@file_path, N'''', N'''''') + N'''' +
        N' WITH (FORMAT = ''CSV'', FIRSTROW = 2, FIELDQUOTE = ''"'', ROWTERMINATOR = ''0x0a'', TABLOCK);';

    EXEC sys.sp_executesql @sql;
END;
GO

CREATE OR ALTER PROCEDURE etl.usp_populate_dim_date
    @start_date DATE,
    @end_date   DATE
AS
BEGIN
    SET NOCOUNT ON;

    WITH numbers AS
    (
        SELECT TOP (DATEDIFF(DAY, @start_date, @end_date) + 1)
               ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) - 1 AS n
        FROM sys.all_objects AS a
        CROSS JOIN sys.all_objects AS b
    ),
    calendar AS
    (
        SELECT DATEADD(DAY, n, @start_date) AS full_date FROM numbers
    )
    INSERT dw.dim_date (date_key, full_date, [year], [quarter], [month], month_name, day_of_month,
                        day_of_week, day_name, is_weekend, year_month)
    SELECT CONVERT(INT, CONVERT(CHAR(8), c.full_date, 112)),
           c.full_date,
           YEAR(c.full_date),
           DATEPART(QUARTER, c.full_date),
           MONTH(c.full_date),
           DATENAME(MONTH, c.full_date),
           DAY(c.full_date),
           dow.day_of_week,
           DATENAME(WEEKDAY, c.full_date),
           CASE WHEN dow.day_of_week >= 6 THEN 1 ELSE 0 END,
           CONVERT(CHAR(7), c.full_date, 126)
    FROM calendar AS c
    -- 1900-01-01 was a Monday, so this gives Monday = 1 whatever @@DATEFIRST is.
    CROSS APPLY (SELECT CAST(DATEDIFF(DAY, '19000101', c.full_date) % 7 + 1 AS TINYINT) AS day_of_week) AS dow
    WHERE NOT EXISTS (SELECT 1 FROM dw.dim_date AS d WHERE d.full_date = c.full_date);
END;
GO

/* Loads reference CSVs and applies them to the ref tables (insert new, update changed). */
CREATE OR ALTER PROCEDURE etl.usp_load_reference
    @reference_path NVARCHAR(400)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    CREATE TABLE #branch (branch_code VARCHAR(10), branch_name NVARCHAR(100), region NVARCHAR(50), opened_date DATE);
    CREATE TABLE #product (product_code VARCHAR(10), product_name NVARCHAR(100), product_type VARCHAR(20), is_lending BIT);
    CREATE TABLE #transaction_type (transaction_type_code VARCHAR(20), description NVARCHAR(100), direction CHAR(2));
    CREATE TABLE #channel (channel_code VARCHAR(10), channel_name NVARCHAR(100), is_digital BIT);

    DECLARE @file NVARCHAR(400);
    SET @file = @reference_path + N'/branches.csv';
    EXEC etl.usp_bulk_insert_csv @file_path = @file, @target = N'#branch';
    SET @file = @reference_path + N'/products.csv';
    EXEC etl.usp_bulk_insert_csv @file_path = @file, @target = N'#product';
    SET @file = @reference_path + N'/transaction_types.csv';
    EXEC etl.usp_bulk_insert_csv @file_path = @file, @target = N'#transaction_type';
    SET @file = @reference_path + N'/channels.csv';
    EXEC etl.usp_bulk_insert_csv @file_path = @file, @target = N'#channel';

    BEGIN TRANSACTION;

    UPDATE r SET branch_name = s.branch_name, region = s.region, opened_date = s.opened_date
    FROM ref.branch AS r JOIN #branch AS s ON s.branch_code = r.branch_code;
    INSERT ref.branch SELECT s.* FROM #branch AS s
    WHERE NOT EXISTS (SELECT 1 FROM ref.branch AS r WHERE r.branch_code = s.branch_code);

    UPDATE r SET product_name = s.product_name, product_type = s.product_type, is_lending = s.is_lending
    FROM ref.product AS r JOIN #product AS s ON s.product_code = r.product_code;
    INSERT ref.product SELECT s.* FROM #product AS s
    WHERE NOT EXISTS (SELECT 1 FROM ref.product AS r WHERE r.product_code = s.product_code);

    UPDATE r SET description = s.description, direction = s.direction
    FROM ref.transaction_type AS r JOIN #transaction_type AS s ON s.transaction_type_code = r.transaction_type_code;
    INSERT ref.transaction_type SELECT s.* FROM #transaction_type AS s
    WHERE NOT EXISTS (SELECT 1 FROM ref.transaction_type AS r WHERE r.transaction_type_code = s.transaction_type_code);

    UPDATE r SET channel_name = s.channel_name, is_digital = s.is_digital
    FROM ref.channel AS r JOIN #channel AS s ON s.channel_code = r.channel_code;
    INSERT ref.channel SELECT s.* FROM #channel AS s
    WHERE NOT EXISTS (SELECT 1 FROM ref.channel AS r WHERE r.channel_code = s.channel_code);

    COMMIT TRANSACTION;
END;
GO
