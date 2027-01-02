$ErrorActionPreference = 'Stop'
$repository = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\..\..'))
$scripts = Join-Path $PSScriptRoot '..\scripts'
. (Join-Path $repository 'Emit.Assessments.ps1')
. (Join-Path $repository 'Emit.Scoped.ps1')
$root = Join-Path $repository ('.assessment-tests-' + [guid]::NewGuid().ToString('N'))
$dashboard = Join-Path $root 'dashboard'
$candidateData = Join-Path $root 'candidate\data'
$metadataPath = Join-Path $root 'live.json'
$receiptPath = Join-Path $root 'assessment-receipt.json'
$indexPath = Join-Path $dashboard 'data\index.json'
$jsPath = Join-Path $dashboard 'data\index.js'
$script:assertions = 0
function Assert($Condition, [string]$Message) {
    $script:assertions++
    if (-not $Condition) { throw "Assessment assertion: $Message" }
}
function Assert-Fails([scriptblock]$Action, [string]$Pattern) {
    $message = ''
    try { & $Action | Out-Null } catch { $message = $_.Exception.Message }
    Assert ($message -match $Pattern) "Expected '$Pattern', got '$message'"
}
function Copy-Value($Value) { $Value | ConvertTo-Json -Depth 60 | ConvertFrom-Json -DateKind String }
function Write-Json($Value, [string]$Path) {
    [IO.File]::WriteAllText($Path, (ConvertTo-Json -InputObject $Value -Depth 60), [Text.UTF8Encoding]::new($false))
}
function Write-Index($Value) {
    Write-Json $Value $indexPath
    [IO.File]::WriteAllText($jsPath, ('window.BOARD_INDEX = ' + (Get-Content $indexPath -Raw) + ';'))
}
function New-Assessment([int]$Number) {
    $r = Get-Content -LiteralPath (Join-Path $repository '.github\skills\powertoys-pr-review\assets\readiness-preflight.example.json') -Raw |
        ConvertFrom-Json -DateKind String
    $r.dimensions.architecture.score = 3
    $r.dimensions.architecture.needed = 'Confirm the accepted integration contract.'
    $r | Add-Member decision (Get-PrReadinessDecision $r) -Force
    ConvertTo-PublicPrAssessment $r -Number $Number
}
function Invoke-Publish([int[]]$Selected = @(1000), [switch]$ValidateOnly, [switch]$Receipt, [string]$Withdrawal) {
    $p = @{
        Dashboard = $dashboard; Numbers = $Selected; CandidateDataPath = $candidateData
        LiveMetadataPath = $metadataPath; ValidateOnly = $ValidateOnly
    }
    if ($Receipt) { $p.ValidationReceiptPath = $receiptPath }
    if ($Withdrawal) { $p.FinalityWithdrawalReceiptPath = $Withdrawal }
    Invoke-ScopedAssessmentDataGeneration @p
}
try {
    New-Item -ItemType Directory -Path (Join-Path $dashboard 'data\items'), (Join-Path $candidateData 'assessments') -Force | Out-Null
    $numbers = @(1000..1049)
    $live = @()
    $rows = @()
    $reviewHashes = @{}
    foreach ($number in $numbers) {
        $r = New-Assessment $number
        Write-Json $r (Join-Path $candidateData "assessments\$number.json")
        $review = [pscustomobject]@{
            number = $number; kind = 'pr'; track = 'review'; stage = 'review_ready'; head_sha = $r.head_sha
            source_updated_at = $r.source_updated_at; generated_at = $r.assessed_at; evaluated_at = $r.assessed_at
            actions = @(@{ type = 'post_review'; label = 'Post proposed review'; review = @{ body = 'Needs author change'; event = 'COMMENT' } })
            proposed_comments = @(@{ id = 'ungrounded'; body = 'Fix the source defect.'; disposition = 'proposed' })
            validation = @{ upstream_head = @{ head_sha = $r.head_sha; result = 'passed' } }
            review_readiness = @{ original = 'Never rewritten by assessment publication' }
        }
        if ($number -in 1040..1042) { $review.head_sha = 'b' * 40 }
        if ($number -in 1043..1049) { $review.source_updated_at = '2026-12-09T00:00:00Z' }
        $path = Join-Path $dashboard "data\items\$number.json"
        Write-Json $review $path
        $reviewHashes[$number] = (Get-FileHash -LiteralPath $path).Hash
        $live += [pscustomobject]@{
            number = $number; headRefOid = $r.head_sha; updatedAt = $r.source_updated_at
            isDraft = $false; state = 'OPEN'; title = "Independent $number"; labels = @()
        }
        $rows += [pscustomobject]@{
            number = $number; kind = 'pr'; title = "Retained $number"; stage = 'review_ready'; primary_action = @{ type = 'post_review' }
            updated_at = $review.source_updated_at; review_readiness = @{ decision = 'legacy'; pin = 'unchanged' }
            review_request_history = @('retained'); proposed_open = 1; has_artifact = $true
        }
    }
    $unselected = [pscustomobject]@{ number = 2000; kind = 'pr'; custom = @{ opaque = @(3, 1, 2) } }
    $index = [pscustomobject]@{
        generated_at = '2026-12-01T00:00:00Z'; artifact_numbers = $numbers
        counts = @{ open_prs = 51; open_issues = 0; community = 51; artifacts = 50 }
        impact = @{ comments_drafted = 999 }; items = @($rows) + @($unselected)
    }
    Write-Index $index
    Write-Json $live $metadataPath
    $originalRows = @{}
    foreach ($row in $rows) { $originalRows[$row.number] = Get-ArtifactContentDigest $row }
    $baselineIndex = Get-FileHash -LiteralPath $indexPath
    $validated = Invoke-Publish $numbers -ValidateOnly
    Assert ($validated.validated_only -and -not (Test-Path (Join-Path $dashboard 'data\assessments'))) 'ValidateOnly never creates assessment directory'
    Assert ((Get-FileHash -LiteralPath $indexPath).Hash -eq $baselineIndex.Hash -and
        -not (Test-Path (Join-Path $dashboard '.scoped-generation.lock'))) 'ValidateOnly performs no writes or locking'
    & (Join-Path $scripts 'Test-PrAssessment.ps1') -Dashboard (Join-Path $root 'candidate') -Numbers $numbers `
        -LiveMetadataPath $metadataPath -OutputReceiptPath $receiptPath | Out-Null
    $result = Invoke-Publish $numbers -Receipt
    Assert ($result.changed_files.Count -eq 52) '40 ungrounded reviews, 3 old heads and 7 old contexts independently publish'
    $after = Get-Content $indexPath -Raw | ConvertFrom-Json -DateKind String
    foreach ($number in $numbers) {
        Assert ((Get-FileHash -LiteralPath (Join-Path $dashboard "data\items\$number.json")).Hash -eq $reviewHashes[$number]) "review bytes unchanged $number"
        $row = Copy-Value (@($after.items | Where-Object number -EQ $number)[0])
        Assert ($row.assessment.decision -eq 'needs_context') "independent summary $number"
        $row.PSObject.Properties.Remove('assessment')
        Assert ((Get-ArtifactContentDigest $row) -ceq $originalRows[$number]) "review index metadata unchanged $number"
    }
    Assert ($after.counts.assessments -eq 50 -and $after.assessment_numbers.Count -eq 50 -and
        ($after.artifact_numbers -join ',') -ceq ($numbers -join ',')) 'assessment manifest is independent of artifact manifest'
    Assert ((Get-ArtifactContentDigest $after.items[-1]) -ceq (Get-ArtifactContentDigest $unselected)) 'unselected index row untouched'
    Assert ((Invoke-Publish $numbers -Receipt).changed_files.Count -eq 0) 'repeated publication is a byte-level no-op'
    $queue = & (Join-Path $scripts 'Get-PrReadinessQueue.ps1') -Dashboard $dashboard -PullRequestsJsonPath $metadataPath | ConvertFrom-Json
    Assert ($queue.stale_prs.Count -eq 40 -and
        ($queue.stale_prs.number -join ',') -ceq ((1000..1039) -join ',') -and
        @($queue.stale_prs | Where-Object { $_.work_type -ne 'readiness_only' -or $_.reason -ne 'finalize_volume' }).Count -eq 0) `
        'current context assessments finalize available review volume without requeueing stale reviews'
    $currentAssessmentPath = Join-Path $dashboard 'data\assessments\1000.json'
    $currentAssessment = Get-Content $currentAssessmentPath -Raw | ConvertFrom-Json -DateKind String
    $held = Copy-Value $currentAssessment
    $held.dimensions.architecture.score = 2
    $held.decision = Get-PrReadinessDecision $held
    Write-Json $held $currentAssessmentPath
    $heldQueue = & (Join-Path $scripts 'Get-PrReadinessQueue.ps1') -Dashboard $dashboard `
        -PullRequestsJsonPath $metadataPath -Numbers @(1000) | ConvertFrom-Json
    Assert ($heldQueue.stale_prs.Count -eq 1 -and $heldQueue.stale_prs[0].reason -eq 'finalize_volume' -and
        $heldQueue.stale_prs[0].work_type -eq 'readiness_only') 'a hold does not suppress available final-volume work'
    Write-Json $currentAssessment $currentAssessmentPath
    $queue = & (Join-Path $scripts 'Get-PrReadinessQueue.ps1') -Dashboard $dashboard -PullRequestsJsonPath $metadataPath -ReassessHolds | ConvertFrom-Json
    Assert ($queue.stale_prs.Count -eq 50) 'explicit reassessment still schedules independent lane'
    Assert-Fails { & (Join-Path $scripts 'Test-DashboardArtifacts.ps1') -Dashboard $dashboard -Numbers 1000 -RequireFindingGrounding 2>$null } 'validation failed'
    $candidatePath = Join-Path $candidateData 'assessments\1000.json'
    $good = Get-Content $candidatePath -Raw | ConvertFrom-Json -DateKind String
    $bad = Copy-Value $good
    $bad | Add-Member private_trace 'C:\private\trace'
    Write-Json $bad $candidatePath
    Assert-Fails { Invoke-Publish } 'canonical public|local paths'
    Write-Json $good $candidatePath
    $live[0].headRefOid = 'c' * 40; Write-Json $live $metadataPath
    Assert-Fails { Invoke-Publish } 'live head/context'
    $live[0].headRefOid = $good.head_sha; $live[0].updatedAt = '2026-12-11T00:00:00Z'; Write-Json $live $metadataPath
    Assert-Fails { Invoke-Publish } 'live head/context'
    $live[0].updatedAt = $good.source_updated_at; Write-Json $live $metadataPath
    $live[0].isDraft = 'false'; Write-Json $live $metadataPath
    Assert-Fails { Invoke-Publish } 'eligible live'
    $live[0].isDraft = $false; Write-Json $live $metadataPath
    $bad = Copy-Value $good; $bad.assessed_at = '2026-12-10T01:00:00Z'; Write-Json $bad $candidatePath
    Assert-Fails { Invoke-Publish -Receipt } 'validation receipt'
    Write-Json $good $candidatePath
    $newer = Copy-Value $good
    $newer.assessed_at = '2026-12-10T01:00:00Z'
    Write-Json $newer $candidatePath
    $rollbackPaths = @($indexPath, $jsPath, (Join-Path $dashboard 'data\assessments\1000.json'))
    $rollbackHashes = @{}
    foreach ($path in $rollbackPaths) { $rollbackHashes[$path] = (Get-FileHash -LiteralPath $path).Hash }
    $lockedJs = [IO.File]::Open($jsPath, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
    try { Assert-Fails { Invoke-Publish } 'being used|denied|access|another process' }
    finally { $lockedJs.Dispose() }
    foreach ($path in $rollbackPaths) {
        Assert ((Get-FileHash -LiteralPath $path).Hash -ceq $rollbackHashes[$path]) 'partial publication rolls back sidecar and indexes'
    }
    Write-Json $good $candidatePath
    $savedIndex = Get-Content $indexPath -Raw | ConvertFrom-Json -DateKind String
    foreach ($manifest in @(@(1000, 1000), @(-1), @('1000'), @(1000.5))) {
        $badIndex = Copy-Value $savedIndex; $badIndex.assessment_numbers = @($manifest); Write-Index $badIndex
        Assert-Fails { Invoke-Publish } 'distinct positive|manifest/count'
    }
    $badIndex = Copy-Value $savedIndex; $badIndex.counts.assessments = 49; Write-Index $badIndex
    Assert-Fails { Invoke-Publish } 'manifest/count'
    Write-Index $savedIndex
    [IO.File]::WriteAllText($jsPath, 'window.BOARD_INDEX = {};')
    Assert-Fails { Invoke-Publish } 'disagree'
    Write-Index $savedIndex
    $bad = Copy-Value $good; $bad.assessed_at = '2026-12-10T00:00:00.001Z'
    Write-Json $bad (Join-Path $dashboard 'data\assessments\1000.json')
    Assert-Fails { Invoke-Publish } 'older or conflicting'
    Write-Json $good (Join-Path $dashboard 'data\assessments\1000.json')
    $lock = [IO.File]::Open((Join-Path $dashboard '.scoped-generation.lock'), [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
    try { Assert-Fails { Invoke-Publish } 'already exists|being used|exists' }
    finally { $lock.Dispose(); Remove-Item -LiteralPath (Join-Path $dashboard '.scoped-generation.lock') }
    $withoutReview = Copy-Value $good; $withoutReview.number = 2000
    Write-Json $withoutReview (Join-Path $candidateData 'assessments\2000.json')
    $live += [pscustomobject]@{ number=2000; headRefOid=$good.head_sha; updatedAt=$good.source_updated_at; isDraft=$false; labels=@() }
    Write-Json $live $metadataPath
    Assert ((Invoke-Publish @(2000)).changed_files.Count -eq 3) 'preflight publishes without any review item'
    Assert (-not (Test-Path -LiteralPath (Join-Path $dashboard 'data\items\2000.json'))) 'assessment publication never invents review item'
    $bad = Copy-Value $good; $bad.number = 9999
    Write-Json $bad (Join-Path $candidateData 'assessments\9999.json')
    Assert-Fails { Invoke-Publish @(9999) } 'existing eligible canonical PR index row'
    $constructorPath = Join-Path $root 'constructed.json'
    & (Join-Path $scripts 'Set-PrAssessment.ps1') -Number 1000 -AssessmentPath $candidatePath -OutputPath $constructorPath
    Assert ((Get-ArtifactContentDigest (Get-Content $constructorPath -Raw | ConvertFrom-Json -DateKind String)) -ceq
        (Get-ArtifactContentDigest $good)) 'constructor preserves pins scores and dates'
    $review = Get-Content (Join-Path $dashboard 'data\items\1000.json') -Raw | ConvertFrom-Json -DateKind String
    $review.proposed_comments = @(
        [pscustomobject]@{ id='one'; body='Concrete first change'; disposition='proposed'; selection_group=@{id='pair';atomic=$true} },
        [pscustomobject]@{ id='two'; body='Concrete second change'; disposition='proposed'; selection_group=@{id='pair';atomic=$true} }
    )
    $review.source_updated_at = '2026-12-09T00:00:00Z'
    $review.review_readiness = $null
    Write-Json $review (Join-Path $dashboard 'data\items\1000.json')
    $final = Copy-Value $good
    $final.phase = 'post_review'; $final.assessed_at = '2026-12-10T02:00:00Z'
    $final.dimensions.volume.score = 5
    $final.dimensions.volume.evidence = @('https://github.com/microsoft/PowerToys/pull/1000')
    $final.volume = [pscustomobject]@{
        raw_proposed=2; distinct_new=2; existing_unresolved_automatic=0; combined=2
        proposals=@(
            [pscustomobject]@{id='one';decision='new';reason='First independent finding';duplicate_of=$null},
            [pscustomobject]@{id='two';decision='new';reason='Second independent finding';duplicate_of=$null}
        ); existing_comments=@()
    }
    $final | Add-Member proposal_digest (Get-PrReadinessProposalDigest $review)
    $final.decision = Get-PrReadinessDecision $final
    Write-Json $final $candidatePath
    $scoped = Copy-Value $final
    $scoped.dimensions.architecture.score = 3
    $scoped.dimensions.architecture.needed = 'Resolve the separate integration direction.'
    $scoped.maintainer_summary = 'Local existing-behavior corrections only; the separate integration direction remains unresolved.'
    $scoped | Add-Member feedback_scope @{
        kind = 'localized_existing_behavior'; unresolved_dimensions = @('architecture')
        findings = @('one', 'two' | ForEach-Object { @{
            id = $_; independence_rationale = 'Preserves an existing mapping independently of integration direction.'
            counterevidence_disposition = 'The open integration discussion does not change this established mapping.'
            evidence = @("https://github.com/microsoft/PowerToys/blob/$($scoped.head_sha)/src/Test.cs#L1-L5")
        } })
    }
    $scoped.decision = Get-PrReadinessDecision $scoped
    $scoped = ConvertTo-PublicPrAssessment $scoped -Number 1000
    Write-Json $scoped $candidatePath
    Assert ($scoped.decision -eq 'eligible' -and (Invoke-Publish -ValidateOnly).validated_only) 'standalone scoped eligibility passes the actual assessment publisher without certifying review quality'
    Assert ((Get-PrAssessmentSummary $scoped -ReviewArtifact $review).eligibility_scope -eq 'localized_feedback') 'standalone index projection preserves limited eligibility scope'
    foreach ($existingCount in @(2, 3)) {
        $budget = Copy-Value $final
        $budget.dimensions.architecture.score = 4
        $budget.dimensions.architecture.needed = $null
        $budget.volume.existing_comments = @(for ($i = 0; $i -lt $existingCount; $i++) {
            @{url="https://github.com/microsoft/PowerToys/pull/1000#discussion_r$(500+$i)"
                is_resolved=$false; automation_evidence='Unresolved live Pulse root with provenance marker'}
        })
        $budget.volume.existing_unresolved_automatic = $existingCount
        $budget.volume.combined = 2 + $existingCount
        $budget.dimensions.volume.score = if ($existingCount -eq 2) { 4 } else { 3 }
        $budget.dimensions.volume.needed = if ($existingCount -eq 3) { 'Resolve existing automatic feedback without splitting the atomic proposal pair.' } else { $null }
        $budget.maintainer_summary = if ($existingCount -eq 3) { 'Two new atomic comments plus three unresolved automatic roots exceed the four-comment budget.' } else { $null }
        $budget.decision = Get-PrReadinessDecision $budget
        Write-Json $budget $candidatePath
        $expected = if ($existingCount -eq 2) { 'eligible' } else { 'hold' }
        Assert ($budget.policy -eq 'pr-readiness-v3' -and $budget.decision -eq $expected -and
            (Invoke-Publish -ValidateOnly).validated_only) "independent v3 publisher preserves four/five comment boundary: $($budget.volume.combined)"
        Assert ((Get-PrAssessmentSummary $budget -ReviewArtifact $review).decision -eq $expected) 'dashboard index preserves the actual v3 decision rather than recalculating it from legacy bands'
    }
    Write-Json $final $candidatePath
    $withoutDigest = Copy-Value $final; $withoutDigest.PSObject.Properties.Remove('proposal_digest')
    $withoutDigestPath = Join-Path $root 'without-digest.json'; Write-Json $withoutDigest $withoutDigestPath
    Assert-Fails { & (Join-Path $scripts 'Set-PrAssessment.ps1') -Number 1000 -AssessmentPath $withoutDigestPath `
        -OutputPath (Join-Path $root 'invented-final.json') -ReviewArtifactPath (Join-Path $dashboard 'data\items\1000.json') } 'proposal_digest'
    Assert-Fails { & (Join-Path $scripts 'Set-PrAssessment.ps1') -Number 1000 -AssessmentPath $candidatePath `
        -OutputPath (Join-Path $root 'unbound-final.json') } 'actual matching-head'
    Assert ((Invoke-Publish).changed_files.Count -eq 3) 'post-review binds payload independently of older review discussion pin'
    $review.proposed_comments[0].body = 'Changed actual proposal after final assessment'
    Write-Json $review (Join-Path $dashboard 'data\items\1000.json')
    Assert-Fails { Invoke-Publish } 'proposal_digest'
    $review.proposed_comments[0].body = 'Concrete first change'
    Write-Json $review (Join-Path $dashboard 'data\items\1000.json')
    $invalidFinal = Copy-Value $final; $invalidFinal.volume.raw_proposed = 1; Write-Json $invalidFinal $candidatePath
    Assert-Fails { Invoke-Publish } 'every proposed'
    $invalidFinal = Copy-Value $final
    $invalidFinal.volume.proposals[1].decision='duplicate'; $invalidFinal.volume.proposals[1].duplicate_of='one'
    $invalidFinal.volume.distinct_new=1; $invalidFinal.volume.combined=1; Write-Json $invalidFinal $candidatePath
    Assert-Fails { Invoke-Publish } 'atomic group'
    $bad = Copy-Value $good; $bad.assessed_at = '2026-12-10T03:00:00Z'; Write-Json $bad $candidatePath
    Assert-Fails { Invoke-Publish } 'current final'
    $withdrawalPath = Join-Path $root 'withdrawal.json'
    $proofPath = Join-Path $root 'finality-evidence.json'
    Write-Json @{ unsupported_final_proposal_scope = $true } $proofPath
    $withdrawal = [pscustomobject]@{
        schemaVersion = 1; operation = 'withdraw_invalid_assessment_finality'
        assessments = @([pscustomobject]@{
            number = 1000; head_sha = $bad.head_sha; source_updated_at = $bad.source_updated_at
            reason = 'unsupported_final_proposal_scope'
            existing_content_sha256 = Get-ArtifactContentDigest $final
            candidate_content_sha256 = Get-ArtifactContentDigest $bad
            evidence = @(@{ path = $proofPath; sha256 = (Get-FileHash $proofPath -Algorithm SHA256).Hash.ToLowerInvariant() })
        })
    }
    $savedWithdrawalFiles = @{}
    foreach ($path in @($indexPath, $jsPath, $receiptPath, $currentAssessmentPath, (Join-Path $dashboard 'data\items\1000.json'))) {
        $savedWithdrawalFiles[$path] = [IO.File]::ReadAllBytes($path)
    }
    try {
        Write-Json $withdrawal $withdrawalPath
        Assert-Fails { Invoke-Publish -Withdrawal $withdrawalPath } 'requires strict validation'
        & (Join-Path $scripts 'Test-PrAssessment.ps1') -Dashboard (Join-Path $root 'candidate') -Numbers 1000 `
            -LiveMetadataPath $metadataPath -OutputReceiptPath $receiptPath | Out-Null
        Assert-Fails { Invoke-Publish -Receipt -Withdrawal $withdrawalPath } 'incomplete neutral review'
        $neutral = Copy-Value $review
        $neutral.source_updated_at = $bad.source_updated_at
        $neutral.stage = 'review_in_progress'; $neutral.actions = @(); $neutral.proposed_comments = @()
        $neutral | Add-Member needs_revalidation $true -Force
        Write-Json $neutral (Join-Path $dashboard 'data\items\1000.json')
        $neutralHash = (Get-FileHash (Join-Path $dashboard 'data\items\1000.json')).Hash
        $withdrawal.assessments[0].candidate_content_sha256 = '0' * 64
        Write-Json $withdrawal $withdrawalPath
        Assert-Fails { Invoke-Publish -Receipt -Withdrawal $withdrawalPath } 'exact existing and pending'
        $withdrawal.assessments[0].candidate_content_sha256 = Get-ArtifactContentDigest $bad
        $withdrawal.assessments[0].evidence[0].sha256 = '0' * 64
        Write-Json $withdrawal $withdrawalPath
        Assert-Fails { Invoke-Publish -Receipt -Withdrawal $withdrawalPath } 'evidence is missing or changed'
        $withdrawal.assessments[0].evidence[0].sha256 = (Get-FileHash $proofPath -Algorithm SHA256).Hash.ToLowerInvariant()
        Write-Json $withdrawal $withdrawalPath
        Assert ((Invoke-Publish -Receipt -Withdrawal $withdrawalPath -ValidateOnly).validated_only) 'bound withdrawal validates without writing'
        $neutral.stage = 'needs_validation'
        Write-Json $neutral (Join-Path $dashboard 'data\items\1000.json')
        $neutralHash = (Get-FileHash (Join-Path $dashboard 'data\items\1000.json')).Hash
        Assert ((Invoke-Publish -Receipt -Withdrawal $withdrawalPath -ValidateOnly).validated_only) 'neutral validation debt also permits evidenced finality withdrawal'
        $neutral | Add-Member primary_action @{ type = 'approve' }
        Write-Json $neutral (Join-Path $dashboard 'data\items\1000.json')
        Assert-Fails { Invoke-Publish -Receipt -Withdrawal $withdrawalPath } 'incomplete neutral review'
        $neutral.PSObject.Properties.Remove('primary_action')
        Write-Json $neutral (Join-Path $dashboard 'data\items\1000.json')
        Assert ((Invoke-Publish -Receipt -Withdrawal $withdrawalPath).changed_files.Count -eq 3) 'explicit evidenced correction withdraws invalid finality'
        $corrected = Get-Content $currentAssessmentPath -Raw | ConvertFrom-Json -DateKind String
        Assert ($corrected.phase -eq 'preflight' -and $null -eq $corrected.volume -and
            -not $corrected.PSObject.Properties['proposal_digest']) 'withdrawal retains honest pending volume without final attestation'
        Assert ((Get-FileHash (Join-Path $dashboard 'data\items\1000.json')).Hash -ceq $neutralHash) 'withdrawal never changes review bytes'
        Assert-Fails { Invoke-Publish -Receipt -Withdrawal $withdrawalPath } 'only to a current final-to-preflight'
    } finally {
        foreach ($path in $savedWithdrawalFiles.Keys) { [IO.File]::WriteAllBytes($path, $savedWithdrawalFiles[$path]) }
    }
    Write-Json $final $candidatePath
    $migrationData = Join-Path $root 'migration'
    $legacy = Copy-Value $review
    $legacy.source_updated_at=$final.source_updated_at
    $legacy.review_readiness=ConvertTo-PublicPrReadiness $final
    $legacy.number = 3000
    Write-Json $legacy (Join-Path $dashboard 'data\items\3000.json')
    $legacyHash = (Get-FileHash -LiteralPath (Join-Path $dashboard 'data\items\3000.json')).Hash
    $migration = & (Join-Path $scripts 'Export-PrAssessments.ps1') -Dashboard $dashboard -Numbers 3000 -OutputDataPath $migrationData `
        -LiveMetadataPath $metadataPath | ConvertFrom-Json
    Assert ($migration.assessments[0].status -eq 'exported' -and $migration.assessments[0].freshness -eq 'stale') "migration retains historical final without relabeling as current: $($migration | ConvertTo-Json -Compress -Depth 10)"
    $migrated = Get-Content (Join-Path $migrationData 'assessments\3000.json') -Raw | ConvertFrom-Json -DateKind String
    Assert ($migrated.head_sha -ceq $final.head_sha -and $migrated.assessed_at -ceq $final.assessed_at -and
        $migrated.proposal_digest -ceq $final.proposal_digest) 'migration preserves original scores pins timestamps and digest'
    $migration = & (Join-Path $scripts 'Export-PrAssessments.ps1') -Dashboard $dashboard -Numbers 3000 -OutputDataPath $migrationData | ConvertFrom-Json
    Assert ($migration.assessments[0].status -eq 'unchanged') 'migration is idempotent'
    $migrated.assessed_at='2026-12-11T00:00:00Z'; Write-Json $migrated (Join-Path $migrationData 'assessments\3000.json')
    $migration = & (Join-Path $scripts 'Export-PrAssessments.ps1') -Dashboard $dashboard -Numbers 3000 -OutputDataPath $migrationData | ConvertFrom-Json
    Assert ($migration.assessments[0].status -eq 'invalid_or_conflicting') 'migration refuses conflicting/newer sidecar overwrite'
    $legacy.proposed_comments[0].body = 'Changed after original final'
    Write-Json $legacy (Join-Path $dashboard 'data\items\3000.json')
    $migration = & (Join-Path $scripts 'Export-PrAssessments.ps1') -Dashboard $dashboard -Numbers 3000 -OutputDataPath $migrationData | ConvertFrom-Json
    Assert ($migration.assessments[0].status -eq 'invalid_or_conflicting' -and $migration.assessments[0].reason -match 'proposal_digest') 'migration never invents final attestation'
    $legacy.proposed_comments[0].body = 'Concrete first change'
    Write-Json $legacy (Join-Path $dashboard 'data\items\3000.json')
    Assert ((Get-FileHash -LiteralPath (Join-Path $dashboard 'data\items\3000.json')).Hash -ceq $legacyHash) 'migration never rewrites review bytes'
    Assert-Fails { & (Join-Path $scripts 'Export-PrAssessments.ps1') -Dashboard $dashboard -OutputDataPath (Join-Path $dashboard 'data') } 'separate candidate'
    $legacyArrays = Copy-Value $legacy
    $legacyArrays.number = 3001
    $legacyArrays.review_readiness.dimensions.feature_behavior.needed = @()
    $legacyArrays.review_readiness.dimensions.architecture.needed = @('Confirm the accepted integration contract.')
    $legacyArrays.review_readiness.dimensions.completeness.needed = @()
    $legacyArraysPath = Join-Path $dashboard 'data\items\3001.json'
    Write-Json $legacyArrays $legacyArraysPath
    $legacyArraysHash = (Get-FileHash -LiteralPath $legacyArraysPath).Hash
    $migration = & (Join-Path $scripts 'Export-PrAssessments.ps1') -Dashboard $dashboard -Numbers 3001 -OutputDataPath $migrationData | ConvertFrom-Json
    Assert ($migration.assessments[0].status -eq 'exported' -and
        $migration.assessments[0].normalizations.Count -eq 3) 'legacy needed arrays migrate with exact explicit normalization receipts'
    $migratedArrays = Get-Content (Join-Path $migrationData 'assessments\3001.json') -Raw | ConvertFrom-Json -DateKind String
    Assert ($null -eq $migratedArrays.dimensions.feature_behavior.needed -and
        $migratedArrays.dimensions.architecture.needed -ceq 'Confirm the accepted integration contract.' -and
        $null -eq $migratedArrays.dimensions.completeness.needed -and
        $migratedArrays.proposal_digest -ceq $legacyArrays.review_readiness.proposal_digest) 'normalization changes shape only, never evidence scores pins or final attestation'
    Assert ((Get-FileHash -LiteralPath $legacyArraysPath).Hash -ceq $legacyArraysHash) 'legacy migration leaves original array-containing review bytes unchanged'
    $legacyArrays.number = 3002; $legacyArrays.review_readiness.dimensions.architecture.needed = @('Text', 42)
    Write-Json $legacyArrays (Join-Path $dashboard 'data\items\3002.json')
    $migration = & (Join-Path $scripts 'Export-PrAssessments.ps1') -Dashboard $dashboard -Numbers 3002 -OutputDataPath $migrationData | ConvertFrom-Json
    Assert ($migration.assessments[0].status -eq 'invalid_or_conflicting' -and
        $migration.assessments[0].reason -match 'non-string array' -and
        -not (Test-Path -LiteralPath (Join-Path $migrationData 'assessments\3002.json'))) 'mixed legacy arrays fail closed without losing the source'
    $finalPath = Join-Path $dashboard 'data\assessments\1000.json'
    $finalHash = (Get-FileHash -LiteralPath $finalPath).Hash
    $newReview = Copy-Value $review
    $newReview.source_updated_at = $final.source_updated_at
    $newReview.proposed_comments = @(); $newReview.actions = @()
    $newReview | Add-Member owes 'us' -Force
    $newReview | Add-Member pending_author $false -Force
    $newReview.review_readiness = ConvertTo-PublicPrReadiness $final
    $publicReview = ConvertTo-PublicPrArtifact $newReview
    Assert (-not $publicReview.review_readiness -and $newReview.review_readiness.proposal_digest -eq $final.proposal_digest) 'candidate projection drops stale legacy scores without mutating its source'
    $reviewCandidateItems = Join-Path $candidateData 'items'
    New-Item -ItemType Directory -Path $reviewCandidateItems | Out-Null
    Write-Json $publicReview (Join-Path $reviewCandidateItems '1000.json')
    $reviewReceiptPath = Join-Path $root 'review-receipt.json'
    $reviewQualityPath = Join-Path $root 'review-quality.json'
    Write-Json @{ prs = @(@{ number = 1000; reviewQuality = @{
        version = 1; head_sha = $publicReview.head_sha; method = 'cloud'
        completion_reason = 'converged'; findings = @()
    } }) } $reviewQualityPath
    & (Join-Path $scripts 'Test-DashboardArtifacts.ps1') -Dashboard (Join-Path $root 'candidate') -Numbers 1000 `
        -RequireFindingGrounding -GroundingPath $reviewQualityPath -OutputReceiptPath $reviewReceiptPath
    Invoke-ScopedActionDataGeneration -Dashboard $dashboard -Numbers 1000 -CandidateDataPath $candidateData `
        -ValidationReceiptPath $reviewReceiptPath -LiveMetadataPath $metadataPath | Out-Null
    $changedReviewIndex = Get-Content $indexPath -Raw | ConvertFrom-Json -DateKind String
    Assert ($changedReviewIndex.items[0].assessment.decision -eq 'needs_revalidation') 'same-head same-context new review invalidates only final proposal attestation'
    Assert ($changedReviewIndex.items[1].assessment.decision -eq 'needs_context') 'review publication never blankets independent preflight as stale'
    Assert ((Get-FileHash -LiteralPath $finalPath).Hash -ceq $finalHash) 'review publication preserves newer independent sidecar bytes'
    $fullIndex = Copy-Value $changedReviewIndex
    Update-PrAssessmentIndex -Index $fullIndex -DataPath (Join-Path $dashboard 'data')
    Assert ($fullIndex.items[0].assessment.decision -eq 'needs_revalidation' -and
        $fullIndex.items[1].assessment.decision -eq 'needs_context' -and $fullIndex.counts.assessments -eq 51) 'normal full-index projection prefers independent records and validates final payload'
    $typedIndex = $changedReviewIndex | ConvertTo-Json -Depth 60 | ConvertFrom-Json
    Assert ($typedIndex.items[1].updated_at -is [datetime]) 'full generator input decodes ISO timestamps as DateTime'
    Update-PrAssessmentIndex -Index $typedIndex -DataPath (Join-Path $dashboard 'data')
    Assert ($typedIndex.items[1].assessment.decision -eq 'needs_context' -and
        $typedIndex.items[0].assessment.decision -eq 'needs_revalidation') 'typed timestamps preserve valid scores without reviving changed proposals'
    $currentAssessment = Get-Content (Join-Path $dashboard 'data\assessments\1001.json') -Raw | ConvertFrom-Json -DateKind String
    $offsetContext = ([datetimeoffset]$currentAssessment.source_updated_at).ToOffset([timespan]::FromHours(8))
    Assert ((Get-PrAssessmentSummary $currentAssessment -CurrentSourceUpdatedAt $offsetContext).decision -eq 'needs_context') 'equivalent offset timestamps represent the same assessed context'
    Assert ((Get-PrAssessmentSummary $currentAssessment -CurrentSourceUpdatedAt $offsetContext.AddSeconds(1)).decision -eq 'needs_revalidation') 'genuinely newer typed timestamps remain stale'
    Assert ((Get-PrAssessmentSummary $currentAssessment -CurrentSourceUpdatedAt 'invalid').decision -eq 'needs_revalidation') 'malformed current context fails closed'
    $declaredPath = Join-Path $dashboard 'data\assessments\1001.json'
    $declared = Get-Content $declaredPath -Raw | ConvertFrom-Json -DateKind String
    $legacyFallbackPath = Join-Path $dashboard 'data\items\1001.json'
    $legacyFallback = Get-Content $legacyFallbackPath -Raw | ConvertFrom-Json -DateKind String
    $legacyFallback.review_readiness = ConvertTo-PublicPrReadiness $declared
    Write-Json $legacyFallback $legacyFallbackPath
    $savedSidecarPath = Join-Path $root 'saved-sidecar.json'
    [IO.File]::Move($declaredPath, $savedSidecarPath)
    $missingQueue = & (Join-Path $scripts 'Get-PrReadinessQueue.ps1') -Dashboard $dashboard `
        -PullRequestsJsonPath $metadataPath -Numbers 1001 | ConvertFrom-Json
    Assert ($missingQueue.stale_prs.Count -eq 1) 'missing declared sidecar never resurrects otherwise valid legacy scores'
    Update-PrAssessmentIndex -Index $fullIndex -DataPath (Join-Path $dashboard 'data') -Numbers 1001
    Assert ($fullIndex.items[1].assessment.decision -eq 'needs_revalidation' -and
        1001 -in $fullIndex.assessment_numbers) 'full/index refresh preserves missing declaration as unavailable, not legacy green'
    [IO.File]::Move($savedSidecarPath, $declaredPath)
    $savedHeldFiles = @{}
    foreach ($path in @($indexPath, $jsPath, $candidatePath, $currentAssessmentPath,
        (Join-Path $dashboard 'data\items\1000.json'))) {
        $savedHeldFiles[$path] = [IO.File]::ReadAllBytes($path)
    }
    $heldManifestPath = Join-Path $root 'held-manifest.json'
    $heldEvidencePath = Join-Path $root 'held-evidence.json'
    $heldReceiptPath = Join-Path $root 'held-receipt.json'
    Write-Json @{ complete_scope_audit = 'Synthetic test-only complete author-change handoff' } $heldEvidencePath
    $heldProof = @{ path = $heldEvidencePath
        sha256 = (Get-FileHash $heldEvidencePath -Algorithm SHA256).Hash.ToLowerInvariant() }
    function Seal-HeldManifest($Bundle) {
        Write-Json $Bundle.manifest $heldManifestPath
        $Bundle.assessment.volume.held_scope_digest = (Get-FileHash $heldManifestPath -Algorithm SHA256).Hash.ToLowerInvariant()
        Write-Json $Bundle.assessment $candidatePath
    }
    function New-HeldCase([int]$PublicCount, [int]$HeldCount) {
        $actual = Copy-Value $review
        $actual.source_updated_at = $final.source_updated_at
        $actual.proposed_comments = @(for ($i = 1; $i -le $PublicCount; $i++) {
            [pscustomobject]@{ id = "public-$i"; body = "Public concrete change $i"; disposition = 'proposed' }
        })
        $r = Copy-Value $final
        $r.assessed_at = '2026-12-10T04:00:00Z'
        $r.dimensions.architecture.score = 4; $r.dimensions.architecture.needed = $null
        $r.proposal_digest = Get-PrReadinessProposalDigest $actual
        $members = @(for ($i = 1; $i -le $HeldCount; $i++) {
            $body = "Private concrete change $i — exact decoded body`r`n"
            [pscustomobject]@{ id = "held-$i"; body = $body; concrete_author_change = $true
                body_sha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData(
                    [Text.Encoding]::UTF8.GetBytes($body))).ToLowerInvariant()
                evidence = @($heldProof) }
        })
        $r.volume = [pscustomobject]@{
            raw_proposed = $PublicCount; distinct_new = $PublicCount; existing_unresolved_automatic = 0
            combined = $PublicCount + $HeldCount; existing_comments = @()
            proposals = @($actual.proposed_comments | ForEach-Object {
                [pscustomobject]@{ id = $_.id; decision = 'new'; reason = 'Independent public correction'; duplicate_of = $null }
            })
            held_proposals = @($members | ForEach-Object {
                [pscustomobject]@{ id = $_.id; body_sha256 = $_.body_sha256; decision = 'new'
                    reason = 'concrete_author_change'; duplicate_of = $null }
            })
            held_distinct_new = $HeldCount; held_scope_digest = '0' * 64
        }
        $r.dimensions.volume.score = if ($r.volume.combined -le 3) { 5 } elseif ($r.volume.combined -eq 4) { 4 } else { 3 }
        $r.dimensions.volume.needed = if ($r.volume.combined -gt 4) { 'Reduce the complete author-change scope.' } else { $null }
        $r.maintainer_summary = if ($r.volume.combined -gt 4) { 'Complete feedback scope exceeds four author changes.' } else { $null }
        $r.decision = Get-PrReadinessDecision $r
        $manifest = [pscustomobject]@{
            schema_version = 1; kind = 'pr_assessment_held_scope'; number = 1000; head_sha = $r.head_sha
            source_updated_at = $r.source_updated_at; proposal_digest = $r.proposal_digest
            scope_complete = $true; scope_member_ids = @($actual.proposed_comments | ForEach-Object id) + @($members | ForEach-Object id)
            scope_audit_evidence = @($heldProof); held_members = $members; atomic_groups = @()
        }
        $bundle = [pscustomobject]@{ assessment = $r; review = $actual; manifest = $manifest }
        Write-Json $actual (Join-Path $dashboard 'data\items\1000.json')
        Seal-HeldManifest $bundle
        $bundle
    }
    function Invoke-HeldPublish([switch]$ValidateOnly, [switch]$Receipt, [switch]$NoEvidence) {
        $args = @{ Dashboard = $dashboard; Numbers = @(1000); CandidateDataPath = $candidateData
            LiveMetadataPath = $metadataPath; ValidateOnly = $ValidateOnly }
        if (-not $NoEvidence) { $args.HeldScopeEvidencePaths = @{ '1000' = $heldManifestPath } }
        if ($Receipt) { $args.ValidationReceiptPath = $heldReceiptPath }
        Invoke-ScopedAssessmentDataGeneration @args
    }
    try {
        foreach ($counts in @(@(3, 4), @(0, 1), @(0, 4), @(1, 2))) {
            $bundle = New-HeldCase $counts[0] $counts[1]
            $r = $bundle.assessment
            $heldErrors = @(Get-PrAssessmentErrors $r -ReviewArtifact $bundle.review)
            Assert ($heldErrors.Count -eq 0) "held shape validates without certifying private evidence: $($heldErrors -join '; ')"
            Assert ($r.volume.raw_proposed -eq $counts[0] -and $r.volume.proposals.Count -eq $counts[0] -and
                $r.proposal_digest -ceq (Get-PrReadinessProposalDigest $bundle.review)) 'held scope never synthesizes canonical public proposals or changes their digest'
            Assert ((Invoke-HeldPublish -ValidateOnly).validated_only) "verified held scope $($counts -join '+') validates"
            $constructedHeldPath = Join-Path $root "constructed-held-$($counts -join '-').json"
            & (Join-Path $scripts 'Set-PrAssessment.ps1') -Number 1000 -AssessmentPath $candidatePath `
                -ReviewArtifactPath (Join-Path $dashboard 'data\items\1000.json') `
                -HeldScopeEvidencePath $heldManifestPath -OutputPath $constructedHeldPath
            $projection = Get-Content $constructedHeldPath -Raw | ConvertFrom-Json -DateKind String
            Assert ((Get-ArtifactContentDigest $r) -ceq (Get-ArtifactContentDigest $projection)) 'public-safe held volume survives constructor unchanged'
            $strict = & (Join-Path $scripts 'Test-PrAssessment.ps1') -Dashboard (Join-Path $root 'candidate') `
                -ReviewDashboard $dashboard -Numbers 1000 -HeldScopeEvidencePaths @{ '1000' = $heldManifestPath } `
                -OutputReceiptPath $heldReceiptPath
            Assert ($strict.assessments[0].held_scope_digest -ceq $r.volume.held_scope_digest) 'strict receipt records actually verified file digest'
            Assert ($r.dimensions.volume.score -eq $(if ($counts[0] + $counts[1] -le 3) { 5 } elseif ($counts[0] + $counts[1] -eq 4) { 4 } else { 3 })) 'held count consumes v3 volume budget'
            Assert ($r.decision -ceq $(if ($counts[0] + $counts[1] -gt 4) { 'hold' } else { 'eligible' })) 'nonzero held author-change scope is not misreported as nothing_to_post'
        }
        $bundle = New-HeldCase 3 4
        Assert ($bundle.assessment.volume.combined -eq 7 -and $bundle.assessment.decision -ceq 'hold') 'actual public3 plus held4 is seven, score3 and hold'
        $actualHash = (Get-FileHash (Join-Path $dashboard 'data\items\1000.json')).Hash
        Assert-Fails { Invoke-HeldPublish -ValidateOnly -NoEvidence } 'private companion'
        Assert-Fails { Invoke-HeldPublish -NoEvidence } 'private companion'
        Assert-Fails { & (Join-Path $scripts 'Set-PrAssessment.ps1') -Number 1000 -AssessmentPath $candidatePath `
            -ReviewArtifactPath (Join-Path $dashboard 'data\items\1000.json') -OutputPath (Join-Path $root 'missing-held.json') } 'private companion'
        Assert (-not (Test-Path (Join-Path $root 'missing-held.json'))) 'missing evidence fails before constructor writes'
        Remove-Item $heldReceiptPath
        Assert-Fails { & (Join-Path $scripts 'Test-PrAssessment.ps1') -Dashboard (Join-Path $root 'candidate') `
            -ReviewDashboard $dashboard -Numbers 1000 -OutputReceiptPath $heldReceiptPath } 'private companion'
        Assert (-not (Test-Path $heldReceiptPath)) 'missing companion cannot emit strict receipt'
        foreach ($mutation in @('head', 'context', 'digest', 'count', 'duplicate', 'ops', 'body', 'audit', 'incomplete')) {
            $badBundle = Copy-Value $bundle
            switch ($mutation) {
                'head' { $badBundle.manifest.head_sha = 'f' * 40 }
                'context' { $badBundle.manifest.source_updated_at = '2026-12-11T00:00:00Z' }
                'digest' { $badBundle.manifest.proposal_digest = '0' * 64 }
                'count' { $badBundle.manifest.held_members = @($badBundle.manifest.held_members[0..2]) }
                'duplicate' { $badBundle.manifest.held_members[1].id = 'held-1' }
                'ops' { $badBundle.manifest.held_members[0].concrete_author_change = $false }
                'body' { $badBundle.manifest.held_members[0].body += 'mutated' }
                'audit' { $badBundle.manifest.scope_audit_evidence = @() }
                'incomplete' { $badBundle.manifest.scope_complete = $false }
            }
            Seal-HeldManifest $badBundle
            Assert-Fails { Invoke-HeldPublish -ValidateOnly } 'Held'
        }
        Seal-HeldManifest $bundle
        $badPublic = Copy-Value $bundle.assessment
        $badPublic.volume.held_distinct_new = 3
        Write-Json $badPublic $candidatePath
        Assert-Fails { Invoke-HeldPublish -ValidateOnly } 'derived distinct|counts'
        $badPublic = Copy-Value $bundle.assessment
        $badPublic.volume.held_proposals[0].id = 'public-1'
        Write-Json $badPublic $candidatePath
        Assert-Fails { Invoke-HeldPublish -ValidateOnly } 'globally unique'
        Seal-HeldManifest $bundle
        & (Join-Path $scripts 'Test-PrAssessment.ps1') -Dashboard (Join-Path $root 'candidate') `
            -ReviewDashboard $dashboard -Numbers 1000 -HeldScopeEvidencePaths @{ '1000' = $heldManifestPath } `
            -OutputReceiptPath $heldReceiptPath | Out-Null
        $verifiedReceiptHash = (Get-FileHash $heldReceiptPath).Hash
        $beforeProofFailure = @{}
        foreach ($path in @($indexPath, $jsPath, $currentAssessmentPath)) {
            $beforeProofFailure[$path] = (Get-FileHash $path).Hash
        }
        Write-Json @{ changed = 'Retained input was mutated after validation' } $heldEvidencePath
        Assert-Fails { Invoke-HeldPublish -Receipt } 'evidence is missing or changed'
        Assert-Fails { Invoke-HeldPublish -ValidateOnly } 'evidence is missing or changed'
        Assert-Fails { & (Join-Path $scripts 'Test-PrAssessment.ps1') -Dashboard (Join-Path $root 'candidate') `
            -ReviewDashboard $dashboard -Numbers 1000 -HeldScopeEvidencePaths @{ '1000' = $heldManifestPath } `
            -OutputReceiptPath $heldReceiptPath } 'evidence is missing or changed'
        Assert ((Get-FileHash $heldReceiptPath).Hash -ceq $verifiedReceiptHash) 'mutated evidence never rewrites the prior strict receipt'
        foreach ($path in $beforeProofFailure.Keys) {
            Assert ((Get-FileHash $path).Hash -ceq $beforeProofFailure[$path]) 'proof failure occurs before publication writes'
        }
        Write-Json @{ complete_scope_audit = 'Synthetic test-only complete author-change handoff' } $heldEvidencePath
        Add-Content -LiteralPath $heldManifestPath -Value ' '
        Assert-Fails { Invoke-HeldPublish -ValidateOnly } 'file SHA256'
        Seal-HeldManifest $bundle
        $bundle.review.proposed_comments[0] | Add-Member selection_group @{ id = 'cross-boundary'; atomic = $true }
        $bundle.assessment.volume.held_proposals[0] | Add-Member selection_group @{ id = 'cross-boundary'; atomic = $true }
        $bundle.manifest.atomic_groups = @(@{ id = 'cross-boundary'; atomic = $true; member_ids = @('public-1', 'held-1') })
        $bundle.assessment.proposal_digest = Get-PrReadinessProposalDigest $bundle.review
        $bundle.manifest.proposal_digest = $bundle.assessment.proposal_digest
        Write-Json $bundle.review (Join-Path $dashboard 'data\items\1000.json')
        Seal-HeldManifest $bundle
        Assert ((Invoke-HeldPublish -ValidateOnly).validated_only) 'complete atomic public+held group verifies'
        $bundle.manifest.atomic_groups[0].member_ids = @('held-1')
        Seal-HeldManifest $bundle
        Assert-Fails { Invoke-HeldPublish -ValidateOnly } 'full atomic group'
        $bundle.manifest.atomic_groups[0].member_ids = @('public-1', 'held-1')
        $bundle.assessment.volume.held_proposals[0].decision = 'duplicate'
        $bundle.assessment.volume.held_proposals[0].reason = 'same_finding'
        $bundle.assessment.volume.held_proposals[0].duplicate_of = 'public-1'
        $bundle.assessment.volume.held_distinct_new = 3; $bundle.assessment.volume.combined = 6
        Seal-HeldManifest $bundle
        Assert-Fails { Invoke-HeldPublish -ValidateOnly } 'partially select atomic group'
        $bundle = New-HeldCase 3 4
        Assert ((Invoke-HeldPublish).changed_files.Count -eq 3) 'verified held record publishes without trusting receipt flags'
        Assert ((Get-FileHash (Join-Path $dashboard 'data\items\1000.json')).Hash -ceq $actualHash) 'held publication never rewrites canonical review bytes'
        $publishedHeld = Get-Content $currentAssessmentPath -Raw
        Assert ($publishedHeld -notmatch 'Private concrete|scope_audit|concrete_author_change"\s*:\s*true|held-evidence|held-manifest') 'no private bodies, paths or audit evidence enter public data'
    } finally {
        foreach ($path in $savedHeldFiles.Keys) { [IO.File]::WriteAllBytes($path, $savedHeldFiles[$path]) }
    }
    Write-Host "Independent assessment tests passed ($script:assertions assertions)."
} finally {
    if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
}
