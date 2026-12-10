<#
.SYNOPSIS
    Plan the next drain actions from a scoped stale queue and private worker ledger.
.DESCRIPTION
    Read-only and offline: does not start agents, access GitHub, or acquire locks.
    Idle workers never occupy slots. The coordinator executes returned actions,
    persists their results, and calls this planner after each completion.
    Accepts either a stale queue or selected_prs from the dashboard/PR run
    planners, so normal updates and drains use the same worker transitions.
#>
[CmdletBinding(DefaultParameterSetName = 'Queue')]
param(
    [Parameter(Mandatory, ParameterSetName = 'Queue')][string]$QueueJsonPath,
    [Parameter(Mandatory, ParameterSetName = 'QueueInput')][object]$QueueInput,
    [Parameter(Mandatory, ParameterSetName = 'RunPlan')][string]$RunPlanJsonPath,
    [Parameter(Mandatory)][string]$StateJsonPath,
    [ValidateRange(1, 8)][int]$MaxConcurrency = 6,
    [ValidateRange(0, 2147483647)][int]$BuildOwnerNumber = 0,
    [ValidateRange(30, 600)][int]$PollSeconds = 120,
    [datetimeoffset]$Now = [datetimeoffset]::UtcNow,
    [switch]$AsJson
)

$ErrorActionPreference = 'Stop'
$parkedCount = 0
if ($PSCmdlet.ParameterSetName -eq 'RunPlan') {
    $runPlan = Get-Content -LiteralPath $RunPlanJsonPath -Raw | ConvertFrom-Json -DateKind String
    if ($null -eq $runPlan.selected_prs) {
        throw 'Expected selected_prs in the saved run plan, including an empty array.'
    }
    $parkedCount = @($runPlan.parked_prs | Where-Object { $null -ne $_ }).Count
    if (-not $PSBoundParameters.ContainsKey('MaxConcurrency') -and
        $null -ne $runPlan.policy.max_concurrency) {
        $MaxConcurrency = [int]$runPlan.policy.max_concurrency
    }
    $queue = [pscustomobject]@{
        stale_prs = @($runPlan.selected_prs | ForEach-Object {
            [pscustomobject]@{
                number = $_.number
                live_head_sha = $_.live_head_sha
                updated_at = if ($_.live_updated_at) { $_.live_updated_at } else { $_.updated_at }
                work_type = if ($_.classification) { $_.classification } else { $_.work_type }
            }
        })
    }
} elseif ($PSCmdlet.ParameterSetName -eq 'QueueInput') {
    $queue = $QueueInput
} else {
    $queue = Get-Content -LiteralPath $QueueJsonPath -Raw | ConvertFrom-Json -DateKind String
}
$ledger = Get-Content -LiteralPath $StateJsonPath -Raw | ConvertFrom-Json -DateKind String
if (-not $PSBoundParameters.ContainsKey('BuildOwnerNumber') -and $null -ne $ledger.build_owner_number) {
    $savedOwner = 0
    if (-not [int]::TryParse([string]$ledger.build_owner_number, [ref]$savedOwner) -or $savedOwner -lt 0) {
        throw 'Expected a nonnegative PR number in build_owner_number; worker/lease IDs are not PR numbers.'
    }
    $BuildOwnerNumber = $savedOwner
}
if ($null -eq $queue.stale_prs -or $null -eq $ledger.prs) {
    throw 'Expected stale_prs in queue and prs in private ledger, including empty arrays.'
}
$states = @{}
$runningIds = @{}
foreach ($row in @($ledger.prs)) {
    $number = [int]$row.number
    if ($number -le 0 -or $states.ContainsKey($number)) {
        throw "Invalid or duplicate PR in private ledger: $number"
    }
    if ([string]$row.worker_status -notin @('running', 'idle', 'none')) {
        throw "Invalid worker_status for PR $number; expected running, idle or none."
    }
    if ($row.architecture -and [string]$row.architecture.status -notin @(
        'pending', 'cleared', 'changes_required', 'insufficient_evidence'
    )) {
        throw "Invalid architecture status for PR $number; reconcile the private assessment."
    }
    $states[$number] = $row
    if ($row.worker_status -eq 'running') {
        if (-not $row.worker_id -or $runningIds.ContainsKey([string]$row.worker_id)) {
            throw "Missing or multiply assigned running worker_id for PR $number."
        }
        $runningIds[[string]$row.worker_id] = $number
    }
}
if ($runningIds.Count -gt $MaxConcurrency) {
    throw "Running workers exceed concurrency cap: $($runningIds.Count) > $MaxConcurrency."
}

$runnable = [Collections.Generic.List[object]]::new()
$checks = [Collections.Generic.List[object]]::new()
$waits = [Collections.Generic.List[object]]::new()
$exceptions = [Collections.Generic.List[object]]::new()
$completedNoAction = [Collections.Generic.List[object]]::new()
$seen = @{}
:prLoop foreach ($pr in @($queue.stale_prs)) {
    $number = [int]$pr.number
    if ($number -le 0 -or $seen.ContainsKey($number) -or
        [string]$pr.live_head_sha -notmatch '^[a-fA-F0-9]{40}$') {
        throw "Invalid, duplicate or unpinned queue PR: $number"
    }
    $seen[$number] = $true
    $row = $states[$number]
    if ($row -and $row.worker_status -eq 'running') { continue }
    $action = 'reconcile_resume'
    $rank = 3
    $needsBuild = $false
    $pendingValidation = $row -and (
        $row.phase -in @('building', 'needs_validation', 'waiting_validation') -or
        $row.compilation_pending -eq $true -or
        $row.current_run_pending_compilation -eq $true -or
        $row.needs_build_slot -eq $true
    )
    if ($row -and [string]$row.head_sha -ne [string]$pr.live_head_sha) {
        $action = 'reconcile_updated_head'
        $rank = 1
    } elseif ($row.phase -eq 'completed_no_action' -and $row.coordinator_no_action_disposition -and
        -not $pendingValidation -and
        [string]$pr.work_type -notin @('readiness_only', 'readiness_preflight')) {
        $disposition = $row.coordinator_no_action_disposition
        $coveredActivity = [datetimeoffset]::MinValue
        $liveActivity = [datetimeoffset]::MinValue
        if ($disposition.number -eq $number -and
            [string]$disposition.head_sha -eq [string]$pr.live_head_sha -and
            $disposition.assessment_complete -eq $true -and
            $row.review.request_pending -ne $true -and
            $disposition.outcome -eq 'no_supported_author_change' -and
            $disposition.clean_review -eq $false -and $disposition.approval -eq $false -and
            -not [string]::IsNullOrWhiteSpace([string]$disposition.assessment_evidence) -and
            -not [string]::IsNullOrWhiteSpace([string]$disposition.artifact_delivery_receipt) -and
            [datetimeoffset]::TryParse([string]$disposition.source_updated_at, [ref]$coveredActivity) -and
            [datetimeoffset]::TryParse([string]$pr.updated_at, [ref]$liveActivity) -and
            $coveredActivity -eq $liveActivity) {
            $completedNoAction.Add([pscustomobject]@{ number = $number; disposition = $disposition })
            continue
        }
        $action = 'revalidate_context'
        $rank = 2
    } elseif ($row.operator_exception) {
        $exception = $row.operator_exception
        $verifiedAt = [datetimeoffset]::MinValue
        $coveredActivity = [datetimeoffset]::MinValue
        $liveActivity = [datetimeoffset]::MinValue
        if ([string]$exception.head_sha -eq [string]$pr.live_head_sha -and
            $exception.category -in @('external', 'review_policy') -and
            -not [string]::IsNullOrWhiteSpace([string]$exception.detail) -and
            -not [string]::IsNullOrWhiteSpace([string]$exception.remediation) -and
            @($exception.evidence | Where-Object {
                -not [string]::IsNullOrWhiteSpace([string]$_)
            }).Count -gt 0 -and
            [datetimeoffset]::TryParse([string]$exception.verified_at, [ref]$verifiedAt) -and
            $verifiedAt -le $Now -and
            [datetimeoffset]::TryParse([string]$exception.source_updated_at, [ref]$coveredActivity) -and
            [datetimeoffset]::TryParse([string]$pr.updated_at, [ref]$liveActivity) -and
            $coveredActivity -eq $liveActivity) {
            $exceptions.Add([pscustomobject]@{ number = $number; exception = $exception })
            continue
        }
        $action = 'revalidate_operator_exception'
        $rank = 2
    } elseif ([string]$pr.work_type -in @('readiness_only', 'readiness_preflight') -and
        $row.review.request_pending -ne $true -and
        (-not $row -or $row.phase -notin @(
            'waiting_copilot', 'reviewing_findings', 'finalizing'
        ))) {
        $action = 'assess_readiness'
        $rank = 2
    } elseif ($pendingValidation -and $row.phase -notin @(
        'waiting_copilot', 'reviewing_findings', 'finalizing'
    )) {
        $action = 'validate'
        $rank = 1
        $needsBuild = $true
    } elseif ([string]$pr.work_type -eq 'context_revalidation' -and
        (-not $row -or $row.phase -notin @(
            'waiting_copilot', 'reviewing_findings', 'building', 'finalizing'
        ))) {
        $action = 'revalidate_context'
        $rank = 2
    } elseif ($row) {
        switch ([string]$row.phase) {
            'waiting_copilot' {
                if (-not $row.request -or -not $row.request.head_sha -or
                    -not $row.request.requested_at -or -not $row.request.fork_pr -or
                    -not $row.request.fork_repo) {
                    $action = 'recover_request_identity'
                } elseif ($row.review.head_matches -eq $false) {
                    $action = 'reconcile_fork_head'
                    $rank = 1
                } elseif ($row.review.submitted -eq $true) {
                    $action = 'process_review'
                    $rank = 1
                } else {
                    $due = if ($row.review.checked_at) {
                        ([datetimeoffset]$row.review.checked_at).AddSeconds($PollSeconds)
                    } else { $Now }
                    $alreadyDiagnosed = $row.review.diagnosed_request_at -and
                        [datetimeoffset]$row.review.diagnosed_request_at -eq
                            [datetimeoffset]$row.request.requested_at
                    if ($due -gt $Now -and -not $alreadyDiagnosed -and
                        [datetimeoffset]$row.request.requested_at -le $Now.AddMinutes(-10)) {
                        $action = 'diagnose_cloud_wait'
                        $rank = 2
                        break
                    }
                    if ($due -le $Now) {
                        $checks.Add([pscustomobject]@{
                            number = $number
                            action = 'check_saved_review'
                            request = $row.request
                        })
                    } else {
                        $waits.Add([pscustomobject]@{
                            number = $number
                            reason = 'cloud_poll_not_due'
                            next_check_at = $due.ToUniversalTime().ToString('o')
                        })
                    }
                    continue prLoop
                }
            }
            'reviewing_findings' { $action = 'process_review'; $rank = 1 }
            'building' { $action = 'validate'; $rank = 1; $needsBuild = $true }
            'finalizing' { $action = 'finalize_artifact'; $rank = 0 }
            'blocked' {
                if (-not $row.blocker.detail -or -not $row.blocker.remediation) {
                    $action = 'repair_blocker_evidence'
                } elseif ($row.blocker.external -eq $true) {
                    $action = 'publish_terminal_blocker'
                    $rank = 0
                } else {
                    $action = 'repair_local_prerequisite'
                    $rank = 1
                }
            }
        }
        if ([int]$row.round -ge 3 -and $action -in @(
            'reconcile_resume', 'reconcile_missing_review'
        )) {
            $action = 'finalize_review_limit'
            $rank = 0
            $needsBuild = $false
        }
        if ($row.architecture -and $action -in @(
            'process_review', 'reconcile_resume', 'reconcile_missing_review',
            'finalize_review_limit'
        )) {
            if ([string]$row.architecture.head_sha -ne [string]$pr.live_head_sha -or
                $row.architecture.status -in @('pending', 'insufficient_evidence')) {
                $action = 'investigate_architecture'
                $rank = 1
            } elseif ($row.architecture.status -eq 'changes_required') {
                $action = 'draft_architecture_review'
                $rank = 0
            }
        }
    }
    $runnable.Add([pscustomobject]@{
        number = $number
        head_sha = [string]$pr.live_head_sha
        action = $action
        next_action = if ($row) { [string]$row.next_action } else { '' }
        worker_id = if ($row) { [string]$row.worker_id } else { '' }
        rank = $rank
        needs_build_slot = $needsBuild
    })
}

$slots = $MaxConcurrency - $runningIds.Count
$assignments = [Collections.Generic.List[object]]::new()
$buildReserved = $BuildOwnerNumber -gt 0 -or @($ledger.prs | Where-Object {
    $_.worker_status -eq 'running' -and (
        $_.phase -in @('building', 'needs_validation', 'waiting_validation') -or
        $_.holds_build_slot -eq $true
    )
}).Count -gt 0
foreach ($item in @($runnable | Sort-Object rank,
    @{ Expression = { $_.needs_build_slot }; Descending = $true }, number)) {
    if ($item.needs_build_slot -and $buildReserved) {
        $waits.Add([pscustomobject]@{
            number = $item.number
            reason = 'build_slot_owned'
            next_check_at = $Now.AddSeconds($PollSeconds).ToUniversalTime().ToString('o')
        })
        continue
    }
    if ($assignments.Count -ge $slots) { continue }
    $assignments.Add($item)
    if ($item.needs_build_slot) { $buildReserved = $true }
}
$coordinatorActions = @($checks.ToArray())
if ($BuildOwnerNumber -gt 0 -and $runningIds.Count -eq 0) {
    $coordinatorActions += [pscustomobject]@{
        number = $BuildOwnerNumber
        action = 'reconcile_build_owner'
    }
}
$nextCheck = @($waits | Where-Object { $_.next_check_at } |
    Sort-Object next_check_at | Select-Object -First 1)
$buildWaits = @($waits | Where-Object reason -eq 'build_slot_owned')
$sharedWaits = @(if ($buildWaits.Count) {
    [pscustomobject]@{
        reason = 'build_slot_owned'
        build_owner_number = $BuildOwnerNumber
        affected_numbers = @($buildWaits.number)
        next_check_at = $buildWaits[0].next_check_at
    }
})
$plan = [pscustomobject]@{
    planned_at = $Now.ToUniversalTime().ToString('o')
    stale_count = $seen.Count
    running_count = $runningIds.Count
    available_slots = $slots
    runnable_count = $runnable.Count
    assignments = $assignments.ToArray()
    coordinator_actions = $coordinatorActions
    waits = $waits.ToArray()
    shared_waits = $sharedWaits
    operator_exceptions = $exceptions.ToArray()
    operator_exception_count = $exceptions.Count
    completed_no_action_assessments = $completedNoAction.ToArray()
    completed_no_action_count = $completedNoAction.Count
    parked_pr_count = $parkedCount
    next_check_at = if ($nextCheck.Count) { $nextCheck[0].next_check_at } else { $null }
    complete = $seen.Count -eq 0 -and $runningIds.Count -eq 0 -and $BuildOwnerNumber -eq 0 -and $parkedCount -eq 0
    exhausted_with_exceptions = $exceptions.Count -gt 0 -and
        $seen.Count -eq ($exceptions.Count + $completedNoAction.Count) -and
        $runningIds.Count -eq 0 -and $BuildOwnerNumber -eq 0
}
if ($AsJson) { $plan | ConvertTo-Json -Depth 12 } else { $plan }
