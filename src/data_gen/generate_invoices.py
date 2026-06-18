"""Generate synthetic invoice CSV datasets for demo, testing, and validation."""
from __future__ import annotations

import argparse
import csv
import random
from dataclasses import dataclass, field
from datetime import date, timedelta
from pathlib import Path
from typing import Optional

REPO_ROOT = Path(__file__).resolve().parents[2]
OUTPUT_DIR = REPO_ROOT / "data" / "input"

SUPPORTED_CURRENCIES = ["USD", "PEN"]
SUPPORTED_COUNTRIES = ["US", "PE", "BR", "CL", "MX"]
CUSTOMER_IDS = [f"CUSTOMER{str(i).zfill(3)}" for i in range(1, 11)]
FIELDNAMES = ["invoice_id", "invoice_date", "customer_id", "amount", "currency", "country"]

AMOUNT_MIN = 10.0
AMOUNT_MAX = 10000.0
DEFAULT_SIZE = 100
DEFAULT_SEED = 42


@dataclass
class InvoiceRecord:
    invoice_id: str
    invoice_date: str
    customer_id: str
    amount: str
    currency: str
    country: str
    rejection_reason: Optional[str] = field(default=None, repr=False)

    def as_dict(self) -> dict:
        return {k: v for k, v in vars(self).items() if k != "rejection_reason"}


def _random_date(rng: random.Random, start: date, days: int = 730) -> date:
    return start - timedelta(days=rng.randint(0, days))


def generate_valid_record(rng: random.Random, idx: int) -> InvoiceRecord:
    inv_date = _random_date(rng, date(2026, 6, 16))
    return InvoiceRecord(
        invoice_id=f"INV-{str(idx).zfill(6)}",
        invoice_date=inv_date.isoformat(),
        customer_id=rng.choice(CUSTOMER_IDS),
        amount=f"{rng.uniform(AMOUNT_MIN, AMOUNT_MAX):.2f}",
        currency=rng.choice(SUPPORTED_CURRENCIES),
        country=rng.choice(SUPPORTED_COUNTRIES),
    )


def generate_invalid_record(rng: random.Random, idx: int, scenario: str) -> InvoiceRecord:
    """Generate a record with a specific invalid scenario."""
    base = generate_valid_record(rng, idx)
    if scenario == "missing_invoice_id":
        base.invoice_id = ""
    elif scenario == "invalid_date":
        base.invoice_date = "not-a-date"
    elif scenario == "negative_amount":
        base.amount = f"-{rng.uniform(AMOUNT_MIN, AMOUNT_MAX):.2f}"
    elif scenario == "missing_customer":
        base.customer_id = ""
    return base


INVALID_SCENARIOS = [
    "missing_invoice_id",
    "invalid_date",
    "negative_amount",
    "missing_customer",
]


def generate_dataset(
    size: int = DEFAULT_SIZE,
    seed: int = DEFAULT_SEED,
    valid_ratio: float = 0.8,
) -> tuple[list[InvoiceRecord], list[InvoiceRecord]]:
    """Return (valid_records, invalid_records). Deterministic with seed."""
    rng = random.Random(seed)
    n_valid = round(size * valid_ratio)
    n_invalid = size - n_valid

    valid = [generate_valid_record(rng, i + 1) for i in range(n_valid)]
    invalid = [
        generate_invalid_record(rng, n_valid + i + 1, INVALID_SCENARIOS[i % len(INVALID_SCENARIOS)])
        for i in range(n_invalid)
    ]
    return valid, invalid


def _write_csv(records: list[InvoiceRecord], path: Path) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("w", newline="", encoding="utf-8") as fh:
        writer = csv.DictWriter(fh, fieldnames=FIELDNAMES)
        writer.writeheader()
        writer.writerows(r.as_dict() for r in records)


def generate_files(
    output_dir: Path = OUTPUT_DIR,
    size: int = DEFAULT_SIZE,
    seed: int = DEFAULT_SEED,
) -> None:
    """Generate a single invoices.csv with valid and invalid records shuffled together."""
    valid, invalid = generate_dataset(size=size, seed=seed)

    rng = random.Random(seed + 1)
    combined = valid + invalid
    rng.shuffle(combined)
    _write_csv(combined, output_dir / "invoices.csv")

    print(f"Generated {size} records ({len(valid)} valid, {len(invalid)} invalid) → {output_dir / 'invoices.csv'}")


VALID_SIZES = [10, 100, 1000, 10000]


def _prompt_size() -> int:
    options = "  ".join(f"[{s}]" for s in VALID_SIZES)
    while True:
        raw = input(f"How many invoices to generate? {options}: ").strip()
        if raw.isdigit() and int(raw) in VALID_SIZES:
            return int(raw)
        print(f"  Please enter one of: {', '.join(str(s) for s in VALID_SIZES)}")


def main() -> None:
    parser = argparse.ArgumentParser(description="Generate synthetic invoice CSV datasets.")
    parser.add_argument("--size", type=int, choices=VALID_SIZES, default=None)
    parser.add_argument("--seed", type=int, default=DEFAULT_SEED)
    parser.add_argument("--output-dir", type=Path, default=OUTPUT_DIR)
    args = parser.parse_args()

    size = args.size if args.size is not None else _prompt_size()
    generate_files(output_dir=args.output_dir, size=size, seed=args.seed)


if __name__ == "__main__":
    main()
