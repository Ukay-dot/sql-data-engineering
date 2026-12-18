/*
    Dimensional model (star schema) for transaction reporting.

    dim_customer is a Type 2 slowly changing dimension: when a customer's type,
    segment, home branch, risk rating or status changes, the old version is closed
    and a new one is opened. Each transaction links to the customer version that
    was valid on the transaction date, so a report on "transactions by high-risk
    customers last quarter" uses the risk rating at that time, not today's.

    dim_account and the reference dimensions are Type 1: changes overwrite.
*/
CREATE TABLE dw.dim_date
(
    date_key       INT          NOT NULL CONSTRAINT pk_dw_dim_date PRIMARY KEY,  -- yyyymmdd
    full_date      DATE         NOT NULL CONSTRAINT uq_dw_dim_date_full_date UNIQUE,
    [year]         SMALLINT     NOT NULL,
    [quarter]      TINYINT      NOT NULL,
    [month]        TINYINT      NOT NULL,
    month_name     VARCHAR(10)  NOT NULL,
    day_of_month   TINYINT      NOT NULL,
    day_of_week    TINYINT      NOT NULL,  -- 1 = Monday, independent of @@DATEFIRST
    day_name       VARCHAR(10)  NOT NULL,
    is_weekend     BIT          NOT NULL,
    year_month     CHAR(7)      NOT NULL   -- e.g. 2026-01
);

CREATE TABLE dw.dim_branch
(
    branch_key  INT IDENTITY(1, 1) NOT NULL CONSTRAINT pk_dw_dim_branch PRIMARY KEY,
    branch_code VARCHAR(10)   NOT NULL CONSTRAINT uq_dw_dim_branch_code UNIQUE,
    branch_name NVARCHAR(100) NOT NULL,
    region      NVARCHAR(50)  NOT NULL,
    opened_date DATE          NOT NULL
);

CREATE TABLE dw.dim_product
(
    product_key  INT IDENTITY(1, 1) NOT NULL CONSTRAINT pk_dw_dim_product PRIMARY KEY,
    product_code VARCHAR(10)   NOT NULL CONSTRAINT uq_dw_dim_product_code UNIQUE,
    product_name NVARCHAR(100) NOT NULL,
    product_type VARCHAR(20)   NOT NULL,
    is_lending   BIT           NOT NULL
);

CREATE TABLE dw.dim_channel
(
    channel_key  INT IDENTITY(1, 1) NOT NULL CONSTRAINT pk_dw_dim_channel PRIMARY KEY,
    channel_code VARCHAR(10)   NOT NULL CONSTRAINT uq_dw_dim_channel_code UNIQUE,
    channel_name NVARCHAR(100) NOT NULL,
    is_digital   BIT           NOT NULL
);

CREATE TABLE dw.dim_transaction_type
(
    transaction_type_key  INT IDENTITY(1, 1) NOT NULL CONSTRAINT pk_dw_dim_transaction_type PRIMARY KEY,
    transaction_type_code VARCHAR(20)   NOT NULL CONSTRAINT uq_dw_dim_transaction_type_code UNIQUE,
    description           NVARCHAR(100) NOT NULL,
    direction             CHAR(2)       NOT NULL
);

CREATE TABLE dw.dim_customer
(
    customer_key      INT IDENTITY(1, 1) NOT NULL CONSTRAINT pk_dw_dim_customer PRIMARY KEY,
    customer_id       VARCHAR(20)   NOT NULL,
    customer_type     VARCHAR(20)   NOT NULL,
    segment           VARCHAR(20)   NOT NULL,
    home_branch_key   INT           NOT NULL CONSTRAINT fk_dw_dim_customer_branch REFERENCES dw.dim_branch (branch_key),
    risk_rating       VARCHAR(10)   NOT NULL,
    status            VARCHAR(10)   NOT NULL,
    onboarding_date   DATE          NOT NULL,
    row_hash          VARBINARY(32) NOT NULL,  -- SHA-256 of the Type 2 attributes
    valid_from        DATE          NOT NULL,
    valid_to          DATE          NOT NULL,
    is_current        BIT           NOT NULL,
    inserted_batch_id INT           NOT NULL,
    updated_batch_id  INT           NULL,
    CONSTRAINT ck_dw_dim_customer_validity CHECK (valid_from <= valid_to)
);

-- At most one current version per customer.
CREATE UNIQUE INDEX ux_dw_dim_customer_current ON dw.dim_customer (customer_id) WHERE is_current = 1;
CREATE UNIQUE INDEX ux_dw_dim_customer_history ON dw.dim_customer (customer_id, valid_from);

CREATE TABLE dw.dim_account
(
    account_key       INT IDENTITY(1, 1) NOT NULL CONSTRAINT pk_dw_dim_account PRIMARY KEY,
    account_id        VARCHAR(20)   NOT NULL CONSTRAINT uq_dw_dim_account_id UNIQUE,
    customer_id       VARCHAR(20)   NOT NULL,
    product_key       INT           NOT NULL CONSTRAINT fk_dw_dim_account_product REFERENCES dw.dim_product (product_key),
    branch_key        INT           NOT NULL CONSTRAINT fk_dw_dim_account_branch REFERENCES dw.dim_branch (branch_key),
    open_date         DATE          NOT NULL,
    close_date        DATE          NULL,
    status            VARCHAR(10)   NOT NULL,
    row_hash          VARBINARY(32) NOT NULL,
    inserted_batch_id INT           NOT NULL,
    updated_batch_id  INT           NULL
);

CREATE TABLE dw.fact_transaction
(
    transaction_key      BIGINT IDENTITY(1, 1) NOT NULL CONSTRAINT pk_dw_fact_transaction PRIMARY KEY,
    transaction_id       VARCHAR(20)    NOT NULL CONSTRAINT uq_dw_fact_transaction_id UNIQUE,
    date_key             INT            NOT NULL CONSTRAINT fk_dw_fact_transaction_date REFERENCES dw.dim_date (date_key),
    transaction_ts       DATETIME2(0)   NOT NULL,
    value_date           DATE           NOT NULL,
    account_key          INT            NOT NULL CONSTRAINT fk_dw_fact_transaction_account REFERENCES dw.dim_account (account_key),
    customer_key         INT            NOT NULL CONSTRAINT fk_dw_fact_transaction_customer REFERENCES dw.dim_customer (customer_key),
    branch_key           INT            NOT NULL CONSTRAINT fk_dw_fact_transaction_branch REFERENCES dw.dim_branch (branch_key),
    product_key          INT            NOT NULL CONSTRAINT fk_dw_fact_transaction_product REFERENCES dw.dim_product (product_key),
    channel_key          INT            NOT NULL CONSTRAINT fk_dw_fact_transaction_channel REFERENCES dw.dim_channel (channel_key),
    transaction_type_key INT            NOT NULL CONSTRAINT fk_dw_fact_transaction_type REFERENCES dw.dim_transaction_type (transaction_type_key),
    amount               DECIMAL(18, 2) NOT NULL,  -- always positive
    signed_amount        DECIMAL(18, 2) NOT NULL,  -- credits positive, debits negative
    reference            VARCHAR(50)    NULL,
    batch_id             INT            NOT NULL,
    CONSTRAINT ck_dw_fact_transaction_amount CHECK (amount > 0)
);

CREATE INDEX ix_dw_fact_transaction_date ON dw.fact_transaction (date_key) INCLUDE (amount, signed_amount);
CREATE INDEX ix_dw_fact_transaction_batch ON dw.fact_transaction (batch_id);
GO
