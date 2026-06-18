# smoke_invoke.ps1 - Upload a test CSV, wait for Lambda processing, then download
# the CloudWatch logs for that invocation into logs/lambda_invoke.log.
#
# Usage:
#   tests\aws\smoke\smoke_invoke.ps1
#   tests\aws\smoke\smoke_invoke.ps1 -WaitSeconds 60

param(
    [int]$WaitSeconds = 45
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# Terraform outputs
Push-Location "$PSScriptRoot\..\..\..\infra"
try {
    $dataBucket   = (terraform output -raw data_bucket_name    2>$null)
    $logGroupName = (terraform output -raw log_group_name      2>$null)
    $functionName = (terraform output -raw lambda_function_name 2>$null)
} finally {
    Pop-Location
}

if (-not $dataBucket -or -not $logGroupName -or -not $functionName) {
    Write-Error "Could not read terraform outputs. Run 'terraform apply' first."
    exit 1
}

# Log output path
$repoRoot = Resolve-Path "$PSScriptRoot\..\..\.."
$logsDir  = Join-Path $repoRoot "logs"
if (-not (Test-Path $logsDir)) { New-Item -ItemType Directory -Path $logsDir | Out-Null }
$logFile  = Join-Path $logsDir "lambda_invoke.log"

function Write-Log {
    param([string]$Message)
    $ts   = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $line = "[$ts] $Message"
    Write-Host $line
    Add-Content -Path $logFile -Value $line -Encoding UTF8
}

# Build test CSV
$timestamp  = Get-Date -Format "yyyyMMddHHmmss"
$invoiceDate = (Get-Date).ToString("yyyy-MM-dd")
$s3Key      = "landing/incoming/smoke_invoke_$timestamp.csv"

$csvLines = @(
    "invoice_id,invoice_date,customer_id,amount",
    "INV-INVOKE-001,$invoiceDate,CUST001,750.00",
    "INV-INVOKE-002,$invoiceDate,CUST002,120.50",
    ",bad-date,,"
)
$csvContent = $csvLines -join "`n"

$tmpFile = [System.IO.Path]::GetTempFileName() -replace "\.tmp$", ".csv"
[System.IO.File]::WriteAllText($tmpFile, $csvContent, (New-Object System.Text.UTF8Encoding $false))

# Record time before upload (used to filter log streams)
$uploadTime = [DateTimeOffset]::UtcNow

"" | Set-Content -Path $logFile -Encoding UTF8
Write-Log "=== smoke_invoke run: $timestamp ==="
Write-Log "Function : $functionName"
Write-Log "Bucket   : $dataBucket"
Write-Log "Log group: $logGroupName"
Write-Log "S3 key   : $s3Key"

# Upload
Write-Log "Uploading test CSV to s3://$dataBucket/$s3Key ..."
aws s3 cp $tmpFile "s3://$dataBucket/$s3Key" | Out-Null
Remove-Item $tmpFile
Write-Log "Upload complete. Waiting ${WaitSeconds}s for Lambda ..."
Start-Sleep -Seconds $WaitSeconds

# Fetch log streams active after upload
$startMs = $uploadTime.ToUnixTimeMilliseconds()

$streamsRaw = aws logs describe-log-streams `
    --log-group-name $logGroupName `
    --order-by LastEventTime `
    --descending `
    --max-items 10 2>&1

$streams = @(($streamsRaw | ConvertFrom-Json).logStreams |
    Where-Object { $_.lastEventTimestamp -ge $startMs })

if ($streams.Count -eq 0) {
    Write-Log "[WARN] No log streams found after upload time. Lambda may not have been triggered."
    Write-Log "       Verify bucket notification: s3://$dataBucket/landing/incoming/"
} else {
    Write-Log "Found $($streams.Count) log stream(s) with events after upload."
}

# Download log events from each matching stream
$totalEvents = 0
foreach ($stream in $streams) {
    $streamName = $stream.logStreamName
    Write-Log "--- Stream: $streamName ---"

    $eventsRaw = aws logs get-log-events `
        --log-group-name  $logGroupName `
        --log-stream-name $streamName `
        --start-time      $startMs `
        --limit           200 2>&1

    $events = ($eventsRaw | ConvertFrom-Json).events
    foreach ($ev in $events) {
        $evTime = [DateTimeOffset]::FromUnixTimeMilliseconds($ev.timestamp).ToString("yyyy-MM-dd HH:mm:ss UTC")
        $msg    = $ev.message -replace "`r", ""
        try {
            $parsed = $msg | ConvertFrom-Json -ErrorAction Stop
            $pretty = $parsed | ConvertTo-Json -Compress
            Add-Content -Path $logFile -Value "  $evTime  $pretty" -Encoding UTF8
        } catch {
            Add-Content -Path $logFile -Value "  $evTime  $msg" -Encoding UTF8
        }
        $totalEvents++
    }
}

Write-Log "Total log events captured: $totalEvents"

# Check for errors in captured logs
$logContent = Get-Content $logFile -Raw
$hasError = (
    ($logContent -match '"log_level"\s*:\s*"ERROR"') -or
    ($logContent -match '"errorType"') -or
    ($logContent -match 'ImportModuleError')
)

if ($hasError) {
    Write-Log "[FAIL] ERROR events detected in Lambda logs - see $logFile"
} else {
    Write-Log "[PASS] No ERROR events in Lambda logs."
}

# Check S3 outputs
$bronzeObjs = (aws s3 ls "s3://$dataBucket/bronze/invoices/" --recursive 2>$null) |
    Where-Object { $_ -match "\.parquet$" }

if ($bronzeObjs) {
    Write-Log "[PASS] Parquet objects found in bronze layer."
} else {
    Write-Log "[FAIL] No Parquet objects in bronze layer."
}

$rejectedObjs = (aws s3 ls "s3://$dataBucket/rejected/invoices/" --recursive 2>$null) |
    Where-Object { $_ -match "smoke_invoke" }

if ($rejectedObjs) {
    Write-Log "[PASS] Rejected CSV found for invalid row."
} else {
    Write-Log "[WARN] No rejected object found for this run (may be a timing issue)."
}

Write-Log "=== Done. Full log saved to: $logFile ==="

if ($hasError -or -not $bronzeObjs) {
    exit 1
}
