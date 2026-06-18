"""Lambda handler: invoice-silver-to-gold.

Reads Silver Parquet, aggregates by (customer_id, invoice_month),
writes Gold Parquet summary.
"""
from __future__ import annotations

import io
import logging
import urllib.parse
from collections import defaultdict
from decimal import Decimal
from typing import Any

import boto3
import pyarrow as pa
import pyarrow.parquet as pq

logger = logging.getLogger(__name__)
logger.setLevel(logging.INFO)

SILVER_PREFIX = "silver/invoices"
GOLD_PREFIX = "gold/invoices_summary"

GOLD_SCHEMA = pa.schema([
    pa.field("customer_id", pa.string()),
    pa.field("invoice_month", pa.string()),
    pa.field("invoice_count", pa.int64()),
    pa.field("total_amount", pa.decimal128(18, 2)),
    pa.field("total_amount_eur", pa.decimal128(18, 2)),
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


def _aggregate_rows(table: pa.Table, partition_ts: str) -> list[dict]:
    rows = table.to_pydict()
    n = table.num_rows

    # group_key → {invoice_count, total_amount, total_amount_eur}
    groups: dict[tuple, dict] = defaultdict(lambda: {
        "invoice_count": 0,
        "total_amount": Decimal("0"),
        "total_amount_eur": Decimal("0"),
    })

    for i in range(n):
        key = (rows["customer_id"][i], rows["invoice_month"][i])
        groups[key]["invoice_count"] += 1
        groups[key]["total_amount"] += Decimal(str(rows["amount"][i]))
        eur = rows.get("amount_eur", [None] * n)[i]
        if eur is not None:
            groups[key]["total_amount_eur"] += Decimal(str(eur))

    result = []
    for (customer_id, invoice_month), agg in groups.items():
        result.append({
            "customer_id": customer_id,
            "invoice_month": invoice_month,
            "invoice_count": agg["invoice_count"],
            "total_amount": agg["total_amount"].quantize(Decimal("0.01")),
            "total_amount_eur": agg["total_amount_eur"].quantize(Decimal("0.01")),
            "partition_ts": partition_ts,
        })
    return result


def _write_parquet_to_s3(
    s3_client: Any,
    bucket: str,
    partition_ts: str,
    filename: str,
    rows: list[dict],
) -> None:
    columns: dict[str, list] = {name: [] for name in GOLD_SCHEMA.names}
    for row in rows:
        for name in GOLD_SCHEMA.names:
            columns[name].append(row.get(name))
    table = pa.table(columns, schema=GOLD_SCHEMA)
    buf = io.BytesIO()
    pq.write_table(table, buf)
    key = f"{GOLD_PREFIX}/partition_ts={partition_ts}/{filename}"
    s3_client.put_object(Bucket=bucket, Key=key, Body=buf.getvalue())
    logger.info({"event": "gold_written", "bucket": bucket, "key": key, "rows": len(rows)})


def process_silver_file(s3_client: Any, bucket: str, source_key: str) -> dict:
    """Read one Silver Parquet file, aggregate, write Gold Parquet."""
    table = _read_parquet_from_s3(s3_client, bucket, source_key)
    logger.info({"event": "silver_read", "key": source_key, "rows": table.num_rows})

    partition_ts = source_key.split("partition_ts=")[-1].split("/")[0]
    filename = source_key.split("/")[-1]

    rows = _aggregate_rows(table, partition_ts)
    _write_parquet_to_s3(s3_client, bucket, partition_ts, filename, rows)

    return {
        "status": "processed",
        "source_key": source_key,
        "groups": len(rows),
        "partition_ts": partition_ts,
    }


def handler(event: dict, context: Any) -> dict:
    """Lambda entry point for invoice-silver-to-gold."""
    logger.info({"event": "handler_invoked", "records": len(event.get("Records", []))})

    bucket, key = _parse_event(event)

    if not key.startswith(f"{SILVER_PREFIX}/") or not key.endswith(".parquet"):
        logger.warning({"event": "unexpected_key", "key": key})
        return {"status": "skipped", "reason": "unexpected_key"}

    s3 = boto3.client("s3")
    result = process_silver_file(s3_client=s3, bucket=bucket, source_key=key)
    logger.info({"event": "handler_complete", **result})
    return result
