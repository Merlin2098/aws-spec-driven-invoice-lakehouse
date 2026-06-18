"""Unit tests for invoice-bronze-to-silver handler using moto (mocked S3)."""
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

from src.jobs.bronze_to_silver import (
    BRONZE_PREFIX,
    SILVER_PREFIX,
    SILVER_SCHEMA,
    _enrich_rows,
    process_bronze_file,
)

pytestmark = pytest.mark.skipif(not MOTO_AVAILABLE, reason="moto not installed")

BUCKET = "test-invoice-lakehouse"
PARTITION_DATE = "2026-06-16"
BRONZE_KEY = f"{BRONZE_PREFIX}/partition_date={PARTITION_DATE}/invoices.parquet"

BRONZE_SCHEMA = pa.schema([
    pa.field("invoice_id", pa.string()),
    pa.field("invoice_date", pa.date32()),
    pa.field("customer_id", pa.string()),
    pa.field("amount", pa.decimal128(18, 2)),
    pa.field("source_file", pa.string()),
    pa.field("processed_at", pa.timestamp("us", tz="UTC")),
    pa.field("partition_date", pa.string()),
])

SAMPLE_BRONZE_ROWS = [
    {
        "invoice_id": "INV-001",
        "invoice_date": date(2026, 1, 15),
        "customer_id": "customer001",
        "amount": Decimal("150.00"),
        "source_file": "landing/incoming/invoices.csv",
        "processed_at": datetime(2026, 6, 16, 12, 0, 0, tzinfo=timezone.utc),
        "partition_date": PARTITION_DATE,
    },
    {
        "invoice_id": "INV-002",
        "invoice_date": date(2026, 2, 20),
        "customer_id": "customer002",
        "amount": Decimal("200.50"),
        "source_file": "landing/incoming/invoices.csv",
        "processed_at": datetime(2026, 6, 16, 12, 0, 0, tzinfo=timezone.utc),
        "partition_date": PARTITION_DATE,
    },
]


def _write_bronze_parquet(s3_client, rows: list[dict]) -> None:
    columns: dict[str, list] = {name: [] for name in BRONZE_SCHEMA.names}
    for row in rows:
        for name in BRONZE_SCHEMA.names:
            columns[name].append(row.get(name))
    table = pa.table(columns, schema=BRONZE_SCHEMA)
    buf = io.BytesIO()
    pq.write_table(table, buf)
    s3_client.put_object(Bucket=BUCKET, Key=BRONZE_KEY, Body=buf.getvalue())


def _read_silver_parquet(s3_client) -> pa.Table:
    silver_prefix = f"{SILVER_PREFIX}/partition_date={PARTITION_DATE}/"
    objs = s3_client.list_objects_v2(Bucket=BUCKET, Prefix=silver_prefix)
    key = objs["Contents"][0]["Key"]
    response = s3_client.get_object(Bucket=BUCKET, Key=key)
    return pq.read_table(io.BytesIO(response["Body"].read()))


class TestEnrichRows:
    def test_amount_eur_computed(self):
        table = pa.table(
            {
                "invoice_id": ["INV-001"],
                "invoice_date": pa.array([date(2026, 1, 15)], type=pa.date32()),
                "customer_id": ["customer001"],
                "amount": pa.array([Decimal("100.00")], type=pa.decimal128(18, 2)),
                "source_file": ["s3://x"],
                "processed_at": pa.array(
                    [datetime(2026, 1, 1, tzinfo=timezone.utc)],
                    type=pa.timestamp("us", tz="UTC"),
                ),
                "partition_date": ["2026-01-15"],
            }
        )
        rows = _enrich_rows(table)
        assert rows[0]["amount_eur"] == Decimal("92.00")

    def test_customer_id_uppercased(self):
        table = pa.table(
            {
                "invoice_id": ["INV-001"],
                "invoice_date": pa.array([date(2026, 1, 15)], type=pa.date32()),
                "customer_id": ["customer001"],
                "amount": pa.array([Decimal("100.00")], type=pa.decimal128(18, 2)),
                "source_file": ["s3://x"],
                "processed_at": pa.array(
                    [datetime(2026, 1, 1, tzinfo=timezone.utc)],
                    type=pa.timestamp("us", tz="UTC"),
                ),
                "partition_date": ["2026-01-15"],
            }
        )
        rows = _enrich_rows(table)
        assert rows[0]["customer_id"] == "CUSTOMER001"

    def test_invoice_month_derived(self):
        table = pa.table(
            {
                "invoice_id": ["INV-001"],
                "invoice_date": pa.array([date(2026, 3, 5)], type=pa.date32()),
                "customer_id": ["c1"],
                "amount": pa.array([Decimal("50.00")], type=pa.decimal128(18, 2)),
                "source_file": ["s3://x"],
                "processed_at": pa.array(
                    [datetime(2026, 3, 5, tzinfo=timezone.utc)],
                    type=pa.timestamp("us", tz="UTC"),
                ),
                "partition_date": ["2026-03-05"],
            }
        )
        rows = _enrich_rows(table)
        assert rows[0]["invoice_month"] == "2026-03"


@mock_aws
class TestProcessBronzeFile:
    def _setup(self):
        s3 = boto3.client("s3", region_name="us-east-1")
        s3.create_bucket(Bucket=BUCKET)
        return s3

    def test_writes_silver_parquet(self):
        s3 = self._setup()
        _write_bronze_parquet(s3, SAMPLE_BRONZE_ROWS)

        result = process_bronze_file(s3, BUCKET, BRONZE_KEY)

        assert result["status"] == "processed"
        assert result["rows"] == 2

        silver = _read_silver_parquet(s3)
        assert silver.num_rows == 2
        assert "amount_eur" in silver.schema.names
        assert "invoice_month" in silver.schema.names

    def test_silver_values_correct(self):
        s3 = self._setup()
        _write_bronze_parquet(s3, SAMPLE_BRONZE_ROWS)
        process_bronze_file(s3, BUCKET, BRONZE_KEY)

        silver = _read_silver_parquet(s3)
        rows = silver.to_pydict()

        assert rows["customer_id"][0] == "CUSTOMER001"
        assert rows["invoice_month"][0] == "2026-01"
        assert Decimal(str(rows["amount_eur"][0])) == Decimal("138.00")

    def test_non_parquet_key_skipped(self):
        from src.jobs.bronze_to_silver import handler
        event = {
            "Records": [{
                "s3": {
                    "bucket": {"name": BUCKET},
                    "object": {"key": "bronze/invoices/_processed/abc.marker"},
                }
            }]
        }
        s3 = self._setup()
        result = handler(event, None)
        assert result["status"] == "skipped"
