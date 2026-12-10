[CmdletBinding(DefaultParameterSetName = 'Path')]
param(
    [Parameter(Mandatory)][string]$Dashboard,
    [Parameter(Mandatory, ParameterSetName = 'Path')][string]$PullRequestsJsonPath,
    [Parameter(Mandatory, ParameterSetName = 'Input')][AllowEmptyCollection()][object[]]$PullRequestsInput,
    [int[]]$Numbers,
    [switch]$IncludeCmdPal,
    [switch]$ReassessHolds,
    [switch]$RefreshVolume
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'PrAssessment.Common.ps1')
if (Test-Path -LiteralPath (Join-Path $Dashboard '.git')) {
    & (Join-Path $PSScriptRoot 'Assert-CanonicalDashboardTarget.ps1') -Dashboard $Dashboard | Out-Null
}
$live = if ($PSCmdlet.ParameterSetName -eq 'Input') { @($PullRequestsInput) } else {
    @(Get-Content -LiteralPath $PullRequestsJsonPath -Raw | ConvertFrom-Json -DateKind String)
}
$queue = @()
$parked = @()
foreach ($pr in $live) {
    if ($Numbers -and [int]$pr.number -notin $Numbers) { continue }
    if ($pr.isDraft -or ($pr.state -and $pr.state -ine 'open')) { continue }
    $labels = if ($pr.labels.nodes) { $pr.labels.nodes } else { $pr.labels }
    $labelNames = @($labels | ForEach-Object { if ($_ -is [string]) { $_ } else { $_.name } })
    if (-not $IncludeCmdPal -and ($pr.is_cmdpal -eq $true -or
        ($labelNames -join '|') -match '(?i)Command Palette|CmdPal' -or
        [string]$pr.title -match '(?i)\bCmdPal\b|Command Palette')) { continue }
    if ([string]$pr.headRefOid -notmatch '^[a-fA-F0-9]{40}$') { throw "PR $($pr.number) has no exact live head." }
    $path = Join-Path $Dashboard "data\items\$([int]$pr.number).json"
    $artifact = try {
        if (Test-Path -LiteralPath $path) { Get-Content -LiteralPath $path -Raw | ConvertFrom-Json -DateKind String }
    } catch { $null }
    $invalidAssessment = $false
    $r = try { Get-PreferredPrAssessment -DataPath (Join-Path $Dashboard 'data') -Number $pr.number -ReviewArtifact $artifact }
        catch { $invalidAssessment = $true; $null }
    $same = $artifact -and $artifact.head_sha -ieq $pr.headRefOid
    $current = -not $invalidAssessment -and $r -and $r.number -eq $pr.number -and
        @(Get-PrAssessmentErrors $r -ReviewArtifact $artifact -LiveMetadata $pr).Count -eq 0
    $hasReview = $same -and $artifact.source_updated_at -ceq $pr.updatedAt -and ($artifact.stage -eq 'review_ready' -or
        @($artifact.actions | Where-Object type -in @('post_review', 'request_changes')).Count)
    if ($current -and -not $ReassessHolds -and
        -not ($RefreshVolume -and $r.phase -eq 'post_review') -and
        -not ($hasReview -and $r.phase -ne 'post_review' -and $r.decision -eq 'awaiting_review')) {
        continue
    }
    $row = [pscustomobject]@{
        number = [int]$pr.number; live_head_sha = $pr.headRefOid; updated_at = $pr.updatedAt
        work_type = if ($hasReview) {
            'readiness_only'
        } else { 'readiness_preflight' }
        reason = if (-not $r) { 'missing_readiness' } elseif (-not $current) { 'stale_or_invalid_readiness' }
            elseif ($r.phase -ne 'post_review') { 'finalize_volume' } else { 'refresh_live_volume' }
    }
    $queue += $row
}
[pscustomobject]@{ stale_prs = $queue; parked_readiness = $parked } | ConvertTo-Json -Depth 20
