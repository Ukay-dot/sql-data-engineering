/*
    Staging.
    *_raw tables hold each file exactly as received: every column is text, so a
    malformed value can never stop the file from loading. BULK INSERT writes to
    the *_load views, which leave out row_id so the identity column numbers rows.

    *_valid tables hold typed rows that passed every data-quality rule.
    All staging tables are emptied at the start of each batch.
*/
CREATE TABLE stg.customer_raw
(
    row_id           INT IDENTITY(1, 1) NOT NULL CONSTRAINT pk_stg_customer_raw PRIMARY KEY,
    customer_id      NVARCHAR(100) NULL,
    customer_type    NVARCHAR(100) NULL,
    segment          NVARCHAR(100) NULL,
    home_branch_code NVARCHAR(100) NULL,
    risk_rating      NVARCHAR(100) NULL,
    status           NVARCHAR(100) NULL,
    onboarding_date  NVARCHAR(100) NULL,
    last_updated_ts  NVARCHAR(100) NULL
);
GO
CREATE VIEW stg.customer_load AS
SELECT customer_id, customer_type, segment, home_branch_code, risk_rating, status,
       onboarding_date, last_updated_ts
FROM stg.customer_raw;
GO

CREATE TABLE stg.account_raw
(
    row_id       INT IDENTITY(1, 1) NOT NULL CONSTRAINT pk_stg_account_raw PRIMARY KEY,
    account_id   NVARCHAR(100) NULL,
    customer_id  NVARCHAR(100) NULL,
    product_code NVARCHAR(100) NULL,
    branch_code  NVARCHAR(100) NULL,
    open_date    NVARCHAR(100) NULL,
    close_date   NVARCHAR(100) NULL,
    status       NVARCHAR(100) NULL
);
GO
CREATE VIEW stg.account_load AS
SELECT account_id, customer_id, product_code, branch_code, open_date, close_date, status
FROM stg.account_raw;
GO

CREATE TABLE stg.transaction_raw
(
    row_id                INT IDENTITY(1, 1) NOT NULL CONSTRAINT pk_stg_transaction_raw PRIMARY KEY,
    transaction_id        NVARCHAR(100) NULL,
    account_id            NVARCHAR(100) NULL,
    transaction_ts        NVARCHAR(100) NULL,
    value_date            NVARCHAR(100) NULL,
    transaction_type_code NVARCHAR(100) NULL,
    channel_code          NVARCHAR(100) NULL,
    amount                NVARCHAR(100) NULL,
    reference             NVARCHAR(100) NULL
);
GO
CREATE VIEW stg.transaction_load AS
SELECT transaction_id, account_id, transaction_ts, value_date, transaction_type_code,
       channel_code, amount, reference
FROM stg.transaction_raw;
GO

CREATE TABLE stg.control_raw
(
    file_name    NVARCHAR(100) NULL,
    record_count NVARCHAR(100) NULL,
    amount_total NVARCHAR(100) NULL
);

CREATE TABLE stg.customer_valid
(
    customer_id      VARCHAR(20)  NOT NULL CONSTRAINT pk_stg_customer_valid PRIMARY KEY,
    customer_type    VARCHAR(20)  NOT NULL,
    segment          VARCHAR(20)  NOT NULL,
    home_branch_code VARCHAR(10)  NOT NULL,
    risk_rating      VARCHAR(10)  NOT NULL,
    status           VARCHAR(10)  NOT NULL,
    onboarding_date  DATE         NOT NULL,
    last_updated_ts  DATETIME2(0) NOT NULL
);

CREATE TABLE stg.account_valid
(
    account_id   VARCHAR(20) NOT NULL CONSTRAINT pk_stg_account_valid PRIMARY KEY,
    customer_id  VARCHAR(20) NOT NULL,
    product_code VARCHAR(10) NOT NULL,
    branch_code  VARCHAR(10) NOT NULL,
    open_date    DATE        NOT NULL,
    close_date   DATE        NULL,
    status       VARCHAR(10) NOT NULL
);

CREATE TABLE stg.transaction_valid
(
    transaction_id        VARCHAR(20)    NOT NULL CONSTRAINT pk_stg_transaction_valid PRIMARY KEY,
    account_id            VARCHAR(20)    NOT NULL,
    transaction_ts        DATETIME2(0)   NOT NULL,
    value_date            DATE           NOT NULL,
    transaction_type_code VARCHAR(20)    NOT NULL,
    channel_code          VARCHAR(10)    NOT NULL,
    amount                DECIMAL(18, 2) NOT NULL,
    reference             VARCHAR(50)    NULL
);
GO
