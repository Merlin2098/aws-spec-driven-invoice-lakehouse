#!/usr/bin/env bash
# precheck.sh — Bash equivalent of precheck/ scripts for CI / Linux environments.
# Reads resource identifiers from terraform output.

set -euo pipefail

INFRA_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../infra" && pwd)"

cd "$INFRA_DIR"

DATA_BUCKET=$(terraform output -raw data_bucket_name)
ATHENA_RESULTS=$(terraform output -raw athena_results_bucket_name)
FUNCTION_NAME=$(terraform output -raw lambda_function_name)
GLUE_DB=$(terraform output -raw glue_database_name)
ATHENA_WG=$(terraform output -raw athena_workgroup_name)
LOG_GROUP=$(terraform output -raw log_group_name)
BUDGET_NAME=$(terraform output -raw budget_name)
ROLE_ARN=$(terraform output -raw lambda_execution_role_arn)

ERRORS=0

check_s3() {
    if aws s3api head-bucket --bucket "$1" 2>/dev/null; then
        echo "[PASS] S3 bucket: $1"
    else
        echo "[FAIL] S3 bucket missing: $1"
        ERRORS=$((ERRORS + 1))
    fi
}

check_lambda() {
    if aws lambda get-function --function-name "$1" --query 'Configuration.FunctionName' --output text 2>/dev/null | grep -q "$1"; then
        echo "[PASS] Lambda: $1"
    else
        echo "[FAIL] Lambda missing: $1"
        ERRORS=$((ERRORS + 1))
    fi
}

check_glue_db() {
    if aws glue get-database --name "$1" --query 'Database.Name' --output text 2>/dev/null | grep -q "$1"; then
        echo "[PASS] Glue database: $1"
    else
        echo "[FAIL] Glue database missing: $1"
        ERRORS=$((ERRORS + 1))
    fi
}

check_athena_wg() {
    if aws athena get-work-group --work-group "$1" --query 'WorkGroup.Name' --output text 2>/dev/null | grep -q "$1"; then
        echo "[PASS] Athena workgroup: $1"
    else
        echo "[FAIL] Athena workgroup missing: $1"
        ERRORS=$((ERRORS + 1))
    fi
}

check_log_group() {
    COUNT=$(aws logs describe-log-groups --log-group-name-prefix "$1" --query 'length(logGroups)' --output text 2>/dev/null || echo 0)
    if [ "$COUNT" -gt 0 ]; then
        echo "[PASS] CloudWatch log group: $1"
    else
        echo "[FAIL] CloudWatch log group missing: $1"
        ERRORS=$((ERRORS + 1))
    fi
}

check_iam_role() {
    ROLE_NAME="${1##*/}"
    if aws iam get-role --role-name "$ROLE_NAME" --query 'Role.RoleName' --output text 2>/dev/null | grep -q "$ROLE_NAME"; then
        echo "[PASS] IAM role: $ROLE_NAME"
    else
        echo "[FAIL] IAM role missing: $ROLE_NAME"
        ERRORS=$((ERRORS + 1))
    fi
}

check_s3 "$DATA_BUCKET"
check_s3 "$ATHENA_RESULTS"
check_lambda "$FUNCTION_NAME"
check_glue_db "$GLUE_DB"
check_athena_wg "$ATHENA_WG"
check_log_group "$LOG_GROUP"
check_iam_role "$ROLE_ARN"

if [ "$ERRORS" -gt 0 ]; then
    echo ""
    echo "FAILED: $ERRORS resource(s) missing."
    exit 1
fi

echo ""
echo "[PASS] All lakehouse resources verified."
