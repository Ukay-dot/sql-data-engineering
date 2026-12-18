"""The synthetic data must be reproducible and internally consistent."""

from __future__ import annotations

import csv
import filecmp
import json
from decimal import Decimal

from generator.generate_data import parse_amount
from tests.conftest import LANDING_DIR


def read_rows(path):
    with open(path, newline="") as handle:
        return list(csv.DictReader(handle))


def test_generator_is_deterministic(tmp_path):
    """Re-running with the default seed reproduces the committed sample files byte for byte."""
    import subprocess
    import sys

    subprocess.run([sys.executable, "generator/generate_data.py", "--output", str(tmp_path)],
                   check=True, cwd=LANDING_DIR.parents[1], capture_output=True)
    for day_dir in LANDING_DIR.iterdir():
        comparison = filecmp.dircmp(day_dir, tmp_path / day_dir.name)
        assert not comparison.diff_files, f"{day_dir.name}: {comparison.diff_files}"
        assert not comparison.left_only and not comparison.right_only


def test_control_file_matches_data_files():
    for day_dir in LANDING_DIR.iterdir():
        control = {row["file_name"]: row for row in read_rows(day_dir / "control.csv")}
        for file_name in ["customers.csv", "accounts.csv", "transactions.csv"]:
            assert int(control[file_name]["record_count"]) == len(read_rows(day_dir / file_name))
        amounts = [parse_amount(r["amount"]) for r in read_rows(day_dir / "transactions.csv")]
        assert Decimal(control["transactions.csv"]["amount_total"]) == sum(a for a in amounts if a is not None)


def test_expected_results_add_up():
    for day_dir in LANDING_DIR.iterdir():
        expected = json.loads((day_dir / "expected_results.json").read_text())
        for entity in ["customers", "accounts", "transactions"]:
            e = expected[entity]
            assert e["expected_valid"] + e["expected_rejected_rows"] == e["rows_in_file"], (day_dir.name, entity)


def test_parse_amount_mirrors_try_convert():
    assert parse_amount("125.50") == Decimal("125.50")
    assert parse_amount("-125.00") == Decimal("-125.00")
    assert parse_amount("N/A") is None
