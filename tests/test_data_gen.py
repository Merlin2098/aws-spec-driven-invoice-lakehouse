"""Unit tests for the synthetic invoice data generator."""
from pathlib import Path

import pytest

from src.data_gen.generate_invoices import (
    DEFAULT_SEED,
    generate_dataset,
    generate_files,
    INVALID_SCENARIOS,
)


class TestGenerateDataset:
    def test_default_size_is_100(self):
        valid, invalid = generate_dataset()
        assert len(valid) + len(invalid) == 100

    def test_default_ratio_80_20(self):
        valid, invalid = generate_dataset(size=100)
        assert len(valid) == 80
        assert len(invalid) == 20

    def test_custom_size(self):
        valid, invalid = generate_dataset(size=10)
        assert len(valid) + len(invalid) == 10

    def test_deterministic_with_seed(self):
        v1, i1 = generate_dataset(size=10, seed=42)
        v2, i2 = generate_dataset(size=10, seed=42)
        assert [r.invoice_id for r in v1] == [r.invoice_id for r in v2]
        assert [r.invoice_id for r in i1] == [r.invoice_id for r in i2]

    def test_different_seeds_differ(self):
        v1, _ = generate_dataset(size=10, seed=42)
        v2, _ = generate_dataset(size=10, seed=99)
        # invoice_id is sequential and seed-independent; use invoice_date which is random
        assert [r.invoice_date for r in v1] != [r.invoice_date for r in v2]

    def test_valid_records_have_positive_amounts(self):
        valid, _ = generate_dataset(size=50, seed=42)
        for r in valid:
            assert float(r.amount) > 0

    def test_valid_records_have_valid_dates(self):
        from datetime import datetime
        valid, _ = generate_dataset(size=50, seed=42)
        for r in valid:
            datetime.strptime(r.invoice_date, "%Y-%m-%d")

    def test_invalid_records_cover_all_scenarios(self):
        _, invalid = generate_dataset(size=100, seed=42)
        # With 20 invalid records and 4 scenarios, each scenario appears at least once
        has_empty_id = any(r.invoice_id == "" for r in invalid)
        has_bad_date = any(r.invoice_date == "not-a-date" for r in invalid)
        has_negative = any(float(r.amount) < 0 for r in invalid)
        has_empty_customer = any(r.customer_id == "" for r in invalid)
        assert has_empty_id
        assert has_bad_date
        assert has_negative
        assert has_empty_customer

    def test_unique_invoice_ids_in_valid(self):
        valid, _ = generate_dataset(size=100, seed=42)
        ids = [r.invoice_id for r in valid]
        assert len(ids) == len(set(ids))


class TestGenerateFiles:
    def test_creates_single_csv_file(self, tmp_path: Path):
        generate_files(output_dir=tmp_path, size=10, seed=42)
        assert (tmp_path / "invoices.csv").exists()
        assert not (tmp_path / "valid_invoices.csv").exists()
        assert not (tmp_path / "invalid_invoices.csv").exists()
        assert not (tmp_path / "mixed_invoices.csv").exists()

    def test_csv_has_all_records(self, tmp_path: Path):
        import csv
        generate_files(output_dir=tmp_path, size=10, seed=42)
        with open(tmp_path / "invoices.csv", encoding="utf-8") as fh:
            rows = list(csv.DictReader(fh))
        assert len(rows) == 10

    def test_csv_contains_mix_of_valid_and_invalid(self, tmp_path: Path):
        import csv
        generate_files(output_dir=tmp_path, size=100, seed=42)
        with open(tmp_path / "invoices.csv", encoding="utf-8") as fh:
            rows = list(csv.DictReader(fh))
        assert len(rows) == 100
        # Presence of invalid records is detectable only by running validation,
        # not by filename — intentional for the demo.
        has_empty_id = any(r["invoice_id"] == "" for r in rows)
        has_bad_date = any(r["invoice_date"] == "not-a-date" for r in rows)
        assert has_empty_id or has_bad_date  # at least some invalid records present

    def test_reproducible_output(self, tmp_path: Path):
        import csv
        dir1 = tmp_path / "run1"
        dir2 = tmp_path / "run2"
        generate_files(output_dir=dir1, size=10, seed=42)
        generate_files(output_dir=dir2, size=10, seed=42)
        with open(dir1 / "invoices.csv", encoding="utf-8") as f1, \
             open(dir2 / "invoices.csv", encoding="utf-8") as f2:
            assert f1.read() == f2.read()
