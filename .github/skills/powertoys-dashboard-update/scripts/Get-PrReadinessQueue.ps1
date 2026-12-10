[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Dashboard,
    [Parameter(Mandatory)][string]$PullRequestsJsonPath,
    [int[]]$Numbers,
    [switch]$IncludeCmdPal,
    [switch]$ReassessHolds
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\..\powertoys-pr-review\scripts\PrReadiness.Common.ps1')
if (Test-Path -LiteralPath (Join-Path $Dashboard '.git')) {
    & (Join-Path $PSScriptRoot 'Assert-CanonicalDashboardTarget.ps1') -Dashboard $Dashboard | Out-Null
}
$live = @(Get-Content -LiteralPath $PullRequestsJsonPath -Raw | ConvertFrom-Json -DateKind String)
$queue = @()
$parked = @()
foreach ($pr in $live) {
    if ($Numbers -and [int]$pr.number -notin $Numbers) { continue }
    if ($pr.isDraft -or ($pr.state -and $pr.state -ine 'open')) { continue }
    if (-not $IncludeCmdPal -and @($pr.labels | Where-Object { "$_" -match 'CmdPal' -or $_.name -match 'CmdPal' }).Count) { continue }
    if ([string]$pr.headRefOid -notmatch '^[a-fA-F0-9]{40}$') { throw "PR $($pr.number) has no exact live head." }
    $path = Join-Path $Dashboard "data\items\$([int]$pr.number).json"
    $artifact = if (Test-Path -LiteralPath $path) { Get-Content -LiteralPath $path -Raw | ConvertFrom-Json -DateKind String } else { $null }
    $r = $artifact.review_readiness
    $same = $artifact -and $artifact.head_sha -ieq $pr.headRefOid
    $current = $same -and $r -and $r.source_updated_at -ceq $pr.updatedAt -and
        @(Get-PrReadinessErrors $r $artifact).Count -eq 0
    $row = [pscustomobject]@{
        number = [int]$pr.number; live_head_sha = $pr.headRefOid; updated_at = $pr.updatedAt
        work_type = if ($same -and ($artifact.stage -eq 'review_ready' -or @($artifact.actions | Where-Object type -in @('post_review', 'request_changes')).Count)) {
            'readiness_only'
        } else { 'readiness_preflight' }
        reason = if (-not $r) { 'missing_readiness' } elseif (-not $current) { 'stale_or_invalid_readiness' } else { 'refresh_live_volume' }
    }
    if ($current -and $r.decision -in @('hold', 'needs_context') -and
        @('feature_behavior', 'architecture', 'completeness' | Where-Object { $r.dimensions.$_.score -lt 4 }).Count -and
        -not $ReassessHolds) {
        $parked += $row
    } else {
        $queue += $row
    }
}
[pscustomobject]@{ stale_prs = $queue; parked_readiness = $parked } | ConvertTo-Json -Depth 20
