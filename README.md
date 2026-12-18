# Banking Data Warehouse ETL with SQL Server

[![CI](https://github.com/Ukay-dot/sql-data-engineering/actions/workflows/ci.yml/badge.svg)](https://github.com/Ukay-dot/sql-data-engineering/actions/workflows/ci.yml)

A daily ETL pipeline, written in T-SQL, that loads core-banking extracts into a SQL Server
star schema. It validates every row against documented data-quality rules, keeps
customer history (Type 2), reconciles against the source system's control totals and
rolls back the whole day if anything does not add up.

All data is **synthetic**, produced by a seeded generator in this repository. No real
bank, customer or employer data is used.

---

## Business problem

Finance, risk and regulatory reports are only as reliable as the warehouse underneath
them. In a bank, the daily load from the core banking system has to cope with problems
that happen in practice:

- **Bad records:** missing IDs, duplicates, codes that are not in reference data,
  negative amounts, transactions dated outside the business day.
- **Incomplete files:** a transfer that is cut off partway delivers a file that
  *looks* fine but silently drops transactions.
- **Re-sent data:** the source re-sends records from an earlier day, which would
  double-count balances if loaded again.
- **Changing customer attributes:** a customer's risk rating or segment changes,
  but a report on last quarter must use the rating that applied *at the time*.

The pipeline is designed so that the warehouse either contains a complete, reconciled day
or nothing at all for that day, and every rejected record can be traced and explained.

## What this project demonstrates

| Skill | Where |
|---|---|
| Dimensional modelling (star schema, surrogate keys, date dimension) | [`sql/06_warehouse_tables.sql`](sql/06_warehouse_tables.sql) |
| Slowly changing dimension Type 2 with hash-based change detection | [`sql/10_dimension_load_procedures.sql`](sql/10_dimension_load_procedures.sql) |
| Table-driven data-quality rules with a quarantine table | [`sql/09_validation_procedures.sql`](sql/09_validation_procedures.sql) |
| Control-total and post-load reconciliation | [`sql/08_…`](sql/08_stage_and_control_check.sql), [`sql/12_…`](sql/12_post_load_reconciliation.sql) |
| Transactional, restartable orchestration with audit logging | [`sql/13_run_daily_load.sql`](sql/13_run_daily_load.sql) |
| Bulk file loading (`BULK INSERT`) and safe dynamic SQL | [`sql/07_utility_procedures.sql`](sql/07_utility_procedures.sql) |
| Window functions, CTEs, `CROSS APPLY`, JSON output | throughout |
| Automated testing, including fault injection, run in CI against a real SQL Server | [`tests/`](tests/), [`.github/workflows/ci.yml`](.github/workflows/ci.yml) |

## Architecture

```mermaid
flowchart LR
    subgraph Source["Core banking extracts (daily)"]
        F1[customers.csv]
        F2[accounts.csv]
        F3[transactions.csv]
        F4[control.csv]
    end

    subgraph Staging["stg: rebuilt each batch"]
        R[(*_raw<br/>all text)]
        V[(*_valid<br/>typed)]
    end

    Q[(dq.rejected_record)]
    W[(dw: star schema)]
    A[(etl: batch audit,<br/>step log,<br/>reconciliation)]

    F1 & F2 & F3 --> |BULK INSERT| R
    F4 --> |BULK INSERT| C{Control totals<br/>match?}
    R --> C
    C -- no --> STOP([Batch FAILED<br/>nothing loaded])
    C -- yes --> DQ{19 data-quality<br/>rules}
    DQ -- fails a rule --> Q
    DQ -- passes all --> V
    V --> |one transaction| W
    W --> P{Post-load<br/>reconciliation}
    P -- mismatch --> RB([ROLLBACK<br/>batch FAILED])
    P -- balanced --> OK([COMMIT<br/>batch SUCCEEDED])
    C & DQ & P -.-> A
```

## Data model

```mermaid
erDiagram
    fact_transaction }o--|| dim_date : date_key
    fact_transaction }o--|| dim_account : account_key
    fact_transaction }o--|| dim_customer : "customer_key (version valid on the transaction date)"
    fact_transaction }o--|| dim_branch : branch_key
    fact_transaction }o--|| dim_product : product_key
    fact_transaction }o--|| dim_channel : channel_key
    fact_transaction }o--|| dim_transaction_type : transaction_type_key
    dim_customer }o--|| dim_branch : home_branch_key
    dim_account }o--|| dim_product : product_key
    dim_account }o--|| dim_branch : branch_key

    dim_customer {
        int customer_key PK
        varchar customer_id "natural key"
        varchar segment "Type 2"
        varchar risk_rating "Type 2"
        varchar status "Type 2"
        date valid_from
        date valid_to
        bit is_current
        varbinary row_hash
    }
    fact_transaction {
        bigint transaction_key PK
        varchar transaction_id "unique"
        decimal amount "always positive"
        decimal signed_amount "credit +, debit -"
        int batch_id "lineage"
    }
```

Column-level descriptions are in [`docs/data_dictionary.md`](docs/data_dictionary.md).

## Dataset

[`generator/generate_data.py`](generator/generate_data.py) simulates a fictional retail bank with
eight branches and six products over three business days (5–7 January 2026):

| File | Content | Rows per day |
|---|---|---|
| `customers.csv` | Full snapshot of the customer master | ~1,510–1,560 |
| `accounts.csv` | Full snapshot of the account master | ~2,520–2,610 |
| `transactions.csv` | Transactions posted that day | ~4,010 |
| `control.csv` | Record counts and amount total sent by the "source system" | 3 |

From day to day, about 2% of active customers change segment, risk rating, home branch or
status, 25 new customers are onboarded and 10 accounts are closed.

Each day the generator also **injects known problems** (bad codes, duplicates, re-sent
records and so on) and writes them to `expected_results.json`. The tests compare the
pipeline's rejections against this file, so "the pipeline catches bad data" is a checked
claim, not an assertion. The generator is seeded: the same command always produces the
same files, and a test verifies this.

## Data-quality rules

A row that breaks any rule is kept out of the warehouse and written to `dq.rejected_record`
once for each rule it breaks, with its original values stored as JSON.

| Code | Rule | Code | Rule |
|---|---|---|---|
| C01 | Missing customer ID | A05 | Unknown branch |
| C02 | Duplicate customer ID | A06 | Invalid account status |
| C03 | Invalid customer type, segment, risk rating or status | A07 | Invalid or inconsistent open/close dates |
| C04 | Unknown home branch | T01 | Missing transaction ID |
| C05 | Invalid or future onboarding date | T02 | Duplicate transaction ID |
| A01 | Missing account ID | T03 | Unknown account |
| A02 | Duplicate account ID | T04 | Amount not numeric or not positive |
| A03 | Unknown customer | T05 | Unknown transaction type or channel |
| A04 | Unknown product | T06 / T07 | Outside the business date / already loaded |

The full definitions are stored in the database (`dq.rule`) so reports can show them.

## Results

Output of `python -m bankdw.run` on the sample data:

```
batch_id  business_date  status     transactions_loaded  rows_rejected  failed_checks
1         2026-01-05     SUCCEEDED  4000                 33             0
2         2026-01-06     SUCCEEDED  4000                 36             0
3         2026-01-07     SUCCEEDED  4000                 36             0
```

**Every injected problem was caught, and no valid row was rejected.** Across the three days,
105 rows were quarantined, exactly the number injected. The 3 rows above the 33 on days 2
and 3 are records re-sent from the previous day, and each is flagged under two rules:
outside the business date (T06) and already loaded (T07).

**Reconciliation for 6 January (batch 2)** (from `etl.reconciliation_result`):

| Stage | Entity | Check | Expected | Actual |
|---|---|---|---|---|
| Pre-load | transaction | Control record count = rows staged | 4,016 | 4,016 |
| Pre-load | transaction | Control amount total = amount staged | 1,624,465.28 | 1,624,465.28 |
| Post-load | customer | Accepted rows match current dim_customer version | 1,525 | 1,525 |
| Post-load | transaction | Rows received = accepted + rejected | 4,016 | 4,016 |
| Post-load | transaction | Rows loaded to fact = rows accepted | 4,000 | 4,000 |
| Post-load | transaction | Amount received = loaded + rejected | 1,624,465.28 | 1,624,465.28 |

**Customer history.** The warehouse holds 1,606 customer versions for 1,550 customers.
The 56 changes are 20 home-branch moves, 16 risk-rating changes, 12 segment changes
and 8 customers becoming dormant. Each is visible in `rpt.v_customer_attribute_changes`:

```
customer_id  changed_on  attribute         old_value  new_value
C0000054     2026-01-06  segment           MASS       AFFLUENT
C0000061     2026-01-06  home_branch_code  BR004      BR003
```

Transactions before a change link to the old version and transactions after it link
to the new one. The tests check this for every row.

**Failure handling** (verified by the tests, see below):

| Scenario | Outcome |
|---|---|
| Transaction file loses its last 50 rows in transit | Batch stops at the control check; nothing validated or loaded; shortfall of 50 recorded |
| Post-load totals do not balance (fault injected) | All dimension and fact changes for the day rolled back; failed checks still recorded |
| Same business date run twice | Refused; no duplicate data |
| Business date earlier than one already loaded | Refused, to protect the Type 2 history |
| Files missing | Batch marked FAILED with the error message |
| Previously failed date re-run after the fix | Loads cleanly |

### Recommendations for a team running a load like this

1. **Insist on a control file from the source system.** Without one, a truncated file is
   indistinguishable from a quiet day. The control check is cheap and is the only defence
   against that failure.
2. **Quarantine and report rejected rows; never drop them silently.** `rpt.v_dq_rejections_by_rule`
   gives operations a daily list to raise with the source-system owners, and a trend that
   shows whether data quality is improving.
3. **Load each business day as one transaction.** Reports then never show a half-loaded
   day, and a failed day can be re-run after the fix with no manual clean-up.
4. **Keep history on attributes that regulatory and risk reports filter on** (risk rating,
   segment, status), so past reports can be reproduced exactly.

## Testing

```
31 passed
```

| Test file | What it proves |
|---|---|
| `test_data_quality.py` | Rejections per rule and per day exactly match the injected problems; duplicates reject every copy; original values are kept |
| `test_reconciliation.py` | All checks pass; fact counts and amounts equal the generator's totals; debit/credit signs are correct; no transaction loaded twice |
| `test_dimensions.py` | One current version per customer; no gaps or overlaps in history; versions opened and closed match the changes generated; point-in-time joins are correct |
| `test_failure_handling.py` | The six failure scenarios above, including a fault injected into the fact load to prove the rollback |
| `test_generator.py` | The sample data is reproducible and its control files are correct |

The suite was checked by deliberately weakening rule T04 (allowing negative amounts):
the data-quality tests failed, and the fact table's `CHECK (amount > 0)` constraint also
blocked the load, a second line of defence.

## How to run

Requirements: Docker and Python 3.10+.

Start SQL Server 2022 (Developer edition) in a container:

```bash
docker compose up -d --wait
```

Install the Python dependencies (used for deployment, running and tests):

```bash
pip install -r requirements.txt
```

Create the database and load reference data:

```bash
python -m bankdw.deploy --recreate
```

Load all three sample business days:

```bash
python -m bankdw.run
```

Run the test suite:

```bash
python -m pytest
```

Connect with SSMS or Azure Data Studio to `localhost,1433` (user `sa`, password from
`docker-compose.yml`) to explore the `rpt` views. To regenerate the sample data:

```bash
python generator/generate_data.py
```

## Repository structure

```
├── sql/                    T-SQL, deployed in file order
│   ├── 00–06               database, schemas and tables (ref, stg, dq, etl, dw)
│   ├── 07                  helpers: BULK INSERT wrapper, calendar, reference load
│   ├── 08–12               staging, control check, validation, dimension and fact loads, reconciliation
│   ├── 13_run_daily_load   the orchestrator
│   └── 14_reporting_views  rpt views for operations and data quality
├── data/
│   ├── reference/          branches, products, transaction types, channels
│   └── landing/YYYY-MM-DD/ daily extracts + control file + expected_results.json
├── generator/              synthetic data generator (Python)
├── bankdw/                 deploy and run commands (Python)
├── tests/                  pytest suite
├── docs/                   data dictionary
└── docker-compose.yml      local SQL Server
```

## Design decisions

- **All logic is in T-SQL stored procedures.** Python only deploys scripts, calls
  `etl.usp_run_daily_load` and runs the tests. Any scheduler can call the same procedure,
  whether SQL Server Agent, an SSIS Execute SQL Task or Airflow.
- **Raw staging tables are all text.** A malformed value (`N/A` in an amount column) must
  become a rejected row with an explanation, not a failed `BULK INSERT`.
- **Duplicates reject every copy.** When two rows share a transaction ID, the pipeline cannot
  know which is correct, so both go to quarantine for investigation.
- **`UPDATE` + `INSERT` rather than `MERGE`.** It is easier to read and log step by step, and it
  avoids `MERGE`'s documented concurrency pitfalls.
- **A row missing from a snapshot is not treated as a deletion.** A customer absent from
  today's file (or rejected today) keeps its current version. Detecting deletions would need
  an explicit signal from the source.
- **Post-load reconciliation returns results instead of writing them.** It runs inside the
  transaction; results captured in a table variable survive a rollback, so a failed batch
  still shows *why* it failed.

### How this maps to SSIS

The project uses plain T-SQL so it runs anywhere, including CI. In an SSIS package, the
same design maps as follows:

| This project | SSIS equivalent |
|---|---|
| `etl.usp_stage_files` (BULK INSERT) | Data Flow: Flat File Source → OLE DB Destination |
| `etl.usp_check_control_totals` | Execute SQL Task with a precedence constraint on the result |
| Validation procedures | Data Flow with Conditional Split / Lookup, error output to a quarantine table |
| `etl.usp_load_dim_customer` | Slowly Changing Dimension transform or a hash-based Lookup pattern |
| Batch transaction + rollback | Sequence container with `TransactionOption = Required` |
| `etl.batch_run`, `etl.step_log` | SSIS logging / SSISDB catalog reports |

## Limitations and next steps

- Single currency; a multi-currency version would add an FX rate dimension and amounts in
  reporting currency.
- Transactions only reference accounts already known to the warehouse or in the same batch;
  late-arriving accounts are rejected (T03) rather than held for a later retry.
- Volumes are small (≈4,000 transactions/day). At production volumes the fact table would be
  partitioned by date and the validation step batched.
- Next: a balance snapshot fact (end-of-day balance per account) to support the
  [financial performance](https://github.com/Ukay-dot/banking-financial-analytics) project.

---

Part of my [data analytics portfolio](https://github.com/Ukay-dot).
