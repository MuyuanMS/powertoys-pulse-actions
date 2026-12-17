$ErrorActionPreference = 'Stop'
$scripts = Join-Path $PSScriptRoot '..\scripts'
$root = Join-Path $PSScriptRoot "pulse-resume-$([guid]::NewGuid().ToString('N'))"
New-Item -ItemType Directory -Path $root | Out-Null
$head = 'a' * 40
$forkHead = 'b' * 40
$now = [datetimeoffset]::UtcNow
$fixture = @{ history = $true; age = 11; files = 20; fail = $false; saturated = $false; submitted = $false; refFailure = $false; permission = 'WRITE' }
$script:assertions = 0
$savedFork = $env:POWERTOYS_FORK_REPO
$savedExitCode = $global:LASTEXITCODE
function Assert($Condition, [string]$Message) {
    $script:assertions++
    if (-not $Condition) { throw "Resume assertion: $Message" }
}
function Fails([scriptblock]$Action, [string]$Pattern) {
    $failure = ''
    try { & $Action | Out-Null } catch { $failure = $_.Exception.Message }
    Assert ($failure -match $Pattern) "Expected '$Pattern', got '$failure'."
}
function git {
    $arguments = $args -join ' '
    $global:LASTEXITCODE = 0
    if ($arguments -match 'remote -v$') { return 'fork https://github.com/example/PowerToys.git (fetch)' }
    if ($arguments -match 'show-ref --verify --quiet') { $global:LASTEXITCODE = 1; return }
    if ($arguments -match 'worktree list --porcelain$') { return @("worktree $root", 'branch refs/heads/pr-iterate/42', '') }
    throw "Unexpected git call: $arguments"
}
function gh {
    $arguments = @($args)
    $global:LASTEXITCODE = 0
    if ($arguments[0] -eq 'repo' -and $arguments[1] -eq 'view') {
        return (@{ nameWithOwner = 'example/PowerToys'; isFork = $true; viewerPermission = $fixture.permission } |
            ConvertTo-Json -Compress)
    }
    if ($arguments[0] -eq 'pr' -and $arguments[1] -eq 'view') {
        return (@{ headRefOid = $head; state = 'OPEN'; title = 'Fixture'; changedFiles = $fixture.files } | ConvertTo-Json -Compress)
    }
    if ($arguments[0] -eq 'pr' -and $arguments[1] -eq 'list') {
        Assert ($arguments -contains '1000') 'Resume discovery does not truncate at twenty mirror PRs.'
        if ($fixture.fail) { $global:LASTEXITCODE = 1; return '[]' }
        $count = if ($fixture.saturated) { 1000 } else { 21 }
        $mirrors = @(1..$count | ForEach-Object { @{
            number = $_; title = '[PR 42] mirror'; state = if ($_ -eq 21) { 'OPEN' } else { 'CLOSED' }
            headRefName = 'pr-iterate/42'; headRefOid = $forkHead; updatedAt = $now.AddDays(-1).AddMinutes($_).ToString('o')
            url = "https://github.com/example/PowerToys/pull/$_"
        } })
        return (ConvertTo-Json -InputObject $mirrors -Compress)
    }
    if ($arguments[0] -ne 'api') { throw "Unexpected gh command: $arguments" }
    $endpoint = [string]$arguments[1]
    if ($endpoint -eq 'user') { return 'fixture' }
    if ($endpoint -eq 'graphql') {
        return '{"data":{"repository":{"pullRequest":{"reviewThreads":{"nodes":[],"pageInfo":{"hasNextPage":false,"endCursor":null}}}}}}'
    }
    if ($endpoint -match '/git/ref/heads/') {
        if ($fixture.refFailure) { $global:LASTEXITCODE = 1; return 'HTTP 503 unavailable' }
        return (@{ object = @{ sha = $forkHead } } | ConvertTo-Json -Compress)
    }
    if ($endpoint -match '/git/commits/') { return (@{ committer = @{ date = $now.AddDays(-1).ToString('o') } } | ConvertTo-Json -Compress) }
    if ($endpoint -match '^repos/example/PowerToys/pulls/\d+$') {
        return (@{ head = @{ sha = $forkHead }; changed_files = $fixture.files; requested_reviewers = @() } | ConvertTo-Json -Compress)
    }
    if ($endpoint -match '^repos/example/PowerToys/pulls/(\d+)/reviews\?per_page=100&page=(\d+)$') {
        $reviews = if (($fixture.history -and $Matches[1] -eq '1' -or
                $fixture.submitted -and $Matches[1] -eq '21') -and $Matches[2] -eq '1') {
            @(@{ id = 100; user = @{ login = 'copilot-pull-request-reviewer[bot]' }; state = 'COMMENTED'
                commit_id = $forkHead; submitted_at = $(if ($Matches[1] -eq '21') {
                    $now.ToString('o')
                } else { $now.AddMinutes(-30).ToString('o') }); body = 'Findings: None' })
        } else { @() }
        return (ConvertTo-Json -InputObject @($reviews | Where-Object { $null -ne $_ }) -Depth 5 -Compress)
    }
    if ($endpoint -match '^repos/example/PowerToys/issues/(\d+)/timeline\?per_page=100&page=(\d+)$') {
        $number = [int]$Matches[1]
        $events = if ($fixture.history -and $number -in @(1, 20, 21) -and $Matches[2] -eq '1') {
            $age = if ($number -eq 1) { 31 } elseif ($number -eq 20) { 20 } else { $fixture.age }
            @(@{ id = $number; event = 'review_requested'; created_at = $now.AddMinutes(-$age).ToString('o')
                requested_reviewer = @{ login = 'copilot-pull-request-reviewer[bot]' } })
        } else { @() }
        return (ConvertTo-Json -InputObject @($events | Where-Object { $null -ne $_ }) -Depth 5 -Compress)
    }
    throw "Unexpected/unpaginated API read: $endpoint"
}
function Resume([string]$StatePath) {
    $parameters = @{ PRNumber = 42; ClonePath = $root }
    if ($StatePath) { $parameters.StateJsonPath = $StatePath }
    & (Join-Path $scripts 'Get-ReviewResumeState.ps1') @parameters
}
try {
    $env:POWERTOYS_FORK_REPO = 'example/PowerToys'
    $fixture.permission = 'READ'
    Fails { Resume } 'process-local GH_TOKEN'
    $fixture.permission = 'WRITE'
    $result = Resume
    Assert ($result.requestsUsed -eq 3 -and $result.reviewPullRequestNumber -eq 21 -and
        $result.resumeAction -eq 'finalize-review-limit') 'History across old mirrors preserves the consumed cap and discovers mirror 21.'
    $fixture.age = 1
    Assert ((Resume).resumeAction -eq 'wait-copilot-review') 'A genuinely young third request is checked rather than abandoned.'
    $fixture.submitted = $true
    Assert ((Resume).resumeAction -eq 'resume-review-loop') 'A submitted third review is processed before capped finalization.'
    $fixture.age = 11
    Assert ((Resume).resumeAction -eq 'resume-review-loop') 'A late third result is processed even after the bounded wait.'
    $fixture.submitted = $false
    $fixture.history = $false
    Assert ((Resume).resumeAction -eq 'request-copilot-review') 'A recovered mirror with no automatic request explicitly requests review.'
    $statePath = Join-Path $root 'state.json'
    @{ prs = @(@{ number = 42; round = 8; local_review = @{ completed = $true; head_sha = $head } }) } |
        ConvertTo-Json -Depth 5 | Set-Content $statePath
    Assert ((Resume $statePath).requestsUsed -eq 8 -and
        (Resume $statePath).resumeAction -eq 'finalize-review-limit') 'Legacy saved lifetime history survives missing remote observations.'
    @{ prs = @(@{ number = 42; round = 3; request = @{
        fork_repo = 'example/PowerToys'; fork_pr = 21; head_sha = $forkHead
        requested_at = $now.AddMinutes(-1).ToString('o'); after_review_id = 100
    } }) } | ConvertTo-Json -Depth 6 | Set-Content $statePath
    Assert ((Resume $statePath).resumeAction -eq 'wait-copilot-review') 'A young saved third request survives delayed native request history.'
    $fixture.submitted = $true
    Assert ((Resume $statePath).resumeAction -eq 'wait-copilot-review') 'Saved baseline excludes a preexisting review from satisfying the third request.'
    $fixture.submitted = $false
    @{ prs = @(@{ number = 42; round = 8; local_review = @{ completed = $true; head_sha = $head } }) } |
        ConvertTo-Json -Depth 5 | Set-Content $statePath
    $fixture.files = 501
    Assert ((Resume).resumeAction -eq 'local-review-once') 'Confirmed file-limit fallback does not require another cloud request.'
    Assert ((Resume $statePath).resumeAction -eq 'validate-and-draft-local') 'Completed same-head local coverage resumes validation, not another pass.'
    $fixture.refFailure = $true
    Fails { Resume } 'Cannot discover mirror branch'
    $fixture.refFailure = $false
    $fixture.fail = $true
    Fails { Resume } 'Cannot discover prior mirror'
    $fixture.fail = $false; $fixture.saturated = $true
    Fails { Resume } 'API search limit'
    function git {
        $fixture.syncCalls.Add(($args -join ' '))
        $global:LASTEXITCODE = if ($fixture.syncCalls.Count -eq $fixture.syncFailAt) { 1 } else { 0 }
    }
    foreach ($failureAt in 1..4) {
        $fixture.syncCalls = [Collections.Generic.List[string]]::new()
        $fixture.syncFailAt = $failureAt
        Fails { & (Join-Path $scripts 'Sync-ForkMain.ps1') -ClonePath $root } 'Cannot'
        Assert ($fixture.syncCalls.Count -eq $failureAt) 'A failed fork-main operation cannot continue to a stale or wrong-branch push.'
    }
    $fixture.syncCalls = [Collections.Generic.List[string]]::new()
    $fixture.syncFailAt = 0
    & (Join-Path $scripts 'Sync-ForkMain.ps1') -ClonePath $root 6>$null
    Assert ($fixture.syncCalls.Count -eq 4 -and $fixture.syncCalls[3] -eq 'push fork main') 'Successful synchronization uses one normal push after a fast-forward.'
    Write-Host "Review resume tests passed ($script:assertions assertions)."
} finally {
    $env:POWERTOYS_FORK_REPO = $savedFork
    $global:LASTEXITCODE = $savedExitCode
    Remove-Item Function:\gh, Function:\git
    Remove-Item -LiteralPath $root -Recurse -Force
}
