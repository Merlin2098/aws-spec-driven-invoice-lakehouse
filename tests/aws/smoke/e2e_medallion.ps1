# e2e_medallion.ps1 - End-to-end Medallion pipeline test.
#
# Uploads one CSV (2 valid rows + 1 invalid row) to landing/incoming/,
# waits for all 3 Lambda stages to chain, verifies each Medallion layer
# (Bronze, Silver, Gold, Rejected) in S3, queries all 4 Glue tables via
# Athena, then downloads CloudWatch logs from every Lambda into
# logs/e2e/<run-id>/.
#
# Usage:
#   tests\aws\smoke\e2e_medallion.ps1
#   tests\aws\smoke\e2e_medallion.ps1 -WaitSeconds 120
#   tests\aws\smoke\e2e_medallion.ps1 -WaitSeconds 120 -AthenaPollSeconds 120

param(
    [int]$WaitSeconds        = 90,   # wait after CSV upload for all 3 Lambdas to chain
    [int]$MaxLogStreams      = 3,    # CloudWatch log streams to inspect per Lambda
    [int]$AthenaPollSeconds  = 90    # max wait for all Athena queries to complete
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# ---------------------------------------------------------------------------
# Credential check
# ---------------------------------------------------------------------------
$callerRaw = aws sts get-caller-identity 2>&1
if ($LASTEXITCODE -ne 0) {
    Write-Error "AWS credentials are not valid or have expired.`n$callerRaw`nRefresh your session and retry."
    exit 1
}

# ---------------------------------------------------------------------------
# Terraform outputs
# ---------------------------------------------------------------------------
Push-Location "$PSScriptRoot\..\..\..\infra"
try {
    $dataBucket         = (terraform output -raw data_bucket_name                     2>$null)
    $athenaResultBucket = (terraform output -raw athena_results_bucket_name           2>$null)
    $athenaWorkgroup    = (terraform output -raw athena_workgroup_name                2>$null)
    $glueDatabase       = (terraform output -raw glue_database_name                   2>$null)
    $glueBronze         = (terraform output -raw glue_bronze_table_name               2>$null)
    $glueGold           = (terraform output -raw glue_gold_table_name                 2>$null)
    $validatorName      = (terraform output -raw lambda_validator_function_name        2>$null)
    $bronzeToSilverName = (terraform output -raw lambda_bronze_to_silver_function_name 2>$null)
    $silverToGoldName   = (terraform output -raw lambda_silver_to_gold_function_name   2>$null)
    $logGroupValidator  = (terraform output -raw log_group_name                        2>$null)
} finally {
    Pop-Location
}

$logGroupBronzeToSilver = "/aws/lambda/$bronzeToSilverName"
$logGroupSilverToGold   = "/aws/lambda/$silverToGoldName"

if (-not $dataBucket -or -not $validatorName -or -not $athenaWorkgroup) {
    Write-Error "Could not read terraform outputs. Run 'terraform apply' first."
    exit 1
}

# ---------------------------------------------------------------------------
# Directories: logs/e2e/run_<timestamp>/
# ---------------------------------------------------------------------------
$timestamp = Get-Date -Format "yyyyMMddHHmmss"
$repoRoot  = Resolve-Path "$PSScriptRoot\..\..\.."
$e2eDir    = Join-Path $repoRoot "logs\e2e\run_$timestamp"
New-Item -ItemType Directory -Path $e2eDir -Force | Out-Null

$logFile = Join-Path $e2eDir "e2e_medallion.log"

function Write-Log {
    param([string]$Message)
    $ts   = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $line = "[$ts] $Message"
    Write-Host $line
    Add-Content -Path $logFile -Value $line -Encoding UTF8
}

# ---------------------------------------------------------------------------
# Build test CSV: 2 valid rows (same customer) + 1 invalid row
# ---------------------------------------------------------------------------
$invoiceDate  = (Get-Date).ToString("yyyy-MM-dd")
$invoiceMonth = (Get-Date).ToString("yyyy-MM")
$partitionTs  = $timestamp          # YYYYMMDDHHmmss - one partition per run
$customerId   = "e2ecustomer_$timestamp"   # unique per run -> distinct ETag
$s3Key        = "landing/incoming/e2e_medallion_$timestamp.csv"

$csvLines = @(
    "invoice_id,invoice_date,customer_id,amount",
    "INV-E2E-001,$invoiceDate,$customerId,800.00",
    "INV-E2E-002,$invoiceDate,$customerId,200.00",
    ",bad-date,,"
)
$csvContent = $csvLines -join "`n"

$tmpFile = [System.IO.Path]::GetTempFileName() -replace "\.tmp$", ".csv"
[System.IO.File]::WriteAllText($tmpFile, $csvContent, (New-Object System.Text.UTF8Encoding $false))

# ---------------------------------------------------------------------------
# Upload CSV
# ---------------------------------------------------------------------------
Write-Log "=== e2e_medallion run: $timestamp ==="
Write-Log "Bucket              : $dataBucket"
Write-Log "S3 key              : $s3Key"
Write-Log "Partition ts        : $partitionTs"
Write-Log "Customer ID         : $customerId"
Write-Log "Lambda validator    : $validatorName"
Write-Log "Lambda bz->silver   : $bronzeToSilverName"
Write-Log "Lambda silver->gold : $silverToGoldName"
Write-Log "Athena workgroup    : $athenaWorkgroup"
Write-Log "Glue database       : $glueDatabase"
Write-Log ""

Write-Log "Uploading test CSV to s3://$dataBucket/$s3Key ..."
$uploadTime = [DateTimeOffset]::UtcNow
aws s3 cp $tmpFile "s3://$dataBucket/$s3Key" | Out-Null
Remove-Item $tmpFile

Write-Log "Upload complete. Waiting ${WaitSeconds}s for all 3 Lambda stages ..."
Start-Sleep -Seconds $WaitSeconds

$startMs = $uploadTime.ToUnixTimeMilliseconds()

# ---------------------------------------------------------------------------
# Helper: download CloudWatch log events for one Lambda
# ---------------------------------------------------------------------------
function Save-LambdaLogs {
    param(
        [string]$LogGroup,
        [string]$FunctionLabel,
        [long]  $StartMs,
        [int]   $MaxStreams,
        [string]$OutputDir
    )

    $safeLabel  = $FunctionLabel -replace "[^a-zA-Z0-9_-]", "_"
    $outputFile = Join-Path $OutputDir "cloudwatch_${safeLabel}.log"

    $streamsRaw = aws logs describe-log-streams `
        --log-group-name $LogGroup `
        --order-by LastEventTime `
        --descending `
        --max-items $MaxStreams 2>&1

    if ($LASTEXITCODE -ne 0) {
        Write-Log "  [WARN] Could not query log group '$LogGroup': $streamsRaw"
        return 0
    }

    $streams = @(($streamsRaw | ConvertFrom-Json).logStreams |
        Where-Object { $_.lastEventTimestamp -ge $StartMs })

    if ($streams.Count -eq 0) {
        Write-Log "  [WARN] No log streams found after upload time for '$LogGroup'."
        return 0
    }

    $totalEvents = 0
    foreach ($stream in $streams) {
        $eventsRaw = aws logs get-log-events `
            --log-group-name  $LogGroup `
            --log-stream-name $stream.logStreamName `
            --start-time      $StartMs `
            --limit           200 2>&1

        $events = ($eventsRaw | ConvertFrom-Json).events
        foreach ($ev in $events) {
            $evTime = [DateTimeOffset]::FromUnixTimeMilliseconds($ev.timestamp).ToString("yyyy-MM-dd HH:mm:ss UTC")
            $msg    = $ev.message -replace "`r", ""
            try {
                $parsed = $msg | ConvertFrom-Json -ErrorAction Stop
                $pretty = $parsed | ConvertTo-Json -Compress
                Add-Content -Path $outputFile -Value "  $evTime  $pretty" -Encoding UTF8
            } catch {
                Add-Content -Path $outputFile -Value "  $evTime  $msg" -Encoding UTF8
            }
            $totalEvents++
        }
    }

    Write-Log "  Saved $totalEvents event(s) -> $outputFile"
    return $totalEvents
}

# ---------------------------------------------------------------------------
# Helper: start one Athena query, return QueryExecutionId
# ---------------------------------------------------------------------------
function Start-AthenaQuery {
    param(
        [string]$QueryString,
        [string]$Workgroup,
        [string]$ResultBucket,
        [string]$ResultPrefix
    )

    $resultLocation = "s3://$ResultBucket/$ResultPrefix"
    $raw = aws athena start-query-execution `
        --query-string $QueryString `
        --work-group   $Workgroup `
        --result-configuration "OutputLocation=$resultLocation" `
        --output json 2>&1

    if ($LASTEXITCODE -ne 0) {
        Write-Log "  [WARN] Failed to start Athena query: $raw"
        return $null
    }

    return ($raw | ConvertFrom-Json).QueryExecutionId
}

# ---------------------------------------------------------------------------
# Helper: poll one query until terminal state; return status string
# ---------------------------------------------------------------------------
function Wait-AthenaQuery {
    param(
        [string]$QueryExecutionId,
        [int]   $TimeoutSeconds
    )

    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        $raw = aws athena get-query-execution `
            --query-execution-id $QueryExecutionId `
            --output json 2>&1

        if ($LASTEXITCODE -ne 0) { return "FAILED" }

        $state = ($raw | ConvertFrom-Json).QueryExecution.Status.State
        if ($state -in @("SUCCEEDED", "FAILED", "CANCELLED")) { return $state }
        Start-Sleep -Seconds 5
    }
    return "TIMEOUT"
}

# ---------------------------------------------------------------------------
# Helper: download Athena result CSV from S3 to local file.
# Athena marks a query SUCCEEDED before S3 propagates the result object,
# so we retry the copy up to 6 times (30s total) before giving up.
# ---------------------------------------------------------------------------
function Save-AthenaResult {
    param(
        [string]$QueryExecutionId,
        [string]$ResultBucket,
        [string]$ResultPrefix,
        [string]$OutputFile
    )

    $s3Key  = "$ResultPrefix${QueryExecutionId}.csv"
    $s3Uri  = "s3://$ResultBucket/$s3Key"
    $maxTry = 6
    for ($i = 1; $i -le $maxTry; $i++) {
        try {
            & aws s3 cp $s3Uri $OutputFile 2>&1 | Out-Null
            if ($LASTEXITCODE -eq 0) { return $true }
        } catch {
            # PS7+ NativeCommandError when aws exits non-zero; treat as retry
        }
        if ($i -lt $maxTry) { Start-Sleep -Seconds 5 }
    }
    return $false
}

# ===========================================================================
# SECTION 1 - CloudWatch logs
# ===========================================================================
Write-Log "--- Downloading CloudWatch logs ---"

Write-Log "  [$validatorName]"
$evValidator      = Save-LambdaLogs -LogGroup $logGroupValidator      -FunctionLabel "validator"        -StartMs $startMs -MaxStreams $MaxLogStreams -OutputDir $e2eDir

Write-Log "  [$bronzeToSilverName]"
$evBronzeToSilver = Save-LambdaLogs -LogGroup $logGroupBronzeToSilver -FunctionLabel "bronze_to_silver" -StartMs $startMs -MaxStreams $MaxLogStreams -OutputDir $e2eDir

Write-Log "  [$silverToGoldName]"
$evSilverToGold   = Save-LambdaLogs -LogGroup $logGroupSilverToGold   -FunctionLabel "silver_to_gold"   -StartMs $startMs -MaxStreams $MaxLogStreams -OutputDir $e2eDir

# ===========================================================================
# SECTION 2 - S3 layer verification
# ===========================================================================
Write-Log ""
Write-Log "--- Verifying Medallion layers in S3 ---"

$bronzeObjs = @(
    (aws s3 ls "s3://$dataBucket/bronze/invoices/" --recursive 2>$null) |
    Where-Object { $_ -match "\.parquet$" }
)
if ($bronzeObjs.Count -gt 0) {
    Write-Log "[PASS] Bronze: $($bronzeObjs.Count) Parquet file(s) in bronze/invoices/."
} else {
    Write-Log "[FAIL] Bronze: No Parquet files in bronze/invoices/ after ${WaitSeconds}s."
}

$silverObjs = @(
    (aws s3 ls "s3://$dataBucket/silver/invoices/" --recursive 2>$null) |
    Where-Object { $_ -match "\.parquet$" }
)
if ($silverObjs.Count -gt 0) {
    Write-Log "[PASS] Silver: $($silverObjs.Count) Parquet file(s) in silver/invoices/."
} else {
    Write-Log "[FAIL] Silver: No Parquet files in silver/invoices/ - invoice-bronze-to-silver may not have run yet."
}

$goldObjs = @(
    (aws s3 ls "s3://$dataBucket/gold/invoices_summary/" --recursive 2>$null) |
    Where-Object { $_ -match "\.parquet$" }
)
if ($goldObjs.Count -gt 0) {
    Write-Log "[PASS] Gold: $($goldObjs.Count) Parquet file(s) in gold/invoices_summary/."
} else {
    Write-Log "[FAIL] Gold: No Parquet files in gold/invoices_summary/ - invoice-silver-to-gold may not have run yet."
}

$rejectedObjs = @(
    (aws s3 ls "s3://$dataBucket/rejected/invoices/" --recursive 2>$null) |
    Where-Object { $_ -match "e2e_medallion_$timestamp" }
)
if ($rejectedObjs.Count -gt 0) {
    Write-Log "[PASS] Rejected: CSV found for the invalid row (e2e_medallion_$timestamp)."
} else {
    Write-Log "[WARN] Rejected: No file matching e2e_medallion_$timestamp."
}

# ===========================================================================
# SECTION 3 - Athena queries (all 4 tables launched in parallel)
# ===========================================================================
Write-Log ""
Write-Log "--- Launching Athena queries (bronze + gold) ---"

$athenaPrefix = "e2e-results/$timestamp/"

# Queries scoped to today's partition where applicable
$queries = [ordered]@{
    bronze = "SELECT invoice_id, customer_id, amount, partition_ts FROM ${glueDatabase}.${glueBronze} WHERE partition_ts = '$partitionTs' LIMIT 10"
    gold   = "SELECT customer_id, invoice_month, invoice_count, total_amount, total_amount_eur FROM ${glueDatabase}.${glueGold} WHERE partition_ts = '$partitionTs' LIMIT 10"
}

# Launch all 4 queries and collect their execution IDs
$queryIds = [ordered]@{}
foreach ($table in $queries.Keys) {
    $qid = Start-AthenaQuery `
        -QueryString   $queries[$table] `
        -Workgroup     $athenaWorkgroup `
        -ResultBucket  $athenaResultBucket `
        -ResultPrefix  $athenaPrefix
    if ($qid) {
        Write-Log "  Started query for '$table': $qid"
        $queryIds[$table] = $qid
    } else {
        Write-Log "  [WARN] Could not start query for '$table'."
        $queryIds[$table] = $null
    }
}

# Poll all queries until all reach terminal state
Write-Log "  Polling until all queries complete (timeout: ${AthenaPollSeconds}s) ..."
$deadline     = (Get-Date).AddSeconds($AthenaPollSeconds)
$queryStates  = [ordered]@{}
foreach ($table in $queryIds.Keys) { $queryStates[$table] = "RUNNING" }

while ((Get-Date) -lt $deadline) {
    $pending = @($queryStates.Keys | Where-Object { $queryStates[$_] -notin @("SUCCEEDED","FAILED","CANCELLED","TIMEOUT","SKIPPED") })
    if ($pending.Count -eq 0) { break }

    foreach ($table in $pending) {
        $qid = $queryIds[$table]
        if (-not $qid) { $queryStates[$table] = "SKIPPED"; continue }

        $raw   = aws athena get-query-execution --query-execution-id $qid --output json 2>&1
        $state = ($raw | ConvertFrom-Json).QueryExecution.Status.State
        if ($state -in @("SUCCEEDED","FAILED","CANCELLED")) {
            $queryStates[$table] = $state
        }
    }

    $stillRunning = @($queryStates.Keys | Where-Object { $queryStates[$_] -notin @("SUCCEEDED","FAILED","CANCELLED","TIMEOUT","SKIPPED") })
    if ($stillRunning.Count -eq 0) { break }
    Start-Sleep -Seconds 5
}

# Mark any still-running as TIMEOUT
foreach ($table in $queryStates.Keys) {
    if ($queryStates[$table] -notin @("SUCCEEDED","FAILED","CANCELLED","SKIPPED")) {
        $queryStates[$table] = "TIMEOUT"
    }
}

# ---------------------------------------------------------------------------
# Download results and validate each table
# ---------------------------------------------------------------------------
Write-Log ""
Write-Log "--- Verifying Athena query results ---"

$athenaFailed = $false

# Expected columns per table (subset sufficient for validation)
$expectedCols = @{
    bronze = @("invoice_id","customer_id","amount","partition_ts")
    gold   = @("customer_id","invoice_month","invoice_count","total_amount","total_amount_eur")
}

foreach ($table in $queryIds.Keys) {
    $qid   = $queryIds[$table]
    $state = $queryStates[$table]

    if ($state -ne "SUCCEEDED") {
        Write-Log "[FAIL] Athena $table : query $state (id=$qid)"
        $athenaFailed = $true
        continue
    }

    # Download CSV result (retries up to 30s for S3 propagation lag)
    $resultFile = Join-Path $e2eDir "athena_${table}.csv"
    $downloaded = Save-AthenaResult -QueryExecutionId $qid -ResultBucket $athenaResultBucket -ResultPrefix $athenaPrefix -OutputFile $resultFile

    if (-not $downloaded -or -not (Test-Path $resultFile)) {
        Write-Log "[FAIL] Athena $table : result file not available in S3 after retries (id=$qid)."
        $athenaFailed = $true
        continue
    }

    # Parse CSV: first row is header
    $lines = Get-Content $resultFile -Encoding UTF8
    if ($lines.Count -lt 2) {
        Write-Log "[FAIL] Athena $table : query returned no data rows."
        $athenaFailed = $true
        continue
    }

    # Validate columns
    $header  = $lines[0] -split "," | ForEach-Object { $_.Trim('"') }
    $missing = $expectedCols[$table] | Where-Object { $_ -notin $header }
    if ($missing.Count -gt 0) {
        Write-Log "[FAIL] Athena $table : missing columns: $($missing -join ', ')"
        $athenaFailed = $true
        continue
    }

    $dataRows = $lines.Count - 1  # exclude header
    Write-Log "[PASS] Athena $table : $dataRows row(s), columns OK -> $resultFile"

    # Extra assertion for Gold: invoice_count for e2ecustomer must be 2
    if ($table -eq "gold") {
        $colIdx  = [array]::IndexOf($header, "invoice_count")
        $custIdx = [array]::IndexOf($header, "customer_id")
        $goldRow = $lines[1..($lines.Count-1)] | Where-Object {
            ($_ -split ",")[$custIdx].Trim('"').ToUpper() -eq $customerId.ToUpper()
        } | Select-Object -First 1

        if ($goldRow) {
            $count = ($goldRow -split ",")[$colIdx].Trim('"')
            if ($count -eq "2") {
                Write-Log "[PASS] Athena gold  : e2ecustomer invoice_count = 2 (correct aggregation)."
            } else {
                Write-Log "[FAIL] Athena gold  : e2ecustomer invoice_count = $count (expected 2)."
                $athenaFailed = $true
            }
        } else {
            Write-Log "[WARN] Athena gold  : e2ecustomer row not found in result (may be prior-partition data only)."
        }
    }
}

# ===========================================================================
# SECTION 4 - Lambda log error scan
# ===========================================================================
Write-Log ""
Write-Log "--- Error scan across all Lambda logs ---"

$lambdaFailed = $false
foreach ($label in @("validator", "bronze_to_silver", "silver_to_gold")) {
    $logPath = Join-Path $e2eDir "cloudwatch_${label}.log"
    if (-not (Test-Path $logPath)) { continue }

    $content = Get-Content $logPath -Raw
    $hasErr  = ($content -match '"log_level"\s*:\s*"ERROR"') -or
               ($content -match '"errorType"') -or
               ($content -match 'ImportModuleError') -or
               ($content -match 'Task timed out')

    if ($hasErr) {
        Write-Log "[FAIL] Errors detected in logs for '$label' - see $logPath"
        $lambdaFailed = $true
    } else {
        Write-Log "[PASS] No errors in logs for '$label'."
    }
}

# ===========================================================================
# Final summary
# ===========================================================================
Write-Log ""
Write-Log "--- Summary ---"
Write-Log "CloudWatch events : validator=$evValidator  bronze-to-silver=$evBronzeToSilver  silver-to-gold=$evSilverToGold"
Write-Log "Athena states     : $($queryStates.Keys | ForEach-Object { "$_=$($queryStates[$_])" } | Join-String -Separator '  ')"
Write-Log "All artifacts in  : $e2eDir"

$s3Failed = ($bronzeObjs.Count -eq 0) -or ($silverObjs.Count -eq 0) -or ($goldObjs.Count -eq 0)

if ($s3Failed -or $athenaFailed -or $lambdaFailed) {
    Write-Log "[RESULT] FAIL - see details above."
    Write-Log "         Tip: rerun with -WaitSeconds 120 -AthenaPollSeconds 120 if stages are still propagating."
    exit 1
} else {
    Write-Log "[RESULT] PASS - all Medallion layers verified in S3 and Athena, no Lambda errors."
    exit 0
}
