<#
.SYNOPSIS
    Select bounded or drain-mode work from the exhaustive dashboard inventory.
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
    [int]$PrBatchSize = $(if ($env:POWERTOYS_PR_REVIEW_BATCH_SIZE) {
        [int]$env:POWERTOYS_PR_REVIEW_BATCH_SIZE
    } elseif ($env:POWERTOYS_DASHBOARD_DRAIN_QUEUE -eq '1') {
        [int]::MaxValue
    } else {
        16
    }),
    [ValidateRange(1, 2147483647)]
    [int]$IssueBatchSize = $(if ($env:POWERTOYS_ISSUE_REVALIDATION_BATCH_SIZE) {
        [int]$env:POWERTOYS_ISSUE_REVALIDATION_BATCH_SIZE
    } elseif ($env:POWERTOYS_DASHBOARD_DRAIN_QUEUE -eq '1') {
        [int]::MaxValue
    } else {
        75
    }),
    [ValidateRange(0, 2147483647)]
    [int]$OldIssueReserve = $(if ($env:POWERTOYS_OLD_ISSUE_RESERVE) {
        [int]$env:POWERTOYS_OLD_ISSUE_RESERVE
    } elseif ($env:POWERTOYS_DASHBOARD_DRAIN_QUEUE -eq '1') {
        0
    } else {
        15
    }),
    [ValidateRange(0, 100)]
    [int]$SpareIssuesPerUnusedPrSlot = $(if ($env:POWERTOYS_SPARE_ISSUES_PER_UNUSED_PR_SLOT) {
        [int]$env:POWERTOYS_SPARE_ISSUES_PER_UNUSED_PR_SLOT
    } else {
        4
    }),
    [ValidateRange(1, 8)]
    [int]$MaxConcurrency = $(if ($env:POWERTOYS_PR_REVIEW_CONCURRENCY) {
        [int]$env:POWERTOYS_PR_REVIEW_CONCURRENCY
    } else { 3 }),
    [ValidateRange(0, 90)]
    [int]$RunBudgetMinutes = $(if ($env:POWERTOYS_DASHBOARD_RUN_BUDGET_MINUTES) {
        [int]$env:POWERTOYS_DASHBOARD_RUN_BUDGET_MINUTES
    } else { 50 }),
    [int[]]$PrNumbers,
    [int[]]$IssueNumbers,
    [switch]$DrainQueue,
    [string]$CandidatesJsonPath,
    [string]$StateJsonPath,
    [ValidateRange(1, 8)][int]$MaxAssessmentConcurrency = 2,
    [switch]$AsJson
)

$ErrorActionPreference = 'Stop'
$Dashboard = (Resolve-Path $Dashboard).Path
$isDrainMode = $DrainQueue -or $env:POWERTOYS_DASHBOARD_DRAIN_QUEUE -eq '1'
if ($isDrainMode) {
    if (-not $PSBoundParameters.ContainsKey('PrBatchSize') -and -not $env:POWERTOYS_PR_REVIEW_BATCH_SIZE) {
        $PrBatchSize = [int]::MaxValue
    }
    if (-not $PSBoundParameters.ContainsKey('IssueBatchSize') -and -not $env:POWERTOYS_ISSUE_REVALIDATION_BATCH_SIZE) {
        $IssueBatchSize = [int]::MaxValue
    }
    if (-not $PSBoundParameters.ContainsKey('MaxConcurrency') -and -not $env:POWERTOYS_PR_REVIEW_CONCURRENCY) {
        $MaxConcurrency = 6
    }
    if (-not $PSBoundParameters.ContainsKey('RunBudgetMinutes') -and -not $env:POWERTOYS_DASHBOARD_RUN_BUDGET_MINUTES) {
        $RunBudgetMinutes = 0
    }
}

if ($CandidatesJsonPath) {
    $inventory = Get-Content (Resolve-Path $CandidatesJsonPath) -Raw | ConvertFrom-Json -DateKind String
} else {
    $raw = & pwsh -NoProfile -File (Join-Path $PSScriptRoot 'Get-DashboardUpdateCandidates.ps1') `
        -Dashboard $Dashboard -Upstream $Upstream -AsJson
    if ($LASTEXITCODE -ne 0) {
        throw "Dashboard update candidate discovery failed with exit code $LASTEXITCODE."
    }
    $inventory = ($raw -join "`n") | ConvertFrom-Json -DateKind String
}

$prCandidates = @(
    @($inventory.prs | Where-Object {
        $_.classification -in @('full_review', 'context_revalidation') -and
        ($PrNumbers.Count -eq 0 -or [int]$_.number -in $PrNumbers)
    }) |
        Sort-Object `
            @{ Expression = {
                if (@($_.reasons) -contains 'new_commits_since_proposed_review' -or
                    @($_.reasons) -contains 'new_commits_since_artifact_head') { 0 }
                elseif (@($_.reasons) -contains 'new_discussion_on_reviewed_head' -or
                    @($_.reasons) -contains 'new_activity_after_author_wait' -or
                    @($_.reasons) -contains 'new_activity_after_blocker') { 1 }
                elseif (@($_.reasons) -contains 'missing_artifact' -or
                    ($_.classification -eq 'full_review' -and -not $_.reasons)) { 2 }
                elseif (@($_.reasons) -contains 'refresh_live_volume') { 4 }
                else { 3 }
            } }, `
            @{ Expression = {
                if ($_.live_updated_at) { [datetime]$_.live_updated_at } else { [datetime]::MinValue }
            }; Descending = $true }, `
            number
)
$issueCandidates = @(
    @($inventory.issues | Where-Object {
        $_.classification -eq 'issue_revalidation' -and
        ($IssueNumbers.Count -eq 0 -or [int]$_.number -in $IssueNumbers)
    }) |
        Sort-Object `
            @{ Expression = {
                if ($_.live_updated_at) { [datetime]$_.live_updated_at } else { [datetime]::MinValue }
            }; Descending = $true }, `
            number
)

$assessmentCandidates = @($inventory.prs | Where-Object {
    ($_.assessment_required -eq $true -or $_.classification -eq 'readiness_only') -and
    $_.classification -ne 'excluded' -and
    ($PrNumbers.Count -eq 0 -or [int]$_.number -in $PrNumbers)
} | Sort-Object @{ Expression = { if ($_.assessment_reason -eq 'refresh_live_volume') { 1 } else { 0 } } },
    @{ Expression = { $_.live_updated_at }; Descending = $true }, number |
    ForEach-Object {
        [pscustomobject]@{
            number = $_.number; live_head_sha = $_.live_head_sha; updated_at = $_.live_updated_at
            work_type = if ($_.assessment_work_type) { $_.assessment_work_type } else { 'readiness_only' }
            reason = $_.assessment_reason
        }
    })
$parkedPrs = @()
$waitingPrs = @()
$waitingAssessments = @()
if ($StateJsonPath -and $PrNumbers.Count -eq 0) {
    $queue = @{ stale_prs = @($prCandidates | ForEach-Object {
        @{
            number = $_.number; live_head_sha = $_.live_head_sha
            updated_at = $_.live_updated_at; work_type = $_.classification
        }
    }); assessment_prs = $assessmentCandidates }
    $reconciled = & (Join-Path $PSScriptRoot 'Get-PrReviewDispatchPlan.ps1') `
        -QueueInput $queue -StateJsonPath $StateJsonPath -MaxConcurrency $MaxConcurrency `
        -MaxAssessmentConcurrency $MaxAssessmentConcurrency
    $parkedNumbers = @($reconciled.operator_exceptions.number) + @($reconciled.completed_no_action_assessments.number)
    $parkedPrs = @($prCandidates | Where-Object { $_.number -in $parkedNumbers })
    $waitingNumbers = @($reconciled.running_numbers) + @($reconciled.waits.number) + @($reconciled.coordinator_actions |
        Where-Object action -eq 'check_saved_review' | ForEach-Object number)
    $waitingPrs = @($prCandidates | Where-Object { $_.number -in $waitingNumbers -and $_.number -notin $parkedNumbers })
    $waitingAssessments = @($assessmentCandidates | Where-Object number -In $reconciled.assessment_unavailable_numbers)
}
$actionablePrs = @($prCandidates | Where-Object { $_.number -notin $parkedPrs.number -and $_.number -notin $waitingPrs.number })
$selectedPrs = @($actionablePrs | Select-Object -First $PrBatchSize)
$deferredPrs = @($actionablePrs | Select-Object -Skip $PrBatchSize)
$actionableAssessments = @($assessmentCandidates | Where-Object number -NotIn $waitingAssessments.number)
$selectedAssessments = @($actionableAssessments | Select-Object -First $PrBatchSize)
$deferredAssessments = @($actionableAssessments | Select-Object -Skip $PrBatchSize)
$unusedPrSlots = if ($isDrainMode -or $PrBatchSize -eq [int]::MaxValue) {
    0
} else {
    [math]::Max(0, $PrBatchSize - $selectedPrs.Count)
}
$effectiveIssueBatchSize = if ($isDrainMode -or $IssueBatchSize -eq [int]::MaxValue) {
    [int]::MaxValue
} else {
    $IssueBatchSize + ($unusedPrSlots * $SpareIssuesPerUnusedPrSlot)
}
$oldIssueCount = if ($IssueNumbers.Count -gt 0 -or $isDrainMode) {
    0
} else {
    [math]::Min($OldIssueReserve, $effectiveIssueBatchSize)
}
$oldIssues = @(
    $issueCandidates |
        Sort-Object `
            @{ Expression = {
                if ($_.live_updated_at) { [datetime]$_.live_updated_at } else { [datetime]::MinValue }
            } }, `
            number |
        Select-Object -First $oldIssueCount
)
$oldIssueNumbers = @($oldIssues | ForEach-Object { [int]$_.number })
$newestIssues = @(
    $issueCandidates |
        Where-Object { [int]$_.number -notin $oldIssueNumbers } |
        Select-Object -First ([math]::Max(0, $effectiveIssueBatchSize - $oldIssues.Count))
)
$selectedIssues = @($newestIssues) + @($oldIssues)
$selectedIssueNumbers = @($selectedIssues | ForEach-Object { [int]$_.number })
$deferredIssues = @($issueCandidates | Where-Object {
    [int]$_.number -notin $selectedIssueNumbers
})

$plannedAt = [datetimeoffset]::UtcNow
$plan = [pscustomobject]@{
    planned_at = $plannedAt.ToString('o')
    deadline_utc = if ($RunBudgetMinutes -gt 0) { $plannedAt.AddMinutes($RunBudgetMinutes).ToString('o') } else { $null }
    stop_new_work_after_utc = if ($RunBudgetMinutes -gt 0) {
        $plannedAt.AddMinutes([math]::Max(0, $RunBudgetMinutes - 10)).ToString('o')
    } else { $null }
    upstream = $Upstream
    dashboard = $Dashboard
    policy = [pscustomobject]@{
        drain_mode = $isDrainMode
        max_concurrency = $MaxConcurrency
        max_assessment_concurrency = $MaxAssessmentConcurrency
        run_budget_minutes = $RunBudgetMinutes
        pr_batch_size = $PrBatchSize
        issue_batch_size = $IssueBatchSize
        effective_issue_batch_size = $effectiveIssueBatchSize
        old_issue_reserve = $OldIssueReserve
        selected_old_issue_count = $oldIssues.Count
        unused_pr_slots = $unusedPrSlots
        spare_issues_per_unused_pr_slot = $SpareIssuesPerUnusedPrSlot
        explicit_pr_numbers = @($PrNumbers)
        explicit_issue_numbers = @($IssueNumbers)
    }
    inventory_summary = $inventory.summary
    selected_pr_count = $selectedPrs.Count
    deferred_pr_count = $deferredPrs.Count
    parked_pr_count = $parkedPrs.Count
    parked_prs = $parkedPrs
    waiting_prs = $waitingPrs
    waiting_pr_count = $waitingPrs.Count
    selected_issue_count = $selectedIssues.Count
    deferred_issue_count = $deferredIssues.Count
    selected_prs = $selectedPrs
    deferred_prs = $deferredPrs
    selected_assessments = $selectedAssessments
    waiting_assessments = $waitingAssessments
    deferred_assessments = $deferredAssessments
    selected_assessment_count = $selectedAssessments.Count
    deferred_assessment_count = $deferredAssessments.Count
    selected_issues = $selectedIssues
    deferred_issues = $deferredIssues
}

if ($AsJson) {
    $plan | ConvertTo-Json -Depth 10
} else {
    Write-Host "Dashboard update plan: PRs selected=$($selectedPrs.Count) deferred=$($deferredPrs.Count); issues selected=$($selectedIssues.Count) deferred=$($deferredIssues.Count)"
    $selectedPrs | Format-Table number, classification, artifact_stage, title -AutoSize
    $selectedIssues | Format-Table number, classification, artifact_stage, title -AutoSize
}
