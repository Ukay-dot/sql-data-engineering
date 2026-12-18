/*
    Data-quality rules and rejected rows.
    A row that breaks any rule is kept out of the warehouse and written to
    dq.rejected_record once per rule it breaks, with the original values as JSON,
    so operations staff can investigate and ask the source system to correct it.
*/
CREATE TABLE dq.[rule]
(
    rule_code   CHAR(3)       NOT NULL CONSTRAINT pk_dq_rule PRIMARY KEY,
    entity      VARCHAR(20)   NOT NULL,
    rule_name   NVARCHAR(100) NOT NULL,
    description NVARCHAR(400) NOT NULL
);

INSERT dq.[rule] (rule_code, entity, rule_name, description)
VALUES
    ('C01', 'customer', 'Missing customer ID', 'customer_id is empty.'),
    ('C02', 'customer', 'Duplicate customer ID', 'customer_id appears more than once in the file. Every copy is rejected because the correct one cannot be identified.'),
    ('C03', 'customer', 'Invalid code value', 'customer_type, segment, risk_rating or status is not an approved value.'),
    ('C04', 'customer', 'Unknown home branch', 'home_branch_code is not in branch reference data.'),
    ('C05', 'customer', 'Invalid date', 'onboarding_date is not a valid date or is after the business date, or last_updated_ts is not a valid timestamp.'),
    ('A01', 'account', 'Missing account ID', 'account_id is empty.'),
    ('A02', 'account', 'Duplicate account ID', 'account_id appears more than once in the file. Every copy is rejected.'),
    ('A03', 'account', 'Unknown customer', 'customer_id is neither a valid customer in this batch nor a customer already in the warehouse.'),
    ('A04', 'account', 'Unknown product', 'product_code is not in product reference data.'),
    ('A05', 'account', 'Unknown branch', 'branch_code is not in branch reference data.'),
    ('A06', 'account', 'Invalid status', 'status is not an approved account status.'),
    ('A07', 'account', 'Invalid or inconsistent dates', 'open_date is invalid or after the business date; close_date is invalid, before open_date or after the business date; or close_date does not agree with status CLOSED.'),
    ('T01', 'transaction', 'Missing transaction ID', 'transaction_id is empty.'),
    ('T02', 'transaction', 'Duplicate transaction ID', 'transaction_id appears more than once in the file. Every copy is rejected.'),
    ('T03', 'transaction', 'Unknown account', 'account_id is neither a valid account in this batch nor an account already in the warehouse.'),
    ('T04', 'transaction', 'Invalid amount', 'amount is not numeric or is not greater than zero.'),
    ('T05', 'transaction', 'Unknown code', 'transaction_type_code or channel_code is not in reference data.'),
    ('T06', 'transaction', 'Outside business date', 'transaction_ts is not a valid timestamp or does not fall on the business date, or value_date is not a valid date.'),
    ('T07', 'transaction', 'Already loaded', 'transaction_id was already loaded by an earlier batch.');

CREATE TABLE dq.rejected_record
(
    rejected_record_id BIGINT IDENTITY(1, 1) NOT NULL CONSTRAINT pk_dq_rejected_record PRIMARY KEY,
    batch_id           INT            NOT NULL,
    entity             VARCHAR(20)    NOT NULL,
    source_row_id      INT            NOT NULL,
    natural_key        NVARCHAR(100)  NULL,
    rule_code          CHAR(3)        NOT NULL CONSTRAINT fk_dq_rejected_record_rule REFERENCES dq.[rule] (rule_code),
    raw_record         NVARCHAR(MAX)  NOT NULL,
    rejected_at        DATETIME2(0)   NOT NULL CONSTRAINT df_dq_rejected_record_rejected_at DEFAULT SYSUTCDATETIME()
);

CREATE INDEX ix_dq_rejected_record_batch ON dq.rejected_record (batch_id, entity, rule_code);
GO
