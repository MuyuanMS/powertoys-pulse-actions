$ErrorActionPreference = 'Stop'
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\..\..'))
$review = Join-Path $root '.github\skills\powertoys-pr-review'
$update = Join-Path $root '.github\skills\powertoys-dashboard-update'
. (Join-Path $review 'scripts\PrReadiness.Common.ps1')
$sandbox = Join-Path ([IO.Path]::GetTempPath()) "pulse-readiness-$([guid]::NewGuid().ToString('N'))"
$temp = Join-Path $sandbox 'dashboard'
New-Item -ItemType Directory -Path (Join-Path $temp 'data\items') -Force | Out-Null
$script:assertions = 0
function Assert($Condition, [string]$Message) {
    $script:assertions++
    if (-not $Condition) { throw "Readiness assertion: $Message" }
}
function Copy-Value($Value) { ConvertFrom-Json -InputObject ($Value | ConvertTo-Json -Depth 60) -DateKind String }
function New-Assessment {
    $r = Get-Content -LiteralPath (Join-Path $review 'assets\readiness-preflight.example.json') -Raw | ConvertFrom-Json -DateKind String
    $r.policy = 'pr-readiness-v1'
    $r
}
function Set-Decision($R) { $R | Add-Member decision (Get-PrReadinessDecision $R) -Force }
function New-Final($Artifact, [int]$New, [int]$Existing, [string]$Policy = 'pr-readiness-v1') {
    $r = New-Assessment
    $r.policy = $Policy
    $r.phase = 'post_review'
    $Artifact.proposed_comments = @(for ($i=0; $i -lt $New; $i++) {
        [pscustomobject]@{ id = "c$i"; disposition = 'proposed'; body = "Finding $i"; kind = 'inline' }
    })
    $r.volume = [pscustomobject]@{
        raw_proposed=$New; distinct_new=$New; existing_unresolved_automatic=$Existing; combined=($New+$Existing)
        proposals = @(for ($i=0; $i -lt $New; $i++) { @{ id="c$i"; decision='new'; reason='Independent source-supported finding' } })
        existing_comments = @(for ($i=0; $i -lt $Existing; $i++) {
            @{ url="https://github.com/microsoft/PowerToys/pull/123#discussion_r$(100+$i)"
               is_resolved=$false; automation_evidence='Saved Pulse provenance marker and unresolved live thread' }
        })
    }
    $n = $New+$Existing
    $limit = if ($Policy -eq 'pr-readiness-v3') { 4 } else { 5 }
    $r.dimensions.volume.score = if ($n -le 3) { 5 } elseif ($n -le $limit) { 4 } elseif ($n -le 10) { 3 } elseif ($n -le 20) { 2 } else { 1 }
    $r.dimensions.volume.evidence = @('https://github.com/microsoft/PowerToys/pull/123')
    if ($n -gt $limit) {
        $r.dimensions.volume.needed = 'Resolve existing feedback and decide which complete review to communicate.'
        $r.maintainer_summary = 'Independent findings exceed the automatic comment budget; maintainer triage needed.'
    }
    $r | Add-Member proposal_digest (Get-PrReadinessProposalDigest $Artifact) -Force
    Set-Decision $r
    return $r
}
try {
    $a = [pscustomobject]@{
        number=123; kind='pr'; head_sha=('a'*40); source_updated_at='2026-12-10T00:00:00Z'
        generated_at='2026-12-10T00:00:00Z'; evaluated_at='2026-12-10T00:00:00Z'
        stage='review_in_progress'; track='review'; owes='us'; pending_author=$false
        proposed_comments=@(); actions=@()
    }
    $r = New-Assessment
    Set-Decision $r
    Assert ($r.decision -eq 'awaiting_review' -and @(Get-PrReadinessErrors $r $a).Count -eq 0) 'passing preflight with pending volume'
    $r.dimensions.volume.score = 5
    Assert (@(Get-PrReadinessErrors $r $a) -match 'must be null') 'preflight cannot fabricate volume'
    $r = New-Assessment
    $r.dimensions.architecture.score=3; $r.dimensions.architecture.needed='Find the accepted architecture decision.'
    Set-Decision $r
    Assert ($r.decision -eq 'needs_context' -and @(Get-PrReadinessErrors $r $a).Count -eq 0) 'uncertainty is separate from grounded rejection'
    $r.dimensions.architecture.score=2; Set-Decision $r
    Assert ($r.decision -eq 'hold') 'one low dimension cannot be averaged away'
    $r.dimensions.architecture.evidence=@()
    Assert (@(Get-PrReadinessErrors $r $a) -match 'requires evidence') 'grounded holds require evidence'
    $r = New-Assessment; $r.dimensions.completeness.score=2; $r.dimensions.completeness.needed='Implement the core integration.'; Set-Decision $r
    Assert (@(Get-PrReadinessErrors $r $a) -match 'consolidated') 'foundational hold requires maintainer summary'
    foreach ($case in @(@(0,5),@(3,5),@(4,4),@(5,4),@(6,3),@(10,3),@(11,2),@(20,2),@(21,1))) {
        $r = New-Final $a 0 $case[0]
        Assert ($r.dimensions.volume.score -eq $case[1] -and @(Get-PrReadinessErrors $r $a).Count -eq 0) "volume boundary $($case[0])"
    }
    $r = New-Final $a 0 0
    Assert ($r.decision -eq 'nothing_to_post') 'zero findings are not a postable bundle'
    foreach ($count in @(6, 10, 11)) {
        $r = New-Final $a 1 ($count - 1)
        Assert ($r.decision -eq 'hold') "v1 retains the original five-comment budget at $count"
        $r.policy = 'pr-readiness-v2'
        Set-Decision $r
        $expected = if ($count -le 10) { 'eligible' } else { 'hold' }
        Assert ($r.decision -eq $expected -and @(Get-PrReadinessErrors $r $a).Count -eq 0) "v2 bounded volume at $count"
    }
    Assert ((Get-Content (Join-Path $review 'assets\readiness-preflight.example.json') -Raw | ConvertFrom-Json).policy -eq 'pr-readiness-v3') 'new assessments explicitly select the four-comment policy'
    foreach ($case in @(@(0,5),@(3,5),@(4,4),@(5,3),@(10,3),@(11,2),@(20,2),@(21,1))) {
        $newCount = if ($case[0] -eq 0) { 0 } else { 1 }
        $r = New-Final $a $newCount ($case[0] - $newCount) 'pr-readiness-v3'
        $expected = if ($case[0] -eq 0) { 'nothing_to_post' } elseif ($case[0] -le 4) { 'eligible' } else { 'hold' }
        Assert ($r.dimensions.volume.score -eq $case[1] -and $r.decision -eq $expected -and
            @(Get-PrReadinessErrors $r $a).Count -eq 0) "v3 counts new plus existing roots without changing historical policies: $($case[0])"
    }
    $r = New-Final $a 1 4 'pr-readiness-v3'
    $r.dimensions.volume.score = 4; Set-Decision $r
    Assert (@(Get-PrReadinessErrors $r $a) -match 'count thresholds') 'v3 cannot use a legacy score4 to approve five comments'
    $r = New-Final $a 1 4 'pr-readiness-v3'
    $r.maintainer_summary = ''
    Assert (@(Get-PrReadinessErrors $r $a) -match 'consolidated') 'five-comment v3 holds retain a consolidated summary'
    $r = New-Final $a 1 4
    Assert ($r.decision -eq 'eligible' -and @(Get-PrReadinessErrors $r $a).Count -eq 0) 'v1 five-comment records retain their historical decision'
    $r = New-Final $a 1 7; $r.policy = 'pr-readiness-v2'
    $r.dimensions.architecture.score = 3; $r.dimensions.architecture.needed = 'Resolve the scoped design decision.'
    Set-Decision $r
    Assert ($r.decision -eq 'needs_context') 'v2 cannot average architectural uncertainty away with reasonable volume'
    $r.dimensions.architecture.score = 4; Set-Decision $r
    $r.maintainer_summary = $null
    Assert (@(Get-PrReadinessErrors $r $a) -match 'consolidated') 'v2 still requires a summary above five'
    $r.policy = 'pr-readiness-v99'
    Assert (@(Get-PrReadinessErrors $r $a) -match 'Unsupported') 'unknown future policies fail closed'
    $r = New-Final $a 2 3
    $r.policy = 'pr-readiness-v2'
    $r.dimensions.architecture.score = 3
    $r.dimensions.architecture.needed = 'Resolve the host-isolation direction separately.'
    $r.maintainer_summary = 'These localized corrections do not settle the host-isolation decision; that direction remains unresolved.'
    $r | Add-Member feedback_scope ([pscustomobject]@{
        kind = 'localized_existing_behavior'; unresolved_dimensions = @('architecture')
        findings = @('c0', 'c1' | ForEach-Object { [pscustomobject]@{
            id = $_; independence_rationale = 'Restores the existing setting mapping regardless of host isolation.'
            counterevidence_disposition = 'The open design discussion does not change this established mapping.'
            evidence = @("https://github.com/microsoft/PowerToys/blob/$($a.head_sha)/src/Test.cs#L1-L5")
        } })
    })
    Set-Decision $r
    Assert ($r.decision -eq 'eligible' -and @(Get-PrReadinessErrors $r $a).Count -eq 0) 'v2 permits proven local feedback without pretending an unsettled architectural decision is green'
    $public = ConvertTo-PublicPrReadiness $r
    Assert (@(Get-PrReadinessErrors (Copy-Value $public) $a).Count -eq 0 -and
        $public.dimensions.architecture.score -eq 3 -and $public.dimensions.architecture.needed) 'scoped public projection retains the uncertainty and exact finding evidence'
    $a | Add-Member review_readiness $r -Force
    Assert ((Get-PrReadinessSummary $a).eligibility_scope -eq 'localized_feedback') 'index distinguishes limited feedback eligibility'
    $v3 = Copy-Value $r; $v3.policy = 'pr-readiness-v3'
    $v3.dimensions.volume.score = 3
    $v3.dimensions.volume.needed = 'Resolve existing automatic roots before adding the complete new feedback.'
    Set-Decision $v3
    Assert ($v3.decision -eq 'hold' -and @(Get-PrReadinessErrors $v3 $a).Count -eq 0) 'v3 localized scope cannot bypass the volume hold at five comments'
    $v3.volume.existing_comments = @($v3.volume.existing_comments | Select-Object -First 2)
    $v3.volume.existing_unresolved_automatic = 2; $v3.volume.combined = 4
    $v3.dimensions.volume.score = 4; Set-Decision $v3
    Assert ($v3.decision -eq 'eligible' -and @(Get-PrReadinessErrors $v3 $a).Count -eq 0) 'v3 retains source-proven local scope within the four-comment cap'
    foreach ($case in @('missing-finding', 'duplicate-finding', 'unpinned-source', 'missing-rebuttal', 'missing-summary', 'wrong-dimension')) {
        $bad = Copy-Value $r
        switch ($case) {
            'missing-finding' { $bad.feedback_scope.findings = @($bad.feedback_scope.findings[0]) }
            'duplicate-finding' { $bad.feedback_scope.findings += $bad.feedback_scope.findings[0] }
            'unpinned-source' { $bad.feedback_scope.findings[0].evidence = @('https://github.com/microsoft/PowerToys/pull/123') }
            'missing-rebuttal' { $bad.feedback_scope.findings[0].counterevidence_disposition = '' }
            'missing-summary' { $bad.maintainer_summary = '' }
            'wrong-dimension' { $bad.feedback_scope.unresolved_dimensions = @('feature_behavior') }
        }
        Set-Decision $bad
        Assert ($bad.decision -eq 'needs_context' -and @(Get-PrReadinessErrors $bad $a).Count -gt 0) "invalid scoped exception cannot redeem uncertainty: $case"
    }
    $bad = Copy-Value $r; $bad.dimensions.architecture.score = 2; Set-Decision $bad
    Assert ($bad.decision -eq 'hold') 'scoped feedback cannot override a grounded direction rejection'
    $bad = Copy-Value $r; $bad.policy = 'pr-readiness-v1'; Set-Decision $bad
    Assert ($bad.decision -eq 'needs_context' -and @(Get-PrReadinessErrors $bad $a) -match 'final v2') 'v1 cannot silently acquire a scoped exception'
    $bad = Copy-Value $r; $bad.phase = 'preflight'; Set-Decision $bad
    Assert ($bad.decision -eq 'needs_context') 'preflight cannot pre-certify unknown final feedback'
    $bad = Copy-Value $r; $bad.dimensions.architecture.needed = ''
    Assert (@(Get-PrReadinessErrors $bad $a) -match 'below 4') 'scoped eligibility never removes the clarification needed for direction'
    $r = New-Final $a 2 3
    Assert ($r.decision -eq 'eligible' -and @(Get-PrReadinessErrors $r $a).Count -eq 0) 'combined existing and proposed count'
    $r.volume.existing_comments[1].url=$r.volume.existing_comments[0].url
    Assert (@(Get-PrReadinessErrors $r $a) -match 'Duplicate existing') 'do not count the same posted root twice'
    $r = New-Final $a 2 2
    foreach ($comment in $r.volume.existing_comments) {
        $comment.url = 'https://github.com/microsoft/PowerToys/pull/123#pullrequestreview-100'
    }
    $r.volume.existing_comments[0].finding_id = 'first-independent-finding'
    $r.volume.existing_comments[1].finding_id = 'second-independent-finding'
    Assert (@(Get-PrReadinessErrors $r $a).Count -eq 0) 'independent standalone findings may share their real review permalink'
    $public = ConvertTo-PublicPrReadiness $r
    Assert ($public.volume.existing_comments[1].finding_id -eq 'second-independent-finding') 'public projection preserves standalone finding identity'
    Assert (@(Get-PrReadinessErrors (Copy-Value $public) $a).Count -eq 0) 'shared-permalink identities survive public JSON round trip'
    $r.volume.existing_comments[1].finding_id = 'invalid finding identity'
    Assert (@(Get-PrReadinessErrors $r $a) -match 'finding_id') 'malformed standalone identities are rejected'
    $r.volume.existing_comments[1].finding_id = 'first-independent-finding'
    Assert (@(Get-PrReadinessErrors $r $a) -match 'Duplicate existing') 'one standalone finding cannot be counted twice'
    $r.volume.existing_comments[1].Remove('finding_id')
    Assert (@(Get-PrReadinessErrors $r $a) -match 'Duplicate existing') 'whole-review and per-finding counting cannot overlap'
    $r = New-Final $a 2 2
    $r.volume.existing_comments[0].finding_id = 'split-inline-root'
    Assert (@(Get-PrReadinessErrors $r $a) -match 'finding_id') 'inline root comments cannot be split into extra counted findings'
    $r = New-Final $a 2 0
    $a.proposed_comments[0].body='Changed after evaluation'
    Assert (@(Get-PrReadinessErrors $r $a) -match 'proposal_digest') 'changed body invalidates final assessment'
    $r = New-Final $a 2 0
    $r.head_sha='b'*40
    Assert (@(Get-PrReadinessErrors $r $a) -match 'artifact head') 'stale head rejected'
    $r = New-Final $a 2 0
    $r.source_updated_at='2026-12-09T00:00:00Z'
    Assert (@(Get-PrReadinessErrors $r $a) -match 'source_updated_at') 'stale discussion rejected'
    $r = New-Final $a 2 0
    $a | Add-Member review_readiness $r -Force
    Assert ((Get-PrReadinessSummary $a -CurrentSourceUpdatedAt '2026-12-11T00:00:00Z').decision -eq 'needs_revalidation') 'stale index context cannot display eligible'
    $r = New-Final $a 2 0
    $r.volume.proposals[1].decision='duplicate'; $r.volume.proposals[1].duplicate_of='c0'
    $r.volume.distinct_new=1; $r.volume.combined=1; Set-Decision $r
    Assert (@(Get-PrReadinessErrors $r $a).Count -eq 0) 'explicit deduplication retains all evidence'
    $r.volume.proposals[1].duplicate_of='invented'
    Assert (@(Get-PrReadinessErrors $r $a) -match 'must identify') 'invented duplicate targets rejected'
    $r.volume.proposals[1].duplicate_of='c0'
    foreach($p in $a.proposed_comments) { $p | Add-Member selection_group @{id='atomic';atomic=$true} }
    $r.proposal_digest=Get-PrReadinessProposalDigest $a
    Assert (@(Get-PrReadinessErrors $r $a) -match 'atomic group') 'atomic groups cannot be partly deduplicated'
    $r = New-Assessment; Set-Decision $r; $a.proposed_comments=@()
    $a | Add-Member review_readiness $r -Force
    $r | Add-Member private_trace 'C:\private\trace.log'
    . (Join-Path $update 'scripts\PublicPrArtifact.ps1')
    $projected = ConvertTo-PublicPrArtifact $a
    Assert (-not $projected.review_readiness.private_trace) 'private extension fields are projected out'
    $a.review_readiness=ConvertTo-PublicPrReadiness $r
    $path=Join-Path $temp 'data\items\123.json'
    $a | ConvertTo-Json -Depth 60 | Set-Content $path
    @{items=@(@{number=123;kind='pr';stage='review_in_progress'})} | ConvertTo-Json -Depth 10 | Set-Content (Join-Path $temp 'data\index.json')
    & (Join-Path $update 'scripts\Test-DashboardArtifacts.ps1') -Dashboard $temp -Numbers 123 -RequireReadiness
    & (Join-Path $root 'Sanitize-ActionData.ps1') -DataPath (Join-Path $temp 'data') -PrivateStatePath (Join-Path $sandbox 'receipts')
    $saved=Get-Content $path -Raw | ConvertFrom-Json -DateKind String
    Assert ($saved.review_readiness.dimensions.volume.score -eq $null) 'sanitizer preserves pending volume'
    $index=Get-Content (Join-Path $temp 'data\index.json') -Raw | ConvertFrom-Json
    Assert ($index.items[0].review_readiness.decision -eq 'awaiting_review') 'index gets four-score summary'
    & (Join-Path $update 'scripts\Set-PrReviewCheckpoint.ps1') -Dashboard $temp -Number 123 -HeadSha $a.head_sha `
        -SourceUpdatedAt $a.source_updated_at -Phase queued -Detail 'Continue the current assessment.' -PrivateStatePath (Join-Path $sandbox 'receipts')
    $saved=Get-Content $path -Raw | ConvertFrom-Json -DateKind String
    Assert ($saved.review_readiness.decision -eq 'awaiting_review') 'same-input checkpoint preserves preflight assessment'
    $r=New-Assessment; $r.dimensions.architecture.score=2; $r.dimensions.architecture.needed='Agree the redesign.'; Set-Decision $r
    $a.review_readiness=$r; $a | ConvertTo-Json -Depth 60 | Set-Content $path
    $live=Join-Path $temp 'live.json'
    @(@{number=123;headRefOid=$a.head_sha;updatedAt=$a.source_updated_at;isDraft=$false;labels=@()}) | ConvertTo-Json -Depth 10 -AsArray | Set-Content $live
    $q=& (Join-Path $update 'scripts\Get-PrReadinessQueue.ps1') -Dashboard $temp -PullRequestsJsonPath $live | ConvertFrom-Json
    Assert ($q.stale_prs.Count -eq 0) 'current low scores are complete assessment work'
    $q=& (Join-Path $update 'scripts\Get-PrReadinessQueue.ps1') -Dashboard $temp -PullRequestsJsonPath $live -ReassessHolds | ConvertFrom-Json
    Assert ($q.stale_prs.Count -eq 1) 'explicit recheck can release parked context work'
    $q=& (Join-Path $update 'scripts\Get-StalePrReviewQueue.ps1') -Dashboard $temp -PullRequestsJsonPath $live -AsJson | ConvertFrom-Json
    Assert ($q.stale_count -eq 1 -and $q.stale_prs[0].work_type -eq 'full_review') 'low assessment never suppresses missing cloud review'
    $r.dimensions.architecture.score=4; Set-Decision $r
    $r | ConvertTo-Json -Depth 60 | Set-Content (Join-Path $temp 'assessment.json')
    & (Join-Path $update 'scripts\Set-PrReadiness.ps1') -ArtifactPath $path -AssessmentPath (Join-Path $temp 'assessment.json') -OutputPath (Join-Path $temp 'candidate.json')
    & (Join-Path $review 'scripts\Test-PrReadiness.ps1') -ArtifactPath (Join-Path $temp 'candidate.json') -RequireReadiness
    $a.review_readiness=$r; $a.stage='review_in_progress'
    $a | ConvertTo-Json -Depth 60 | Set-Content $path
    $q=& (Join-Path $update 'scripts\Get-StalePrReviewQueue.ps1') -Dashboard $temp -PullRequestsJsonPath $live -AsJson | ConvertFrom-Json
    Assert ($q.stale_count -eq 1 -and $q.stale_prs[0].work_type -eq 'full_review') 'passing preflight remains queued for substantive review'
    $a.stage='review_ready'; $a.review_readiness=$null
    $a | ConvertTo-Json -Depth 60 | Set-Content $path
    $q=& (Join-Path $update 'scripts\Get-StalePrReviewQueue.ps1') -Dashboard $temp -PullRequestsJsonPath $live -AsJson | ConvertFrom-Json
    Assert ($q.stale_count -eq 0 -and $q.assessment_prs.Count -eq 1) 'current legacy reviews need only the independent assessment queue'
    $queuePath=Join-Path $temp 'queue.json'
    $q | ConvertTo-Json -Depth 20 | Set-Content $queuePath
    $issuesPath=Join-Path $temp 'issues.json'; '[]' | Set-Content $issuesPath
    $issueQueuePath=Join-Path $temp 'issue-queue.json'; '{"issues":[]}' | Set-Content $issueQueuePath
    $inventory=& (Join-Path $update 'scripts\Get-DashboardUpdateCandidates.ps1') -Dashboard $temp `
        -PullRequestsJsonPath $live -IssuesJsonPath $issuesPath -PrQueueJsonPath $queuePath -IssueQueueJsonPath $issueQueuePath -AsJson | ConvertFrom-Json
    Assert ($inventory.prs[0].classification -eq 'no_action' -and $inventory.prs[0].assessment_required) 'normal discovery tracks assessment independently of current cloud review'
    $inventoryPath=Join-Path $temp 'inventory.json'; $inventory | ConvertTo-Json -Depth 20 | Set-Content $inventoryPath
    $statePath=Join-Path $sandbox 'state.json'
    @{
        prs=@(@{
            number=123; head_sha=$a.head_sha; worker_status='idle'; phase='completed_no_action'; round=3
            coordinator_no_action_disposition=@{
                number=123; head_sha=$a.head_sha; source_updated_at=$a.source_updated_at
                assessment_complete=$true; outcome='no_supported_author_change'; clean_review=$false; approval=$false
                assessment_evidence='Saved substantive assessment'; artifact_delivery_receipt='Saved delivered review'
            }
        })
    } | ConvertTo-Json -Depth 20 | Set-Content $statePath
    $stateHash=(Get-FileHash $statePath).Hash
    $plan=& (Join-Path $update 'scripts\Get-DashboardUpdateRunPlan.ps1') -Dashboard $temp `
        -CandidatesJsonPath $inventoryPath -StateJsonPath $statePath -PrBatchSize 1 -AsJson | ConvertFrom-Json
    Assert ($plan.selected_pr_count -eq 0 -and $plan.selected_assessment_count -eq 1) 'assessment selection does not consume a cloud-review batch slot'
    $planPath=Join-Path $temp 'plan.json'; $plan | ConvertTo-Json -Depth 20 | Set-Content $planPath
    $dispatch=& (Join-Path $update 'scripts\Get-PrReviewDispatchPlan.ps1') -RunPlanJsonPath $planPath -StateJsonPath $statePath
    Assert ($dispatch.assessment_assignments[0].action -eq 'assess_readiness' -and
        -not $dispatch.assessment_assignments[0].needs_build_slot) 'independent backfill at the request cap needs no request or build slot'
    Assert ((Get-FileHash $statePath).Hash -eq $stateHash) 'assessment routing preserves lifetime request history'
    $saved=Get-Content $statePath -Raw | ConvertFrom-Json -DateKind String
    $saved.prs[0].phase='waiting_copilot'
    $saved.prs[0] | Add-Member request @{head_sha=$a.head_sha;requested_at='2026-12-10T00:00:00Z';fork_repo='example/fork';fork_pr=1}
    $saved.prs[0] | Add-Member review @{submitted=$true;head_matches=$true}
    $saved | ConvertTo-Json -Depth 20 | Set-Content $statePath
    $dispatch=& (Join-Path $update 'scripts\Get-PrReviewDispatchPlan.ps1') -RunPlanJsonPath $planPath -StateJsonPath $statePath
    Assert ($dispatch.assignments[0].action -eq 'process_review') 'readiness backfill cannot abandon a saved submitted cloud request'
    $a.review_readiness=New-Final $a 0 0
    $a | ConvertTo-Json -Depth 60 | Set-Content $path
    $q=& (Join-Path $update 'scripts\Get-StalePrReviewQueue.ps1') -Dashboard $temp -PullRequestsJsonPath $live -AsJson | ConvertFrom-Json
    Assert ($q.stale_count -eq 0) 'completed assessment clears the drain queue instead of looping forever'
    $q | ConvertTo-Json -Depth 20 | Set-Content $queuePath
    $inventory=& (Join-Path $update 'scripts\Get-DashboardUpdateCandidates.ps1') -Dashboard $temp `
        -PullRequestsJsonPath $live -IssuesJsonPath $issuesPath -PrQueueJsonPath $queuePath -IssueQueueJsonPath $issueQueuePath -AsJson | ConvertFrom-Json
    Assert ($inventory.prs[0].classification -eq 'no_action' -and $inventory.prs[0].assessment_required) 'next normal tick refreshes volume without queueing cloud review'
    $a.review_readiness.dimensions.architecture.score=2
    $a.review_readiness.dimensions.architecture.needed='Establish agreement for the redesign.'
    Set-Decision $a.review_readiness
    $a | ConvertTo-Json -Depth 60 | Set-Content $path
    $inventory=& (Join-Path $update 'scripts\Get-DashboardUpdateCandidates.ps1') -Dashboard $temp `
        -PullRequestsJsonPath $live -IssuesJsonPath $issuesPath -PrQueueJsonPath $queuePath -IssueQueueJsonPath $issueQueuePath -AsJson | ConvertFrom-Json
    Assert ($inventory.prs[0].classification -eq 'no_action' -and $inventory.prs[0].assessment_required) 'low final scores do not change cloud-review freshness or stop live volume assessment'
    $a.review_readiness = New-Assessment
    Set-Decision $a.review_readiness
    $a.stage = 'awaiting_review_approval'
    $a.actions = @(@{type='post_review';review=@{head_sha=$a.head_sha}})
    $a | ConvertTo-Json -Depth 60 | Set-Content $path
    $q=& (Join-Path $update 'scripts\Get-StalePrReviewQueue.ps1') -Dashboard $temp -PullRequestsJsonPath $live -AsJson | ConvertFrom-Json
    Assert ($q.stale_count -eq 0 -and $q.assessment_prs[0].reason -eq 'finalize_volume') 'a cloud draft published after preflight queues final volume without redundant cloud review'
    $q | ConvertTo-Json -Depth 20 | Set-Content $queuePath
    $inventory=& (Join-Path $update 'scripts\Get-DashboardUpdateCandidates.ps1') -Dashboard $temp `
        -PullRequestsJsonPath $live -IssuesJsonPath $issuesPath -PrQueueJsonPath $queuePath -IssueQueueJsonPath $issueQueuePath -AsJson | ConvertFrom-Json
    Assert ($inventory.prs[0].assessment_required -and $inventory.prs[0].assessment_reason -eq 'finalize_volume') 'delta discovery also finalizes pending volume after an independently published cloud draft'
    $a.review_readiness = New-Final $a 1 0
    $assessmentPath = Join-Path $temp 'final-assessment.json'
    $a.review_readiness | ConvertTo-Json -Depth 60 | Set-Content $assessmentPath
    $a.proposed_comments[0].body = 'Updated after the assessor read the snapshot'
    $a | ConvertTo-Json -Depth 60 | Set-Content $path
    $failure = ''
    try {
        & (Join-Path $update 'scripts\Set-PrReadiness.ps1') -ArtifactPath $path `
            -AssessmentPath $assessmentPath -OutputPath (Join-Path $temp 'stale-join.json')
    } catch { $failure = $_.Exception.Message }
    Assert ($failure -match 'proposal_digest.*stale' -and -not (Test-Path (Join-Path $temp 'stale-join.json'))) 'parallel stale assessment cannot be re-signed over newer review bodies'
    Write-Host "Readiness tests passed ($script:assertions assertions)."
} finally {
    Remove-Item -LiteralPath $sandbox -Recurse -Force
}
