"""Lambda handler: invoice-bronze-to-silver.

Reads Bronze Parquet, enriches rows (FX, invoice_month, customer_id normalization),
writes Silver Parquet.
"""
from __future__ import annotations

import io
import logging
import urllib.parse
from datetime import date
from decimal import Decimal
from typing import Any

import boto3
import pyarrow as pa
import pyarrow.parquet as pq

logger = logging.getLogger(__name__)
logger.setLevel(logging.INFO)

BRONZE_PREFIX = "bronze/invoices"
SILVER_PREFIX = "silver/invoices"

FX_RATE_EUR = Decimal("0.92")

SILVER_SCHEMA = pa.schema([
    pa.field("invoice_id", pa.string()),
    pa.field("invoice_date", pa.date32()),
    pa.field("customer_id", pa.string()),
    pa.field("amount", pa.decimal128(18, 2)),
    pa.field("amount_eur", pa.decimal128(18, 2)),
    pa.field("invoice_month", pa.string()),
    pa.field("source_file", pa.string()),
    pa.field("processed_at", pa.timestamp("us", tz="UTC")),
    pa.field("partition_ts", pa.string()),
])


def _parse_event(event: dict) -> tuple[str, str]:
    record = event["Records"][0]
    bucket = record["s3"]["bucket"]["name"]
    key = urllib.parse.unquote_plus(record["s3"]["object"]["key"])
    return bucket, key


def _read_parquet_from_s3(s3_client: Any, bucket: str, key: str) -> pa.Table:
    response = s3_client.get_object(Bucket=bucket, Key=key)
    buf = io.BytesIO(response["Body"].read())
    return pq.read_table(buf)


def _enrich_rows(table: pa.Table) -> list[dict]:
    rows = table.to_pydict()
    n = table.num_rows
    result = []
    for i in range(n):
        invoice_date: date = rows["invoice_date"][i]
        amount: Decimal = rows["amount"][i]
        result.append({
            "invoice_id": rows["invoice_id"][i],
            "invoice_date": invoice_date,
            "customer_id": rows["customer_id"][i].upper(),
            "amount": amount,
            "amount_eur": (amount * FX_RATE_EUR).quantize(Decimal("0.01")),
            "invoice_month": invoice_date.strftime("%Y-%m"),
            "source_file": rows["source_file"][i],
            "processed_at": rows["processed_at"][i],
            "partition_ts": rows["partition_ts"][i],
        })
    return result


def _write_parquet_to_s3(
    s3_client: Any,
    bucket: str,
    prefix: str,
    partition_ts: str,
    filename: str,
    rows: list[dict],
) -> None:
    columns: dict[str, list] = {name: [] for name in SILVER_SCHEMA.names}
    for row in rows:
        for name in SILVER_SCHEMA.names:
            columns[name].append(row.get(name))
    table = pa.table(columns, schema=SILVER_SCHEMA)
    buf = io.BytesIO()
    pq.write_table(table, buf)
    key = f"{prefix}/partition_ts={partition_ts}/{filename}"
    s3_client.put_object(Bucket=bucket, Key=key, Body=buf.getvalue())
    logger.info({"event": "silver_written", "bucket": bucket, "key": key, "rows": len(rows)})


def process_bronze_file(s3_client: Any, bucket: str, source_key: str) -> dict:
    """Read one Bronze Parquet file, enrich, write Silver Parquet."""
    table = _read_parquet_from_s3(s3_client, bucket, source_key)
    logger.info({"event": "bronze_read", "key": source_key, "rows": table.num_rows})

    rows = _enrich_rows(table)

    partition_ts = rows[0]["partition_ts"] if rows else source_key.split("partition_ts=")[-1].split("/")[0]
    filename = source_key.split("/")[-1]

    _write_parquet_to_s3(s3_client, bucket, SILVER_PREFIX, partition_ts, filename, rows)

    return {
        "status": "processed",
        "source_key": source_key,
        "rows": len(rows),
        "partition_ts": partition_ts,
    }


def handler(event: dict, context: Any) -> dict:
    """Lambda entry point for invoice-bronze-to-silver."""
    logger.info({"event": "handler_invoked", "records": len(event.get("Records", []))})

    bucket, key = _parse_event(event)

    if not key.startswith(f"{BRONZE_PREFIX}/") or not key.endswith(".parquet"):
        logger.warning({"event": "unexpected_key", "key": key})
        return {"status": "skipped", "reason": "unexpected_key"}

    s3 = boto3.client("s3")
    result = process_bronze_file(s3_client=s3, bucket=bucket, source_key=key)
    logger.info({"event": "handler_complete", **result})
    return result
