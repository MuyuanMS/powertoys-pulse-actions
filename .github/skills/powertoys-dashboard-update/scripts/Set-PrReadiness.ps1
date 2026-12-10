[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ArtifactPath,
    [Parameter(Mandatory)][string]$AssessmentPath,
    [Parameter(Mandatory)][string]$OutputPath
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\..\powertoys-pr-review\scripts\PrReadiness.Common.ps1')
$artifact = Get-Content -LiteralPath $ArtifactPath -Raw | ConvertFrom-Json -DateKind String
$assessment = Get-Content -LiteralPath $AssessmentPath -Raw | ConvertFrom-Json -DateKind String
if ($artifact.kind -ne 'pr') { throw 'Readiness only applies to PR artifacts.' }
if ([IO.Path]::GetFullPath($ArtifactPath) -ieq [IO.Path]::GetFullPath($OutputPath)) {
    throw 'Write a separate candidate artifact; never overwrite the existing artifact in place.'
}
if (Test-Path -LiteralPath $OutputPath) { throw 'Output already exists; preserve the previous candidate.' }
if ($assessment.phase -eq 'preflight' -and ($artifact.stage -eq 'review_ready' -or
    @($artifact.actions | Where-Object type -in @('post_review', 'request_changes')).Count)) {
    throw 'A review is already available; finalize volume on the current payload instead of attaching an older preflight.'
}
# The assessor supplies evidence and judgments; only deterministic fields are derived here.
$assessment | Add-Member -NotePropertyName decision -NotePropertyValue (Get-PrReadinessDecision $assessment) -Force
if ($assessment.phase -eq 'post_review') {
    $digest = Get-PrReadinessProposalDigest $artifact
    if (-not $assessment.proposal_digest -or $assessment.proposal_digest -cne $digest) {
        throw 'Post-review assessment proposal_digest is missing or stale; reassess the current review payload.'
    }
}
$errors = @(Get-PrReadinessErrors -Readiness $assessment -Artifact $artifact)
if ($errors.Count) { throw ($errors -join "`n") }
$public = ConvertTo-PublicPrReadiness $assessment
$artifact | Add-Member -NotePropertyName review_readiness -NotePropertyValue $public -Force
$artifact | ConvertTo-Json -Depth 60 | Set-Content -LiteralPath $OutputPath -Encoding utf8
Write-Host "Saved readiness candidate: $OutputPath. No publication or upstream action performed."
