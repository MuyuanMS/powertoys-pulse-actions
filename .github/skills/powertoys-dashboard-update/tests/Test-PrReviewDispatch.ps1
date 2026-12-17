$ErrorActionPreference = 'Stop'
$planner = Join-Path $PSScriptRoot '..\scripts\Get-PrReviewDispatchPlan.ps1'
$root = Join-Path $PSScriptRoot "powertoys-dispatch-$([guid]::NewGuid().ToString('N'))"
New-Item -ItemType Directory -Path $root | Out-Null
$script:assertions = 0
$head = 'a' * 40
$now = [datetimeoffset]'2026-10-18T15:00:00Z'
function Assert-True([bool]$Condition, [string]$Message) {
    $script:assertions++
    if (-not $Condition) { throw "Assertion failed: $Message" }
}
function Plan($Queue, $Rows, [int]$Cap = 6, [int]$Owner = 0) {
    @{ stale_prs = @($Queue) } | ConvertTo-Json -Depth 12 |
        Set-Content (Join-Path $root 'queue.json')
    @{ prs = @($Rows) } | ConvertTo-Json -Depth 12 |
        Set-Content (Join-Path $root 'state.json')
    & $planner -QueueJsonPath (Join-Path $root 'queue.json') `
        -StateJsonPath (Join-Path $root 'state.json') -MaxConcurrency $Cap `
        -BuildOwnerNumber $Owner -Now $now
}
function Assert-Fails([scriptblock]$Action, [string]$Pattern) {
    $failure = ''
    try { & $Action | Out-Null } catch { $failure = $_.Exception.Message }
    Assert-True ($failure -match $Pattern) "Expected $Pattern, got '$failure'"
}
try {
    $dateDashboard = Join-Path $root 'date-dashboard'
    $dateItems = Join-Path $dateDashboard 'data\items'
    New-Item -ItemType Directory -Path $dateItems -Force | Out-Null
    @{
        number = 1; head_sha = $head; stage = 'awaiting_author'
        pending_author = $true; source_updated_at = $now.ToString('o')
    } | ConvertTo-Json | Set-Content (Join-Path $dateItems '1.json')
    $datePr = @{
        number = 1; title = 'Same-head author wait'; headRefOid = $head; isDraft = $false
        updatedAt = $now.ToOffset([timespan]::FromHours(8)).ToString('o'); labels = @()
    }
    $datePrPath = Join-Path $root 'date-prs.json'
    ConvertTo-Json -InputObject @($datePr) | Set-Content $datePrPath
    $staleReader = Join-Path $PSScriptRoot '..\scripts\Get-StalePrReviewQueue.ps1'
    $dateQueue = & $staleReader -Dashboard $dateDashboard -PullRequestsJsonPath $datePrPath -AsJson | ConvertFrom-Json -DateKind String
    Assert-True ($dateQueue.stale_count -eq 0) 'equivalent UTC and offset dates preserve a current author wait'
    $datePr.updatedAt = $now.AddMinutes(1).ToString('o')
    ConvertTo-Json -InputObject @($datePr) | Set-Content $datePrPath
    $dateQueue = & $staleReader -Dashboard $dateDashboard -PullRequestsJsonPath $datePrPath -AsJson | ConvertFrom-Json -DateKind String
    Assert-True ($dateQueue.stale_count -eq 1 -and
        $dateQueue.stale_prs[0].reasons -contains 'new_activity_after_author_wait') 'real newer discussion invalidates the author wait'
    $candidatePath = Join-Path $root 'candidates.json'
    @{
        prs = @(
            @{ number = 1; classification = 'full_review'; live_head_sha = $head; live_updated_at = $now.ToString('o') }
            @{ number = 2; classification = 'context_revalidation'; live_head_sha = $head; live_updated_at = $now.ToString('o') }
            @{ number = 3; classification = 'context_revalidation'; live_head_sha = $head; live_updated_at = $now.AddDays(-1).ToString('o') }
        )
        issues = @()
        summary = @{}
    } | ConvertTo-Json -Depth 6 | Set-Content $candidatePath
    $updatePlanPath = Join-Path $root 'update-plan.json'
    & (Join-Path $PSScriptRoot '..\scripts\Get-DashboardUpdateRunPlan.ps1') `
        -Dashboard $root -CandidatesJsonPath $candidatePath -PrBatchSize 2 `
        -IssueBatchSize 1 -OldIssueReserve 0 -MaxConcurrency 1 -RunBudgetMinutes 50 `
        -AsJson | Set-Content $updatePlanPath
    $savedPlan = Get-Content $updatePlanPath -Raw | ConvertFrom-Json
    Assert-True (([datetimeoffset]$savedPlan.deadline_utc -
        [datetimeoffset]$savedPlan.planned_at).TotalMinutes -eq 50) 'normal run plan records the exact configured deadline'
    Assert-True (([datetimeoffset]$savedPlan.stop_new_work_after_utc -
        [datetimeoffset]$savedPlan.planned_at).TotalMinutes -eq 40) 'worker cutoff leaves ten minutes to checkpoint and publish'
    @{ prs = @() } | ConvertTo-Json | Set-Content (Join-Path $root 'state.json')
    $inherited = & $planner -RunPlanJsonPath $updatePlanPath `
        -StateJsonPath (Join-Path $root 'state.json') -Now $now
    Assert-True ($inherited.available_slots -eq 1 -and $inherited.assignments.Count -eq 1) 'dispatcher inherits normal-plan concurrency without a second manual setting'
    $delta = & $planner -RunPlanJsonPath $updatePlanPath `
        -StateJsonPath (Join-Path $root 'state.json') -MaxConcurrency 3 -Now $now
    Assert-True ($delta.stale_count -eq 2 -and $delta.assignments.Count -eq 2) 'actual bounded update plan feeds the common dispatcher directly'
    Assert-True ($delta.assignments.number -notcontains 3) 'normal update cannot accidentally dispatch deferred PRs'
    Assert-True (@($delta.assignments | Where-Object {
        $_.number -eq 2 -and $_.action -eq 'revalidate_context'
    }).Count -eq 1) 'normal-plan field adaptation preserves same-head context work'
    @{
        prs = @(@{
            number = 1; head_sha = $head; worker_status = 'idle'
            operator_exception = @{
                head_sha = $head; lane = 'review'; category = 'external'; detail = 'Service unavailable'
                remediation = 'Restore service'; evidence = @('Confirmed service response')
                verified_at = $now.ToString('o'); source_updated_at = $now.ToString('o')
            }
        })
    } | ConvertTo-Json -Depth 6 | Set-Content (Join-Path $root 'state.json')
    $delta = & $planner -RunPlanJsonPath $updatePlanPath `
        -StateJsonPath (Join-Path $root 'state.json') -MaxConcurrency 3 -Now $now
    Assert-True ($delta.operator_exception_count -eq 1) 'normal-plan adaptation preserves activity for exception freshness'
    @{ selected_prs = @() } | ConvertTo-Json | Set-Content $updatePlanPath
    $delta = & $planner -RunPlanJsonPath $updatePlanPath `
        -StateJsonPath (Join-Path $root 'state.json') -Now $now
    Assert-True $delta.complete 'normal empty selection does not pull in deferred work'
    @{ selected_prs = @(@{ number = 9; live_head_sha = 'invalid' }) } |
        ConvertTo-Json -Depth 4 | Set-Content $updatePlanPath
    Assert-Fails { & $planner -RunPlanJsonPath $updatePlanPath `
        -StateJsonPath (Join-Path $root 'state.json') -Now $now } 'unpinned queue'
    @{ selected_prs = $null } | ConvertTo-Json | Set-Content $updatePlanPath
    Assert-Fails { & $planner -RunPlanJsonPath $updatePlanPath `
        -StateJsonPath (Join-Path $root 'state.json') -Now $now } 'Expected selected_prs'
    $savedPlan.policy.max_concurrency = 9
    $savedPlan | ConvertTo-Json -Depth 8 | Set-Content $updatePlanPath
    Assert-Fails { & $planner -RunPlanJsonPath $updatePlanPath `
        -StateJsonPath (Join-Path $root 'state.json') -Now $now } 'MaxConcurrency'
    $fullPlan = & (Join-Path $PSScriptRoot '..\scripts\Get-DashboardUpdateRunPlan.ps1') `
        -Dashboard $root -CandidatesJsonPath $candidatePath -DrainQueue `
        -MaxConcurrency 6 -RunBudgetMinutes 0 -AsJson | ConvertFrom-Json
    Assert-True ($fullPlan.selected_pr_count -eq 3 -and
        $null -eq $fullPlan.deadline_utc -and $null -eq $fullPlan.stop_new_work_after_utc) 'explicit drain plan removes normal selection and deadline without changing the worker'
    $queue = @(1..37 | ForEach-Object { @{ number = $_; live_head_sha = $head } })
    $rows = @(1..37 | ForEach-Object {
        @{ number = $_; head_sha = $head; worker_id = "old-$_"; worker_status = 'idle'; phase = 'review_in_progress' }
    })
    $plan = Plan $queue $rows
    Assert-True ($plan.running_count -eq 0 -and $plan.assignments.Count -eq 6) '37 idle PRs dispatch six, not zero'
    Assert-True ($plan.runnable_count -eq 37 -and -not $plan.complete) 'idle ownership is not completion'
    $again = Plan $queue $rows
    Assert-True (($again.assignments.number -join ',') -eq ($plan.assignments.number -join ',')) 'unchanged queue remains runnable'
    Assert-True ((Plan $queue $rows 8).assignments.Count -eq 8) 'explicit eight-worker cap is respected'
    $rows[0].worker_status = 'running'
    $plan = Plan $queue $rows
    Assert-True ($plan.assignments.Count -eq 5 -and $plan.assignments.number -notcontains 1) 'running PR is not duplicated'
    $rows[0].worker_status = 'idle'
    $rows[0].phase = 'finalizing'
    Assert-True ((Plan $queue $rows).assignments[0].action -eq 'finalize_artifact') 'finalization has priority'
    $rows[0].head_sha = 'b' * 40
    Assert-True ((Plan @($queue[0]) @($rows[0])).assignments[0].action -eq 'reconcile_updated_head') 'new head invalidates old finalization'
    $rows[0].head_sha = $head
    $rows[0].phase = 'waiting_copilot'
    $plan = Plan @($queue[0]) @($rows[0])
    Assert-True ($plan.assignments[0].action -eq 'recover_request_identity') 'missing request identity is runnable recovery'
    $rows[0].request = @{ fork_repo = 'example/PowerToys'; fork_pr = 100; head_sha = $head; requested_at = $now.AddMinutes(-5).ToString('o') }
    $plan = Plan @($queue[0]) @($rows[0])
    Assert-True ($plan.assignments.Count -eq 0 -and $plan.coordinator_actions[0].action -eq 'check_saved_review') 'unknown cloud state gets a read-only check'
    $rows[0].review = @{ submitted = $false; request_pending = $true; checked_at = $now.ToString('o') }
    $plan = Plan @($queue[0]) @($rows[0])
    Assert-True ($plan.coordinator_actions.Count -eq 0 -and $plan.next_check_at -eq $now.AddSeconds(120).ToString('o')) 'pending cloud state has a bounded next check'
    Assert-True (-not $plan.complete) 'pending cloud request is not completion'
    $rows[0].review.request_pending = $false
    $plan = Plan @($queue[0]) @($rows[0])
    Assert-True ($plan.assignments.Count -eq 0 -and $plan.next_check_at) 'empty assignment does not erase a saved request or consume a worker'
    $rows[0].review.request_pending = $true
    $rows[0].review.checked_at = $now.AddMinutes(-3).ToString('o')
    Assert-True ((Plan @($queue[0]) @($rows[0])).coordinator_actions.Count -eq 1) 'due cloud check is scheduled without a worker slot'
    $rows[0].review.submitted = $true
    $rows[0].review.request_pending = $false
    Assert-True ((Plan @($queue[0]) @($rows[0])).assignments[0].action -eq 'process_review') 'arrived review is consumed before new requests'
    $rows[0].review.head_matches = $false
    Assert-True ((Plan @($queue[0]) @($rows[0])).assignments[0].action -eq 'reconcile_fork_head') 'changed fork head cannot consume old review evidence'
    $rows[0].review.head_matches = $true
    $rows[0].review.submitted = $false
    Assert-True ((Plan @($queue[0]) @($rows[0])).coordinator_actions[0].action -eq 'check_saved_review') 'empty assignment still reads the saved request'
    $rows[0].round = 2
    Assert-True ((Plan @($queue[0]) @($rows[0])).coordinator_actions[0].action -eq 'check_saved_review') 'two used iterations do not authorize replacing an outstanding request'
    $rows[0].round = 3
    Assert-True ((Plan @($queue[0]) @($rows[0])).coordinator_actions[0].action -eq 'check_saved_review') 'third saved request is not abandoned when assignment empties'
    $recentRequest = $rows[0].request.requested_at
    $rows[0].request.requested_at = $now.AddMinutes(-11).ToString('o')
    Assert-True ((Plan @($queue[0]) @($rows[0])).coordinator_actions[0].action -eq 'check_saved_review') 'third timeout gets a final read when the saved check predates its deadline'
    $rows[0].review.next_action = 'finalize_review_limit'
    $rows[0].review.checked_at = $now.ToString('o')
    Assert-True ((Plan @($queue[0]) @($rows[0])).assignments[0].action -eq 'finalize_review_limit') 'fresh final read ends the third timeout without indefinite polling'
    $rows[0].review.submitted = $true
    Assert-True ((Plan @($queue[0]) @($rows[0])).assignments[0].action -eq 'process_review') 'a late third result is still read before capped finalization'
    $rows[0].review.submitted = $false
    $rows[0].request.requested_at = $recentRequest
    $rows[0].review.Remove('next_action')
    $rows[0].review.checked_at = $now.AddMinutes(-3).ToString('o')
    Assert-True ((Plan @($queue[0]) @($rows[0]) 3).coordinator_actions[0].action -eq
        (Plan @($queue[0]) @($rows[0]) 6).coordinator_actions[0].action) 'normal delta and drain use the same saved-request transition'
    $rows[0].review.submitted = $true
    Assert-True ((Plan @($queue[0]) @($rows[0])).assignments[0].action -eq 'process_review') 'third review result is consumed rather than discarded at the cap'
    $rows[0].review.submitted = $false
    $rows[0].review.request_pending = $true
    Assert-True ((Plan @($queue[0]) @($rows[0])).coordinator_actions[0].action -eq 'check_saved_review') 'in-flight third request is checked without requesting again'
    $rows[0].review.request_pending = $false
    $rows[0].phase = 'reviewing_findings'
    Assert-True ((Plan @($queue[0]) @($rows[0])).assignments[0].action -eq 'process_review') 'last-round findings must still be disposed'
    $rows[0].phase = 'building'
    Assert-True ((Plan @($queue[0]) @($rows[0])).assignments[0].action -eq 'validate') 'converged third round still receives required validation'
    $rows[0].phase = 'waiting_copilot'
    $savedRequest = $rows[0].request
    $rows[0].request = $null
    Assert-True ((Plan @($queue[0]) @($rows[0])).assignments[0].action -eq 'recover_request_identity') 'round cap cannot discard an unidentified final review'
    $rows[0].request = $savedRequest
    $rows[0].phase = 'queued'
    Assert-True ((Plan @($queue[0]) @($rows[0])).assignments[0].action -eq 'finalize_review_limit') 'exhausted queued review cannot start round four'
    $rows[0].round = 8
    Assert-True ((Plan @($queue[0]) @($rows[0])).assignments[0].action -eq 'finalize_review_limit') 'legacy history exceeding three is preserved and receives no new allowance'
    $rows[0].phase = 'completed_no_action'
    $queue[0].updated_at = $now.ToOffset([timespan]::FromHours(8)).ToString('o')
    $rows[0].coordinator_no_action_disposition = @{
        number = 1; head_sha = $head; source_updated_at = $now.ToString('o')
        assessment_complete = $true; outcome = 'no_supported_author_change'
        clean_review = $false; approval = $false
        assessment_evidence = 'Saved full review and grounded no-action disposition'
        artifact_delivery_receipt = 'Verified neutral artifact and index delivery'
    }
    $plan = Plan @($queue[0]) @($rows[0])
    Assert-True ($plan.assignments.Count -eq 0 -and $plan.completed_no_action_count -eq 1 -and
        $plan.operator_exception_count -eq 0) 'current delivered no-action assessment ends naturally across equivalent timestamp offsets'
    Assert-True (-not $plan.complete) 'neutral completion does not manufacture a publishable review or zero stale queue'
    $completedRow = $rows[0] | ConvertTo-Json -Depth 12 | ConvertFrom-Json -DateKind String
    $rows[0].review.request_pending = $true
    Assert-True ((Plan @($queue[0]) @($rows[0])).completed_no_action_count -eq 0) 'completion marker cannot abandon a still-pending cloud request'
    $rows[0].review.cloud_unavailable = $true
    $rows[0].review.cloud_limitation = 'changed_file_limit'
    $rows[0].review.checked_at = $now.ToString('o')
    $rows[0].local_review = @{ completed = $true; head_sha = $head }
    $localNoAction = Plan @($queue[0]) @($rows[0])
    Assert-True ($localNoAction.completed_no_action_count -eq 1 -and
        $localNoAction.assignments.Count -eq 0 -and
        $localNoAction.completed_no_action_assessments[0].disposition.approval -eq $false) 'completed local zero-finding outcome is acknowledged once even if the refused provider leaves a pending assignment'
    $rows[0].review.Remove('cloud_unavailable')
    $rows[0].review.Remove('cloud_limitation')
    $rows[0].local_review = $null
    $rows[0].review.next_action = 'finalize_review_limit'
    $rows[0].request.requested_at = $now.AddMinutes(-11).ToString('o')
    Assert-True ((Plan @($queue[0]) @($rows[0])).completed_no_action_count -eq 1) 'successfully final-read capped no-action output cannot be parked by a leftover provider assignment'
    $rows[0].request.requested_at = $recentRequest
    $rows[0].review.Remove('next_action')
    $rows[0].review.request_pending = $false
    $queue[0].updated_at = $now.AddMinutes(1).ToString('o')
    Assert-True ((Plan @($queue[0]) @($rows[0])).assignments[0].action -eq 'revalidate_context') 'new same-head discussion reopens only focused no-action context'
    $queue[0].updated_at = $now.ToString('o')
    $rows[0].head_sha = 'b' * 40
    Assert-True ((Plan @($queue[0]) @($rows[0])).assignments[0].action -eq 'reconcile_updated_head') 'new head invalidates completed no-action assessment'
    $rows[0].head_sha = $head
    $rows[0].coordinator_no_action_disposition.assessment_evidence = ''
    Assert-True ((Plan @($queue[0]) @($rows[0])).assignments[0].action -eq 'revalidate_context') 'bare no-action completion cannot park unassessed work'
    $rows[0].coordinator_no_action_disposition = $null
    Assert-True ((Plan @($queue[0]) @($rows[0])).assignments[0].action -eq 'finalize_review_limit') 'phase alone cannot skip capped final assessment'
    $rows[0].round = 0
    $rows[0].phase = 'waiting_copilot'
    $rows[0].review.next_action = 'request_copilot'
    $rows[0].review.checked_at = $now.ToString('o')
    Assert-True ((Plan @($queue[0]) @($rows[0])).assignments[0].action -eq 'request_copilot') 'confirmed missing automatic request is explicitly requested, not left waiting'
    $rows[0].review.cloud_unavailable = $true
    $rows[0].review.cloud_limitation = 'changed_file_limit'
    Assert-True ((Plan @($queue[0]) @($rows[0])).assignments[0].action -eq 'local_review_once') 'confirmed cloud file limit gets one local pass'
    $rows[0].phase = 'blocked'
    $rows[0].operator_exception = @{ lane = 'review'; category = 'external'; detail = 'Provider explicitly refuses this diff file count.' }
    Assert-True ((Plan @($queue[0]) @($rows[0])).assignments[0].action -eq 'local_review_once') 'confirmed cloud limit also releases old parked exceptions'
    $rows[0].review.Remove('cloud_unavailable')
    Assert-True ((Plan @($queue[0]) @($rows[0])).assignments[0].action -eq 'reconcile_resume') 'legacy textual limit requires a fresh read before fallback, not indefinite parking'
    $rows[0].review.cloud_unavailable = $true
    $rows[0].operator_exception = $null
    $rows[0].phase = 'waiting_copilot'
    $rows[0].local_review = @{ completed = $true; head_sha = $head }
    Assert-True ((Plan @($queue[0]) @($rows[0])).assignments[0].action -eq 'finalize_artifact') 'completed local pass proceeds to finalization, not another review round'
    $rows[0].local_review.head_sha = 'b' * 40
    Assert-True ((Plan @($queue[0]) @($rows[0])).assignments[0].action -eq 'local_review_once') 'old-head local coverage cannot certify the new head'
    $rows[0].review.Remove('cloud_unavailable')
    $rows[0].review.Remove('cloud_limitation')
    $rows[0].review.Remove('next_action')
    $rows[0].review.checked_at = $now.AddMinutes(-3).ToString('o')
    $rows[0].local_review = $null
    $rows[0].phase = 'reviewing_findings'
    $rows[0].architecture = @{ head_sha = $head; status = 'pending' }
    $rows[0].phase = 'queued'
    Assert-True ((Plan @($queue[0]) @($rows[0])).assignments[0].action -eq 'reconcile_resume') 'an architecture flag without a returned cloud review cannot create a pre-review exit'
    $rows[0].phase = 'reviewing_findings'
    $rows[0].review.submitted = $true
    Assert-True ((Plan @($queue[0]) @($rows[0])).assignments[0].action -eq 'investigate_architecture') 'pending design investigation takes precedence over fixing cloud findings'
    $rows[0].round = 1
    $rows[0].architecture.status = 'changes_required'
    Assert-True ((Plan @($queue[0]) @($rows[0])).assignments[0].action -eq 'draft_architecture_review') 'grounded design flaw drafts after first round without another request'
    $rows[0].phase = 'queued'
    Assert-True ((Plan @($queue[0]) @($rows[0])).assignments[0].action -eq 'draft_architecture_review') 'replacement worker cannot bypass persisted design decision'
    $rows[0].round = 3
    Assert-True ((Plan @($queue[0]) @($rows[0])).assignments[0].action -eq 'draft_architecture_review') 'design drafts survive exhausted request allowance'
    $rows[0].architecture.head_sha = 'b' * 40
    Assert-True ((Plan @($queue[0]) @($rows[0])).assignments[0].action -eq 'investigate_architecture') 'stale design evidence is investigated rather than exported to new head'
    $rows[0].architecture.head_sha = $head
    $rows[0].architecture.status = 'insufficient_evidence'
    Assert-True ((Plan @($queue[0]) @($rows[0])).assignments[0].action -eq 'investigate_architecture') 'unproven suspicion cannot become a public design verdict'
    $rows[0].architecture.status = 'cleared'
    $rows[0].round = 1
    Assert-True ((Plan @($queue[0]) @($rows[0])).assignments[0].action -eq 'reconcile_resume') 'cleared design concern restores ordinary bounded review'
    $rows[0].architecture.status = 'changes_required'
    $rows[0].phase = 'building'
    Assert-True ((Plan @($queue[0]) @($rows[0])).assignments[0].action -eq 'validate') 'architecture early exit preserves requested validation'
    $rows[0].phase = 'finalizing'
    Assert-True ((Plan @($queue[0]) @($rows[0])).assignments[0].action -eq 'finalize_artifact') 'validated architectural draft can finalize without repeated investigation'
    $rows[0].phase = 'waiting_copilot'
    $rows[0].review.request_pending = $true
    $rows[0].review.submitted = $false
    Assert-True ((Plan @($queue[0]) @($rows[0])).coordinator_actions[0].action -eq 'check_saved_review') 'existing in-flight response is checked even after architectural early exit'
    $rows[0].review.request_pending = $false
    $rows[0].architecture.status = 'unknown'
    Assert-Fails { Plan @($queue[0]) @($rows[0]) } 'Invalid architecture status'
    $rows[0].architecture = $null
    $rows[0].round = 0
    $priorityRows = @(1..37 | ForEach-Object {
        @{ number = $_; head_sha = $head; worker_status = 'idle'; phase = 'reviewing_findings' }
    })
    $priorityRows[-1].phase = 'building'
    Assert-True ((Plan $queue $priorityRows).assignments[0].number -eq 37) 'validation-ready newest PR is not starved behind older finding processing'
    $rows[0].phase = 'blocked'
    Assert-True ((Plan @($queue[0]) @($rows[0])).assignments[0].action -eq 'repair_blocker_evidence') 'bare blocked label is not a terminal blocker'
    $rows[0].blocker = @{ detail = 'Build command not derived'; remediation = 'Read changed project and derive command'; external = $false }
    Assert-True ((Plan @($queue[0]) @($rows[0])).assignments[0].action -eq 'repair_local_prerequisite') 'local planning gap remains runnable'
    $rows[0].blocker.external = $true
    Assert-True ((Plan @($queue[0]) @($rows[0])).assignments[0].action -eq 'publish_terminal_blocker') 'real external gate is published, not hidden in idle state'
    $queue[0].updated_at = $now.AddHours(-1).ToString('o')
    $rows[0].operator_exception = @{
        head_sha = $head; lane = 'review'; category = 'external'
        detail = 'The remote repository remains unavailable after verified authentication.'
        remediation = 'Restore repository access.'
        evidence = @('Saved actual access failure and complete review timeline')
        verified_at = $now.ToString('o'); source_updated_at = $queue[0].updated_at
    }
    $plan = Plan @($queue[0]) @($rows[0])
    Assert-True ($plan.assignments.Count -eq 0 -and $plan.operator_exception_count -eq 1) 'verified policy exception does not repeatedly consume a worker'
    Assert-True ($plan.exhausted_with_exceptions -and -not $plan.complete) 'only verified exceptions is explicitly incomplete, never false drain success'
    $rows[0].operator_exception.Remove('lane')
    Assert-True ((Plan @($queue[0]) @($rows[0])).assignments[0].action -eq 'revalidate_operator_exception') 'legacy unscoped blocker must be revalidated rather than silently parked'
    $rows[0].operator_exception.lane = 'review'
    $completedRow.number = 2
    $completedRow.coordinator_no_action_disposition.number = 2
    $completedRow.coordinator_no_action_disposition.source_updated_at = $queue[0].updated_at
    $plan = Plan @($queue[0], @{ number = 2; live_head_sha = $head; updated_at = $queue[0].updated_at }) @($rows[0], $completedRow)
    Assert-True ($plan.completed_no_action_count -eq 1 -and
        $plan.operator_exception_count -eq 1 -and $plan.exhausted_with_exceptions -and
        -not $plan.complete) 'completed assessments do not hide a real remaining exception or keep requesting finalization'
    $rows[0].operator_exception.source_updated_at = $now.AddHours(-2).ToString('o')
    Assert-True ((Plan @($queue[0]) @($rows[0])).assignments[0].action -eq 'revalidate_operator_exception') 'new activity invalidates acknowledged exception even on unchanged head'
    $rows[0].operator_exception.source_updated_at = $queue[0].updated_at
    $rows[0].operator_exception.evidence = @()
    Assert-True ((Plan @($queue[0]) @($rows[0])).assignments[0].action -eq 'revalidate_operator_exception') 'a bare exception flag cannot park unfinished work'
    $rows[0].operator_exception.evidence = @('Saved evidence')
    $plan = Plan $queue $rows
    Assert-True ($plan.assignments.Count -eq 6 -and $plan.assignments.number -notcontains 1) 'acknowledged older exception releases capacity to uncovered PRs'
    $rows[0].operator_exception = $null
    $queue[0].work_type = 'context_revalidation'
    Assert-True ((Plan @($queue[0]) @($rows[0])).assignments[0].action -eq 'revalidate_context') 'same-head discussion is not sent through full fork iteration'
    $rows[0].phase = 'reviewing_findings'
    Assert-True ((Plan @($queue[0]) @($rows[0])).assignments[0].action -eq 'process_review') 'context refresh does not discard findings already being processed'
    $rows[0].phase = 'building'
    Assert-True ((Plan @($queue[0]) @($rows[0])).assignments[0].action -eq 'validate') 'context refresh preserves outstanding validation'
    $rows[0].phase = 'finalizing'
    Assert-True ((Plan @($queue[0]) @($rows[0])).assignments[0].action -eq 'finalize_artifact') 'context refresh preserves ready publication'
    $rows[0].phase = 'waiting_copilot'
    $rows[0].review.submitted = $true
    Assert-True ((Plan @($queue[0]) @($rows[0])).assignments[0].action -eq 'process_review') 'context refresh consumes an arrived cloud result'
    $rows[0].review.submitted = $false
    $queue[0].work_type = 'full_review'
    $rows[0].phase = 'waiting_copilot'
    $rows[0].review.request_pending = $true
    $rows[0].review.checked_at = $now.ToString('o')
    $rows[0].request.requested_at = $now.AddMinutes(-11).ToString('o')
    Assert-True ((Plan @($queue[0]) @($rows[0])).assignments[0].action -eq 'diagnose_cloud_wait') 'freshly checked old cloud request gets bounded diagnosis rather than infinite polling'
    $rows[0].review.request_pending = $false
    Assert-True ((Plan @($queue[0]) @($rows[0])).assignments[0].action -eq 'diagnose_cloud_wait') 'empty assignment receives the same bounded diagnosis after a fresh read'
    $rows[0].review.diagnosed_request_at = $rows[0].request.requested_at
    $resumedPlan = Plan @($queue[0]) @($rows[0])
    Assert-True ($resumedPlan.assignments.Count -eq 0 -and $resumedPlan.next_check_at) 'persisted diagnosis survives resume without reassigning the same investigation'
    $rows[0].review.submitted = $true
    Assert-True ((Plan @($queue[0]) @($rows[0])).assignments[0].action -eq 'process_review') 'a diagnosed request still consumes its eventual result'
    $rows[0].review.submitted = $false
    $rows[0].request.requested_at = $now.AddMinutes(-12).ToString('o')
    Assert-True ((Plan @($queue[0]) @($rows[0])).assignments[0].action -eq 'diagnose_cloud_wait') 'a different request does not inherit the old diagnosis'
    $rows[0].review.diagnosed_request_at = $null
    $rows[0].review.checked_at = $now.AddMinutes(-3).ToString('o')
    Assert-True ((Plan @($queue[0]) @($rows[0])).coordinator_actions[0].action -eq 'check_saved_review') 'old request still gets a fresh read before diagnosis'
    $rows[0].phase = 'blocked'
    $rows[0].review.request_pending = $false
    $rows[0].head_sha = 'b' * 40
    Assert-True ((Plan @($queue[0]) @($rows[0])).assignments[0].action -eq 'reconcile_updated_head') 'old-head blocker cannot terminate current work'
    $buildRows = @(1..3 | ForEach-Object {
        @{ number = $_; head_sha = $head; worker_status = 'idle'; phase = 'building' }
    })
    $plan = Plan @($queue[0..2]) $buildRows
    Assert-True ($plan.assignments.Count -eq 1 -and $plan.waits.Count -eq 2) 'only one validation build is assigned'
    $plan = Plan @($queue[0..2]) $buildRows 6 99
    Assert-True ($plan.assignments.Count -eq 0 -and $plan.coordinator_actions[0].action -eq 'reconcile_build_owner') 'build wait with no workers requires owner reconciliation'
    Assert-True ($plan.shared_waits.Count -eq 1 -and
        $plan.shared_waits[0].build_owner_number -eq 99 -and
        ($plan.shared_waits[0].affected_numbers -join ',') -eq '1,2,3') 'one shared build wait reports its affected PRs without inventing independent failures'
    $mixedQueue = @(
        @{ number = 1; live_head_sha = $head }
        @{ number = 2; live_head_sha = $head; work_type = 'readiness_only' }
        @{ number = 3; live_head_sha = $head }
        @{ number = 4; live_head_sha = $head; work_type = 'readiness_preflight' }
    )
    $mixedRows = @(
        @{ number = 1; head_sha = $head; worker_status = 'idle'; phase = 'waiting_validation' }
        @{ number = 2; head_sha = $head; worker_status = 'idle'; phase = 'waiting_validation'; compilation_pending = $true; round = 3 }
        @{ number = 3; head_sha = $head; worker_status = 'idle'; phase = 'finalizing' }
    )
    $plan = Plan $mixedQueue $mixedRows 6 99
    Assert-True (($plan.assignments.number -join ',') -eq '3,4' -and
        ($plan.assignments.action -join ',') -eq 'finalize_artifact,reconcile_resume' -and
        ($plan.assessment_assignments.number -join ',') -eq '2,4') 'assessment and cloud lanes dispatch concurrently despite a reserved build slot'
    Assert-True ($mixedRows[1].compilation_pending -and $mixedRows[1].round -eq 3 -and
        $plan.shared_waits[0].affected_numbers.Count -eq 1) 'assessment routing preserves pending validation and consumed requests'
    $mixedRows[1].phase = 'finalizing'
    Assert-True ((Plan $mixedQueue $mixedRows 6 99).assignments[1].action -eq 'finalize_artifact') 'readiness selection cannot restart already finalizing output'
    $mixedRows[1].phase = 'waiting_copilot'
    $mixedRows[1].request = @{ fork_repo = 'example/fork'; fork_pr = 2; head_sha = $head; requested_at = $now.ToString('o') }
    $mixedRows[1].review = @{ submitted = $true; head_matches = $true }
    Assert-True (@((Plan $mixedQueue $mixedRows 6 99).assignments | Where-Object {
        $_.number -eq 2 -and $_.action -eq 'process_review'
    }).Count -eq 1) 'backfill routing consumes a submitted cloud result before assessment'
    $buildRows[0].validation = @{ requires_build_slot = $false }
    $plan = Plan @($queue[0..2]) $buildRows 6 99
    Assert-True ($plan.assignments.Count -eq 1 -and $plan.assignments[0].number -eq 1 -and
        -not $plan.assignments[0].needs_build_slot) 'actual parser/data-only validation is not blocked by an unrelated guest lease'
    $separateQueue = Join-Path $root 'assessment-only.json'
    @{ stale_prs = @(@{number=90;live_head_sha=$head},@{number=91;live_head_sha=$head}) } |
        ConvertTo-Json -Depth 6 | Set-Content $separateQueue
    @{ prs = @(@{number=1;head_sha=$head;phase='queued';worker_status='running';worker_id='cloud-1'}) } |
        ConvertTo-Json -Depth 6 | Set-Content (Join-Path $root 'state.json')
    $parallel = & $planner -QueueInput @{stale_prs=@(@{number=1;live_head_sha=$head})} `
        -AssessmentQueueJsonPath $separateQueue -StateJsonPath (Join-Path $root 'state.json') `
        -MaxConcurrency 1 -MaxAssessmentConcurrency 2 -Now $now
    Assert-True ($parallel.assignments.Count -eq 0 -and $parallel.assessment_assignments.Count -eq 2) 'a full cloud pool cannot consume independent assessment capacity or force identical PR selection'
    $laneInput = @{
        stale_prs = @(1..5 | ForEach-Object { @{ number = $_; live_head_sha = $head } })
        assessment_prs = @(90..93 | ForEach-Object { @{ number = $_; live_head_sha = $head } })
    }
    $laneRows = @(
        @{ number = 1; head_sha = $head; phase = 'queued'; worker_status = 'running'; worker_id = 'review-owner' }
        @{ number = 90; head_sha = $head; worker_status = 'idle'; assessment = @{ worker_status = 'running'; worker_id = 'assessment-owner' } }
    )
    $laneParameters = @{
        QueueInput = $laneInput; StateJsonPath = (Join-Path $root 'state.json')
        MaxConcurrency = 3; MaxAssessmentConcurrency = 2; BuildOwnerNumber = 99; Now = $now
    }
    @{ prs = $laneRows } | ConvertTo-Json -Depth 8 | Set-Content $laneParameters.StateJsonPath
    $parallel = & $planner @laneParameters
    Assert-True ($parallel.assignments.Count -eq 2 -and $parallel.assessment_assignments.Count -eq 1 -and
        $parallel.assignments.number -notcontains 1 -and $parallel.assessment_assignments.number -notcontains 90) 'both bounded lanes refill concurrently without duplicating running owners while compilation is reserved'
    $laneRows[1].assessment.worker_id = 'review-owner'
    @{ prs = $laneRows } | ConvertTo-Json -Depth 8 | Set-Content $laneParameters.StateJsonPath
    Assert-Fails { & $planner @laneParameters } 'multiply assigned assessment worker_id'
    $laneRows[1].assessment.worker_id = 'assessment-owner'
    $laneParameters.MaxAssessmentConcurrency = 1
    $laneRows += @{ number = 91; head_sha = $head; worker_status = 'idle'; assessment = @{ worker_status = 'running'; worker_id = 'second-assessment' } }
    @{ prs = $laneRows } | ConvertTo-Json -Depth 8 | Set-Content $laneParameters.StateJsonPath
    Assert-Fails { & $planner @laneParameters } 'exceed MaxAssessmentConcurrency'
    $assessmentRows = @(
        @{number=90;head_sha=$head;phase='queued';worker_status='idle';assessment=@{
            head_sha=$head;source_updated_at=$now.ToString('o');phase='finalizing';worker_status='idle';result_path='saved-assessment.json'
        }}
        @{number=91;head_sha=$head;phase='queued';worker_status='idle'}
    )
    $assessmentInput = @{stale_prs=@();assessment_prs=@(
        @{number=90;live_head_sha=$head;updated_at=$now.ToString('o')}
        @{number=91;live_head_sha=$head;updated_at=$now.ToString('o')}
    )}
    @{prs=$assessmentRows}|ConvertTo-Json -Depth 12|Set-Content (Join-Path $root 'state.json')
    $parallel = & $planner -QueueInput $assessmentInput -StateJsonPath (Join-Path $root 'state.json') `
        -MaxAssessmentConcurrency 1 -Now $now
    Assert-True ($parallel.coordinator_actions[0].action -eq 'publish_assessment' -and
        $parallel.assessment_assignments[0].number -eq 91) 'publish a finished assessment and refill its slot without rescoring or waiting for the cloud lane'
    $assessmentInput.assessment_prs[0].live_head_sha = 'b'*40
    $parallel = & $planner -QueueInput $assessmentInput -StateJsonPath (Join-Path $root 'state.json') `
        -MaxAssessmentConcurrency 1 -Now $now
    Assert-True ($parallel.coordinator_actions.Count -eq 0 -and $parallel.assessment_assignments[0].number -eq 90) 'changed head invalidates only its stale assessment publication'
    $pendingCloud = @(
        @{number=1;head_sha=$head;phase='waiting_copilot';worker_status='running';worker_id='saved-poll';
            request=@{fork_repo='example/fork';fork_pr=1;head_sha=$head;requested_at=$now.AddMinutes(-5).ToString('o')};
            review=@{checked_at=$now.ToString('o');submitted=$false;request_pending=$true}}
        @{number=2;head_sha=$head;phase='queued';worker_status='idle'}
    )
    $parallel = Plan @(@{number=1;live_head_sha=$head},@{number=2;live_head_sha=$head}) $pendingCloud 1
    Assert-True ($parallel.running_count -eq 0 -and $parallel.assignments[0].number -eq 2) 'a saved cloud wait releases review capacity even if legacy worker status still says running'
    @{ prs=@(); active=$false } | ConvertTo-Json | Set-Content (Join-Path $root 'state.json')
    Assert-Fails { & $planner -QueueInput @{stale_prs=@()} -StateJsonPath (Join-Path $root 'state.json') } 'cancelled'
    Assert-True ((Plan @() @()).complete) 'empty queue with no running workers is complete'
    Assert-True (-not (Plan @() @() 6 99).complete) 'outstanding build ownership must be reconciled before completion'
    Assert-True (Plan @() @($rows[0])).complete 'historical idle row does not prevent completion'
    Assert-Fails { Plan $queue @($rows[1], $rows[1]) } 'duplicate PR'
    $running = @(1..2 | ForEach-Object {
        @{ number = $_; head_sha = $head; worker_status = 'running'; worker_id = 'same'; phase = 'building' }
    })
    Assert-Fails { Plan $queue $running } 'multiply assigned'
    $running[1].worker_id = 'other'
    Assert-Fails { Plan $queue $running 1 } 'exceed concurrency'
    Assert-Fails { Plan @(@{number=1;live_head_sha='not-a-sha'}) @() } 'unpinned queue'
    Assert-Fails { Plan @($queue[0],$queue[0]) @() } 'duplicate or unpinned'
    $simulationRows = @(1..37 | ForEach-Object {
        @{ number = $_; head_sha = $head; worker_status = 'idle'; phase = 'review_in_progress' }
    })
    $remaining = @($queue)
    $completed = [Collections.Generic.HashSet[int]]::new()
    for ($pass = 0; $pass -lt 100 -and $remaining.Count; $pass++) {
        $step = Plan $remaining $simulationRows 8
        Assert-True ($step.assignments.Count -gt 0) 'simulation cannot stall with local work and idle capacity'
        foreach ($assignment in $step.assignments) {
            $row = $simulationRows[$assignment.number - 1]
            switch ($assignment.action) {
                'reconcile_resume' { $row.phase = 'building' }
                'validate' { $row.phase = 'finalizing' }
                'finalize_artifact' { Assert-True ($completed.Add($assignment.number)) 'each PR finalizes only once' }
                default { throw "Unexpected simulation action: $($assignment.action)" }
            }
        }
        $remaining = @($remaining | Where-Object { -not $completed.Contains([int]$_.number) })
    }
    Assert-True ($remaining.Count -eq 0 -and $completed.Count -eq 37) 'all 37 idle PRs reach finalization in bounded simulation'
    $live = @(1..205 | ForEach-Object {
        @{ number = $_; headRefOid = $head; title = "PR $_"; isDraft = $false; updatedAt = '2026-10-18T15:00:00Z'; labels = @() }
    })
    $live[0].labels = @(@{ name = 'Product-Command Palette' })
    $live[1].title = '[CmdPal] Fix focus'
    $live[2].is_cmdpal = $true
    $live[3].isDraft = $true
    $liveJson = ConvertTo-Json -InputObject $live -Depth 6
    function gh {
        if ($args -notcontains '2147483647') { throw 'Live discovery must not truncate at 200 PRs.' }
        $global:LASTEXITCODE = 0
        $liveJson
    }
    $queueScript = Join-Path $PSScriptRoot '..\scripts\Get-StalePrReviewQueue.ps1'
    $full = & $queueScript -Dashboard $root -AsJson | ConvertFrom-Json
    Assert-True ($full.stale_count -eq 204) 'normal discovery retains CmdPal and includes more than 200 PRs'
    $scoped = & $queueScript -Dashboard $root -ExcludeCmdPal -AsJson | ConvertFrom-Json
    Assert-True ($scoped.stale_count -eq 201 -and $scoped.excluded_cmdpal.Count -eq 3) 'PR-only drain excludes CmdPal labels, titles and explicit classification'
    Assert-True ($scoped.stale_prs.number -notcontains 4) 'drafts remain excluded'
    Write-Host "PR review dispatch tests passed ($script:assertions assertions)."
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force
}
