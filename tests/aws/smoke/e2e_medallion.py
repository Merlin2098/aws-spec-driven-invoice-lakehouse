"""e2e_medallion.py - End-to-end Medallion pipeline test.

Uploads one CSV (2 valid rows + 1 invalid row) to landing/incoming/,
waits for all 3 Lambda stages to chain, verifies each Medallion layer
(Bronze, Silver, Gold, Rejected) in S3, queries Bronze and Gold Glue
tables via Athena, then downloads CloudWatch logs from every Lambda into
logs/e2e/<run-id>/.

Usage:
    python tests/aws/smoke/e2e_medallion.py
    python tests/aws/smoke/e2e_medallion.py --wait-seconds 120
    python tests/aws/smoke/e2e_medallion.py --wait-seconds 120 --athena-poll-seconds 120
"""
import argparse
import csv
import io
import json
import re
import sys
import time
from datetime import datetime, timezone
from pathlib import Path

from botocore.exceptions import ClientError

# ---------------------------------------------------------------------------
# Bootstrap: load credentials via shared helper
# ---------------------------------------------------------------------------
sys.path.insert(0, str(Path(__file__).parent.parent.parent))
from aws_session import get_client  # noqa: E402

# ---------------------------------------------------------------------------
# Terraform outputs
# ---------------------------------------------------------------------------
INFRA_DIR = Path(__file__).parent.parent.parent.parent / "infra"


def _tf_output(name: str) -> str:
    import subprocess
    result = subprocess.run(
        ["terraform", "output", "-raw", name],
        cwd=INFRA_DIR,
        capture_output=True,
        text=True,
    )
    return result.stdout.strip()


def load_tf_outputs() -> dict:
    keys = [
        "data_bucket_name",
        "athena_results_bucket_name",
        "athena_workgroup_name",
        "glue_database_name",
        "glue_bronze_table_name",
        "glue_gold_table_name",
        "lambda_validator_function_name",
        "lambda_bronze_to_silver_function_name",
        "lambda_silver_to_gold_function_name",
        "log_group_name",
    ]
    outputs = {k: _tf_output(k) for k in keys}
    missing = [k for k, v in outputs.items() if not v]
    if missing:
        print(f"ERROR: Could not read terraform outputs: {missing}")
        print("       Run 'terraform apply' first.")
        sys.exit(1)
    return outputs


# ---------------------------------------------------------------------------
# Logging
# ---------------------------------------------------------------------------
_log_file: Path | None = None


def log(message: str) -> None:
    ts = datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M:%S")
    line = f"[{ts}] {message}"
    print(line)
    if _log_file:
        with _log_file.open("a", encoding="utf-8") as f:
            f.write(line + "\n")


# ---------------------------------------------------------------------------
# CloudWatch helpers
# ---------------------------------------------------------------------------
def save_lambda_logs(
    logs_client,
    log_group: str,
    function_label: str,
    start_ms: int,
    max_streams: int,
    output_dir: Path,
) -> int:
    safe_label = re.sub(r"[^a-zA-Z0-9_-]", "_", function_label)
    output_file = output_dir / f"cloudwatch_{safe_label}.log"

    try:
        resp = logs_client.describe_log_streams(
            logGroupName=log_group,
            orderBy="LastEventTime",
            descending=True,
            limit=max_streams,
        )
    except ClientError as e:
        log(f"  [WARN] Could not query log group '{log_group}': {e}")
        return 0

    streams = [
        s for s in resp.get("logStreams", [])
        if s.get("lastEventTimestamp", 0) >= start_ms
    ]
    if not streams:
        log(f"  [WARN] No log streams found after upload time for '{log_group}'.")
        return 0

    total_events = 0
    with output_file.open("w", encoding="utf-8") as f:
        for stream in streams:
            events_resp = logs_client.get_log_events(
                logGroupName=log_group,
                logStreamName=stream["logStreamName"],
                startTime=start_ms,
                limit=200,
            )
            for ev in events_resp.get("events", []):
                ev_time = datetime.fromtimestamp(
                    ev["timestamp"] / 1000, tz=timezone.utc
                ).strftime("%Y-%m-%d %H:%M:%S UTC")
                msg = ev["message"].rstrip("\r\n")
                try:
                    parsed = json.loads(msg)
                    line = f"  {ev_time}  {json.dumps(parsed)}"
                except (json.JSONDecodeError, TypeError):
                    line = f"  {ev_time}  {msg}"
                f.write(line + "\n")
                total_events += 1

    log(f"  Saved {total_events} event(s) -> {output_file}")
    return total_events


# ---------------------------------------------------------------------------
# Athena helpers
# ---------------------------------------------------------------------------
def start_athena_query(athena_client, query_string: str, workgroup: str) -> str | None:
    try:
        resp = athena_client.start_query_execution(
            QueryString=query_string,
            WorkGroup=workgroup,
        )
        return resp["QueryExecutionId"]
    except ClientError as e:
        log(f"  [WARN] Failed to start Athena query: {e}")
        return None


def poll_athena_queries(
    athena_client,
    query_ids: dict,
    timeout_seconds: int,
) -> dict:
    states = {table: "RUNNING" for table in query_ids}
    deadline = time.time() + timeout_seconds

    while time.time() < deadline:
        pending = [t for t, s in states.items() if s not in ("SUCCEEDED", "FAILED", "CANCELLED", "TIMEOUT", "SKIPPED")]
        if not pending:
            break
        for table in pending:
            qid = query_ids[table]
            if not qid:
                states[table] = "SKIPPED"
                continue
            try:
                resp = athena_client.get_query_execution(QueryExecutionId=qid)
                state = resp["QueryExecution"]["Status"]["State"]
                if state in ("SUCCEEDED", "FAILED", "CANCELLED"):
                    states[table] = state
            except ClientError:
                states[table] = "FAILED"
        if all(s in ("SUCCEEDED", "FAILED", "CANCELLED", "TIMEOUT", "SKIPPED") for s in states.values()):
            break
        time.sleep(5)

    for table in states:
        if states[table] not in ("SUCCEEDED", "FAILED", "CANCELLED", "SKIPPED"):
            states[table] = "TIMEOUT"

    return states


def get_athena_rows(athena_client, query_execution_id: str) -> list:
    rows = []
    paginator = athena_client.get_paginator("get_query_results")
    for page in paginator.paginate(QueryExecutionId=query_execution_id):
        rows.extend(page["ResultSet"]["Rows"])
    return rows  # rows[0] is the header


# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
def main() -> int:
    global _log_file

    parser = argparse.ArgumentParser(description="e2e Medallion pipeline smoke test")
    parser.add_argument("--wait-seconds", type=int, default=90)
    parser.add_argument("--max-log-streams", type=int, default=3)
    parser.add_argument("--athena-poll-seconds", type=int, default=90)
    args = parser.parse_args()

    tf = load_tf_outputs()

    data_bucket      = tf["data_bucket_name"]
    athena_workgroup = tf["athena_workgroup_name"]
    glue_database        = tf["glue_database_name"]
    glue_bronze          = tf["glue_bronze_table_name"]
    glue_gold            = tf["glue_gold_table_name"]
    validator_name       = tf["lambda_validator_function_name"]
    bronze_to_silver     = tf["lambda_bronze_to_silver_function_name"]
    silver_to_gold       = tf["lambda_silver_to_gold_function_name"]
    log_group_validator  = tf["log_group_name"]
    log_group_b2s        = f"/aws/lambda/{bronze_to_silver}"
    log_group_s2g        = f"/aws/lambda/{silver_to_gold}"

    # Run directory
    timestamp = datetime.now(timezone.utc).strftime("%Y%m%d%H%M%S")
    repo_root = Path(__file__).parent.parent.parent.parent
    e2e_dir = repo_root / "logs" / "e2e" / f"run_{timestamp}"
    e2e_dir.mkdir(parents=True, exist_ok=True)
    _log_file = e2e_dir / "e2e_medallion.log"

    # Test CSV
    invoice_date = datetime.now(timezone.utc).strftime("%Y-%m-%d")
    customer_id  = f"e2ecustomer_{timestamp}"
    s3_key       = f"landing/incoming/e2e_medallion_{timestamp}.csv"

    csv_rows = [
        ["invoice_id", "invoice_date", "customer_id", "amount"],
        ["INV-E2E-001", invoice_date, customer_id, "800.00"],
        ["INV-E2E-002", invoice_date, customer_id, "200.00"],
        ["", "bad-date", "", ""],
    ]
    buf = io.StringIO()
    writer = csv.writer(buf, lineterminator="\n")
    writer.writerows(csv_rows)
    csv_bytes = buf.getvalue().encode("utf-8")

    # AWS clients
    s3      = get_client("s3")
    logs    = get_client("logs")
    athena  = get_client("athena")

    log(f"=== e2e_medallion run: {timestamp} ===")
    log(f"Bucket              : {data_bucket}")
    log(f"S3 key              : {s3_key}")
    log(f"Customer ID         : {customer_id}")
    log(f"Lambda validator    : {validator_name}")
    log(f"Lambda bz->silver   : {bronze_to_silver}")
    log(f"Lambda silver->gold : {silver_to_gold}")
    log(f"Athena workgroup    : {athena_workgroup}")
    log(f"Glue database       : {glue_database}")
    log("")

    # -----------------------------------------------------------------------
    # Upload CSV
    # -----------------------------------------------------------------------
    log(f"Uploading test CSV to s3://{data_bucket}/{s3_key} ...")
    upload_time_ms = int(time.time() * 1000)
    s3.put_object(Bucket=data_bucket, Key=s3_key, Body=csv_bytes)

    log(f"Upload complete. Waiting {args.wait_seconds}s for all 3 Lambda stages ...")
    time.sleep(args.wait_seconds)

    # -----------------------------------------------------------------------
    # SECTION 1 - CloudWatch logs
    # -----------------------------------------------------------------------
    log("--- Downloading CloudWatch logs ---")
    log(f"  [{validator_name}]")
    ev_validator = save_lambda_logs(logs, log_group_validator, "validator",        upload_time_ms, args.max_log_streams, e2e_dir)
    log(f"  [{bronze_to_silver}]")
    ev_b2s       = save_lambda_logs(logs, log_group_b2s,       "bronze_to_silver", upload_time_ms, args.max_log_streams, e2e_dir)
    log(f"  [{silver_to_gold}]")
    ev_s2g       = save_lambda_logs(logs, log_group_s2g,       "silver_to_gold",   upload_time_ms, args.max_log_streams, e2e_dir)

    # -----------------------------------------------------------------------
    # SECTION 2 - S3 layer verification
    # -----------------------------------------------------------------------
    log("")
    log("--- Verifying Medallion layers in S3 ---")

    def list_parquet(prefix: str) -> list:
        resp = s3.list_objects_v2(Bucket=data_bucket, Prefix=prefix)
        return [o["Key"] for o in resp.get("Contents", []) if o["Key"].endswith(".parquet")]

    bronze_objs   = list_parquet("bronze/invoices/")
    silver_objs   = list_parquet("silver/invoices/")
    gold_objs     = list_parquet("gold/invoices_summary/")

    resp_rejected = s3.list_objects_v2(Bucket=data_bucket, Prefix="rejected/invoices/")
    rejected_objs = [o["Key"] for o in resp_rejected.get("Contents", []) if f"e2e_medallion_{timestamp}" in o["Key"]]

    s3_failed = False
    if bronze_objs:
        log(f"[PASS] Bronze: {len(bronze_objs)} Parquet file(s) in bronze/invoices/.")
    else:
        log(f"[FAIL] Bronze: No Parquet files in bronze/invoices/ after {args.wait_seconds}s.")
        s3_failed = True

    if silver_objs:
        log(f"[PASS] Silver: {len(silver_objs)} Parquet file(s) in silver/invoices/.")
    else:
        log("[FAIL] Silver: No Parquet files in silver/invoices/ - invoice-bronze-to-silver may not have run yet.")
        s3_failed = True

    if gold_objs:
        log(f"[PASS] Gold: {len(gold_objs)} Parquet file(s) in gold/invoices_summary/.")
    else:
        log("[FAIL] Gold: No Parquet files in gold/invoices_summary/ - invoice-silver-to-gold may not have run yet.")
        s3_failed = True

    if rejected_objs:
        log(f"[PASS] Rejected: CSV found for the invalid row (e2e_medallion_{timestamp}).")
    else:
        log(f"[WARN] Rejected: No file matching e2e_medallion_{timestamp}.")

    # -----------------------------------------------------------------------
    # SECTION 3 - Athena queries
    # -----------------------------------------------------------------------
    log("")
    log("--- Launching Athena queries (bronze + gold) ---")

    # Partition projection type=injected requires a static WHERE partition_ts = '...'
    # Resolve the actual partition_ts by finding the Bronze S3 key for this run's CSV.
    run_file_prefix = f"e2e_medallion_{timestamp}"
    bronze_prefix = "bronze/invoices/"
    partition_ts: str | None = None

    log(f"  Resolving partition_ts for run file '{run_file_prefix}' ...")
    resp_pts = s3.list_objects_v2(Bucket=data_bucket, Prefix=bronze_prefix)
    for obj in resp_pts.get("Contents", []):
        key = obj["Key"]
        if run_file_prefix in key and "partition_ts=" in key:
            # key format: bronze/invoices/partition_ts=20260618033235/e2e_medallion_...parquet
            partition_ts = key.split("partition_ts=")[1].split("/")[0]
            break

    if partition_ts:
        log(f"  partition_ts resolved: {partition_ts}")
    else:
        log("  [WARN] Could not resolve partition_ts from S3 — Athena queries will be skipped.")

    queries = {
        "bronze": (
            f"SELECT invoice_id, customer_id, amount, partition_ts"
            f" FROM {glue_database}.{glue_bronze}"
            f" WHERE partition_ts = '{partition_ts}'"
            if partition_ts else None
        ),
        "gold": (
            f"SELECT customer_id, invoice_month, invoice_count, total_amount, total_amount_eur"
            f" FROM {glue_database}.{glue_gold}"
            f" WHERE partition_ts = '{partition_ts}'"
            if partition_ts else None
        ),
    }

    query_ids = {}
    for table, query in queries.items():
        if not query:
            log(f"  [SKIP] '{table}': no partition_ts available.")
            query_ids[table] = None
            continue
        qid = start_athena_query(athena, query, athena_workgroup)
        if qid:
            log(f"  Started query for '{table}': {qid}")
        else:
            log(f"  [WARN] Could not start query for '{table}'.")
        query_ids[table] = qid

    log(f"  Polling until all queries complete (timeout: {args.athena_poll_seconds}s) ...")
    query_states = poll_athena_queries(athena, query_ids, args.athena_poll_seconds)

    log("")
    log("--- Verifying Athena query results ---")

    expected_cols = {
        "bronze": ["invoice_id", "customer_id", "amount", "partition_ts"],
        "gold":   ["customer_id", "invoice_month", "invoice_count", "total_amount", "total_amount_eur"],
    }

    # Column formatters for readable demo output
    row_formatters = {
        "bronze": lambda r: f"{r[0]} | {r[1]} | {r[2]} USD | partition={r[3]}",
        "gold":   lambda r: f"{r[0]} | {r[1]} | {r[2]} invoice(s) | {r[3]} USD | {r[4]} EUR",
    }

    athena_failed = False
    for table, qid in query_ids.items():
        state = query_states[table]
        if state != "SUCCEEDED":
            log(f"[FAIL] Athena {table}: query {state} (id={qid})")
            athena_failed = True
            continue

        rows = get_athena_rows(athena, qid)
        if len(rows) < 2:
            log(f"[FAIL] Athena {table}: query returned no data rows.")
            athena_failed = True
            continue

        header  = [c["VarCharValue"] for c in rows[0]["Data"]]
        missing = [c for c in expected_cols[table] if c not in header]
        if missing:
            log(f"[FAIL] Athena {table}: missing columns: {', '.join(missing)}")
            athena_failed = True
            continue

        data_rows = rows[1:]
        log(f"[PASS] Athena {table}: {len(data_rows)} row(s)")
        fmt = row_formatters[table]
        for row in data_rows:
            values = [c.get("VarCharValue", "") for c in row["Data"]]
            log(f"       {fmt(values)}")

    # -----------------------------------------------------------------------
    # SECTION 4 - Lambda log error scan
    # -----------------------------------------------------------------------
    log("")
    log("--- Error scan across all Lambda logs ---")

    error_patterns = re.compile(
        r'"log_level"\s*:\s*"ERROR"|"errorType"|ImportModuleError|Task timed out'
    )

    lambda_failed = False
    for label in ("validator", "bronze_to_silver", "silver_to_gold"):
        log_path = e2e_dir / f"cloudwatch_{label}.log"
        if not log_path.exists():
            continue
        content = log_path.read_text(encoding="utf-8")
        if error_patterns.search(content):
            log(f"[FAIL] Errors detected in logs for '{label}' - see {log_path}")
            lambda_failed = True
        else:
            log(f"[PASS] No errors in logs for '{label}'.")

    # -----------------------------------------------------------------------
    # Final summary
    # -----------------------------------------------------------------------
    log("")
    log("--- Summary ---")
    log(f"CloudWatch events : validator={ev_validator}  bronze-to-silver={ev_b2s}  silver-to-gold={ev_s2g}")
    log("Athena states     : " + "  ".join(f"{t}={s}" for t, s in query_states.items()))
    log(f"All artifacts in  : {e2e_dir}")

    if s3_failed or athena_failed or lambda_failed:
        log("[RESULT] FAIL - see details above.")
        log("         Tip: rerun with --wait-seconds 120 --athena-poll-seconds 120 if stages are still propagating.")
        return 1

    log("[RESULT] PASS - all Medallion layers verified in S3 and Athena, no Lambda errors.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
