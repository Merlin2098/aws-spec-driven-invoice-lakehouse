# smoke_resources.ps1 — Quick existence check for all core lakehouse resources.
# Reads all identifiers from terraform output.

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

Push-Location "$PSScriptRoot\..\..\..\infra"
try {
    $dataBucket      = (terraform output -raw data_bucket_name 2>$null)
    $athenaResults   = (terraform output -raw athena_results_bucket_name 2>$null)
    $functionName    = (terraform output -raw lambda_function_name 2>$null)
    $glueDb          = (terraform output -raw glue_database_name 2>$null)
    $athenaWorkgroup = (terraform output -raw athena_workgroup_name 2>$null)
    $logGroupName    = (terraform output -raw log_group_name 2>$null)
} finally {
    Pop-Location
}

$errors = 0

function Check-S3Bucket($name) {
    try {
        aws s3api head-bucket --bucket $name 2>$null
        Write-Host "[PASS] S3 bucket: $name"
    } catch {
        Write-Host "[FAIL] S3 bucket missing: $name"
        $script:errors++
    }
}

function Check-Lambda($name) {
    $fn = aws lambda get-function --function-name $name 2>$null | ConvertFrom-Json
    if ($fn.Configuration.FunctionName) {
        Write-Host "[PASS] Lambda: $name"
    } else {
        Write-Host "[FAIL] Lambda missing: $name"
        $script:errors++
    }
}

function Check-GlueDb($name) {
    $db = aws glue get-database --name $name 2>$null | ConvertFrom-Json
    if ($db.Database.Name) {
        Write-Host "[PASS] Glue database: $name"
    } else {
        Write-Host "[FAIL] Glue database missing: $name"
        $script:errors++
    }
}

function Check-AthenaWorkgroup($name) {
    $wg = aws athena get-work-group --work-group $name 2>$null | ConvertFrom-Json
    if ($wg.WorkGroup.Name) {
        Write-Host "[PASS] Athena workgroup: $name"
    } else {
        Write-Host "[FAIL] Athena workgroup missing: $name"
        $script:errors++
    }
}

function Check-LogGroup($name) {
    $lg = aws logs describe-log-groups --log-group-name-prefix $name 2>$null | ConvertFrom-Json
    if ($lg.logGroups.Count -gt 0) {
        Write-Host "[PASS] CloudWatch log group: $name"
    } else {
        Write-Host "[FAIL] CloudWatch log group missing: $name"
        $script:errors++
    }
}

Check-S3Bucket $dataBucket
Check-S3Bucket $athenaResults
Check-Lambda $functionName
Check-GlueDb $glueDb
Check-AthenaWorkgroup $athenaWorkgroup
Check-LogGroup $logGroupName

if ($errors -gt 0) {
    Write-Error "$errors resource(s) missing. See above for details."
    exit 1
}
Write-Host "[PASS] All lakehouse resources exist."
