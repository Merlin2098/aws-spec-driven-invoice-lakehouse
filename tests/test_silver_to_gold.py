"""Unit tests for invoice-silver-to-gold handler using moto (mocked S3)."""
from __future__ import annotations

import io
from datetime import date, datetime, timezone
from decimal import Decimal

import boto3
import pytest

try:
    from moto import mock_aws
    MOTO_AVAILABLE = True
except ImportError:
    MOTO_AVAILABLE = False

import pyarrow as pa
import pyarrow.parquet as pq

from src.jobs.silver_to_gold import (
    GOLD_PREFIX,
    SILVER_PREFIX,
    _aggregate_rows,
    process_silver_file,
)

pytestmark = pytest.mark.skipif(not MOTO_AVAILABLE, reason="moto not installed")

BUCKET = "test-invoice-lakehouse"
PARTITION_DATE = "2026-06-16"
SILVER_KEY = f"{SILVER_PREFIX}/partition_date={PARTITION_DATE}/invoices.parquet"

SILVER_SCHEMA = pa.schema([
    pa.field("invoice_id", pa.string()),
    pa.field("invoice_date", pa.date32()),
    pa.field("customer_id", pa.string()),
    pa.field("amount", pa.decimal128(18, 2)),
    pa.field("amount_eur", pa.decimal128(18, 2)),
    pa.field("invoice_month", pa.string()),
    pa.field("source_file", pa.string()),
    pa.field("processed_at", pa.timestamp("us", tz="UTC")),
    pa.field("partition_date", pa.string()),
])

# Two rows for CUSTOMER001/2026-01, one for CUSTOMER002/2026-01
SAMPLE_SILVER_ROWS = [
    {
        "invoice_id": "INV-001",
        "invoice_date": date(2026, 1, 15),
        "customer_id": "CUSTOMER001",
        "amount": Decimal("100.00"),
        "amount_eur": Decimal("92.00"),
        "invoice_month": "2026-01",
        "source_file": "landing/incoming/invoices.csv",
        "processed_at": datetime(2026, 6, 16, 12, 0, 0, tzinfo=timezone.utc),
        "partition_date": PARTITION_DATE,
    },
    {
        "invoice_id": "INV-002",
        "invoice_date": date(2026, 1, 20),
        "customer_id": "CUSTOMER001",
        "amount": Decimal("200.00"),
        "amount_eur": Decimal("184.00"),
        "invoice_month": "2026-01",
        "source_file": "landing/incoming/invoices.csv",
        "processed_at": datetime(2026, 6, 16, 12, 0, 0, tzinfo=timezone.utc),
        "partition_date": PARTITION_DATE,
    },
    {
        "invoice_id": "INV-003",
        "invoice_date": date(2026, 1, 25),
        "customer_id": "CUSTOMER002",
        "amount": Decimal("50.00"),
        "amount_eur": Decimal("46.00"),
        "invoice_month": "2026-01",
        "source_file": "landing/incoming/invoices.csv",
        "processed_at": datetime(2026, 6, 16, 12, 0, 0, tzinfo=timezone.utc),
        "partition_date": PARTITION_DATE,
    },
]


def _write_silver_parquet(s3_client, rows: list[dict]) -> None:
    columns: dict[str, list] = {name: [] for name in SILVER_SCHEMA.names}
    for row in rows:
        for name in SILVER_SCHEMA.names:
            columns[name].append(row.get(name))
    table = pa.table(columns, schema=SILVER_SCHEMA)
    buf = io.BytesIO()
    pq.write_table(table, buf)
    s3_client.put_object(Bucket=BUCKET, Key=SILVER_KEY, Body=buf.getvalue())


def _read_gold_parquet(s3_client) -> pa.Table:
    gold_prefix = f"{GOLD_PREFIX}/partition_date={PARTITION_DATE}/"
    objs = s3_client.list_objects_v2(Bucket=BUCKET, Prefix=gold_prefix)
    key = objs["Contents"][0]["Key"]
    response = s3_client.get_object(Bucket=BUCKET, Key=key)
    return pq.read_table(io.BytesIO(response["Body"].read()))


class TestAggregateRows:
    def _make_table(self, rows: list[dict]) -> pa.Table:
        columns: dict[str, list] = {name: [] for name in SILVER_SCHEMA.names}
        for row in rows:
            for name in SILVER_SCHEMA.names:
                columns[name].append(row.get(name))
        return pa.table(columns, schema=SILVER_SCHEMA)

    def test_two_rows_same_group_aggregated(self):
        table = self._make_table(SAMPLE_SILVER_ROWS[:2])
        result = _aggregate_rows(table, PARTITION_DATE)
        assert len(result) == 1
        assert result[0]["invoice_count"] == 2
        assert result[0]["total_amount"] == Decimal("300.00")
        assert result[0]["total_amount_eur"] == Decimal("276.00")

    def test_multiple_groups_produce_multiple_rows(self):
        table = self._make_table(SAMPLE_SILVER_ROWS)
        result = _aggregate_rows(table, PARTITION_DATE)
        assert len(result) == 2
        counts = {r["customer_id"]: r["invoice_count"] for r in result}
        assert counts["CUSTOMER001"] == 2
        assert counts["CUSTOMER002"] == 1

    def test_partition_date_set_on_all_rows(self):
        table = self._make_table(SAMPLE_SILVER_ROWS)
        result = _aggregate_rows(table, PARTITION_DATE)
        assert all(r["partition_date"] == PARTITION_DATE for r in result)


@mock_aws
class TestProcessSilverFile:
    def _setup(self):
        s3 = boto3.client("s3", region_name="us-east-1")
        s3.create_bucket(Bucket=BUCKET)
        return s3

    def test_writes_gold_parquet(self):
        s3 = self._setup()
        _write_silver_parquet(s3, SAMPLE_SILVER_ROWS)

        result = process_silver_file(s3, BUCKET, SILVER_KEY)

        assert result["status"] == "processed"
        assert result["groups"] == 2

        gold = _read_gold_parquet(s3)
        assert gold.num_rows == 2
        assert "invoice_count" in gold.schema.names
        assert "total_amount" in gold.schema.names
        assert "total_amount_eur" in gold.schema.names

    def test_totals_correct(self):
        s3 = self._setup()
        _write_silver_parquet(s3, SAMPLE_SILVER_ROWS)
        process_silver_file(s3, BUCKET, SILVER_KEY)

        gold = _read_gold_parquet(s3)
        rows = gold.to_pydict()
        by_customer = {rows["customer_id"][i]: i for i in range(gold.num_rows)}

        c1_idx = by_customer["CUSTOMER001"]
        assert rows["invoice_count"][c1_idx] == 2
        assert Decimal(str(rows["total_amount"][c1_idx])) == Decimal("300.00")
        assert Decimal(str(rows["total_amount_eur"][c1_idx])) == Decimal("276.00")

    def test_non_parquet_key_skipped(self):
        from src.jobs.silver_to_gold import handler
        event = {
            "Records": [{
                "s3": {
                    "bucket": {"name": BUCKET},
                    "object": {"key": "silver/invoices/partition_date=2026-06-16/data.csv"},
                }
            }]
        }
        s3 = self._setup()
        result = handler(event, None)
        assert result["status"] == "skipped"
