# Data dictionary

Warehouse (`dw`) tables and the main operational tables. Staging tables mirror the source
files column for column and are described in the [README](../README.md#dataset).

## dw.fact_transaction

Grain: one row per posted transaction.

| Column | Type | Description |
|---|---|---|
| transaction_key | BIGINT | Surrogate key |
| transaction_id | VARCHAR(20) | Source transaction ID; unique, so a transaction can never be loaded twice |
| date_key | INT | Posting date, `yyyymmdd` → `dim_date` |
| transaction_ts | DATETIME2(0) | Posting timestamp |
| value_date | DATE | Date the funds take effect |
| account_key | INT | → `dim_account` |
| customer_key | INT | → `dim_customer`, the version valid on the posting date |
| branch_key | INT | Account's branch → `dim_branch` |
| product_key | INT | Account's product → `dim_product` |
| channel_key | INT | → `dim_channel` |
| transaction_type_key | INT | → `dim_transaction_type` |
| amount | DECIMAL(18,2) | Absolute amount; must be greater than zero |
| signed_amount | DECIMAL(18,2) | Positive for credits, negative for debits; sum it for net flow |
| reference | VARCHAR(50) | Source reference |
| batch_id | INT | Batch that loaded the row → `etl.batch_run` (lineage) |

## dw.dim_customer (Type 2)

Grain: one row per customer **version**.

| Column | Type | Description |
|---|---|---|
| customer_key | INT | Surrogate key, one per version |
| customer_id | VARCHAR(20) | Source customer ID (natural key) |
| customer_type | VARCHAR(20) | INDIVIDUAL, SME, CORPORATE *(tracked)* |
| segment | VARCHAR(20) | MASS, AFFLUENT, PRIVATE, SME, CORPORATE *(tracked)* |
| home_branch_key | INT | → `dim_branch` *(tracked)* |
| risk_rating | VARCHAR(10) | LOW, MEDIUM, HIGH *(tracked)* |
| status | VARCHAR(10) | ACTIVE, DORMANT, CLOSED *(tracked)* |
| onboarding_date | DATE | Type 1: corrections overwrite every version |
| row_hash | VARBINARY(32) | SHA-256 of the tracked attributes, used to detect change |
| valid_from / valid_to | DATE | Period the version applies to; `valid_to = 9999-12-31` for the current version |
| is_current | BIT | 1 for the current version (enforced unique per customer) |
| inserted_batch_id / updated_batch_id | INT | Batches that created and last changed the row |

## dw.dim_account (Type 1)

| Column | Type | Description |
|---|---|---|
| account_key | INT | Surrogate key |
| account_id | VARCHAR(20) | Source account ID (unique) |
| customer_id | VARCHAR(20) | Owning customer (natural key; join to the version needed) |
| product_key / branch_key | INT | → `dim_product`, `dim_branch` |
| open_date / close_date | DATE | `close_date` is set only when status is CLOSED |
| status | VARCHAR(10) | ACTIVE, DORMANT, CLOSED |
| row_hash | VARBINARY(32) | SHA-256 of all attributes |

## Reference dimensions

| Table | Natural key | Attributes |
|---|---|---|
| dw.dim_branch | branch_code | branch_name, region, opened_date |
| dw.dim_product | product_code | product_name, product_type (CURRENT, SAVINGS, TERM_DEPOSIT, LOAN), is_lending |
| dw.dim_channel | channel_code | channel_name, is_digital |
| dw.dim_transaction_type | transaction_type_code | description, direction (DR / CR) |
| dw.dim_date | date_key (`yyyymmdd`) | year, quarter, month, day of week (Monday = 1), weekend flag, year_month; 2015–2030 |

## Operational tables

| Table | Grain | Purpose |
|---|---|---|
| etl.batch_run | One row per run | Business date, status (RUNNING / SUCCEEDED / FAILED), timings, error message |
| etl.step_log | One row per step | Row counts at each step of a batch |
| etl.reconciliation_result | One row per check | Expected vs actual value; `passed` is computed |
| dq.rule | One row per rule | Rule code, entity, name and description |
| dq.rejected_record | One row per rule broken by a row | Source row number, natural key, rule, original values as JSON |

## Reporting views

| View | Use |
|---|---|
| rpt.v_batch_summary | Daily operations check: status, volume, rejections, failed checks |
| rpt.v_dq_rejections_by_rule | Data-quality trend by rule, for raising issues with source-system owners |
| rpt.v_daily_transaction_summary | Count, gross and net amount by date, channel and transaction type |
| rpt.v_customer_attribute_changes | Every change to a tracked customer attribute, with old and new values |
