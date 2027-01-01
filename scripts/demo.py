"""Ejecuta el pipeline completo en local, con un S3 simulado (moto) y sin AWS.

Llama a los mismos handlers que se despliegan en Lambda. En AWS los encadenan
los eventos de S3; aquí este script construye esos eventos a mano.

Uso: python scripts/demo.py [archivo.csv]
"""

from __future__ import annotations

import csv
import io
import logging
import os
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(REPO_ROOT))

# Credenciales falsas: garantizan que nada llegue a una cuenta real.
os.environ.update(
    AWS_ACCESS_KEY_ID="demo",
    AWS_SECRET_ACCESS_KEY="demo",
    AWS_SESSION_TOKEN="demo",
    AWS_DEFAULT_REGION="us-east-1",
)

import boto3  # noqa: E402
import pyarrow.parquet as pq  # noqa: E402
from moto import mock_aws  # noqa: E402

from src.jobs import bronze_to_silver, silver_to_gold, validator  # noqa: E402

BUCKET = "invoice-lakehouse-demo"
DEFAULT_CSV = REPO_ROOT / "examples" / "invoices.csv"
HIDDEN_COLUMNS = {"source_file", "processed_at", "partition_ts"}


def s3_event(s3, key: str) -> dict:
    etag = s3.head_object(Bucket=BUCKET, Key=key)["ETag"].strip('"')
    return {
        "Records": [
            {"s3": {"bucket": {"name": BUCKET}, "object": {"key": key, "eTag": etag}}}
        ]
    }


def read_rows(s3, key: str) -> list[dict]:
    body = s3.get_object(Bucket=BUCKET, Key=key)["Body"].read()
    if key.endswith(".parquet"):
        return pq.read_table(io.BytesIO(body)).to_pylist()
    return list(csv.DictReader(io.StringIO(body.decode("utf-8"))))


def show(title: str, s3, key: str) -> None:
    rows = read_rows(s3, key)
    columns = [name for name in rows[0] if name not in HIDDEN_COLUMNS]
    table = [columns, *([str(row[name]) for name in columns] for row in rows)]
    widths = [max(len(line[i]) for line in table) for i in range(len(columns))]
    print(f"\n{title}\n  {key}")
    for line in table:
        cells = (cell.ljust(width) for cell, width in zip(line, widths, strict=True))
        print("  " + " | ".join(cells).rstrip())


@mock_aws
def run(csv_path: Path) -> None:
    s3 = boto3.client("s3")
    s3.create_bucket(Bucket=BUCKET)

    landing_key = f"landing/incoming/{csv_path.name}"
    s3.put_object(Bucket=BUCKET, Key=landing_key, Body=csv_path.read_bytes())
    show("1. LANDING: llega el CSV", s3, landing_key)

    event = s3_event(s3, landing_key)
    result = validator.handler(event, None)
    print(
        f"\n-> invoice-validator: {result['valid_rows']} válidas, "
        f"{result['invalid_rows']} rechazadas"
    )
    if result["invalid_rows"]:
        show("2a. REJECTED: filas inválidas y motivo", s3, f"rejected/invoices/{csv_path.name}")
    if not result["valid_rows"]:
        print("\nSin filas válidas: el pipeline termina aquí.")
        return

    suffix = f"partition_ts={result['partition_ts']}/{csv_path.stem}.parquet"
    bronze_key = f"bronze/invoices/{suffix}"
    silver_key = f"silver/invoices/{suffix}"
    show("2b. BRONZE: filas válidas", s3, bronze_key)

    bronze_to_silver.handler(s3_event(s3, bronze_key), None)
    print("\n-> invoice-bronze-to-silver")
    show("3. SILVER: euros, mes y cliente normalizado", s3, silver_key)

    silver_to_gold.handler(s3_event(s3, silver_key), None)
    print("\n-> invoice-silver-to-gold")
    show("4. GOLD: totales por cliente y mes", s3, f"gold/invoices_summary/{suffix}")

    repeated = validator.handler(event, None)
    print(f"\nSi el mismo archivo llega otra vez: {repeated['status']} ({repeated['reason']})")


def main() -> int:
    sys.stdout.reconfigure(encoding="utf-8")
    logging.disable(logging.CRITICAL)
    csv_path = Path(sys.argv[1]) if len(sys.argv) > 1 else DEFAULT_CSV
    if not csv_path.is_file():
        print(f"No existe el archivo: {csv_path}", file=sys.stderr)
        return 1
    run(csv_path)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
