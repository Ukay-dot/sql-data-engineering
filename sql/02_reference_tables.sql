/*
    Reference data. Branches, products, transaction types and channels are loaded
    from the CSV files in data/reference by etl.usp_load_reference. Domain values are small,
    stable code lists, so they are seeded here.
*/
CREATE TABLE ref.branch
(
    branch_code VARCHAR(10)   NOT NULL CONSTRAINT pk_ref_branch PRIMARY KEY,
    branch_name NVARCHAR(100) NOT NULL,
    region      NVARCHAR(50)  NOT NULL,
    opened_date DATE          NOT NULL
);

CREATE TABLE ref.product
(
    product_code VARCHAR(10)   NOT NULL CONSTRAINT pk_ref_product PRIMARY KEY,
    product_name NVARCHAR(100) NOT NULL,
    product_type VARCHAR(20)   NOT NULL,
    is_lending   BIT           NOT NULL
);

CREATE TABLE ref.transaction_type
(
    transaction_type_code VARCHAR(20)   NOT NULL CONSTRAINT pk_ref_transaction_type PRIMARY KEY,
    description           NVARCHAR(100) NOT NULL,
    direction             CHAR(2)       NOT NULL
        CONSTRAINT ck_ref_transaction_type_direction CHECK (direction IN ('DR', 'CR'))
);

CREATE TABLE ref.channel
(
    channel_code VARCHAR(10)   NOT NULL CONSTRAINT pk_ref_channel PRIMARY KEY,
    channel_name NVARCHAR(100) NOT NULL,
    is_digital   BIT           NOT NULL
);

CREATE TABLE ref.domain_value
(
    domain_name  VARCHAR(30) NOT NULL,
    domain_value VARCHAR(30) NOT NULL,
    CONSTRAINT pk_ref_domain_value PRIMARY KEY (domain_name, domain_value)
);

INSERT ref.domain_value (domain_name, domain_value)
VALUES ('CUSTOMER_TYPE', 'INDIVIDUAL'), ('CUSTOMER_TYPE', 'SME'), ('CUSTOMER_TYPE', 'CORPORATE'),
       ('CUSTOMER_SEGMENT', 'MASS'), ('CUSTOMER_SEGMENT', 'AFFLUENT'), ('CUSTOMER_SEGMENT', 'PRIVATE'),
       ('CUSTOMER_SEGMENT', 'SME'), ('CUSTOMER_SEGMENT', 'CORPORATE'),
       ('RISK_RATING', 'LOW'), ('RISK_RATING', 'MEDIUM'), ('RISK_RATING', 'HIGH'),
       ('CUSTOMER_STATUS', 'ACTIVE'), ('CUSTOMER_STATUS', 'DORMANT'), ('CUSTOMER_STATUS', 'CLOSED'),
       ('ACCOUNT_STATUS', 'ACTIVE'), ('ACCOUNT_STATUS', 'DORMANT'), ('ACCOUNT_STATUS', 'CLOSED');
GO
