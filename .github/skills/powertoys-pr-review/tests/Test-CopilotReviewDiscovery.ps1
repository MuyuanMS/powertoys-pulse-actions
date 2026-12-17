$ErrorActionPreference = 'Stop'
$scripts = Join-Path $PSScriptRoot '..\scripts'
. (Join-Path $scripts 'ReviewPayload.Common.ps1')
$script:assertions = 0
$head = '0d66394e940394eaa60a41c22412e19848af3e18'
$requestedAt = [datetimeoffset]'2026-09-21T01:10:00Z'
$fixture = @{}

function Assert-True([bool]$Condition, [string]$Message) {
    $script:assertions++
    if (-not $Condition) { throw "Assertion failed: $Message" }
}
function New-Review([long]$Id, [string]$HeadSha = $head, [datetimeoffset]$At = $requestedAt.AddMinutes(1)) {
    [pscustomobject]@{
        id = $Id; commit_id = $HeadSha; submitted_at = $At.ToString('o')
        state = 'COMMENTED'; user = @{ login = 'copilot-pull-request-reviewer[bot]' }
        body = 'Findings: None'; html_url = "https://github.com/example/PowerToys/pull/860#pullrequestreview-$Id"
    }
}
function Reset-Fixture([switch]$Request) {
    $fixture.calls = [Collections.Generic.List[string]]::new()
    $fixture.reviews = @(1..100 | ForEach-Object { New-Review $_ -At $requestedAt.AddDays(-1) })
    $fixture.reviews += New-Review 101
    if ($Request) {
        foreach ($review in $fixture.reviews) { $review.user = @{ login = 'some-human' } }
    }
    $fixture.changedFiles = 20
    $fixture.liveHead = $head
    $fixture.pending = @()
    $fixture.failEndpoint = ''
    $fixture.malformed = $false
    $fixture.collectionResponse = $null
    $fixture.posted = $false
    $fixture.completeOnPost = $false
    $fixture.completeOnSleep = $false
    $fixture.moveOnPost = $false
    $fixture.failAfterPost = $false
    $fixture.postCount = 0
    $fixture.payloads = [Collections.Generic.List[object]]::new()
    $fixture.recordRequest = $false
    $fixture.sleepCount = 0
    $fixture.threadFailure = $false
    $fixture.threadStalledCursor = $false
    $fixture.renamedThreadAuthor = $false
    $fixture.timeline = @()
    $fixture.reviewComments = @()
}

# No GitHub writes or waits: exercise the real scripts through a strict gh fake.
function gh {
    $arguments = @($args)
    if ($arguments[0] -ne 'api') { throw "Unexpected gh command: $arguments" }
    $endpoint = [string]$arguments[1]
    $fixture.calls.Add($endpoint)
    $global:LASTEXITCODE = 0
    if ($endpoint -eq 'graphql') {
        $secondPage = $arguments -contains 'cursor=page2'
        if ($fixture.threadFailure -and $secondPage) {
            $global:LASTEXITCODE = 1
            return '{"errors":[{"message":"unavailable"}]}'
        }
        $nodes = if ($secondPage) {
            @(
                @{ isResolved = $false; comments = @{ nodes = @(@{ author = $(if ($fixture.renamedThreadAuthor) {
                    @{ login = 'Copilot'; databaseId = 175728472 }
                } else {
                    @{ login = 'copilot-pull-request-reviewer' }
                }) }) } },
                @{ isResolved = $false; comments = @{ nodes = @(@{ author = @{ login = 'github-advanced-security' } }) } }
            )
        } else {
            @(1..100 | ForEach-Object { @{ isResolved = $true; comments = @{ nodes = @(@{ author = @{ login = 'copilot-pull-request-reviewer' } }) } } })
        }
        return (@{ data = @{ repository = @{ pullRequest = @{ reviewThreads = @{
            nodes = $nodes
            pageInfo = @{ hasNextPage = (-not $secondPage -or $fixture.threadStalledCursor); endCursor = 'page2' }
        } } } } } | ConvertTo-Json -Depth 15 -Compress)
    }
    if ($endpoint -eq $fixture.failEndpoint -or
        ($fixture.failAfterPost -and $fixture.posted -and $endpoint -match 'reviews\?')) {
        $global:LASTEXITCODE = 1
        return '{"message":"API unavailable"}'
    }
    if ($endpoint -eq 'repos/example/PowerToys/pulls/860/requested_reviewers') {
        if ($arguments -notcontains '--method' -or $arguments -notcontains 'POST') {
            throw 'Request must explicitly use POST.'
        }
        $inputSource = $arguments[[array]::IndexOf($arguments, '--input') + 1]
        if ($inputSource -cne '-') { throw 'JSON requests must use stdin, not caller-directory scratch files.' }
        $payload = ($input -join "`n") | ConvertFrom-Json
        $fixture.payloads.Add($payload)
        if (@($payload.reviewers).Count -ne 1 -or $payload.reviewers[0] -ne 'copilot-pull-request-reviewer[bot]') {
            throw 'Wrong requested reviewer.'
        }
        $fixture.postCount++
        $fixture.posted = $true
        if ($fixture.recordRequest) {
            $fixture.timeline += @{
                id = 200; event = 'review_requested'
                created_at = [datetimeoffset]::UtcNow.ToString('o')
                requested_reviewer = @{ login = 'copilot-pull-request-reviewer[bot]' }
            }
        }
        if ($fixture.completeOnPost) {
            $fixture.reviews += New-Review 102 -At ([datetimeoffset]::UtcNow)
        }
        if ($fixture.moveOnPost) { $fixture.liveHead = 'f' * 40 }
        return '{"requested_reviewers":[]}'
    }
    if ($endpoint -eq 'repos/example/PowerToys/pulls/860') {
        return (@{ head = @{ sha = $fixture.liveHead }; changed_files = $fixture.changedFiles; requested_reviewers = $fixture.pending } | ConvertTo-Json -Depth 5 -Compress)
    }
    if ($endpoint -match '^repos/example/PowerToys/pulls/860/reviews\?per_page=100&page=(\d+)$') {
        if ($fixture.malformed) { return 'not-json' }
        if ($null -ne $fixture.collectionResponse) { return $fixture.collectionResponse }
        $page = [int]$Matches[1]
        $batch = @($fixture.reviews | Select-Object -Skip (($page - 1) * 100) -First 100)
        return (ConvertTo-Json -InputObject $batch -Depth 5 -Compress)
    }
    if ($endpoint -match '^repos/example/PowerToys/pulls/860/reviews/\d+/comments\?per_page=100&page=(\d+)$') {
        $page = [int]$Matches[1]
        $batch = @($fixture.reviewComments | Select-Object -Skip (($page - 1) * 100) -First 100)
        return (ConvertTo-Json -InputObject $batch -Depth 5 -Compress)
    }
    if ($endpoint -match '^repos/example/PowerToys/issues/860/timeline\?per_page=100&page=(\d+)$') {
        $page = [int]$Matches[1]
        $batch = @($fixture.timeline | Select-Object -Skip (($page - 1) * 100) -First 100)
        return (ConvertTo-Json -InputObject $batch -Depth 10 -Compress)
    }
    throw "Unexpected/unpaginated API call: $endpoint"
}
function Start-Sleep {
    param([double]$Seconds)
    $fixture.sleepCount++
    if (-not $fixture.completeOnSleep -or $fixture.sleepCount -gt 1) { throw 'Unexpected polling wait' }
    $fixture.reviews += New-Review 102 -At ([datetimeoffset]::UtcNow)
}
function Read-Status {
    & (Join-Path $scripts 'Get-CopilotReviewStatus.ps1') -ForkRepo example/PowerToys `
        -PRNumber 860 -HeadSha $head -RequestedAt $requestedAt
}
function Send-Request([int]$Timeout = 0, [int]$Used = 0) {
    & (Join-Path $scripts 'Request-CopilotReview.ps1') -ForkRepo example/PowerToys `
        -PRNumber 860 -TimeoutMinutes $Timeout -RequestsUsed $Used 6>$null 3>$null
}
function Assert-Fails([scriptblock]$Action, [string]$Pattern, [string]$Message) {
    $failure = ''
    try { & $Action | Out-Null } catch { $failure = $_.Exception.Message }
    Assert-True ($failure -match $Pattern) "$Message (got '$failure')"
}

$savedExitCode = $global:LASTEXITCODE
try {
    Reset-Fixture
    $jsonBody = "Quoted `"text`", backslash \ and Unicode café.`nSecond line."
    Invoke-GhJsonInput -Endpoint 'repos/example/PowerToys/pulls/860/requested_reviewers' `
        -Payload @{ reviewers = @('copilot-pull-request-reviewer[bot]'); body = $jsonBody } | Out-Null
    Assert-True ($fixture.payloads.Count -eq 1 -and $fixture.payloads[0].body -ceq $jsonBody) 'JSON stdin preserves Unicode, escapes and multiline text without requiring a writable caller directory.'
    Reset-Fixture
    Assert-Fails {
        & (Join-Path $scripts 'Request-CopilotReview.ps1') -ForkRepo example/PowerToys -PRNumber 860
    } 'reconciled actual request count' 'Unknown request history cannot default to a fresh allowance.'
    Assert-Fails { Send-Request -Used -1 } 'reconciled actual request count' 'Negative request history is rejected.'
    foreach ($used in @(3, 8)) {
        Assert-Fails { Send-Request -Used $used } 'three-iteration review cap' 'Current and legacy exhausted histories cannot request another review.'
    }
    Assert-True ($fixture.calls.Count -eq 0 -and $fixture.postCount -eq 0) 'Cap rejection happens before any API read or write.'
    foreach ($used in @(0, 1, 2)) {
        Reset-Fixture -Request
        $fixture.completeOnPost = $true
        $result = Send-Request -Used $used
        Assert-True ($result.Submitted -and $fixture.postCount -eq 1) "Used count $used allows exactly one remaining request."
    }
    Reset-Fixture
    $status = Read-Status
    Assert-True ($status.Submitted -and $status.ReviewId -eq 101) 'Review beyond page 1 is discovered.'
    Assert-True ($status.ReviewsScanned -eq 101 -and $fixture.calls -contains 'repos/example/PowerToys/pulls/860/reviews?per_page=100&page=2') 'All pages are consumed.'
    Assert-True ($fixture.postCount -eq 0 -and $fixture.sleepCount -eq 0) 'Resume is strictly read-only and immediate.'
    Assert-True ($status.ReviewCommitSha -ceq $head -and $status.ReviewBody -eq 'Findings: None') 'Result retains head and review evidence, not just a boolean.'

    Reset-Fixture
    $fixture.reviews = @($fixture.reviews | Select-Object -First 38) + @(New-Review 39)
    $status = Read-Status
    Assert-True ($status.Submitted -and $status.ReviewId -eq 39) '50663 regression: review 39 is not hidden behind default page of 30.'

    Reset-Fixture
    $fixture.reviews += New-Review 102 -HeadSha ('f' * 40) -At $requestedAt.AddHours(1)
    $status = Read-Status
    Assert-True ($status.ReviewId -eq 101) 'Newer review on a different head cannot replace matching-head evidence.'
    $fixture.liveHead = 'f' * 40
    $status = Read-Status
    Assert-True (-not $status.Submitted -and -not $status.HeadMatches) 'A moved live head cannot be marked reviewed.'

    Reset-Fixture
    $fixture.reviews = @(New-Review 101 -At $requestedAt)
    Assert-True ((Read-Status).Submitted) 'GitHub same-second timestamp is accepted.'
    $status = & (Join-Path $scripts 'Get-CopilotReviewStatus.ps1') -ForkRepo example/PowerToys -PRNumber 860 -HeadSha $head -RequestedAt $requestedAt -AfterReviewId 101
    Assert-True (-not $status.Submitted) 'Baseline review ID excludes a pre-existing same-second review.'
    $fixture.reviews[0].submitted_at = $requestedAt.AddSeconds(-1).ToString('o')
    Assert-True (-not (Read-Status).Submitted) 'Reviews preceding request are excluded.'
    $fixture.reviews[0].submitted_at = $requestedAt.AddMinutes(1).ToString('o')
    foreach ($state in @('PENDING', 'DISMISSED')) {
        $fixture.reviews[0].state = $state
        Assert-True (-not (Read-Status).Submitted) "$state is not a completed review."
    }
    $fixture.reviews[0].state = 'COMMENTED'
    $fixture.reviews[0].user.login = 'some-human'
    Assert-True (-not (Read-Status).Submitted) 'Human review cannot satisfy Copilot wait.'
    $fixture.reviews[0].user.login = 'copilot-pull-request-reviewer'
    Assert-True ((Read-Status).Submitted) 'Recognized non-bot-suffixed Copilot login is accepted.'
    $fixture.reviews[0].user = @{ login = 'Copilot'; id = 42 }
    Assert-True (-not (Read-Status).Submitted) 'A display login without the Copilot bot identity cannot satisfy the wait.'
    $fixture.reviews[0].user.id = 175728472
    Assert-True ((Read-Status).Submitted) 'Stable bot identity discovers reviews under the current Copilot login.'

    Reset-Fixture
    $fixture.reviews = @()
    $fixture.pending = @(@{ login = 'copilot-pull-request-reviewer[bot]' })
    $status = Read-Status
    Assert-True (-not $status.Submitted -and $status.RequestPending -and $status.ReviewsScanned -eq 0) 'Empty review list preserves genuine pending state.'
    Assert-True ((Send-Request).RequestObserved) 'Duplicate requests recover the pending identity instead of failing.'
    Assert-True ($fixture.postCount -eq 0) 'Pending request did not trigger a POST.'

    Reset-Fixture
    $fixture.reviews = @()
    $fixture.pending = @(@{ login = 'Copilot'; id = 175728472 })
    Assert-True ((Read-Status).RequestPending) 'Stable bot identity preserves pending state under the current Copilot login.'
    Assert-True ((Send-Request).RequestObserved) 'Current Copilot assignment recovers without a duplicate request.'
    Assert-True ($fixture.postCount -eq 0) 'Current Copilot assignment is detected before any POST.'

    Reset-Fixture
    $automaticAt = [datetimeoffset]::UtcNow.AddMinutes(-1)
    $automaticRequest = @{
        id = 101; event = 'review_requested'; created_at = $automaticAt.ToString('o')
        requested_reviewer = @{ login = 'Copilot'; id = 175728472 }
    }
    $fixture.timeline = @(1..100 | ForEach-Object { @{ id = $_; event = 'labeled' } }) + @($automaticRequest)
    $fixture.reviews = @()
    Assert-True ((Send-Request).RequestsUsed -eq 1) 'Mirror-creation automatic request is recovered and counted rather than getting stuck.'
    Assert-True ((Send-Request -Used 1).RequestedAt -eq $automaticAt) 'An accepted automatic request is resumed with its real timestamp even when requested_reviewers is empty.'
    Assert-True ($fixture.postCount -eq 0 -and $fixture.calls -contains 'repos/example/PowerToys/issues/860/timeline?per_page=100&page=2') 'Automatic request detection paginates without another POST.'
    $implicitReview = New-Review 90 -At $automaticAt.AddMinutes(-20)
    $laterRequests = @($automaticRequest, @{
        id = 102; event = 'review_requested'; created_at = $automaticAt.AddSeconds(1).ToString('o')
        requested_reviewer = @{ login = 'Copilot'; id = 175728472 }
    })
    $history = Get-CopilotRequestState @{ requested_reviewers = @() } @($implicitReview) $laterRequests
    Assert-True ($history.RequestsUsed -eq 3) 'An earlier implicit automatic review plus two later requests cannot be undercounted as two.'
    $history = Get-CopilotRequestState @{ requested_reviewers = @(@{ login = 'Copilot'; id = 175728472 }) } @($implicitReview) @()
    Assert-True ($history.RequestsUsed -eq 2) 'Pending automatic work without a native event is not hidden by a previous submitted review.'
    $fixture.reviews = @(New-Review 101 -At $automaticAt.AddSeconds(1))
    $fixture.reviews[0].user.login = 'some-human'
    Assert-True ((Send-Request -Used 1).RequestObserved -and $fixture.postCount -eq 0) 'A human review does not consume an outstanding automatic Copilot request.'
    $fixture.reviews[0].user.login = 'copilot-pull-request-reviewer[bot]'
    $fixture.completeOnPost = $true
    Assert-True ((Send-Request -Used 1).Submitted -and $fixture.postCount -eq 1) 'A submitted Copilot response allows a reconciled subsequent round.'
    $fixture.reviews = @(New-Review 101 -At $automaticAt)
    $fixture.postCount = 0
    Assert-True ((Send-Request -Used 1).Submitted -and $fixture.postCount -eq 1) 'GitHub second-precision completion timestamps remain valid for a subsequent reconciled round.'

    Reset-Fixture
    $fixture.reviews = @()
    $fixture.timeline = @($automaticRequest) + @(@{
        id = 102; event = 'review_request_removed'; created_at = $automaticAt.AddSeconds(1).ToString('o')
        requested_reviewer = @{ login = 'Copilot'; id = 175728472 }
    })
    $fixture.completeOnPost = $true
    Assert-True ((Send-Request -Used 1).Submitted -and $fixture.postCount -eq 1) 'An explicitly removed request allows a reconciled subsequent round.'
    Reset-Fixture
    $fixture.failEndpoint = 'repos/example/PowerToys/issues/860/timeline?per_page=100&page=1'
    Assert-Fails { Send-Request } 'GitHub API request failed' 'Unavailable native request history fails closed before another request.'
    Assert-True ($fixture.postCount -eq 0) 'Timeline failure cannot consume another cloud request.'

    Reset-Fixture
    $fixture.reviews = @(1..100 | ForEach-Object { New-Review $_ })
    $status = Read-Status
    Assert-True ($status.ReviewId -eq 100 -and $status.ReviewsScanned -eq 100) 'Exactly full page reads the empty next page and resolves timestamp ties by ID.'
    foreach ($endpoint in @('repos/example/PowerToys/pulls/860', 'repos/example/PowerToys/pulls/860/reviews?per_page=100&page=2')) {
        Reset-Fixture
        $fixture.failEndpoint = $endpoint
        Assert-Fails { Read-Status } 'GitHub API request failed' 'API failure is not a successful empty/pending result.'
    }
    Reset-Fixture
    $fixture.malformed = $true
    Assert-Fails { Read-Status } 'JSON' 'Malformed JSON fails explicitly.'
    foreach ($response in @('', 'null', '{"message":"partial response"}')) {
        Reset-Fixture
        $fixture.collectionResponse = $response
        Assert-Fails { Read-Status } '(Empty GitHub collection|Expected a GitHub collection array)' 'Missing or non-array collections cannot fabricate a clean/pending review.'
    }

    Reset-Fixture -Request
    $fixture.completeOnPost = $true
    $result = Send-Request
    Assert-True ($result.Submitted -and $result.ReviewId -eq 102) 'Fast completion with empty requested_reviewers is discovered immediately.'
    Assert-True ($result.AfterReviewId -eq 101 -and $null -ne $result.RequestedAt -and $result.HeadSha -eq $head) 'Request returns a resumable identity.'
    Assert-True ($fixture.postCount -eq 1 -and $fixture.sleepCount -eq 0) 'Timeout 0 performs one immediate check without waiting.'

    Reset-Fixture -Request
    $result = Send-Request
    Assert-True (-not $result.Submitted -and $fixture.postCount -eq 1 -and $fixture.sleepCount -eq 0) 'Bounded no-result check returns resume state without polling.'
    Reset-Fixture -Request
    $fixture.recordRequest = $true
    $result = Send-Request
    $recovered = Send-Request -Used $result.RequestsUsed
    Assert-True ($fixture.postCount -eq 1 -and $recovered.RequestObserved -and
        $recovered.RequestsUsed -eq 1) 'Explicit recovery for a missing automatic request is idempotent once native acceptance is observable.'
    Reset-Fixture -Request
    $fixture.completeOnSleep = $true
    $result = Send-Request 1
    Assert-True ($result.Submitted -and $fixture.sleepCount -eq 1 -and $fixture.postCount -eq 1) 'Subsequent poll also uses complete pagination.'
    Reset-Fixture -Request
    $fixture.failEndpoint = 'repos/example/PowerToys/pulls/860/requested_reviewers'
    Assert-Fails { Send-Request } 'GitHub API request failed: POST' 'POST failure is not reported as a review timeout.'
    Reset-Fixture -Request
    $fixture.failAfterPost = $true
    Assert-Fails { Send-Request } 'GitHub API request failed' 'Polling failure is not reported as a review timeout.'
    Reset-Fixture -Request
    $fixture.recordRequest = $true
    $fixture.failAfterPost = $true
    Assert-Fails { Send-Request } 'GitHub API request failed' 'Post-acceptance read failure remains an explicit recoverable error.'
    $fixture.failAfterPost = $false
    $recovered = Send-Request -Used 1
    Assert-True ($fixture.postCount -eq 1 -and $recovered.RequestObserved) 'Recovery after an accepted request and failed read does not issue another request.'
    Reset-Fixture -Request
    $fixture.moveOnPost = $true
    Assert-Fails { Send-Request } 'Fork head moved' 'Head movement during a request requires reconciliation.'

    Reset-Fixture -Request
    $missing = & (Join-Path $scripts 'Get-CopilotReviewStatus.ps1') -ForkRepo example/PowerToys -PRNumber 860 -HeadSha $head
    Assert-True ($missing.NextAction -eq 'request_copilot' -and $missing.RequestsUsed -eq 0) 'A mirror with no automatic request gets an explicit request operation.'
    $fixture.changedFiles = 501
    $fallback = Send-Request
    Assert-True ($fallback.NextAction -eq 'local_review_once' -and $fallback.CloudUnavailable -and
        $fixture.postCount -eq 0 -and $fallback.RequestsUsed -eq 0) '501 changed files selects one local pass without wasting a cloud request.'
    $fixture.changedFiles = 500
    Assert-True (-not (Read-Status).CloudUnavailable) '500 files does not invent a provider refusal.'
    $fixture.failEndpoint = 'repos/example/PowerToys/pulls/860'
    Assert-Fails { Read-Status } 'GitHub API request failed' 'Authentication/API errors are not local-fallback evidence.'
    Reset-Fixture
    $fixture.reviews = @(New-Review 101)
    $fixture.reviews[0].body = "I couldn't review this pull request because it exceeds the changed file limit."
    $status = Read-Status
    Assert-True ($status.CloudUnavailable -and $status.CloudLimitation -eq 'provider_refusal' -and
        $status.CloudLimitationEvidence.review_id -eq 101) 'Actual matching-head provider refusal with no inline comments permits the local pass.'
    Assert-True ((Send-Request -Used 1).NextAction -eq 'local_review_once' -and $fixture.postCount -eq 0) 'Refused review is not repeatedly requested.'
    $refusalBody = $fixture.reviews[0].body
    $fixture.reviews[0].body += "`n`nFinding: the shutdown callback accesses released state."
    Assert-True (-not (Read-Status).CloudUnavailable -and
        (Read-Status).NextAction -eq 'process_review') 'A refusal phrase alongside substantive body analysis is not automatic local-fallback evidence.'
    $fixture.reviews[0].body = "The old log said: $refusalBody"
    Assert-True (-not (Read-Status).CloudUnavailable) 'Quoting a provider warning does not prove that the matching review itself refused.'
    $fixture.reviews[0].body = $refusalBody
    $fixture.reviewComments = @(1..101 | ForEach-Object { @{ id = $_; body = 'Concrete finding' } })
    $status = Read-Status
    Assert-True (-not $status.CloudUnavailable -and $status.NextAction -eq 'process_review' -and
        $fixture.calls -contains 'repos/example/PowerToys/pulls/860/reviews/101/comments?per_page=100&page=2') 'A limitation warning with substantive inline findings still processes the complete review.'
    $fixture.failEndpoint = 'repos/example/PowerToys/pulls/860/reviews/101/comments?per_page=100&page=2'
    Assert-Fails { Read-Status } 'GitHub API request failed' 'Unavailable later comment pages cannot certify empty provider refusal.'
    Reset-Fixture -Request
    $capped = & (Join-Path $scripts 'Get-CopilotReviewStatus.ps1') -ForkRepo example/PowerToys `
        -PRNumber 860 -HeadSha $head -RequestsUsed 3 -RequestedAt ([datetimeoffset]::UtcNow.AddMinutes(-11))
    Assert-True ($capped.NextAction -eq 'finalize_review_limit' -and -not $capped.Submitted) 'Exhausted no-analysis requests finish without claiming a clean review.'
    Reset-Fixture
    $count = & (Join-Path $scripts 'Get-UnresolvedCopilotThreads.ps1') -ForkOwner example -PRNumber 860
    Assert-True ($count -eq 1) 'Unresolved Copilot thread beyond 100 is counted; other bots are not Copilot.'
    $fixture.renamedThreadAuthor = $true
    $count = & (Join-Path $scripts 'Get-UnresolvedCopilotThreads.ps1') -ForkOwner example -PRNumber 860
    Assert-True ($count -eq 1) 'GraphQL bot identity preserves unresolved threads under the current Copilot login.'
    $fixture.threadFailure = $true
    Assert-Fails { & (Join-Path $scripts 'Get-UnresolvedCopilotThreads.ps1') -ForkOwner example -PRNumber 860 } 'Cannot read review threads' 'Thread page failure must not look like zero unresolved threads.'
    $fixture.threadFailure = $false
    $fixture.threadStalledCursor = $true
    Assert-Fails { & (Join-Path $scripts 'Get-UnresolvedCopilotThreads.ps1') -ForkOwner example -PRNumber 860 } 'pagination did not advance' 'Repeated thread cursor fails instead of looping.'
} finally {
    $global:LASTEXITCODE = $savedExitCode
}
Write-Host "Copilot review discovery tests passed ($script:assertions assertions)."
