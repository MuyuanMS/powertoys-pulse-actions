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
    [string]$AssessmentQueueJsonPath,
    [ValidateRange(1, 8)][int]$MaxConcurrency = 6,
    [ValidateRange(1, 8)][int]$MaxAssessmentConcurrency = 2,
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
    if (-not $PSBoundParameters.ContainsKey('MaxAssessmentConcurrency') -and
        $null -ne $runPlan.policy.max_assessment_concurrency) {
        $MaxAssessmentConcurrency = [int]$runPlan.policy.max_assessment_concurrency
    }
    $queue = [pscustomobject]@{
        assessment_prs = @(@($runPlan.selected_assessments) + @($runPlan.waiting_assessments) |
            Where-Object { $null -ne $_ })
        stale_prs = @(@($runPlan.selected_prs) + @($runPlan.waiting_prs) |
            Where-Object { $null -ne $_ } | ForEach-Object {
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
if ($ledger.active -eq $false -or $ledger.status -eq 'cancelled_by_operator') {
    throw 'The drain is cancelled; explicit operator restart is required.'
}
if ($AssessmentQueueJsonPath) {
    $assessmentQueue = Get-Content -LiteralPath $AssessmentQueueJsonPath -Raw | ConvertFrom-Json -DateKind String
    $assessmentPrs = @($assessmentQueue.stale_prs)
} else {
    $assessmentPrs = @($queue.assessment_prs | Where-Object { $null -ne $_ })
}
$assessmentPrs += @($queue.stale_prs | Where-Object {
    $_.work_type -in @('readiness_only', 'readiness_preflight') -and $_.number -notin $assessmentPrs.number
})
$reviewPrs = @($queue.stale_prs | Where-Object work_type -ne 'readiness_only')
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
    if ($row.worker_status -eq 'running' -and $row.phase -ne 'waiting_copilot') {
        if (-not $row.worker_id -or $runningIds.ContainsKey([string]$row.worker_id)) {
            throw "Missing or multiply assigned running worker_id for PR $number."
        }
        $runningIds[[string]$row.worker_id] = $number
    }
}
if ($runningIds.Count -gt $MaxConcurrency) {
    throw "Running workers exceed concurrency cap: $($runningIds.Count) > $MaxConcurrency."
}
foreach ($pr in $assessmentPrs) {
    if ($pr.number -notin $reviewPrs.number -and
        $states[[int]$pr.number].phase -in @('waiting_copilot', 'reviewing_findings', 'finalizing')) {
        $reviewPrs += $pr
    }
}

$runnable = [Collections.Generic.List[object]]::new()
$checks = [Collections.Generic.List[object]]::new()
$waits = [Collections.Generic.List[object]]::new()
$exceptions = [Collections.Generic.List[object]]::new()
$completedNoAction = [Collections.Generic.List[object]]::new()
$seen = @{}
:prLoop foreach ($pr in $reviewPrs) {
    $number = [int]$pr.number
    if ($number -le 0 -or $seen.ContainsKey($number) -or
        [string]$pr.live_head_sha -notmatch '^[a-fA-F0-9]{40}$') {
        throw "Invalid, duplicate or unpinned queue PR: $number"
    }
    $seen[$number] = $true
    $row = $states[$number]
    if ($row -and $row.worker_status -eq 'running' -and $row.phase -ne 'waiting_copilot') { continue }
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
    } elseif (-not $pendingValidation -and $row.review.cloud_unavailable -eq $true -and
        $row.review.head_matches -eq $true -and $row.review.checked_at -and
        ($row.review.cloud_limitation -eq 'changed_file_limit' -or
            ($row.review.cloud_limitation -eq 'provider_refusal' -and
                $row.review.cloud_limitation_evidence.review_id -gt 0 -and
                $row.review.cloud_limitation_evidence.body_sha256 -cmatch '^[a-f0-9]{64}$' -and
                $row.review.cloud_limitation_evidence.url))) {
        $action = if ($row.local_review.completed -eq $true -and
            [string]$row.local_review.head_sha -ceq [string]$pr.live_head_sha) { 'finalize_artifact' } else { 'local_review_once' }
        $rank = 0
    } elseif ($row.operator_exception -and -not $pendingValidation -and
        $row.phase -notin @('waiting_copilot', 'reviewing_findings', 'finalizing') -and
        $row.review.request_pending -ne $true -and
        $row.operator_exception.lane -notin @('assessment', 'validation', 'publication', 'delivery')) {
        $exception = $row.operator_exception
        $verifiedAt = [datetimeoffset]::MinValue
        $coveredActivity = [datetimeoffset]::MinValue
        $liveActivity = [datetimeoffset]::MinValue
        $legacyLimit = $exception.category -in @('external', 'review_policy', 'review_limit', 'cloud_unavailable') -and
            [string]$exception.detail -match '(?i)(?:provider|copilot|cloud).{0,100}(?:file[ -]?(?:count|limit)|too many files|500 files)|(?:three|3)[ -]?(?:request|iteration).{0,40}(?:cap|limit)|review[ _-]limit'
        if ($legacyLimit) {
            # Old text is a reason to re-read provider state, not permission to claim fallback or clean completion.
            $action = 'reconcile_resume'
            $rank = 0
        } elseif ($exception.lane -eq 'review' -and
            [string]$exception.head_sha -eq [string]$pr.live_head_sha -and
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
        if (-not $legacyLimit) {
            $action = 'revalidate_operator_exception'
            $rank = 2
        }
    } elseif ($pendingValidation -and $row.phase -notin @(
        'waiting_copilot', 'reviewing_findings', 'finalizing'
    )) {
        $action = 'validate'
        $rank = 1
        $needsBuild = $row.validation.requires_build_slot -ne $false
    } elseif ([string]$pr.work_type -eq 'context_revalidation' -and
        (-not $row -or $row.phase -notin @(
            'waiting_copilot', 'reviewing_findings', 'building', 'finalizing'
        ))) {
        $action = 'revalidate_context'
        $rank = 2
    } elseif ($row) {
        switch ([string]$row.phase) {
            'waiting_copilot' {
                if ($row.review.head_matches -eq $false) {
                    $action = 'reconcile_fork_head'
                    $rank = 1
                } elseif ($row.review.cloud_unavailable -eq $true -and
                    ($row.review.cloud_limitation -eq 'changed_file_limit' -or
                        ($row.review.cloud_limitation -eq 'provider_refusal' -and
                            $row.review.cloud_limitation_evidence.review_id -gt 0 -and
                            $row.review.cloud_limitation_evidence.body_sha256 -cmatch '^[a-f0-9]{64}$' -and
                            $row.review.cloud_limitation_evidence.url)) -and
                    $row.review.head_matches -eq $true -and $row.review.checked_at) {
                    $action = if ($row.local_review.completed -eq $true -and
                        [string]$row.local_review.head_sha -ceq [string]$pr.live_head_sha) {
                        'finalize_artifact'
                    } else { 'local_review_once' }
                    $rank = 0
                } elseif ($row.review.submitted -eq $true) {
                    $action = 'process_review'
                    $rank = 1
                } elseif ([int]$row.round -ge 3 -and
                    $row.review.next_action -eq 'finalize_review_limit' -and
                    $row.review.head_matches -eq $true -and $row.review.checked_at) {
                    $action = 'finalize_review_limit'
                    $rank = 0
                } elseif ([int]$row.round -ge 3 -and
                    $row.request.requested_at -and
                    [datetimeoffset]$row.request.requested_at -le $Now.AddMinutes(-10)) {
                    $action = 'finalize_review_limit'
                    $rank = 0
                } elseif ($row.review.next_action -eq 'request_copilot' -and
                    $row.review.head_matches -eq $true -and $row.review.checked_at -and
                    [int]$row.round -lt 3) {
                    $action = 'request_copilot'
                    $rank = 1
                } elseif (-not $row.request -or -not $row.request.head_sha -or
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
            'local_review' {
                $action = if ($row.local_review.completed -eq $true -and
                    [string]$row.local_review.head_sha -ceq [string]$pr.live_head_sha) {
                    'finalize_artifact'
                } else { 'local_review_once' }
                $rank = 1
            }
            'reviewing_findings' { $action = 'process_review'; $rank = 1 }
            'building' { $action = 'validate'; $rank = 1; $needsBuild = $row.validation.requires_build_slot -ne $false }
            'finalizing' { $action = 'finalize_artifact'; $rank = 0 }
            'blocked' {
                if ([int]$row.round -ge 3 -and $row.blocker.category -eq 'review_limit') {
                    $action = 'finalize_review_limit'
                    $rank = 0
                } elseif (-not $row.blocker.detail -or -not $row.blocker.remediation) {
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
        if ($row.architecture -and ($row.review.submitted -eq $true -or $row.review.substantive -eq $true) -and $action -in @(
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
        $_.holds_build_slot -eq $true -or (
            $_.phase -in @('building', 'needs_validation', 'waiting_validation') -and
            $_.validation.requires_build_slot -ne $false
        )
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
$assessmentAssignments = [Collections.Generic.List[object]]::new()
$assessmentRunning = @($ledger.prs | Where-Object { $_.assessment.worker_status -eq 'running' })
if ($assessmentRunning.Count -gt $MaxAssessmentConcurrency) {
    throw 'Running assessment workers exceed MaxAssessmentConcurrency.'
}
$assessmentIds = @{}
foreach ($row in $assessmentRunning) {
    $id = [string]$row.assessment.worker_id
    if (-not $id -or $assessmentIds.ContainsKey($id) -or $runningIds.ContainsKey($id)) {
        throw 'Missing or multiply assigned assessment worker_id.'
    }
    $assessmentIds[$id] = $true
}
$assessmentSeen = @{}
$assessmentWaits = [Collections.Generic.List[object]]::new()
$assessmentUnavailable = [Collections.Generic.List[int]]::new()
foreach ($pr in $assessmentPrs) {
    $number = [int]$pr.number
    if ($number -le 0 -or $assessmentSeen.ContainsKey($number) -or
        [string]$pr.live_head_sha -notmatch '^[a-fA-F0-9]{40}$') {
        throw "Invalid, duplicate or unpinned assessment PR: $number"
    }
    $assessmentSeen[$number] = $true
    $assessment = $states[$number].assessment
    if ($assessment.worker_status -eq 'running') {
        $assessmentUnavailable.Add($number)
        continue
    }
    if ($assessment.head_sha -eq $pr.live_head_sha -and
        $assessment.source_updated_at -eq $pr.updated_at -and
        $assessment.phase -eq 'finalizing' -and $assessment.result_path) {
        $checks.Add([pscustomobject]@{
            number = $number; action = 'publish_assessment'; result_path = $assessment.result_path
        })
        $assessmentUnavailable.Add($number)
        continue
    }
    if ($assessment.head_sha -eq $pr.live_head_sha -and
        $assessment.source_updated_at -eq $pr.updated_at -and
        $assessment.phase -eq 'waiting' -and $assessment.blocker.category -eq 'external' -and
        $assessment.blocker.detail -and $assessment.blocker.remediation -and
        @($assessment.blocker.evidence | Where-Object { $_ }).Count -gt 0 -and $assessment.retry_after -and
        [datetimeoffset]$assessment.retry_after -gt $Now) {
        $assessmentWaits.Add([pscustomobject]@{
            number = $number; reason = 'assessment_retry_not_due'
            next_check_at = $assessment.retry_after
        })
        $assessmentUnavailable.Add($number)
        continue
    }
    if ($assessmentAssignments.Count -lt ($MaxAssessmentConcurrency - $assessmentRunning.Count)) {
        $assessmentAssignments.Add([pscustomobject]@{
            number = $number; head_sha = [string]$pr.live_head_sha
            source_updated_at = [string]$pr.updated_at; action = 'assess_readiness'
            lane = 'assessment'; needs_build_slot = $false
        })
    }
}
$coordinatorActions = @($checks.ToArray())
if ($BuildOwnerNumber -gt 0 -and $runningIds.Count -eq 0) {
    $coordinatorActions += [pscustomobject]@{
        number = $BuildOwnerNumber
        action = 'reconcile_build_owner'
    }
}
$nextCheck = @(@($waits.ToArray()) + @($assessmentWaits.ToArray()) | Where-Object { $_.next_check_at } |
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
    running_numbers = @($runningIds.Values)
    available_slots = $slots
    runnable_count = $runnable.Count
    assignments = $assignments.ToArray()
    assessment_assignments = $assessmentAssignments.ToArray()
    assessment_count = $assessmentSeen.Count
    assessment_running_count = $assessmentRunning.Count
    assessment_available_slots = $MaxAssessmentConcurrency - $assessmentRunning.Count
    assessment_waits = $assessmentWaits.ToArray()
    assessment_unavailable_numbers = $assessmentUnavailable.ToArray()
    coordinator_actions = $coordinatorActions
    waits = $waits.ToArray()
    shared_waits = $sharedWaits
    operator_exceptions = $exceptions.ToArray()
    operator_exception_count = $exceptions.Count
    completed_no_action_assessments = $completedNoAction.ToArray()
    completed_no_action_count = $completedNoAction.Count
    parked_pr_count = $parkedCount
    next_check_at = if ($nextCheck.Count) { $nextCheck[0].next_check_at } else { $null }
    complete = $seen.Count -eq 0 -and $assessmentSeen.Count -eq 0 -and
        $assessmentRunning.Count -eq 0 -and $runningIds.Count -eq 0 -and $BuildOwnerNumber -eq 0 -and $parkedCount -eq 0
    exhausted_with_exceptions = $exceptions.Count -gt 0 -and
        $seen.Count -eq ($exceptions.Count + $completedNoAction.Count) -and
        $runningIds.Count -eq 0 -and $BuildOwnerNumber -eq 0 -and
        $assessmentSeen.Count -eq 0 -and $assessmentRunning.Count -eq 0
}
if ($AsJson) { $plan | ConvertTo-Json -Depth 12 } else { $plan }
