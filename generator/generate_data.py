"""Generate synthetic daily extracts from a fictional retail bank's core banking system.

The bank, its customers, accounts and transactions are entirely synthetic. The
output mimics what a warehouse team typically receives each business day:

* customers.csv     - full snapshot of the customer master
* accounts.csv      - full snapshot of the account master
* transactions.csv  - that day's posted transactions (delta)
* control.csv       - record counts and amount totals sent by the source system

Known data-quality problems are injected on purpose, and every injected problem
is written to ``expected_results.json``. The test suite uses that file to prove
the pipeline rejects exactly the bad rows and nothing else.

Run from the repository root:

    python generator/generate_data.py
"""

from __future__ import annotations

import argparse
import csv
import json
import random
from collections import Counter
from dataclasses import dataclass
from datetime import date, datetime, timedelta
from decimal import Decimal, InvalidOperation
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]
REFERENCE_DIR = REPO_ROOT / "data" / "reference"

CUSTOMER_COLUMNS = [
    "customer_id", "customer_type", "segment", "home_branch_code",
    "risk_rating", "status", "onboarding_date", "last_updated_ts",
]
ACCOUNT_COLUMNS = [
    "account_id", "customer_id", "product_code", "branch_code",
    "open_date", "close_date", "status",
]
TRANSACTION_COLUMNS = [
    "transaction_id", "account_id", "transaction_ts", "value_date",
    "transaction_type_code", "channel_code", "amount", "reference",
]

# Transaction mix per product type: (type, channels, relative weight, lognormal mu, sigma)
TRANSACTION_PROFILES = {
    "CURRENT": [
        ("CARD_PAYMENT", ["POS"], 35, 3.4, 0.9),
        ("TRANSFER_OUT", ["MOBILE", "INTERNET", "BRANCH"], 20, 5.0, 1.0),
        ("TRANSFER_IN", ["MOBILE", "INTERNET"], 15, 5.4, 1.0),
        ("WITHDRAWAL", ["ATM", "BRANCH"], 15, 4.2, 0.6),
        ("DEPOSIT", ["BRANCH", "ATM"], 10, 5.2, 0.9),
        ("FEE", ["SYSTEM"], 5, 1.6, 0.4),
    ],
    "SAVINGS": [
        ("TRANSFER_IN", ["MOBILE", "INTERNET"], 45, 5.3, 1.0),
        ("TRANSFER_OUT", ["MOBILE", "INTERNET"], 25, 5.5, 1.0),
        ("DEPOSIT", ["BRANCH"], 20, 5.6, 0.9),
        ("WITHDRAWAL", ["BRANCH", "ATM"], 10, 4.8, 0.7),
    ],
    "LOAN": [
        ("LOAN_REPAYMENT", ["SYSTEM", "MOBILE", "BRANCH"], 100, 6.0, 0.5),
    ],
}

# Business customers transact in larger amounts.
BUSINESS_AMOUNT_MULTIPLIER = 6


@dataclass
class Customer:
    customer_id: str
    customer_type: str
    segment: str
    home_branch_code: str
    risk_rating: str
    status: str
    onboarding_date: date
    last_updated_ts: datetime

    def row(self) -> dict:
        return {
            "customer_id": self.customer_id,
            "customer_type": self.customer_type,
            "segment": self.segment,
            "home_branch_code": self.home_branch_code,
            "risk_rating": self.risk_rating,
            "status": self.status,
            "onboarding_date": self.onboarding_date.isoformat(),
            "last_updated_ts": self.last_updated_ts.strftime("%Y-%m-%d %H:%M:%S"),
        }


@dataclass
class Account:
    account_id: str
    customer_id: str
    product_code: str
    branch_code: str
    open_date: date
    close_date: date | None
    status: str

    def row(self) -> dict:
        return {
            "account_id": self.account_id,
            "customer_id": self.customer_id,
            "product_code": self.product_code,
            "branch_code": self.branch_code,
            "open_date": self.open_date.isoformat(),
            "close_date": self.close_date.isoformat() if self.close_date else "",
            "status": self.status,
        }


def read_codes(file_name: str, key: str) -> list[str]:
    with open(REFERENCE_DIR / file_name, newline="") as handle:
        return [row[key] for row in csv.DictReader(handle)]


def read_product_types() -> dict[str, str]:
    with open(REFERENCE_DIR / "products.csv", newline="") as handle:
        return {row["product_code"]: row["product_type"] for row in csv.DictReader(handle)}


def parse_amount(value: str) -> Decimal | None:
    """Mirror SQL Server's TRY_CONVERT(DECIMAL(18,2), value): None if not numeric."""
    try:
        return Decimal(value)
    except InvalidOperation:
        return None


class BankSimulator:
    """Keeps the state of the fictional bank from one business day to the next."""

    def __init__(self, seed: int, n_customers: int, txns_per_day: int):
        self.rng = random.Random(seed)
        self.n_customers = n_customers
        self.txns_per_day = txns_per_day
        self.branches = read_codes("branches.csv", "branch_code")
        self.product_types = read_product_types()
        self.customers: dict[str, Customer] = {}
        self.accounts: dict[str, Account] = {}
        self._customer_seq = 0
        self._account_seq = 0
        self._txn_seq = 0
        self.previous_day_transactions: list[dict] = []

    # ---- id helpers -------------------------------------------------------------
    def next_customer_id(self) -> str:
        self._customer_seq += 1
        return f"C{self._customer_seq:07d}"

    def next_account_id(self) -> str:
        self._account_seq += 1
        return f"A{self._account_seq:08d}"

    def next_transaction_id(self) -> str:
        self._txn_seq += 1
        return f"T{self._txn_seq:010d}"

    # ---- entity creation ---------------------------------------------------------
    def random_date(self, start: date, end: date) -> date:
        return start + timedelta(days=self.rng.randint(0, (end - start).days))

    def new_customer(self, business_date: date, onboarded_today: bool) -> Customer:
        rng = self.rng
        customer_type = rng.choices(["INDIVIDUAL", "SME", "CORPORATE"], [85, 12, 3])[0]
        if customer_type == "INDIVIDUAL":
            segment = rng.choices(["MASS", "AFFLUENT", "PRIVATE"], [80, 17, 3])[0]
        else:
            segment = customer_type
        onboarding = (
            business_date if onboarded_today
            else self.random_date(date(2015, 1, 1), business_date - timedelta(days=30))
        )
        customer = Customer(
            customer_id=self.next_customer_id(),
            customer_type=customer_type,
            segment=segment,
            home_branch_code=rng.choice(self.branches),
            risk_rating=rng.choices(["LOW", "MEDIUM", "HIGH"], [70, 25, 5])[0],
            status="ACTIVE" if onboarded_today else rng.choices(["ACTIVE", "DORMANT"], [92, 8])[0],
            onboarding_date=onboarding,
            last_updated_ts=datetime.combine(onboarding, datetime.min.time()) + timedelta(hours=9),
        )
        self.customers[customer.customer_id] = customer
        self.open_accounts_for(customer, business_date, onboarded_today)
        return customer

    def open_accounts_for(self, customer: Customer, business_date: date, today: bool) -> None:
        rng = self.rng
        if customer.customer_type == "INDIVIDUAL":
            products = ["CUR01"]
            products += rng.sample(["SAV01", "TD12", "LN01"], k=rng.choices([0, 1, 2], [45, 40, 15])[0])
        else:
            products = ["CUR02"] + (["LN02"] if rng.random() < 0.4 else [])
        for product in products:
            branch = customer.home_branch_code if rng.random() < 0.85 else rng.choice(self.branches)
            open_date = business_date if today else self.random_date(
                customer.onboarding_date, business_date - timedelta(days=1)
            )
            status = "DORMANT" if customer.status == "DORMANT" and product != "LN01" else "ACTIVE"
            account = Account(self.next_account_id(), customer.customer_id, product, branch,
                              open_date, None, status)
            self.accounts[account.account_id] = account

    def customer_row_template(self, business_date: date) -> dict:
        """A valid-looking customer row that is NOT added to the bank's state."""
        return Customer(
            customer_id=self.next_customer_id(),
            customer_type="INDIVIDUAL", segment="MASS",
            home_branch_code=self.rng.choice(self.branches), risk_rating="LOW", status="ACTIVE",
            onboarding_date=business_date,
            last_updated_ts=datetime.combine(business_date, datetime.min.time()),
        ).row()

    # ---- daily changes -------------------------------------------------------------
    def apply_daily_changes(self, business_date: date) -> dict:
        """Change some customer attributes, close some accounts, onboard new customers."""
        rng = self.rng
        stamp = datetime.combine(business_date, datetime.min.time()) + timedelta(hours=7)
        active = sorted(c for c, cust in self.customers.items() if cust.status == "ACTIVE")
        changed = rng.sample(active, k=round(len(active) * 0.02))
        status_changed_accounts: set[str] = set()
        for customer_id in changed:
            customer = self.customers[customer_id]
            options = ["risk_rating", "home_branch_code", "status"]
            if customer.customer_type == "INDIVIDUAL":
                options.append("segment")
            attribute = rng.choice(options)
            if attribute == "risk_rating":
                customer.risk_rating = rng.choice(
                    [r for r in ["LOW", "MEDIUM", "HIGH"] if r != customer.risk_rating])
            elif attribute == "home_branch_code":
                customer.home_branch_code = rng.choice(
                    [b for b in self.branches if b != customer.home_branch_code])
            elif attribute == "segment":
                customer.segment = {"MASS": "AFFLUENT", "AFFLUENT": "PRIVATE", "PRIVATE": "AFFLUENT"}[
                    customer.segment]
            else:
                customer.status = "DORMANT"
                for account in self.accounts.values():
                    if (account.customer_id == customer_id and account.status == "ACTIVE"
                            and self.product_types[account.product_code] != "LOAN"):
                        account.status = "DORMANT"
                        status_changed_accounts.add(account.account_id)
            customer.last_updated_ts = stamp

        open_accounts = sorted(a for a, acc in self.accounts.items() if acc.status == "ACTIVE")
        closed = rng.sample(open_accounts, k=10)
        for account_id in closed:
            self.accounts[account_id].status = "CLOSED"
            self.accounts[account_id].close_date = business_date
            status_changed_accounts.discard(account_id)

        accounts_before = len(self.accounts)
        new_customers = [self.new_customer(business_date, onboarded_today=True) for _ in range(25)]
        return {
            "changed_customers": len(changed),
            "new_customers": len(new_customers),
            "closed_accounts": len(closed),
            "dormant_accounts": len(status_changed_accounts),
            "new_accounts": len(self.accounts) - accounts_before,
        }

    # ---- transactions ----------------------------------------------------------------
    def genuine_transactions(self, business_date: date) -> list[dict]:
        rng = self.rng
        eligible = sorted(
            a for a, acc in self.accounts.items()
            if acc.status == "ACTIVE" and self.product_types[acc.product_code] in TRANSACTION_PROFILES
        )
        rows = []
        for _ in range(self.txns_per_day):
            account = self.accounts[rng.choice(eligible)]
            profile = TRANSACTION_PROFILES[self.product_types[account.product_code]]
            txn_type, channels, _, mu, sigma = rng.choices(profile, [p[2] for p in profile])[0]
            amount = rng.lognormvariate(mu, sigma)
            if self.customers[account.customer_id].customer_type != "INDIVIDUAL":
                amount *= BUSINESS_AMOUNT_MULTIPLIER
            posted = datetime.combine(business_date, datetime.min.time()) + timedelta(
                seconds=rng.randint(0, 86_399))
            rows.append({
                "transaction_id": self.next_transaction_id(),
                "account_id": account.account_id,
                "transaction_ts": posted.strftime("%Y-%m-%d %H:%M:%S"),
                "value_date": business_date.isoformat(),
                "transaction_type_code": txn_type,
                "channel_code": rng.choice(channels),
                "amount": f"{max(amount, 1):.2f}",
                "reference": f"REF{rng.randrange(10**8):08d}",
            })
        return rows


# ---- injected data-quality issues -------------------------------------------------------
class IssueInjector:
    """Collects deliberately broken rows and counts them by the rule they should break."""

    def __init__(self) -> None:
        self.rows: list[dict] = []
        self.by_rule: Counter = Counter()
        self.distinct_rows = 0

    def add(self, rules: list[str], base: dict, copies: int = 1, **overrides: str) -> None:
        row = {**base, **overrides}
        for _ in range(copies):
            self.rows.append(dict(row))
            self.distinct_rows += 1
            for rule in rules:
                self.by_rule[rule] += 1


def inject_customer_issues(sim: BankSimulator, business_date: date) -> IssueInjector:
    """Extra customer rows that must be rejected. They own no accounts, so nothing cascades."""
    bad = IssueInjector()
    new = lambda: sim.customer_row_template(business_date)  # noqa: E731
    bad.add(["C01"], new(), customer_id="")
    bad.add(["C02"], new(), copies=2)
    bad.add(["C03"], new(), segment="GOLD")
    bad.add(["C03"], new(), risk_rating="VERY HIGH")
    bad.add(["C03"], new(), status="OPEN")
    bad.add(["C04"], new(), home_branch_code="BR999")
    bad.add(["C04"], new(), home_branch_code="BR999")
    bad.add(["C05"], new(), onboarding_date=(business_date + timedelta(days=30)).isoformat())
    bad.add(["C05"], new(), onboarding_date="2025-02-30")
    return bad


def inject_account_issues(sim: BankSimulator, business_date: date) -> IssueInjector:
    """Extra account rows that must be rejected. They receive no transactions."""
    rng = sim.rng
    owners = sorted(c for c, cust in sim.customers.items() if cust.status == "ACTIVE")

    def new() -> dict:
        return Account(sim.next_account_id(), rng.choice(owners), "CUR01", rng.choice(sim.branches),
                       business_date, None, "ACTIVE").row()

    bad = IssueInjector()
    bad.add(["A01"], new(), account_id="")
    bad.add(["A02"], new(), copies=2)
    bad.add(["A03"], new(), customer_id="C9999999")
    bad.add(["A03"], new(), customer_id="C9999999")
    bad.add(["A04"], new(), product_code="XX99")
    bad.add(["A04"], new(), product_code="XX99")
    bad.add(["A05"], new(), branch_code="BR999")
    bad.add(["A06"], new(), status="FROZEN")
    bad.add(["A07"], new(), status="CLOSED",
            close_date=(business_date - timedelta(days=3)).isoformat())
    return bad


def inject_transaction_issues(sim: BankSimulator, business_date: date,
                              genuine: list[dict]) -> IssueInjector:
    rng = sim.rng

    def new() -> dict:
        return {**rng.choice(genuine), "transaction_id": sim.next_transaction_id(),
                "reference": f"REF{rng.randrange(10**8):08d}"}

    just_before_midnight = datetime.combine(business_date, datetime.min.time()) - timedelta(minutes=5)
    bad = IssueInjector()
    bad.add(["T01"], new(), transaction_id="")
    bad.add(["T02"], new(), copies=2)
    for _ in range(3):
        bad.add(["T03"], new(), account_id="A99999999")
    for amount in ["N/A", "-125.00", "0.00"]:
        bad.add(["T04"], new(), amount=amount)
    bad.add(["T05"], new(), channel_code="FAX")
    bad.add(["T05"], new(), transaction_type_code="REFUND")
    bad.add(["T06"], new(), transaction_ts=just_before_midnight.strftime("%Y-%m-%d %H:%M:%S"))
    bad.add(["T06"], new(), transaction_ts="2026-13-01 10:00:00")
    # Records re-sent from the previous day keep their original timestamp, so each
    # breaks two rules: T06 (wrong business date) and T07 (already loaded).
    if sim.previous_day_transactions:
        for original in rng.sample(sim.previous_day_transactions, k=3):
            bad.add(["T06", "T07"], original)
    return bad


# ---- output -----------------------------------------------------------------------------
def write_csv(path: Path, columns: list[str], rows: list[dict]) -> None:
    with open(path, "w", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=columns, lineterminator="\n")
        writer.writeheader()
        writer.writerows(rows)


def amount_total(rows: list[dict]) -> Decimal:
    return sum((a for a in (parse_amount(r["amount"]) for r in rows) if a is not None), Decimal("0"))


def generate_day(sim: BankSimulator, business_date: date, first_day: bool, out_dir: Path) -> dict:
    if first_day:
        for _ in range(sim.n_customers):
            sim.new_customer(business_date, onboarded_today=False)
        changes = {"changed_customers": 0, "new_customers": len(sim.customers), "closed_accounts": 0,
                   "dormant_accounts": 0, "new_accounts": len(sim.accounts)}
    else:
        changes = sim.apply_daily_changes(business_date)

    customer_rows = [c.row() for c in sim.customers.values()]
    bad_customers = inject_customer_issues(sim, business_date)
    account_rows = [a.row() for a in sim.accounts.values()]
    bad_accounts = inject_account_issues(sim, business_date)
    genuine_txns = sim.genuine_transactions(business_date)
    bad_txns = inject_transaction_issues(sim, business_date, genuine_txns)

    all_customers = customer_rows + bad_customers.rows
    all_accounts = account_rows + bad_accounts.rows
    all_txns = genuine_txns + bad_txns.rows
    for rows in (all_customers, all_accounts, all_txns):
        sim.rng.shuffle(rows)

    out_dir.mkdir(parents=True, exist_ok=True)
    write_csv(out_dir / "customers.csv", CUSTOMER_COLUMNS, all_customers)
    write_csv(out_dir / "accounts.csv", ACCOUNT_COLUMNS, all_accounts)
    write_csv(out_dir / "transactions.csv", TRANSACTION_COLUMNS, all_txns)
    write_csv(out_dir / "control.csv", ["file_name", "record_count", "amount_total"], [
        {"file_name": "customers.csv", "record_count": len(all_customers), "amount_total": "0.00"},
        {"file_name": "accounts.csv", "record_count": len(all_accounts), "amount_total": "0.00"},
        {"file_name": "transactions.csv", "record_count": len(all_txns),
         "amount_total": f"{amount_total(all_txns):.2f}"},
    ])

    expected = {
        "business_date": business_date.isoformat(),
        "customers": {
            "rows_in_file": len(all_customers),
            "expected_valid": len(customer_rows),
            "expected_rejected_rows": bad_customers.distinct_rows,
            "expected_rejected_by_rule": dict(sorted(bad_customers.by_rule.items())),
            "new_customers": changes["new_customers"],
            "changed_customers": changes["changed_customers"],
        },
        "accounts": {
            "rows_in_file": len(all_accounts),
            "expected_valid": len(account_rows),
            "expected_rejected_rows": bad_accounts.distinct_rows,
            "expected_rejected_by_rule": dict(sorted(bad_accounts.by_rule.items())),
            "new_accounts": changes["new_accounts"],
            "closed_accounts": changes["closed_accounts"],
            "dormant_accounts": changes["dormant_accounts"],
        },
        "transactions": {
            "rows_in_file": len(all_txns),
            "expected_valid": len(genuine_txns),
            "expected_rejected_rows": bad_txns.distinct_rows,
            "expected_rejected_by_rule": dict(sorted(bad_txns.by_rule.items())),
            "expected_valid_amount_total": f"{amount_total(genuine_txns):.2f}",
        },
    }
    (out_dir / "expected_results.json").write_text(json.dumps(expected, indent=2) + "\n")
    sim.previous_day_transactions = genuine_txns
    return expected


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--start-date", type=date.fromisoformat, default=date(2026, 1, 5))
    parser.add_argument("--days", type=int, default=3)
    parser.add_argument("--customers", type=int, default=1500)
    parser.add_argument("--transactions-per-day", type=int, default=4000)
    parser.add_argument("--seed", type=int, default=20260105)
    parser.add_argument("--output", type=Path, default=REPO_ROOT / "data" / "landing")
    args = parser.parse_args()

    sim = BankSimulator(args.seed, args.customers, args.transactions_per_day)
    for offset in range(args.days):
        business_date = args.start_date + timedelta(days=offset)
        summary = generate_day(sim, business_date, offset == 0, args.output / business_date.isoformat())
        print(f"{business_date}: {summary['customers']['rows_in_file']} customers, "
              f"{summary['accounts']['rows_in_file']} accounts, "
              f"{summary['transactions']['rows_in_file']} transactions")


if __name__ == "__main__":
    main()
