# validate_tags.ps1 — Verify that mandatory tags (Project, Environment, ManagedBy, CostCenter)
# are present on the Lambda function. Reads resource identifier from terraform output.

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

Push-Location "$PSScriptRoot\..\..\..\infra"
try {
    $functionName = (terraform output -raw lambda_function_name 2>$null)
} finally {
    Pop-Location
}

if (-not $functionName) {
    Write-Error "Could not read lambda_function_name from terraform output."
    exit 1
}

Write-Host "Checking tags on Lambda function: $functionName"

$fnInfo = aws lambda get-function --function-name $functionName | ConvertFrom-Json
$tags = $fnInfo.Tags

$requiredTags = @("Project", "Environment", "ManagedBy", "CostCenter")
$missing = @()
foreach ($tag in $requiredTags) {
    if (-not $tags.PSObject.Properties[$tag]) {
        $missing += $tag
    }
}

if ($missing.Count -gt 0) {
    Write-Error "Missing mandatory tags on '$functionName': $($missing -join ', ')"
    exit 1
}

Write-Host "[PASS] All mandatory tags present on '$functionName'."
