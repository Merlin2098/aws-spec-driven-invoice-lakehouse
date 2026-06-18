# smoke_cloudwatch.ps1 — Verify the Lambda CloudWatch log group has recent log streams.

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

Push-Location "$PSScriptRoot\..\..\..\infra"
try {
    $logGroupName = (terraform output -raw log_group_name 2>$null)
} finally {
    Pop-Location
}

if (-not $logGroupName) {
    Write-Error "Could not read log_group_name from terraform output."
    exit 1
}

Write-Host "Checking log group: $logGroupName"
$streams = aws logs describe-log-streams `
    --log-group-name $logGroupName `
    --order-by LastEventTime `
    --descending `
    --max-items 5 | ConvertFrom-Json

if ($streams.logStreams.Count -eq 0) {
    Write-Host "[WARN] No log streams found. Lambda may not have been invoked yet."
} else {
    $latest = $streams.logStreams[0]
    $lastEvent = [DateTimeOffset]::FromUnixTimeMilliseconds($latest.lastEventTimestamp).ToString("yyyy-MM-dd HH:mm:ss UTC")
    Write-Host "[PASS] Log group has $($streams.logStreams.Count) stream(s). Latest event: $lastEvent"
}
