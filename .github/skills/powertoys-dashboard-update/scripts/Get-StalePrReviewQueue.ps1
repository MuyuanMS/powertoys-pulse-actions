<#
.SYNOPSIS
    Find PowerToys PRs that must go through the looped review before publishing.
.DESCRIPTION
    Enumerates all live open upstream PRs and compares them with dashboard
    artifacts. A PR is queued for a full review when it has no publishable
    proposed review action for the live head or has new commits since the
    artifact head. A current-head PR with newer discussion is queued separately
    for focused context revalidation.

    This script is intentionally read-only. Use -FailOnStale in dashboard runs
    as a publication gate after workers finish; a non-empty queue means the
    updater must resume/run powertoys-pr-review rather than publish a
    metadata-only refresh.
#>
[CmdletBinding()]
param(
    [string]$Dashboard = $(if ($env:POWERTOYS_DASHBOARD_PATH) {
        $env:POWERTOYS_DASHBOARD_PATH
    } else {
        Join-Path $PSScriptRoot '..\..\..\..'
    }),
    [string]$Upstream = 'microsoft/PowerToys',
    [ValidateRange(1, 2147483647)]
    [int]$Limit = [int]::MaxValue,
    [string]$PullRequestsJsonPath,
    [switch]$ExcludeCmdPal,
    [switch]$AsJson,
    [switch]$FailOnStale
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\..\powertoys-pr-review\scripts\PrReadiness.Common.ps1')
$Dashboard = (Resolve-Path $Dashboard).Path
if (Test-Path (Join-Path $Dashboard '.git')) {
    & (Join-Path $PSScriptRoot 'Assert-CanonicalDashboardTarget.ps1') `
        -Dashboard $Dashboard | Out-Null
}
$itemsPath = Join-Path $Dashboard 'data\items'

function Invoke-GhJson {
    param([Parameter(Mandatory)][string[]]$Arguments)
    $raw = & gh @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "gh $($Arguments -join ' ') failed."
    }

    if ([string]::IsNullOrWhiteSpace(($raw -join "`n"))) {
        return $null
    }

    return ($raw -join "`n" | ConvertFrom-Json -DateKind String)
}

function Read-JsonFile {
    param([Parameter(Mandatory)][string]$Path)
    return Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -DateKind String
}

function Get-Artifact {
    param([int]$Number)
    $path = Join-Path $itemsPath "$Number.json"
    if (-not (Test-Path $path)) {
        return $null
    }

    return Get-Content $path -Raw | ConvertFrom-Json -DateKind String
}

function Test-HasNewerActivity {
    param($Artifact, [string]$LiveUpdatedAt)
    if (-not $Artifact -or [string]::IsNullOrWhiteSpace([string]$Artifact.source_updated_at) -or
        [string]::IsNullOrWhiteSpace($LiveUpdatedAt)) {
        return $false
    }

    return [datetimeoffset]::Parse($LiveUpdatedAt).ToUniversalTime() -gt
        [datetimeoffset]::Parse([string]$Artifact.source_updated_at).ToUniversalTime()
}

function Test-HasApplicableReviewAction {
    param($Artifact, [string]$LiveHead)
    if (-not $Artifact) {
        return $false
    }

    $artifactHead = [string]$Artifact.head_sha
    if ([string]::IsNullOrWhiteSpace($artifactHead) -or $artifactHead -ne $LiveHead) {
        return $false
    }

    if ([string]$Artifact.stage -eq 'review_ready' -and @($Artifact.proposed_comments).Count -eq 0) {
        return $true
    }

    foreach ($action in @($Artifact.actions)) {
        if ($action.type -in @('post_review', 'request_changes') -and $action.review) {
            $reviewHead = [string]$action.review.head_sha
            if ([string]::IsNullOrWhiteSpace($reviewHead)) {
                $reviewHead = $artifactHead
            }
            if ($reviewHead -eq $LiveHead) {
                return $true
            }
        }
        if ($action.type -eq 'hold' -and [string]$Artifact.stage -eq 'review_ready') {
            return $true
        }
    }

    return $false
}

function Test-IsHoldState {
    param($Artifact)
    if (-not $Artifact) {
        return $false
    }

    if ($Artifact.pending_author -eq $true) {
        return $true
    }

    $stage = [string]$Artifact.stage
    return $stage -in @(
        'awaiting_author',
        'waiting_on_author'
    )
}

function Test-IsTerminalBlocker {
    param($Artifact, [string]$LiveHead)
    if (-not $Artifact -or [string]$Artifact.head_sha -ne $LiveHead) {
        return $false
    }

    if ([string]$Artifact.stage -ne 'review_blocked') {
        return $false
    }

    $terminalBlockers = @($Artifact.blockers | Where-Object {
        $null -ne $_ -and $_.terminal -eq $true
    })
    if ($terminalBlockers.Count -eq 0) {
        return $false
    }

    foreach ($blocker in $terminalBlockers) {
        if ([string]::IsNullOrWhiteSpace([string]$blocker.detail) -or
            [string]::IsNullOrWhiteSpace([string]$blocker.remediation)) {
            return $false
        }
    }

    return $true
}

$pullRequests = if ($PullRequestsJsonPath) {
    @(Read-JsonFile $PullRequestsJsonPath)
} else {
    @(
        Invoke-GhJson @('pr', 'list', '-R', $Upstream, '--state', 'open',
            '--json', 'number,title,author,labels,updatedAt,isDraft,headRefOid,url',
            '--limit', "$Limit")
    )
}

$queue = [System.Collections.Generic.List[object]]::new()
$excludedCmdPal = [System.Collections.Generic.List[int]]::new()
foreach ($pr in $pullRequests) {
    $number = [int]$pr.number
    $artifact = Get-Artifact $number

    if ($pr.isDraft) {
        continue
    }
    $labelNames = @($pr.labels | ForEach-Object {
        if ($_ -is [string]) { $_ } else { [string]$_.name }
    })
    if ($ExcludeCmdPal -and (
        $pr.is_cmdpal -eq $true -or
        ($labelNames -join '|') -match '(?i)Command Palette|CmdPal' -or
        [string]$pr.title -match '(?i)\bCmdPal\b|Command Palette'
    )) {
        $excludedCmdPal.Add($number)
        continue
    }
    $artifactHead = if ($artifact) { [string]$artifact.head_sha } else { '' }
    $liveHead = [string]$pr.headRefOid
    $hasNewerActivity = Test-HasNewerActivity $artifact ([string]$pr.updatedAt)
    $isHoldState = Test-IsHoldState $artifact
    $isTerminalBlocker = Test-IsTerminalBlocker $artifact $liveHead
    $r = $artifact.review_readiness
    if ($r -and $r.decision -in @('hold', 'needs_context') -and
        $artifactHead -eq $liveHead -and -not $hasNewerActivity -and
        [string]$r.source_updated_at -ceq [string]$pr.updatedAt -and
        @('feature_behavior', 'architecture', 'completeness' | Where-Object { $r.dimensions.$_.score -lt 4 }).Count -gt 0 -and
        @(Get-PrReadinessErrors $r $artifact).Count -eq 0) {
        continue
    }
    if ($isHoldState -and $artifactHead -eq $liveHead -and -not $hasNewerActivity) {
        continue
    }

    $hasApplicableReview = Test-HasApplicableReviewAction $artifact $liveHead
    $reviewHead = if ($artifact) {
        $reviewAction = @($artifact.actions | Where-Object {
            $_.type -in @('post_review', 'request_changes') -and $_.review
        }) | Select-Object -First 1
        if ($reviewAction -and $reviewAction.review.head_sha) {
            [string]$reviewAction.review.head_sha
        } else {
            ''
        }
    } else {
        ''
    }

    $reasons = [System.Collections.Generic.List[string]]::new()
    if (-not $artifact) {
        $reasons.Add('missing_artifact')
    }
    if (-not $hasApplicableReview) {
        $reasons.Add('missing_current_review_action')
    }
    if ([string]::IsNullOrWhiteSpace($artifactHead)) {
        $reasons.Add('missing_artifact_head_sha')
    }
    elseif ($artifactHead -ne $liveHead) {
        $reasons.Add('new_commits_since_artifact_head')
    }
    if (-not [string]::IsNullOrWhiteSpace($reviewHead) -and $reviewHead -ne $liveHead) {
        $reasons.Add('new_commits_since_proposed_review')
    }
    if ($hasNewerActivity -and $artifactHead -eq $liveHead) {
        if ($isHoldState) {
            $reasons.Add('new_activity_after_author_wait')
        } elseif ($isTerminalBlocker) {
            $reasons.Add('new_activity_after_blocker')
        } elseif ($hasApplicableReview) {
            $reasons.Add('new_discussion_on_reviewed_head')
        }
    }

    if ($hasApplicableReview -and -not $hasNewerActivity -and (
        -not $r -or $r.phase -ne 'post_review' -or
        [string]$r.source_updated_at -cne [string]$pr.updatedAt -or
        @(Get-PrReadinessErrors $r $artifact).Count -gt 0
    )) {
        $reasons.Add('missing_or_stale_readiness')
    }

    if ($reasons.Count -eq 0) {
        continue
    }

    $queue.Add([pscustomobject]@{
        number = $number
        title = [string]$pr.title
        url = [string]$pr.url
        updated_at = [string]$pr.updatedAt
        live_head_sha = $liveHead
        artifact_stage = if ($artifact) { [string]$artifact.stage } else { '' }
        artifact_head_sha = $artifactHead
        proposed_review_head_sha = $reviewHead
        work_type = if ($reasons.Count -eq 1 -and $reasons -contains 'missing_or_stale_readiness') {
            'readiness_only'
        } elseif ($reasons -contains 'new_discussion_on_reviewed_head') {
            'context_revalidation'
        } else {
            'full_review'
        }
        reasons = $reasons.ToArray()
    })
}

$result = [pscustomobject]@{
    generated_at = (Get-Date).ToUniversalTime().ToString('o')
    upstream = $Upstream
    dashboard = $Dashboard
    stale_count = $queue.Count
    stale_prs = $queue.ToArray()
    excluded_cmdpal = $excludedCmdPal.ToArray()
}

if ($AsJson) {
    $result | ConvertTo-Json -Depth 10
} else {
    $queue.ToArray() | Sort-Object number | Format-Table number, artifact_stage, reasons, title -AutoSize
    Write-Host "Stale PR review queue: $($queue.Count)"
}

if ($FailOnStale -and $queue.Count -gt 0) {
    throw "Dashboard has $($queue.Count) applicable PR(s) that still require review or context revalidation."
}
