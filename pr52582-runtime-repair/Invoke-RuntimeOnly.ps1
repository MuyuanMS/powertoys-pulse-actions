[CmdletBinding()]
param([Parameter(Mandatory)][string]$LeaseId)

. (Join-Path $PSScriptRoot 'Hosted.Common.ps1')
Assert-IsolatedLease $LeaseId
try {
    & (Join-Path $PSScriptRoot 'Run-Lifecycle.ps1') -LeaseId $LeaseId
}
catch {
    $failure = $_
    $result = Join-Path $env:GITHUB_WORKSPACE 'pr52582-owned\result'
    New-Item -ItemType Directory -Path $result -Force | Out-Null
    Write-Json -Value @{
        number = 52582
        runtime_lease_id = $LeaseId
        runtime_job_source_sha = $env:GITHUB_SHA
        runtime_run_id = $env:GITHUB_RUN_ID
        image_os = $env:ImageOS
        image_version = $env:ImageVersion
        result = 'REQUIRES_ADJUDICATION'
        error = $failure.Exception.Message
        boundary = $failure.InvocationInfo.PositionMessage
        native_lifecycle_result_present = Test-Path (Join-Path $result 'lifecycle-result.private.json')
        product_defect_established = $false
        compiler_executed = $false
    } -Path (Join-Path $result 'runtime-first-failure.private.json')
    throw
}
