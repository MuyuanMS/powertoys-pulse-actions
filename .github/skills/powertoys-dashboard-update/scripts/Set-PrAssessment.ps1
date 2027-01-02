[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateRange(1, [int]::MaxValue)][int]$Number,
    [Parameter(Mandatory)][string]$AssessmentPath,
    [Parameter(Mandatory)][string]$OutputPath,
    [string]$ReviewArtifactPath,
    [string]$HeldScopeEvidencePath
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'PrAssessment.Common.ps1')
if (Test-Path -LiteralPath $OutputPath) { throw 'Output already exists; preserve the previous assessment.' }
$r = Get-Content -LiteralPath $AssessmentPath -Raw | ConvertFrom-Json -DateKind String
if (($r.PSObject.Properties['number'] -and $r.number -ne $Number) -or
    ($r.PSObject.Properties['kind'] -and $r.kind -cne 'pr_assessment')) { throw 'Assessment identity mismatch.' }
$review = if ($r.phase -eq 'post_review' -and $ReviewArtifactPath) {
    Get-Content -LiteralPath $ReviewArtifactPath -Raw | ConvertFrom-Json -DateKind String
}
$r | Add-Member -NotePropertyName decision -NotePropertyValue (Get-PrReadinessDecision $r) -Force
$public = ConvertTo-PublicPrAssessment $r -Number $Number
$errors = @(Get-PrAssessmentErrors $public -ReviewArtifact $review)
if ($errors.Count) { throw ($errors -join "`n") }
if (Test-PrReadinessHeldScope $public) {
    Assert-PrAssessmentHeldScopeEvidence $public $review -HeldScopeEvidencePath $HeldScopeEvidencePath | Out-Null
}
$public | ConvertTo-Json -Depth 60 | Set-Content -LiteralPath $OutputPath -Encoding utf8
Write-Host "Saved independent assessment: $OutputPath. No review artifact or publication changed."
