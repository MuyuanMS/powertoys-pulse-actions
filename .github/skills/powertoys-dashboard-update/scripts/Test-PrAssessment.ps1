[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Dashboard,
    [Parameter(Mandatory)][int[]]$Numbers,
    [string]$LiveMetadataPath,
    [string]$ReviewDashboard = $Dashboard,
    [string]$OutputReceiptPath,
    [hashtable]$HeldScopeEvidencePaths = @{}
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'PrAssessment.Common.ps1')
if (-not $Numbers.Count -or @($Numbers | Where-Object { $_ -le 0 }).Count) {
    throw 'Assessment validation requires explicit positive numbers.'
}
$live = if ($LiveMetadataPath) { @(Get-Content -LiteralPath $LiveMetadataPath -Raw | ConvertFrom-Json -DateKind String) }
$records = @(
    foreach ($number in @($Numbers | Sort-Object -Unique)) {
        $path = Join-Path $Dashboard "data\assessments\$number.json"
        $r = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json -DateKind String
        if ($r.number -ne $number) { throw "Assessment filename/number mismatch: $number." }
        $review = $null
        if ($r.phase -eq 'post_review') {
            $review = Get-Content -LiteralPath (Join-Path $ReviewDashboard "data\items\$number.json") -Raw |
                ConvertFrom-Json -DateKind String
        }
        $metadata = $null
        if ($LiveMetadataPath) {
            $matches = @($live | Where-Object number -EQ $number)
            if ($matches.Count -ne 1) { throw "PR $number requires exactly one live metadata record." }
            $metadata = $matches[0]
        }
        $errors = @(Get-PrAssessmentErrors $r -ReviewArtifact $review -LiveMetadata $metadata)
        if ($errors.Count) { throw "Assessment $number invalid: $($errors -join '; ')" }
        $record = [ordered]@{
            number = $number; kind = 'pr_assessment'; head_sha = $r.head_sha
            source_updated_at = $r.source_updated_at; content_sha256 = Get-ArtifactContentDigest $r
        }
        if (Test-PrReadinessHeldScope $r) {
            $record.held_scope_digest = Assert-PrAssessmentHeldScopeEvidence $r $review `
                -HeldScopeEvidencePath $HeldScopeEvidencePaths[[string]$number]
        }
        [pscustomobject]$record
    }
)
$receipt = [pscustomobject]@{
    schemaVersion = 1; validator = 'Test-PrAssessment.ps1'; assessments = @($records)
}
if ($OutputReceiptPath) {
    $receipt | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $OutputReceiptPath -Encoding utf8
}
$receipt
