param([string]$ScriptsRoot = (Join-Path $PSScriptRoot '..\scripts'))
$ErrorActionPreference = 'Stop'
$scripts = $ScriptsRoot
$root = Join-Path $PSScriptRoot ".scheduler-fixture-$([guid]::NewGuid().ToString('N'))"
New-Item -ItemType Directory -Path $root | Out-Null
$head = 'a' * 40
$now = [datetimeoffset]::UtcNow
$failures = [Collections.Generic.List[string]]::new()
$script:assertions = 0
function Assert-True([bool]$Condition, [string]$Message) {
    $script:assertions++
    if (-not $Condition) { throw $Message }
}
function Test-Case([string]$Name, [scriptblock]$Body) {
    try { & $Body } catch { $failures.Add("${Name}: $($_.Exception.Message)") }
}
function Save-Json([string]$Name, $Value) {
    $path = Join-Path $root $Name
    ConvertTo-Json -InputObject $Value -Depth 15 | Set-Content $path
    return $path
}
function Dispatch($Pr, $Row, [int]$Owner = 0) {
    $queuePath = Save-Json 'queue.json' @{ stale_prs = @($Pr) }
    $statePath = Save-Json 'state.json' @{ prs = @($Row) }
    & "$scripts\Get-PrReviewDispatchPlan.ps1" -QueueJsonPath $queuePath `
        -StateJsonPath $statePath -BuildOwnerNumber $Owner -MaxConcurrency 3 -Now $now
}
try {
    $pr = @{ number = 52382; live_head_sha = $head; updated_at = $now.ToString('o') }
    $row = @{
        number = 52382; head_sha = $head; worker_status = 'idle'; round = 3
        phase = 'completed_no_action'; compilation_pending = $true
        coordinator_no_action_disposition = @{
            number = 52382; head_sha = $head; source_updated_at = $pr.updated_at
            assessment_complete = $true; outcome = 'no_supported_author_change'
            clean_review = $false; approval = $false
            assessment_evidence = 'Retained source assessment'
            artifact_delivery_receipt = 'Delivered neutral pending metadata'
        }
    }
    Test-Case 'Source-only no-action cannot suppress validation' {
        $plan = Dispatch $pr $row
        Assert-True ($plan.completed_no_action_count -eq 0 -and
            $plan.assignments[0].action -eq 'validate' -and
            $plan.assignments[0].needs_build_slot) 'Pending compilation must override a historical no-action marker.'
        $plan = Dispatch $pr $row 99
        Assert-True ($plan.assignments.Count -eq 0 -and
            $plan.waits[0].reason -eq 'build_slot_owned') 'Historical no-action must wait behind the real build owner.'
    }
    foreach ($phase in @('needs_validation', 'waiting_validation')) {
        Test-Case "Validation phase $phase" {
            $validationRow = @{
                number = 52572; head_sha = $head; worker_status = 'idle'; phase = $phase; round = 1
            }
            $validationPr = @{ number = 52572; live_head_sha = $head; updated_at = $pr.updated_at }
            $plan = Dispatch $validationPr $validationRow
            Assert-True ($plan.assignments[0].action -eq 'validate' -and
                $plan.assignments[0].needs_build_slot) "$phase must reserve validation, not generic review resumption."
            $plan = Dispatch $validationPr $validationRow 99
            Assert-True ($plan.assignments.Count -eq 0 -and $plan.waits.Count -eq 1 -and
                $plan.coordinator_actions[0].action -eq 'reconcile_build_owner') "$phase must respect the occupied slot."
        }
    }
    $candidates = @(
        foreach ($number in 1..16) {
            @{
                number = $number; classification = 'full_review'; work_type = 'full_review'
                live_head_sha = $head; live_updated_at = $now.AddDays(-1).ToString('o')
                updated_at = $now.AddDays(-1).ToString('o'); artifact_stage = 'review_in_progress'
                reasons = @('missing_current_review_action')
            }
        }
        @{
            number = 50; classification = 'full_review'; work_type = 'full_review'
            live_head_sha = $head; live_updated_at = $pr.updated_at; updated_at = $pr.updated_at
            artifact_stage = 'awaiting_review_approval'; reasons = @('new_commits_since_artifact_head')
        }
        @{
            number = 51; classification = 'context_revalidation'; work_type = 'context_revalidation'
            live_head_sha = $head; live_updated_at = $pr.updated_at; updated_at = $pr.updated_at
            artifact_stage = 'review_ready'; reasons = @('new_discussion_on_reviewed_head')
        }
    )
    $candidatePath = Save-Json 'candidates.json' @{ prs = $candidates; issues = @(); summary = @{} }
    $queuePath = Save-Json 'all-queue.json' @{ stale_prs = $candidates }
    Test-Case 'Changed work before neutral stage-only backlog' {
        $plan = & "$scripts\Get-DashboardUpdateRunPlan.ps1" -Dashboard $root `
            -CandidatesJsonPath $candidatePath -PrBatchSize 2 -AsJson | ConvertFrom-Json
        Assert-True (($plan.selected_prs.number -join ',') -eq '50,51') 'Stage-only pending metadata must not outrank changed head/discussion.'
        $plan = & "$scripts\Get-PrReviewRunPlan.ps1" -Dashboard $root `
            -QueueJsonPath $queuePath -BatchSize 2 -AsJson | ConvertFrom-Json
        Assert-True (($plan.selected_prs.number -join ',') -eq '50,51') 'Both bounded planners must prioritize actual changes over a neutral stage.'
    }
    $rows = @(foreach ($candidate in $candidates | Select-Object -First 16) {
        $savedRow = @{
            number = $candidate.number; head_sha = $head; worker_status = 'idle'; phase = 'blocked'
            operator_exception = @{
                head_sha = $head; source_updated_at = $candidate.updated_at; lane = 'review'; category = 'external'
                detail = 'Verified provider failure'; remediation = 'Provider recovery'
                evidence = @('Saved actual run response'); verified_at = $now.AddMinutes(-1).ToString('o')
            }
        }
        if ($candidate.number -gt 8) {
            $savedRow.phase = 'completed_no_action'
            $savedRow.operator_exception = $null
            $savedRow.round = 3
            $savedRow.coordinator_no_action_disposition = @{
                number = $candidate.number; head_sha = $head; source_updated_at = $candidate.updated_at
                assessment_complete = $true; outcome = 'no_supported_author_change'
                clean_review = $false; approval = $false
                assessment_evidence = 'Retained independently completed assessment'
                artifact_delivery_receipt = 'Verified neutral delivery'
            }
        }
        $savedRow
    })
    $statePath = Save-Json 'all-state.json' @{ prs = $rows }
    $stateBefore = Get-FileHash $statePath
    foreach ($kind in @('dashboard', 'pr')) {
        Test-Case "Reconcile private state before $kind batch" {
            if ($kind -eq 'dashboard') {
                $plan = & "$scripts\Get-DashboardUpdateRunPlan.ps1" -Dashboard $root `
                    -CandidatesJsonPath $candidatePath -StateJsonPath $statePath -PrBatchSize 16 -AsJson | ConvertFrom-Json
            } else {
                $plan = & "$scripts\Get-PrReviewRunPlan.ps1" -Dashboard $root `
                    -QueueJsonPath $queuePath -StateJsonPath $statePath -BatchSize 16 -AsJson | ConvertFrom-Json
            }
            Assert-True ($plan.selected_prs.Count -eq 2 -and $plan.parked_prs.Count -eq 16) 'Verified exceptions must not consume the bounded batch.'
            Assert-True (($plan.selected_prs.number -join ',') -eq '50,51') 'Actionable work remains visible after parking unchanged exceptions.'
            $planPath = Save-Json 'selected-plan.json' $plan
            $dispatch = & "$scripts\Get-PrReviewDispatchPlan.ps1" -RunPlanJsonPath $planPath -StateJsonPath $statePath
            Assert-True ($dispatch.assignments.number -contains 51 -and
                @($dispatch.assignments | Where-Object { $_.number -eq 51 -and $_.action -eq 'revalidate_context' }).Count -eq 1) 'Selection preserves original same-head context through actual dispatch.'
        }
    }
    Test-Case 'Reopen changed private exceptions before selection' {
        $rows[0].operator_exception.source_updated_at = $now.AddDays(-2).ToString('o')
        $rows[1].head_sha = 'b' * 40
        $rows[8].coordinator_no_action_disposition.source_updated_at = $now.AddDays(-2).ToString('o')
        $rows[9].compilation_pending = $true
        $statePath = Save-Json 'changed-state.json' @{ prs = $rows }
        $plan = & "$scripts\Get-DashboardUpdateRunPlan.ps1" -Dashboard $root `
            -CandidatesJsonPath $candidatePath -StateJsonPath $statePath -PrBatchSize 16 -AsJson | ConvertFrom-Json
        Assert-True ($plan.parked_prs.Count -eq 12 -and
            $plan.selected_prs.number -contains 1 -and $plan.selected_prs.number -contains 2 -and
            $plan.selected_prs.number -contains 9 -and $plan.selected_prs.number -contains 10) 'Changed context and pending validation invalidate parked assessments without refreshing their evidence.'
    }
    Test-Case 'Waiting first batch cannot starve runnable delta work' {
        $waitRows = @(foreach ($candidate in $candidates | Select-Object -First 16) {
            @{number=$candidate.number;head_sha=$head;phase='waiting_validation';worker_status='idle'}
        })
        $waitingState = Save-Json 'waiting-batch-state.json' @{prs=$waitRows;build_owner_number=52587}
        foreach ($kind in @('dashboard','pr')) {
            $waitingPlan = if ($kind -eq 'dashboard') {
                & "$scripts\Get-DashboardUpdateRunPlan.ps1" -Dashboard $root `
                    -CandidatesJsonPath $candidatePath -StateJsonPath $waitingState -PrBatchSize 2 -AsJson | ConvertFrom-Json
            } else {
                & "$scripts\Get-PrReviewRunPlan.ps1" -Dashboard $root `
                    -QueueJsonPath $queuePath -StateJsonPath $waitingState -BatchSize 2 -AsJson | ConvertFrom-Json
            }
            Assert-True (($waitingPlan.selected_prs.number -join ',') -eq '50,51' -and
                $waitingPlan.waiting_prs.Count -eq 16) "$kind plan retains all waits but fills the bounded batch with runnable PRs."
            $path = Save-Json 'waiting-selection.json' $waitingPlan
            $actual = & "$scripts\Get-PrReviewDispatchPlan.ps1" -RunPlanJsonPath $path -StateJsonPath $waitingState
            Assert-True ($actual.assignments.number -contains 50 -and $actual.assignments.number -contains 51 -and
                $actual.shared_waits[0].affected_numbers.Count -eq 16) 'Refill and source-bound wait tracking survive actual dispatch.'
        }
    }
    Test-Case 'Saved numeric build owner and real next wake' {
        $ownerState = @{
            build_owner_number = 52587; build_owner_id = '81c9703e-ba5a-4401-90fb-7e2159d1de65'
            prs = @(@{ number = 52572; head_sha = $head; phase = 'waiting_validation'; worker_status = 'idle' })
        }
        Test-Case 'Assessment waits cannot consume the assessment batch' {
            $assessmentCandidates = @(90..94 | ForEach-Object {
                @{number=$_;classification='no_action';live_head_sha=$head;live_updated_at=$now.ToString('o');assessment_required=$true}
            })
            $assessmentRows = @(90..93 | ForEach-Object {
                @{number=$_;head_sha=$head;worker_status='idle';phase='queued';assessment=@{
                    head_sha=$head;source_updated_at=$now.ToString('o');worker_status='idle';phase='waiting'
                    retry_after=([datetimeoffset]::UtcNow.AddHours(1).ToString('o'))
                    blocker=@{category='external';detail='Read API rate limit';remediation='Retry after the actual reset';evidence=@('Saved HTTP response')}
                }}
            })
            $assessmentState = Save-Json 'assessment-waits-state.json' @{prs=$assessmentRows}
            $assessmentInventory = Save-Json 'assessment-waits-inventory.json' @{prs=$assessmentCandidates;issues=@();summary=@{}}
            $assessmentQueue = Save-Json 'assessment-waits-queue.json' @{
                stale_prs=@();assessment_prs=@($assessmentCandidates|ForEach-Object {
                    @{number=$_.number;live_head_sha=$head;updated_at=$_.live_updated_at;work_type='readiness_only'}
                })
            }
            foreach ($kind in @('dashboard','pr')) {
                $actual = if ($kind -eq 'dashboard') {
                    & "$scripts\Get-DashboardUpdateRunPlan.ps1" -Dashboard $root -CandidatesJsonPath $assessmentInventory `
                        -StateJsonPath $assessmentState -PrBatchSize 1 -AsJson | ConvertFrom-Json
                } else {
                    & "$scripts\Get-PrReviewRunPlan.ps1" -Dashboard $root -QueueJsonPath $assessmentQueue `
                        -StateJsonPath $assessmentState -BatchSize 1 -AsJson | ConvertFrom-Json
                }
                Assert-True ($actual.selected_assessments[0].number -eq 94 -and
                    $actual.waiting_assessments.Count -eq 4 -and $actual.selected_prs.Count -eq 0) "$kind independently refills assessment capacity beyond waiting first items."
            }
        }
        $ownerPath = Save-Json 'owner-state.json' $ownerState
        $ownerQueue = Save-Json 'owner-queue.json' @{
            stale_prs = @(@{ number = 52572; live_head_sha = $head; updated_at = $pr.updated_at })
        }
        $plan = & "$scripts\Get-PrReviewDispatchPlan.ps1" -QueueJsonPath $ownerQueue `
            -StateJsonPath $ownerPath -MaxConcurrency 3 -Now $now
        Assert-True ($plan.assignments.Count -eq 0 -and
            $plan.coordinator_actions[0].number -eq 52587) 'Recover numeric PR ownership from the ledger, never coerce a worker UUID into a PR number.'
        Assert-True ($plan.next_check_at -eq $now.AddSeconds(120).ToString('o')) 'Build-slot-only waits must advertise a next check instead of a null wake.'
        $ownerState.build_owner_number = $ownerState.build_owner_id
        $ownerPath = Save-Json 'invalid-owner-state.json' $ownerState
        $failure = ''
        try {
            & "$scripts\Get-PrReviewDispatchPlan.ps1" -QueueJsonPath $ownerQueue `
                -StateJsonPath $ownerPath -Now $now | Out-Null
        } catch { $failure = $_.Exception.Message }
        Assert-True ($failure -match 'build_owner_number') 'Malformed saved build ownership must fail closed.'
    }
    Test-Case 'Parked coverage is not delivery' {
        $parkedPlan = Save-Json 'parked-plan.json' @{ selected_prs = @(); parked_prs = @($candidates[0]) }
        $emptyState = Save-Json 'empty-state.json' @{ prs = @() }
        $plan = & "$scripts\Get-PrReviewDispatchPlan.ps1" -RunPlanJsonPath $parkedPlan -StateJsonPath $emptyState
        Assert-True (-not $plan.complete -and $plan.parked_pr_count -eq 1) 'Parking the entire batch cannot manufacture complete delivered coverage.'
    }
    Test-Case 'Routine volume refresh cannot starve missing scores' {
        $inventory = Save-Json 'assessment-priority.json' @{
            prs=@(
                @{number=90;classification='no_action';live_head_sha=$head;live_updated_at=$now.ToString('o');
                    assessment_required=$true;assessment_reason='refresh_live_volume'}
                @{number=91;classification='no_action';live_head_sha=$head;live_updated_at=$now.AddDays(-2).ToString('o');
                    assessment_required=$true;assessment_reason='missing_readiness'}
            )
            issues=@();summary=@{}
        }
        $priority = & "$scripts\Get-DashboardUpdateRunPlan.ps1" -Dashboard $root -CandidatesJsonPath $inventory `
            -PrBatchSize 1 -AsJson | ConvertFrom-Json
        Assert-True ($priority.selected_assessments[0].number -eq 91) 'Missing assessment precedes a newer already-assessed review volume refresh.'
    }
    Assert-True ((Get-FileHash (Join-Path $root 'all-state.json')).Hash -eq $stateBefore.Hash) 'Planning must never mutate lifetime request history or private state.'
    if ($failures.Count) { throw ($failures -join "`n") }
    Write-Host "Scheduled PR reconciliation tests passed ($script:assertions assertions)."
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force
}
