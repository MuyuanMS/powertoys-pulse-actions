[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ArtifactPath,
    [switch]$RequireReadiness
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'PrReadiness.Common.ps1')
$artifact = Get-Content -LiteralPath $ArtifactPath -Raw | ConvertFrom-Json -DateKind String
if (-not $artifact.review_readiness) {
    if ($RequireReadiness) { throw 'Artifact is missing review_readiness.' }
    return
}
$errors = @(Get-PrReadinessErrors -Readiness $artifact.review_readiness -Artifact $artifact)
if ($errors.Count) { throw ($errors -join "`n") }
Write-Host "PR $($artifact.number) readiness valid: $($artifact.review_readiness.decision) (not publication approval)."
