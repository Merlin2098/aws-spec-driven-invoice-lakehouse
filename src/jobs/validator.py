"""Lambda handler: invoice-validator.

Reads CSV from landing/incoming/, validates rows, writes Bronze Parquet + Rejected CSV.
"""
from __future__ import annotations

import csv
import io
import json
import logging
import urllib.parse
from dataclasses import dataclass, field
from datetime import datetime, timezone
from decimal import Decimal, InvalidOperation
from pathlib import Path
from typing import Any, Optional

import boto3
import pyarrow as pa
import pyarrow.parquet as pq

logger = logging.getLogger(__name__)
logger.setLevel(logging.INFO)

REPO_ROOT = Path(__file__).resolve().parents[2]
CONTRACT_PATH = REPO_ROOT / "src" / "contracts" / "invoices_contract.json"

BRONZE_PREFIX = "bronze/invoices"
REJECTED_PREFIX = "rejected/invoices"
PROCESSED_MARKER_PREFIX = "bronze/invoices/_processed"

BRONZE_SCHEMA = pa.schema([
    pa.field("invoice_id", pa.string()),
    pa.field("invoice_date", pa.date32()),
    pa.field("customer_id", pa.string()),
    pa.field("amount", pa.decimal128(18, 2)),
    pa.field("source_file", pa.string()),
    pa.field("processed_at", pa.timestamp("us", tz="UTC")),
    pa.field("partition_ts", pa.string()),
])


@dataclass
class ValidationResult:
    valid: list[dict] = field(default_factory=list)
    invalid: list[dict] = field(default_factory=list)


def _load_contract(path: Path = CONTRACT_PATH) -> dict:
    with path.open(encoding="utf-8") as fh:
        return json.load(fh)


def _validate_row(row: dict, row_num: int) -> tuple[bool, str]:
    """Return (is_valid, rejection_reason). Empty string means valid."""
    reasons = []

    invoice_id = row.get("invoice_id", "")
    if not invoice_id or not invoice_id.strip():
        reasons.append("invoice_id is null or empty")

    invoice_date = row.get("invoice_date", "")
    if not invoice_date:
        reasons.append("invoice_date is null")
    else:
        try:
            datetime.strptime(invoice_date, "%Y-%m-%d")
        except ValueError:
            reasons.append(f"invoice_date '{invoice_date}' is not a valid YYYY-MM-DD date")

    customer_id = row.get("customer_id", "")
    if not customer_id or not customer_id.strip():
        reasons.append("customer_id is null or empty")

    amount_raw = row.get("amount", "")
    if amount_raw is None or str(amount_raw).strip() == "":
        reasons.append("amount is null")
    else:
        try:
            amount_val = Decimal(str(amount_raw))
            if amount_val <= 0:
                reasons.append(f"amount {amount_val} is not greater than zero")
        except InvalidOperation:
            reasons.append(f"amount '{amount_raw}' is not a valid decimal")

    if reasons:
        return False, "; ".join(reasons)
    return True, ""


def validate_rows(rows: list[dict]) -> ValidationResult:
    result = ValidationResult()
    for i, row in enumerate(rows, start=1):
        is_valid, reason = _validate_row(row, i)
        if is_valid:
            result.valid.append(row)
        else:
            rejected = dict(row)
            rejected["rejection_reason"] = reason
            result.invalid.append(rejected)
    return result


def _parse_event(event: dict) -> tuple[str, str]:
    record = event["Records"][0]
    bucket = record["s3"]["bucket"]["name"]
    key = urllib.parse.unquote_plus(record["s3"]["object"]["key"])
    return bucket, key


def _get_etag(event: dict) -> str:
    return event["Records"][0]["s3"]["object"].get("eTag", "").replace('"', "")


def _marker_key(etag: str) -> str:
    return f"{PROCESSED_MARKER_PREFIX}/{etag}.marker"


def _already_processed(s3_client: Any, bucket: str, etag: str) -> bool:
    try:
        s3_client.head_object(Bucket=bucket, Key=_marker_key(etag))
        return True
    except s3_client.exceptions.ClientError:
        return False
    except Exception:  # noqa: BLE001
        return False


def _read_csv_from_s3(s3_client: Any, bucket: str, key: str) -> list[dict]:
    response = s3_client.get_object(Bucket=bucket, Key=key)
    content = response["Body"].read().decode("utf-8")
    reader = csv.DictReader(io.StringIO(content))
    return list(reader)


def _to_bronze_rows(
    valid_rows: list[dict],
    source_file: str,
    processed_at: datetime,
    partition_ts: str,
) -> list[dict]:
    result = []
    for row in valid_rows:
        result.append({
            "invoice_id": row["invoice_id"],
            "invoice_date": datetime.strptime(row["invoice_date"], "%Y-%m-%d").date(),
            "customer_id": row["customer_id"],
            "amount": Decimal(row["amount"]),
            "source_file": source_file,
            "processed_at": processed_at,
            "partition_ts": partition_ts,
        })
    return result


def _rows_to_parquet_bytes(rows: list[dict], schema: pa.Schema) -> bytes:
    columns: dict[str, list] = {name: [] for name in schema.names}
    for row in rows:
        for name in schema.names:
            columns[name].append(row.get(name))
    table = pa.table(columns, schema=schema)
    buf = io.BytesIO()
    pq.write_table(table, buf)
    return buf.getvalue()


def _write_parquet_to_s3(
    s3_client: Any,
    bucket: str,
    prefix: str,
    partition_ts: str,
    filename: str,
    rows: list[dict],
    schema: pa.Schema,
) -> None:
    key = f"{prefix}/partition_ts={partition_ts}/{filename}"
    body = _rows_to_parquet_bytes(rows, schema)
    s3_client.put_object(Bucket=bucket, Key=key, Body=body)
    logger.info({"event": "parquet_written", "bucket": bucket, "key": key, "rows": len(rows)})


def _write_rejected_to_s3(
    s3_client: Any,
    bucket: str,
    source_key: str,
    invalid_rows: list[dict],
) -> None:
    if not invalid_rows:
        return
    fieldnames = list(invalid_rows[0].keys())
    buf = io.StringIO()
    writer = csv.DictWriter(buf, fieldnames=fieldnames)
    writer.writeheader()
    writer.writerows(invalid_rows)
    filename = Path(source_key).name
    key = f"{REJECTED_PREFIX}/{filename}"
    s3_client.put_object(
        Bucket=bucket,
        Key=key,
        Body=buf.getvalue().encode("utf-8"),
    )
    logger.info({"event": "rejected_written", "bucket": bucket, "key": key, "rows": len(invalid_rows)})


def _write_marker(s3_client: Any, bucket: str, etag: str) -> None:
    s3_client.put_object(Bucket=bucket, Key=_marker_key(etag), Body=b"")


def process_invoice_file(
    s3_client: Any,
    landing_bucket: str,
    data_bucket: str,
    source_key: str,
    etag: str,
    processed_at: Optional[datetime] = None,
) -> dict:
    """Validate CSV from landing, write Bronze Parquet + Rejected CSV."""
    if processed_at is None:
        processed_at = datetime.now(tz=timezone.utc)

    if _already_processed(s3_client, data_bucket, etag):
        logger.info({"event": "skipped_duplicate", "etag": etag, "key": source_key})
        return {"status": "skipped", "reason": "already_processed", "etag": etag}

    partition_ts = processed_at.strftime("%Y%m%d%H%M%S")
    rows = _read_csv_from_s3(s3_client, landing_bucket, source_key)
    logger.info({"event": "csv_read", "key": source_key, "row_count": len(rows)})

    validation = validate_rows(rows)
    logger.info({
        "event": "validation_complete",
        "valid": len(validation.valid),
        "invalid": len(validation.invalid),
    })

    filename = Path(source_key).stem + ".parquet"

    if validation.valid:
        bronze_rows = _to_bronze_rows(validation.valid, source_key, processed_at, partition_ts)
        _write_parquet_to_s3(
            s3_client, data_bucket, BRONZE_PREFIX, partition_ts, filename, bronze_rows, BRONZE_SCHEMA
        )

    _write_rejected_to_s3(s3_client, data_bucket, source_key, validation.invalid)
    _write_marker(s3_client, data_bucket, etag)

    return {
        "status": "processed",
        "source_key": source_key,
        "valid_rows": len(validation.valid),
        "invalid_rows": len(validation.invalid),
        "partition_ts": partition_ts,
    }


def handler(event: dict, context: Any) -> dict:
    """Lambda entry point for invoice-validator."""
    logger.info({"event": "handler_invoked", "records": len(event.get("Records", []))})

    bucket, key = _parse_event(event)
    etag = _get_etag(event)

    if not key.startswith("landing/incoming/"):
        logger.warning({"event": "unexpected_prefix", "key": key})
        return {"status": "skipped", "reason": "unexpected_prefix"}

    s3 = boto3.client("s3")

    result = process_invoice_file(
        s3_client=s3,
        landing_bucket=bucket,
        data_bucket=bucket,
        source_key=key,
        etag=etag,
    )
    logger.info({"event": "handler_complete", **result})
    return result
