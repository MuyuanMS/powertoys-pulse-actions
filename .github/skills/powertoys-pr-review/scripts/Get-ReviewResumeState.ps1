<#
.SYNOPSIS
    Discover resumable PowerToys PR review state across sessions.
.DESCRIPTION
    Reads durable traces from the current teammate's PowerToys repository,
    review branches, review PRs, Copilot reviews, unresolved threads, commits,
    and local git worktrees. It never mutates branches, reviews, or worktrees.
.PARAMETER PRNumber
    One or more upstream microsoft/PowerToys PR numbers.
.PARAMETER ClonePath
    Optional local PowerToys clone path.
.PARAMETER AsJson
    Emit JSON instead of PowerShell objects.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][int[]]$PRNumber,
    [string]$ClonePath,
    [string]$StateJsonPath,
    [switch]$AsJson
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'ReviewPayload.Common.ps1')
$savedRows = if ($StateJsonPath) { @((Read-JsonFile $StateJsonPath).prs) } else { @() }

$config = & (Join-Path $PSScriptRoot 'Get-ForkConfig.ps1') -ClonePath $ClonePath 6>$null
if ([string]::IsNullOrWhiteSpace([string]$config.ClonePath)) {
    throw 'No local PowerToys clone was found. Pass -ClonePath.'
}

function Get-LocalWorktreeForBranch {
    param(
        [Parameter(Mandatory)][string]$RepositoryPath,
        [Parameter(Mandatory)][string]$BranchName
    )

    $currentPath = ''
    $currentBranch = ''
    foreach ($line in @(& git -C $RepositoryPath worktree list --porcelain)) {
        if ($line.StartsWith('worktree ')) {
            $currentPath = $line.Substring('worktree '.Length)
            $currentBranch = ''
        }
        elseif ($line.StartsWith('branch ')) {
            $currentBranch = $line.Substring('branch refs/heads/'.Length)
            if ($currentBranch -eq $BranchName) {
                return $currentPath.Replace('/', '\')
            }
        }
    }

    return ''
}

$results = [System.Collections.Generic.List[object]]::new()
foreach ($number in $PRNumber) {
    $upstream = & gh pr view $number --repo microsoft/PowerToys --json headRefOid,state,title,changedFiles | ConvertFrom-Json
    if ($LASTEXITCODE -ne 0) {
        throw "Could not read upstream PR $number."
    }

    $expectedBranch = "pr-iterate/$number"
    $branchExists = $false
    $localBranchExists = $false
    $branchSha = ''
    $refOutput = & gh api "repos/$($config.ForkRepo)/git/ref/heads/$expectedBranch" 2>&1
    if ($LASTEXITCODE -eq 0 -and -not [string]::IsNullOrWhiteSpace($refOutput)) {
        $ref = $refOutput | ConvertFrom-Json
        $branchExists = $true
        $branchSha = [string]$ref.object.sha
    }
    elseif ($LASTEXITCODE -ne 0 -and ($refOutput -join "`n") -notmatch '\b404\b') {
        throw "Cannot discover mirror branch for PR ${number}: $($refOutput -join "`n")"
    }
    & git -C $config.ClonePath show-ref --verify --quiet "refs/heads/$expectedBranch"
    if ($LASTEXITCODE -eq 0) {
        $localBranchExists = $true
        if ([string]::IsNullOrWhiteSpace($branchSha)) {
            $branchSha = (& git -C $config.ClonePath rev-parse "refs/heads/$expectedBranch").Trim()
        }
    }

    $reviewPullRequests = [System.Collections.Generic.List[object]]::new()
    $headCandidatesRaw = & gh pr list --repo $config.ForkRepo --state all --head $expectedBranch --limit 1000 --json number,title,state,headRefName,headRefOid,url,updatedAt
    if ($LASTEXITCODE -ne 0) { throw "Cannot discover prior mirror PRs for $number." }
    $headCandidates = @($headCandidatesRaw | ConvertFrom-Json)
    if ($headCandidates.Count -ge 1000) { throw "Mirror history for $number reached the API search limit; reconcile its saved request ledger before proceeding." }
    foreach ($candidate in $headCandidates) {
        $reviewPullRequests.Add($candidate)
    }
    $titleCandidatesRaw = & gh pr list --repo $config.ForkRepo --state all --search "`"[PR $number]`" in:title" --limit 1000 --json number,title,state,headRefName,headRefOid,url,updatedAt
    if ($LASTEXITCODE -ne 0) { throw "Cannot discover legacy mirror PRs for $number." }
    $titleCandidates = @($titleCandidatesRaw | ConvertFrom-Json)
    if ($titleCandidates.Count -ge 1000) { throw "Legacy mirror search for $number reached the API search limit; reconcile its saved request ledger before proceeding." }
    foreach ($candidate in @($titleCandidates | Where-Object { $_.title -match "^\[PR $number\]\s" })) {
        if ($candidate.number -notin @($reviewPullRequests.number)) {
            $reviewPullRequests.Add($candidate)
        }
    }
    $reviewPullRequest = @(
        $reviewPullRequests.ToArray() |
            Sort-Object -Property `
                @{ Expression = { if ($_.state -eq 'OPEN') { 1 } else { 0 } }; Descending = $true },
                @{ Expression = { [datetime]$_.updatedAt }; Descending = $true } |
            Select-Object -First 1
    )
    $reviewPullRequestExists = $reviewPullRequest.Count -eq 1
    if ($reviewPullRequestExists) {
        $reviewPullRequest = $reviewPullRequest[0]
        $expectedBranch = [string]$reviewPullRequest.headRefName
        $branchExists = $true
        $branchSha = [string]$reviewPullRequest.headRefOid
    }

    $worktreePath = Get-LocalWorktreeForBranch -RepositoryPath $config.ClonePath -BranchName $expectedBranch
    $copilotReviews = @()
    $unresolvedThreadCount = 0
    $newestCommitAt = $null
    $latestCopilotReviewAt = $null
    $latestCopilotReview = $null
    $savedRow = @($savedRows | Where-Object number -eq $number)
    if ($savedRow.Count -gt 1) { throw "Duplicate saved request history for PR $number." }
    $saved = if ($savedRow.Count) { $savedRow[0] } else { $null }
    $requestsUsed = [int]$saved.round
    $observedRequests = 0
    foreach ($candidate in $reviewPullRequests) {
        $candidateEndpoint = "repos/$($config.ForkRepo)/pulls/$($candidate.number)"
        $candidatePr = Invoke-GhGet $candidateEndpoint
        $candidateReviews = @(Get-GhPagedItems "$candidateEndpoint/reviews")
        $candidateTimeline = @(Get-GhPagedItems "repos/$($config.ForkRepo)/issues/$($candidate.number)/timeline")
        $observedRequests += (Get-CopilotRequestState $candidatePr $candidateReviews $candidateTimeline).RequestsUsed
    }
    $requestsUsed = [Math]::Max($requestsUsed, $observedRequests)
    $requestStatus = $null
    if ($reviewPullRequestExists) {
        $statusParameters = @{}
        if ($saved.request -and
            [string]$saved.request.fork_repo -eq [string]$config.ForkRepo -and
            [int]$saved.request.fork_pr -eq [int]$reviewPullRequest.number -and
            [string]$saved.request.head_sha -ceq $branchSha) {
            if ($saved.request.requested_at) {
                $statusParameters.RequestedAt = [datetimeoffset]$saved.request.requested_at
            }
            if ($saved.request.after_review_id) {
                $statusParameters.AfterReviewId = [long]$saved.request.after_review_id
            }
        }
        $requestStatus = & (Join-Path $PSScriptRoot 'Get-CopilotReviewStatus.ps1') `
            -ForkRepo $config.ForkRepo -PRNumber $reviewPullRequest.number -HeadSha $branchSha `
            -RequestsUsed $requestsUsed @statusParameters
        $requestsUsed = [Math]::Max($requestsUsed, $requestStatus.RequestsUsed)
        $reviews = @(Get-GhPagedItems -Endpoint "repos/$($config.ForkRepo)/pulls/$($reviewPullRequest.number)/reviews")
        $copilotReviews = @(
            $reviews |
                Where-Object {
                    (Test-CopilotReviewer -Reviewer $_.user) -and
                    $_.state -in @('COMMENTED', 'APPROVED', 'CHANGES_REQUESTED') -and $_.submitted_at
                } |
                Sort-Object submitted_at
        )
        $latestCopilotReview = Get-LatestCopilotReview -Reviews $copilotReviews -HeadSha $branchSha
        if ($latestCopilotReview) {
            $latestCopilotReviewAt = [datetime]$latestCopilotReview.submitted_at
        }

        $unresolvedThreadCount = & (Join-Path $PSScriptRoot 'Get-UnresolvedCopilotThreads.ps1') `
            -ForkOwner $config.ForkOwner `
            -PRNumber ([int]$reviewPullRequest.number)

        $headCommit = Invoke-GhGet "repos/$($config.ForkRepo)/git/commits/$branchSha"
        $newestCommitAt = [datetime]$headCommit.committer.date
    }

    $resumeAction = Get-ReviewResumeAction `
        -BranchExists $branchExists `
        -LocalBranchExists $localBranchExists `
        -ReviewPullRequestExists $reviewPullRequestExists `
        -ReviewPullRequestOpen ($reviewPullRequestExists -and $reviewPullRequest.state -eq 'OPEN') `
        -WorktreePath $worktreePath `
        -CopilotReviewCount $copilotReviews.Count `
        -UnresolvedThreadCount $unresolvedThreadCount `
        -LatestCopilotReviewAt $latestCopilotReviewAt `
        -NewestCommitAt $newestCommitAt `
        -RequestsUsed $requestsUsed `
        -CloudUnavailable (($null -ne $upstream.changedFiles -and $upstream.changedFiles -gt 500) -or
            $requestStatus.CloudUnavailable -eq $true) `
        -LocalReviewCompleted ($saved.local_review.completed -eq $true -and
            [string]$saved.local_review.head_sha -ceq [string]$upstream.headRefOid)

    if ($resumeAction -eq 'resume-review-loop' -and $requestStatus.NextAction -eq 'request_copilot') {
        $resumeAction = 'request-copilot-review'
    }
    if ($resumeAction -eq 'finalize-review-limit') {
        if ($requestStatus.NextAction -eq 'process_review') {
            $resumeAction = 'resume-review-loop'
        } elseif ($requestStatus.NextAction -eq 'check_saved_review') {
            $resumeAction = 'wait-copilot-review'
        } elseif ($requestStatus.NextAction -eq 'reconcile_fork_head') {
            $resumeAction = 'reconcile-fork-head'
        }
    }

    $results.Add([pscustomobject]@{
        upstreamPr = $number
        upstreamState = [string]$upstream.state
        upstreamHeadSha = [string]$upstream.headRefOid
        reviewBranch = $expectedBranch
        reviewBranchExists = $branchExists
        localReviewBranchExists = $localBranchExists
        reviewBranchSha = $branchSha
        reviewPullRequestNumber = if ($reviewPullRequestExists) { [int]$reviewPullRequest.number } else { $null }
        reviewPullRequestState = if ($reviewPullRequestExists) { [string]$reviewPullRequest.state } else { $null }
        reviewPullRequestUrl = if ($reviewPullRequestExists) { [string]$reviewPullRequest.url } else { $null }
        worktreePath = $worktreePath
        copilotReviewCount = $copilotReviews.Count
        requestsUsed = $requestsUsed
        requestStatus = $requestStatus
        latestCopilotReviewAt = $latestCopilotReviewAt
        latestCopilotReviewId = if ($latestCopilotReview) { [long]$latestCopilotReview.id } else { $null }
        latestCopilotReviewCommit = if ($latestCopilotReview) { [string]$latestCopilotReview.commit_id } else { $null }
        newestCommitAt = $newestCommitAt
        unresolvedCopilotThreads = [int]$unresolvedThreadCount
        resumeAction = $resumeAction
        validationRequired = $resumeAction -in @('rebuild-and-draft', 'validate-and-draft-local', 'finalize-review-limit')
        mustRebuild = $false
    })
}

if ($AsJson) {
    $results.ToArray() | ConvertTo-Json -Depth 10
}
else {
    $results.ToArray()
}
