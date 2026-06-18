# validate_iam.ps1 — Verify the Lambda execution IAM role exists and has the expected policies.
# Reads resource identifiers from terraform output (never hardcoded).

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

Push-Location "$PSScriptRoot\..\..\..\infra"
try {
    $roleArn = (terraform output -raw lambda_execution_role_arn 2>$null)
} finally {
    Pop-Location
}

if (-not $roleArn) {
    Write-Error "Could not read lambda_execution_role_arn from terraform output. Run 'terraform apply' first."
    exit 1
}

$roleName = $roleArn -replace ".*role/", ""
Write-Host "Checking IAM role: $roleName"

$role = aws iam get-role --role-name $roleName | ConvertFrom-Json
if (-not $role.Role.RoleId) {
    Write-Error "IAM role '$roleName' not found."
    exit 1
}

$policies = (aws iam list-role-policies --role-name $roleName | ConvertFrom-Json).PolicyNames
Write-Host "Inline policies: $($policies -join ', ')"

$expectedSuffixes = @("lambda-s3-access", "lambda-logs-access")
foreach ($suffix in $expectedSuffixes) {
    $match = $policies | Where-Object { $_ -like "*$suffix*" }
    if (-not $match) {
        Write-Error "Expected policy with suffix '$suffix' not found on role '$roleName'."
        exit 1
    }
}

Write-Host "[PASS] IAM role '$roleName' exists with expected policies."
