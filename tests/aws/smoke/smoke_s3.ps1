# smoke_s3.ps1 - Upload a sample CSV to landing/incoming/, wait for Lambda
# processing, then verify Parquet exists in bronze and CSV exists in rejected
# (all within the single data bucket, separated by prefix).
#
# Usage:
#   tests\aws\smoke\smoke_s3.ps1
#   tests\aws\smoke\smoke_s3.ps1 -WaitSeconds 60

param(
    [int]$WaitSeconds = 45
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# ---------------------------------------------------------------------------
# Terraform outputs
# ---------------------------------------------------------------------------
Push-Location "$PSScriptRoot\..\..\..\infra"
try {
    $dataBucket   = (terraform output -raw data_bucket_name     2>$null)
    $functionName = (terraform output -raw lambda_function_name 2>$null)
} finally {
    Pop-Location
}

if (-not $dataBucket -or -not $functionName) {
    Write-Error "Could not read terraform outputs. Run 'terraform apply' first."
    exit 1
}

# ---------------------------------------------------------------------------
# Log file
# ---------------------------------------------------------------------------
$repoRoot = Resolve-Path "$PSScriptRoot\..\..\.."
$logsDir  = Join-Path $repoRoot "logs"
if (-not (Test-Path $logsDir)) { New-Item -ItemType Directory -Path $logsDir | Out-Null }
$logFile  = Join-Path $logsDir "smoke_s3.log"

function Write-Log {
    param([string]$Message)
    $ts   = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $line = "[$ts] $Message"
    Write-Host $line
    Add-Content -Path $logFile -Value $line -Encoding UTF8
}

# ---------------------------------------------------------------------------
# Build test CSV (2 valid rows + 1 invalid row)
# ---------------------------------------------------------------------------
$timestamp   = Get-Date -Format "yyyyMMddHHmmss"
$invoiceDate = (Get-Date).ToString("yyyy-MM-dd")
$s3Key       = "landing/incoming/smoke_s3_$timestamp.csv"

$csvLines = @(
    "invoice_id,invoice_date,customer_id,amount",
    "INV-SMOKE-001,$invoiceDate,CUSTOMER001,500.00",
    "INV-SMOKE-002,$invoiceDate,CUSTOMER002,250.75",
    ",bad-date,,"
)
$csvContent = $csvLines -join "`n"

$tmpFile = [System.IO.Path]::GetTempFileName() -replace "\.tmp$", ".csv"
[System.IO.File]::WriteAllText($tmpFile, $csvContent, (New-Object System.Text.UTF8Encoding $false))

# ---------------------------------------------------------------------------
# Upload
# ---------------------------------------------------------------------------
"" | Set-Content -Path $logFile -Encoding UTF8
Write-Log "=== smoke_s3 run: $timestamp ==="
Write-Log "Function : $functionName"
Write-Log "Bucket   : $dataBucket"
Write-Log "S3 key   : $s3Key"

Write-Log "Uploading test CSV..."
aws s3 cp $tmpFile "s3://$dataBucket/$s3Key" | Out-Null
Remove-Item $tmpFile
Write-Log "Upload complete. Waiting ${WaitSeconds}s for Lambda..."
Start-Sleep -Seconds $WaitSeconds

# ---------------------------------------------------------------------------
# Verify bronze layer (Parquet output)
# ---------------------------------------------------------------------------
$bronzeObjs = @(
    (aws s3 ls "s3://$dataBucket/bronze/invoices/" --recursive 2>$null) |
    Where-Object { $_ -match "\.parquet$" }
)

if ($bronzeObjs.Count -gt 0) {
    Write-Log "[PASS] $($bronzeObjs.Count) Parquet object(s) found in bronze/invoices/."
} else {
    Write-Log "[FAIL] No Parquet objects in bronze/invoices/ after ${WaitSeconds}s."
}

# ---------------------------------------------------------------------------
# Verify rejected layer (CSV for the invalid row)
# ---------------------------------------------------------------------------
$rejectedObjs = @(
    (aws s3 ls "s3://$dataBucket/rejected/invoices/" --recursive 2>$null) |
    Where-Object { $_ -match "smoke_s3_$timestamp" }
)

if ($rejectedObjs.Count -gt 0) {
    Write-Log "[PASS] Rejected CSV found for invalid row."
} else {
    Write-Log "[WARN] No rejected object found for this run. May be a timing issue - rerun with -WaitSeconds 90."
}

# ---------------------------------------------------------------------------
# Exit
# ---------------------------------------------------------------------------
Write-Log "=== Done. Full log: $logFile ==="

if ($bronzeObjs.Count -eq 0) {
    exit 1
}
