<#
.SYNOPSIS
    Request a GitHub Copilot code review on a fork PR and poll until it lands.
.DESCRIPTION
    Requests 'copilot-pull-request-reviewer[bot]' as a reviewer (the plain
    'copilot' name silently no-ops), then polls the PR reviews until a Copilot
    review is submitted for the pinned fork head after the request time or the timeout elapses. GitHub
    may complete the review before returning the request response, so an empty
    requested_reviewers collection is not treated as evidence that the feature
    is disabled.
.PARAMETER ForkRepo
    owner/PowerToys for the fork that holds the mirror PR.
.PARAMETER PRNumber
    The fork PR number to review.
.PARAMETER TimeoutMinutes
    Maximum minutes to wait (default 10). Use 0 for one immediate check in
    bounded dashboard workers. Resume via Get-CopilotReviewStatus.ps1, not here.
.PARAMETER RequestsUsed
    Reconciled actual requests already used across this upstream PR's preserved
    lanes and sessions. Required before any API access; three prohibits a new request.
.EXAMPLE
    ./Request-CopilotReview.ps1 -ForkRepo octocat/PowerToys -PRNumber 12 -RequestsUsed 0
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $ForkRepo,
    [Parameter(Mandatory)] [int]    $PRNumber,
    [Nullable[int]] $RequestsUsed,
    [ValidateRange(0, 60)][int] $TimeoutMinutes = 10
)

$ErrorActionPreference = 'Stop'
if ($null -eq $RequestsUsed -or $RequestsUsed -lt 0) {
    throw 'Pass -RequestsUsed with the reconciled actual request count across preserved lanes and sessions; do not assume zero.'
}
if ($RequestsUsed -ge 3) {
    throw 'The three-iteration review cap is exhausted. Consume saved results and finish validated drafts; no fourth request is allowed.'
}
. (Join-Path $PSScriptRoot 'ReviewPayload.Common.ps1')
$endpoint = "repos/$ForkRepo/pulls/$PRNumber"
$pullRequest = Invoke-GhGet -Endpoint $endpoint
$headSha = [string]$pullRequest.head.sha
if ($headSha -notmatch '^[a-f0-9]{40}$') { throw "Missing or invalid fork head: $endpoint" }
if (@($pullRequest.requested_reviewers | Where-Object {
    Test-CopilotReviewer -Reviewer $_
}).Count -gt 0) {
    throw 'A Copilot request is already pending. Resume with Get-CopilotReviewStatus.ps1 instead of submitting another request.'
}
$priorReviews = @(Get-GhPagedItems -Endpoint "$endpoint/reviews")
$timeline = @(Get-GhPagedItems -Endpoint "repos/$ForkRepo/issues/$PRNumber/timeline")
$nativeRequests = @($timeline | Where-Object {
    $_.event -eq 'review_requested' -and (Test-CopilotReviewer -Reviewer $_.requested_reviewer)
})
if ($nativeRequests.Count) {
    $latestRequest = $nativeRequests | Sort-Object -Property `
        @{ Expression = { [datetimeoffset]$_.created_at }; Descending = $true },
        @{ Expression = { [long]$_.id }; Descending = $true } | Select-Object -First 1
    if ($nativeRequests.Count -gt $RequestsUsed) {
        throw "The fork timeline contains $($nativeRequests.Count) Copilot request(s), latest at $($latestRequest.created_at), exceeding -RequestsUsed $RequestsUsed. Reconcile automatic and saved requests before requesting again."
    }
    $requestTime = [datetimeoffset]$latestRequest.created_at
    $completed = @($priorReviews | Where-Object {
        (Test-CopilotReviewer -Reviewer $_.user) -and
        $_.state -in @('COMMENTED', 'APPROVED', 'CHANGES_REQUESTED') -and
        $_.submitted_at -and [datetimeoffset]$_.submitted_at -ge $requestTime
    })
    $removed = @($timeline | Where-Object {
        $_.event -eq 'review_request_removed' -and
        (Test-CopilotReviewer -Reviewer $_.requested_reviewer) -and
        [datetimeoffset]$_.created_at -gt $requestTime
    })
    if (-not $completed.Count -and -not $removed.Count) {
        throw "A saved Copilot request at $($latestRequest.created_at) has no submitted review or removal. Resume it with Get-CopilotReviewStatus.ps1 even when requested_reviewers is empty; do not submit another request."
    }
}
$afterReviewId = 0L
foreach ($review in $priorReviews) {
    if ([long]$review.id -gt $afterReviewId) { $afterReviewId = [long]$review.id }
}
# GitHub timestamps have second precision; the baseline ID excludes older same-second reviews.
$requestedAt = [datetimeoffset]::FromUnixTimeSeconds([datetimeoffset]::UtcNow.ToUnixTimeSeconds())

$resp = Invoke-GhJsonInput -Endpoint "$endpoint/requested_reviewers" `
    -Payload @{ reviewers = @('copilot-pull-request-reviewer[bot]') }
if ($null -eq $resp) { throw "Empty review-request response: $endpoint" }

$requested = @($resp.requested_reviewers | Where-Object {
    Test-CopilotReviewer -Reviewer $_
})
$requestPending = $requested.Count -gt 0
if (-not $requestPending) {
    Write-Host "Copilot is not listed as pending; checking for an asynchronously completed review."
}

Write-Host "Requested Copilot review on $ForkRepo#$PRNumber. Polling (timeout ${TimeoutMinutes}m)..."
$deadline = $requestedAt.AddMinutes($TimeoutMinutes)
while ($true) {
    $status = & (Join-Path $PSScriptRoot 'Get-CopilotReviewStatus.ps1') `
        -ForkRepo $ForkRepo -PRNumber $PRNumber -HeadSha $headSha `
        -RequestedAt $requestedAt -AfterReviewId $afterReviewId
    if (-not $status.HeadMatches) {
        throw "Fork head moved from $headSha to $($status.CurrentHeadSha). Reconcile the checkpoint before requesting another review."
    }
    if ($status.Submitted) {
        Write-Host "Copilot review submitted."
        return $status
    }
    $remainingSeconds = ($deadline - [datetimeoffset]::UtcNow).TotalSeconds
    if ($remainingSeconds -le 0) { break }
    Start-Sleep -Seconds ([Math]::Min(30, $remainingSeconds))
}
Write-Warning 'No matching review has arrived. Save RequestedAt, HeadSha and AfterReviewId; resume with Get-CopilotReviewStatus.ps1 without making another request.'
return $status
