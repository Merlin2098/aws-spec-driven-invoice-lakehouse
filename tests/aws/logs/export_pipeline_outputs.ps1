# export_pipeline_outputs.ps1 — Export all terraform outputs to a JSON file for audit/debugging.

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$outputFile = "$PSScriptRoot\terraform_outputs_$(Get-Date -Format 'yyyyMMddHHmmss').json"

Push-Location "$PSScriptRoot\..\..\..\infra"
try {
    terraform output -json | Out-File -FilePath $outputFile -Encoding UTF8
} finally {
    Pop-Location
}

Write-Host "Terraform outputs saved to: $outputFile"
