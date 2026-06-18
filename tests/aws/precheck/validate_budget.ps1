# validate_budget.ps1 — Verify the AWS monthly budget exists.
# Reads the budget name from terraform output.

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

Push-Location "$PSScriptRoot\..\..\..\infra"
try {
    $budgetName = (terraform output -raw budget_name 2>$null)
} finally {
    Pop-Location
}

if (-not $budgetName) {
    Write-Error "Could not read budget_name from terraform output."
    exit 1
}

$accountId = (aws sts get-caller-identity | ConvertFrom-Json).Account
Write-Host "Checking budget: $budgetName (account $accountId)"

$budgets = (aws budgets describe-budgets --account-id $accountId | ConvertFrom-Json).Budgets
$budget = $budgets | Where-Object { $_.BudgetName -eq $budgetName }

if (-not $budget) {
    Write-Error "Budget '$budgetName' not found."
    exit 1
}

Write-Host "[PASS] Budget '$budgetName' exists. Limit: $($budget.BudgetLimit.Amount) $($budget.BudgetLimit.Unit)"
