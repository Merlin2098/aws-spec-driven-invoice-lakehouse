# download_cloudwatch_logs.ps1 — Download the last N log events from the Lambda log group.

param(
    [int]$LastMinutes = 60
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

Push-Location "$PSScriptRoot\..\..\..\infra"
try {
    $logGroupName = (terraform output -raw log_group_name 2>$null)
} finally {
    Pop-Location
}

$startTime = [DateTimeOffset]::UtcNow.AddMinutes(-$LastMinutes).ToUnixTimeMilliseconds()
$outputFile = "$PSScriptRoot\cloudwatch_logs_$(Get-Date -Format 'yyyyMMddHHmmss').json"

Write-Host "Downloading logs from '$logGroupName' (last $LastMinutes minutes)..."

aws logs filter-log-events `
    --log-group-name $logGroupName `
    --start-time $startTime `
    --output json | Out-File -FilePath $outputFile -Encoding UTF8

Write-Host "Logs saved to: $outputFile"
