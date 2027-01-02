$ErrorActionPreference = 'Stop'
$scripts = Join-Path $PSScriptRoot '..\scripts'
. (Join-Path $scripts 'ReviewPayload.Common.ps1')
$root = Join-Path (Get-Location).Path ".pulse-quality-$([guid]::NewGuid().ToString('N'))"
$repo = Join-Path $root 'candidate'
New-Item -ItemType Directory -Path $repo -Force | Out-Null
$script:assertions = 0
function Assert($Condition, [string]$Message) {
    $script:assertions++
    if (-not $Condition) { throw "Quality assertion failed: $Message" }
}
function Fails([scriptblock]$Action, [string]$Pattern) {
    $message = ''
    try { & $Action | Out-Null } catch { $message = $_.Exception.Message }
    Assert ($message -match $Pattern) "Expected '$Pattern', got '$message'."
}
function Copy-Value($Value) { $Value | ConvertTo-Json -Depth 40 | ConvertFrom-Json -DateKind String }
$savedExitCode = $global:LASTEXITCODE
try {
    [IO.File]::WriteAllText((Join-Path $repo '.gitattributes'), "* -text`n")
    $target = Join-Path $repo 'sample.ps1'
    [IO.File]::WriteAllText($target, "[int]`$value = 1`r`n", [Text.UTF8Encoding]::new($true))
    $encodingCases = @(foreach ($bom in @($false, $true)) {
        foreach ($eol in @("`n", "`r`n")) {
            foreach ($terminated in @($false, $true)) {
                $name = "encoding-$bom-$($eol.Length)-$terminated.md"
                $prefix = if ($bom) { [char]0xfeff } else { '' }
                $suffix = if ($terminated) { $eol } else { '' }
                $original = "$prefix# caf$([char]0xe9)${eol}old${eol}tail$suffix"
                $expectedBytes = [Text.Encoding]::UTF8.GetBytes("$prefix# caf$([char]0xe9)${eol}new${eol}tail$suffix")
                [IO.File]::WriteAllBytes((Join-Path $repo $name), [Text.Encoding]::UTF8.GetBytes($original))
                @{path = $name; bytes = $expectedBytes}
            }
        }
    })
    [IO.File]::WriteAllBytes((Join-Path $repo 'encoding-mixed.md'), [Text.Encoding]::UTF8.GetBytes("# header`r`nold`ntail"))
    & git -C $repo init -q
    & git -C $repo add -- .gitattributes sample.ps1 'encoding-*.md'
    & git -C $repo -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm "Quality fixture`n`nCo-authored-by: Copilot <223556219+Copilot@users.noreply.github.com>"
    if ($LASTEXITCODE -ne 0) { throw 'Cannot create isolated fixture.' }
    $head = (& git -C $repo rev-parse HEAD).Trim()
    $encodingItem = [pscustomobject]@{
        id = 'encoding'; kind = 'inline'; path = ''; line = 2; side = 'RIGHT'
        body = '```suggestion' + "`nnew`n" + '```'
    }
    foreach ($case in $encodingCases) {
        $encodingItem.path = $case.path
        $files = @(Get-ReviewCandidateFiles $head @($encodingItem) $repo)
        Assert ($files.Count -eq 1 -and
            [Convert]::ToHexString($files[0].bytes) -ceq [Convert]::ToHexString($case.bytes)) `
            "Literal reconstruction preserves prefix, BOM, EOL and final newline: $($case.path)."
        $expectedHash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($case.bytes)).ToLowerInvariant()
        Assert ($files[0].sha256 -ceq $expectedHash) "Candidate hash covers exact preserved bytes: $($case.path)."
    }
    $encodingItem.path = 'encoding-mixed.md'
    Fails { Get-ReviewCandidateFiles $head @($encodingItem) $repo } 'Mixed/unsupported line endings'
    $item = [pscustomobject]@{
        id = 'value'; kind = 'inline'; path = 'sample.ps1'; startLine = 1; line = 1; side = 'RIGHT'
        body = "### Correct the value`n`n**Severity:** ``medium```n`nUse the required value.`n`n" +
            '```suggestion' + "`n[int]`$value = 2`n" + '```'
    }
    $data = @{ schemaVersion = 2; prs = @(@{
        number = 42; headSha = $head; publicPayload = @{ contextBody = ''; items = @($item) }
    }) }
    $dataPath = Join-Path $root 'data.json'
    $data | ConvertTo-Json -Depth 30 | Set-Content $dataPath
    $proof = Join-Path $root 'parse.ps1'
    [IO.File]::WriteAllText($proof, @'
$ErrorActionPreference = 'Stop'
$tokens = $null; $errors = $null
[Management.Automation.Language.Parser]::ParseFile((Join-Path (Get-Location) 'sample.ps1'), [ref]$tokens, [ref]$errors) | Out-Null
if ($errors.Count) { throw ($errors -join '; ') }
Write-Output 'Exact candidate parsed.'
'@)
    $runner = Join-Path $scripts 'Invoke-ReviewValidation.ps1'
    $arguments = @{
        DataPath = $dataPath; Number = 42; CandidateRepository = $repo; FilePath = 'pwsh'
        ArgumentList = @('-NoProfile', '-File', $proof); ValidationKind = 'parser'
        OutputDirectory = (Join-Path $root 'execution')
    }
    Fails { & $runner @arguments } 'differs from the literal'
    Assert (-not (Test-Path $arguments.OutputDirectory)) 'Wrong candidate cannot execute a command.'
    $expected = @(Get-ReviewCandidateFiles $head @($item) $repo)
    [IO.File]::WriteAllBytes($target, $expected[0].bytes)
    Assert ([IO.File]::ReadAllBytes($target)[0] -eq 239 -and
        [IO.File]::ReadAllText($target).EndsWith("`r`n")) 'Literal reconstruction preserves UTF-8 BOM and CRLF.'
    $receipt = & $runner @arguments
    Assert ($receipt.result -eq 'passed' -and $receipt.exit_code -eq 0) 'Real isolated parser execution produces a passing receipt.'
    $receiptPath = Join-Path $arguments.OutputDirectory 'receipt.json'
    $quality = [pscustomobject]@{
        version = 1; head_sha = $head; method = 'cloud'; completion_reason = 'request_cap'
        findings = @([pscustomobject]@{
            id = 'value'; body_sha256 = Get-FindingBodyHash $item.body; classification = 'defect'
            editorial_checked = $true; author_action = 'Use the required value.'
            severity_rationale = 'Bounded incorrect output.'; counterevidence_disposition = 'Checked the unchanged consumer.'
            validation_requirements = @('parser'); command_receipts = @($receiptPath)
            executed_validation_claims = @(@{ text = 'The exact replacement parses.'; receipt = $receiptPath })
        })
    }
    Assert (@(Test-ReviewQuality @($item) $quality $head -CheckSources -SourceRepository $repo).Count -eq 0) 'Exact body, source candidate and retained logs pass.'
    $focused = Copy-Value $quality
    $focused.method = 'focused_source'
    $focused.completion_reason = 'adjudicated'
    $coveragePath = Join-Path $root 'focused-coverage.json'
    $coverage = @{
        schema_version = 1; kind = 'focused_author_changes'; head_sha = $head
        findings = @(@{ id = $item.id; body_sha256 = Get-FindingBodyHash $item.body })
        evidence = @(@{ path = $receiptPath; sha256 = (Get-FileHash $receiptPath).Hash.ToLowerInvariant() })
    }
    $coverage | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $coveragePath
    $focused | Add-Member coverage_evidence 'Pinned source, counterevidence and exact candidate audit.'
    $focused | Add-Member coverage_evidence_path $coveragePath
    $focused | Add-Member coverage_evidence_sha256 (Get-FileHash $coveragePath).Hash.ToLowerInvariant()
    Assert (@(Test-ReviewQuality @($item) $focused $head -CheckSources -SourceRepository $repo).Count -eq 0) `
        'Honest independent source findings retain the same exact literal and claim receipts.'
    $badFocused = Copy-Value $focused
    $badFocused.completion_reason = 'converged'
    Assert (@(Test-ReviewQuality @($item) $badFocused $head) -match 'cannot claim clean approval') `
        'Focused source evidence cannot masquerade as cloud convergence.'
    $badFocused.findings = @()
    Assert (@(Test-ReviewQuality @() $badFocused $head) -match 'cannot claim clean approval') `
        'An empty focused source review never authorizes approval.'
    $badFocused = Copy-Value $focused
    $badFocused.coverage_evidence_sha256 = '0' * 64
    Assert (@(Test-ReviewQuality @($item) $badFocused $head) -match 'SHA-bound') 'Changed coverage fails closed.'
    $coverage.findings[0].body_sha256 = '0' * 64
    $coverage | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $coveragePath
    $badFocused.coverage_evidence_sha256 = (Get-FileHash $coveragePath).Hash.ToLowerInvariant()
    Assert (@(Test-ReviewQuality @($item) $badFocused $head) -match 'final finding body') `
        'A genuine file hash cannot certify coverage for another literal body.'
    $coverage.findings[0].body_sha256 = Get-FindingBodyHash $item.body
    $coverage.evidence[0].sha256 = '0' * 64
    $coverage | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $coveragePath
    $badFocused.coverage_evidence_sha256 = (Get-FileHash $coveragePath).Hash.ToLowerInvariant()
    Assert (@(Test-ReviewQuality @($item) $badFocused $head) -match 'input is missing or changed') `
        'Focused coverage retains actual input evidence rather than passed flags.'
    $nativeFocused = Copy-Value $item
    $nativeFocused.path = 'sample.cpp'
    Assert (@(Test-ReviewQuality @($nativeFocused) $focused $head) -match 'actual compiler build evidence') `
        'Independent source provenance never bypasses native literal compiler proof.'
    $withContext = Copy-Value $data
    $withContext.prs[0].publicPayload.contextBody = 'Add coverage for the failing boundary case.'
    $withContext | ConvertTo-Json -Depth 30 | Set-Content $dataPath
    $contextArguments = $arguments.Clone()
    $contextArguments.OutputDirectory = Join-Path $root 'context-execution'
    & $runner @contextArguments | Out-Null
    $projectedItems = @($item, [pscustomobject]@{
        id = 'review-body:post'; body = $withContext.prs[0].publicPayload.contextBody
    })
    $projectedQuality = Copy-Value $quality
    $projectedQuality.findings[0].command_receipts = @(Join-Path $contextArguments.OutputDirectory 'receipt.json')
    $projectedQuality.findings[0].executed_validation_claims = @()
    $contextQuality = Copy-Value $quality.findings[0]
    $contextQuality.id = 'review-body:post'
    $contextQuality.body_sha256 = Get-FindingBodyHash $projectedItems[1].body
    $contextQuality.classification = 'context'
    $contextQuality.command_receipts = @()
    $contextQuality.validation_requirements = @()
    $contextQuality.executed_validation_claims = @()
    $projectedQuality.findings += $contextQuality
    Assert (@(Test-ReviewQuality $projectedItems $projectedQuality $head) -match 'unknown or duplicate') 'Unmapped context IDs cannot be silently ignored in receipts.'
    Assert (@(Test-ReviewQuality $projectedItems $projectedQuality $head -CheckSources -SourceRepository $repo `
        -ReceiptItemIdMap @{ 'review-body:post' = 'review-context' }).Count -eq 0) 'Dashboard context projection preserves original immutable command receipt identity.'
    Assert (@(Test-ReviewQuality @($item) $quality $head -ReceiptItemIdMap @{ value = 'review-context' }) -match 'Only a projected') 'Receipt aliases cannot rename literal finding IDs.'
    $dashboard = Join-Path $root 'dashboard'
    New-Item -ItemType Directory -Path (Join-Path $dashboard 'data\items') -Force | Out-Null
    $comment = Copy-Value $item
    $comment.PSObject.Properties.Remove('startLine')
    $comment | Add-Member start_line 1
    $comment | Add-Member in_diff $true
    $companion = [pscustomobject]@{
        id='coverage'; kind='companion'; in_diff=$false; title='Cover the boundary'
        out_of_diff_reason='The coverage belongs in a separate test file.'
        body=@'
**Affected code:** `sample.ps1`.
**Problem:** The value boundary has no focused coverage.
**Why it matters:** A later edit can reintroduce the incorrect value.
**Suggested change:**
1. Add a test for the required value.
**Verification:** Run the focused value test.
'@
    }
    $dashboardQuality = Copy-Value $projectedQuality
    $companionQuality = Copy-Value $contextQuality
    $companionQuality.id = $companion.id
    $companionQuality.classification = 'defect'
    $companionQuality.body_sha256 = Get-FindingBodyHash $companion.body
    $dashboardQuality.findings += $companionQuality
    $artifact = [pscustomobject]@{
        number=42; kind='pr'; track='review'; stage='awaiting_review_approval'; head_sha=$head
        generated_at='2026-12-01T00:00:00Z'; evaluated_at='2026-12-01T00:00:00Z'; source_updated_at='2026-12-01T00:00:00Z'
        proposed_comments=@($comment, $companion)
        actions=@(@{id='post'; type='post_review'; review=@{event='COMMENT'; head_sha=$head; body_prefix=$projectedItems[1].body}})
        validation=@{
            suggestion_patch=@{head_sha=$head; result='passed'; minimal_ranges_reviewed=$true; applied_comment_ids=@('value')}
            line_ending_safety=@{head_sha=$head; result='passed'; checked_comment_ids=@('value'); files=@(@{path='sample.ps1'; result='passed'; line_endings='crlf'})}
        }
    }
    $artifactPath = Join-Path $dashboard 'data\items\42.json'
    Write-JsonFileAtomically $artifactPath $artifact
    $grounding = @{
        version=1; head_sha=$head
        findings=@(@($projectedItems) + @($companion) | ForEach-Object {
            @{
                id=$_.id; origin='upstream'; body_sha256=Get-FindingBodyHash $_.body
                claim='The required value must be preserved.'; upstream_failure='The old value does not meet the boundary.'
                counterevidence='Checked the unchanged consumer.'; why_not_already_fixed='The pinned assignment still uses the old value.'
                verification='Read the pinned assignment.'; sources=@(@{path='sample.ps1'; start_line=1; end_line=1; excerpt=([string][char]0xfeff + '[int]$value = 1')})
            }
        })
    }
    $dashboardEvidence = Join-Path $root 'dashboard-evidence.json'
    Write-JsonFileAtomically $dashboardEvidence @{prs=@(@{number=42; findingGrounding=$grounding; reviewQuality=$dashboardQuality})}
    $dashboardReceipt = Join-Path $root 'dashboard-receipt.json'
    $dashboardValidator = Join-Path $scripts '..\..\powertoys-dashboard-update\scripts\Test-DashboardArtifacts.ps1'
    & $dashboardValidator -Dashboard $dashboard -Numbers 42 -RequireFindingGrounding -GroundingPath $dashboardEvidence `
        -SourceRepository $repo -OutputReceiptPath $dashboardReceipt
    Assert (Test-Path -LiteralPath $dashboardReceipt) 'Strict dashboard validation accepts projected context with the original retained command bundle.'
    $artifact.proposed_comments[0] | Add-Member reviewQuality @{command_receipts=@($receiptPath)}
    Write-JsonFileAtomically $artifactPath $artifact
    Fails { & $dashboardValidator -Dashboard $dashboard -Numbers 42 -RequireFindingGrounding -GroundingPath $dashboardEvidence `
        -SourceRepository $repo -OutputReceiptPath (Join-Path $root 'unsafe-dashboard-receipt.json') 2>$null } 'validation failed'
    Assert (-not (Test-Path (Join-Path $root 'unsafe-dashboard-receipt.json'))) 'Nested private proof cannot receive a public artifact validation receipt.'
    $data | ConvertTo-Json -Depth 30 | Set-Content $dataPath
    $atomicItem = Copy-Value $item
    $atomicItem | Add-Member selectionGroup @{ id='pair'; atomic=$true; total=2; position=1 }
    $atomicOther = Copy-Value $atomicItem
    $atomicOther.id = 'other'; $atomicOther.path = 'other.ps1'; $atomicOther.selectionGroup.position = 2
    $atomicQuality = Copy-Value $quality
    $otherQuality = Copy-Value $quality.findings[0]
    $otherQuality.id = 'other'; $otherQuality.command_receipts = @(); $otherQuality.executed_validation_claims = @()
    $atomicQuality.findings += $otherQuality
    Assert (@(Test-ReviewQuality @($atomicItem, $atomicOther) $atomicQuality $head) -match 'only part of an atomic group') 'A previously independent receipt cannot certify half of a newly atomic correction.'
    $contextData = [pscustomobject]@{ prs = @([pscustomobject]@{
        number = 42; phase = 'ready'; headSha = $head
        publicPayload = @{ contextBody = 'Add the specified validation coverage.'; items = @() }
        internalEvidence = @{ validation = @{ reviewQuality = $quality } }
    }) }
    $decisions = [pscustomobject]@{ schemaVersion = 2; reviewDataHash = 'fixture'; prs = @([pscustomobject]@{
        number = 42; headSha = $head; action = 'comment'; postContext = $true
        contextBody = 'A newly introduced claim without quality evidence.'; items = [pscustomobject]@{}
    }) }
    Assert (@(Test-ReviewDecisionDocument $decisions $contextData fixture) -match 'fresh grounding') 'Dashboard context edits cannot bypass frozen wording adjudication.'
    $decisions.prs[0].contextBody = $contextData.prs[0].publicPayload.contextBody
    Assert (@(Test-ReviewDecisionDocument $decisions $contextData fixture).Count -eq 0) 'Exact adjudicated context remains selectable.'
    $portable = Join-Path $root 'portable-copy'
    Copy-Item -LiteralPath $arguments.OutputDirectory -Destination $portable -Recurse
    $portableReceipt = Join-Path $portable 'receipt.json'
    Assert (@(Get-ReviewCommandReceiptErrors $portableReceipt $head (Get-ReviewLiteralDigest $head @($item)) $expected).Count -eq 0) 'Receipt/log/input bundle remains verifiable after relocation.'
    Add-Content (Join-Path $portable 'stderr.log') 'tampered'
    Assert (@(Get-ReviewCommandReceiptErrors $portableReceipt $head (Get-ReviewLiteralDigest $head @($item)) $expected) -match 'missing or changed') 'Changed logs invalidate execution evidence.'
    $bad = Copy-Value $quality
    $bad.findings[0].body_sha256 = 'f' * 64
    Assert (@(Test-ReviewQuality @($item) $bad $head) -match 'editorial') 'Final prose rewrites require fresh adjudication.'
    $changed = Copy-Value $item
    $changed.body = $changed.body.Replace('value = 2', 'value = 3')
    $bad.findings[0].body_sha256 = Get-FindingBodyHash $changed.body
    Assert (@(Test-ReviewQuality @($changed) $bad $head) -match 'exact head/literals') 'Re-adjudication cannot reuse receipts for different literal code.'
    $bad = Copy-Value $quality
    $bad.findings[0].command_receipts = @()
    Assert (@(Test-ReviewQuality @($item) $bad $head) -match 'retained exact-literal') 'Passed flags without logs do not make a suggestion postable.'
    $compiled = Copy-Value $item
    $compiled.path = 'sample.cs'
    Assert (@(Test-ReviewQuality @($compiled) $quality $head) -match 'actual compiler') 'Native/managed apply buttons cannot use parser-only receipts.'
    $bad = Copy-Value $quality
    $bad.findings[0].executed_validation_claims[0].receipt = 'unretained.json'
    Assert (@(Test-ReviewQuality @($item) $bad $head) -match 'claims must cite') 'Public execution claims cannot cite unavailable proof.'
    $grouped = Copy-Value $data
    $grouped.prs[0].publicPayload.items[0] | Add-Member selectionGroup @{ id = 'pair'; atomic = $true; position = 1; total = 2 }
    $grouped | ConvertTo-Json -Depth 30 | Set-Content $dataPath
    Fails { & $runner @arguments } 'incomplete atomic group'
    $data | ConvertTo-Json -Depth 30 | Set-Content $dataPath
    $failedArguments = $arguments.Clone()
    $failedArguments.OutputDirectory = Join-Path $root 'failed'
    $failedArguments.ArgumentList = @('-NoProfile', '-Command', 'exit 9')
    Fails { & $runner @failedArguments } 'exit 9'
    $failedReceipt = Join-Path $failedArguments.OutputDirectory 'receipt.json'
    Assert (@(Get-ReviewCommandReceiptErrors $failedReceipt $head (Get-ReviewLiteralDigest $head @($item)) $expected) -match 'passing execution') 'Failed observed execution is retained but never promoted.'
    $prose = Copy-Value $item
    $prose.body = 'Please use the required value.'
    $triage = [pscustomobject]@{
        version = 1; head_sha = $head
        findings = @([pscustomobject]@{
            id = $item.id
            suggestion_assessment = [pscustomobject]@{
                reason = 'exact_patch_validation_failed'
                detail = 'The artifact validator reported missing compiler receipts; no compiler ran.'
                attempted_items = @($item)
                command_receipt = ''
            }
        })
    }
    Assert (@(Test-InlineSuggestionTriage @($prose) $triage) -match 'retained failed') 'Missing compiler receipts are pending validation, not a failed patch.'
    $assessment = $triage.findings[0].suggestion_assessment
    $assessment.command_receipt = $receiptPath
    Assert (@(Test-InlineSuggestionTriage @($prose) $triage) -match 'failed execution') 'A passing command cannot justify dropping a native suggestion.'
    $assessment.command_receipt = $failedReceipt
    $assessment.detail = 'The focused exact-candidate check executed and returned exit 9.'
    Assert (@(Test-InlineSuggestionTriage @($prose) $triage -CheckSources -SourceRepository $repo).Count -eq 0) 'A retained failed execution bound to the exact candidate permits prose.'
    $groupedProse = Copy-Value $prose
    $groupedProse | Add-Member selectionGroup @{ id = 'pair'; atomic = $true; total = 2; position = 1 }
    $groupedOther = Copy-Value $groupedProse
    $groupedOther.id = 'other'; $groupedOther.selectionGroup.position = 2
    Assert (@(Test-InlineSuggestionTriage -Items @($groupedProse, $groupedOther) -Grounding $triage) -match 'complete atomic') 'A failed independent attempt cannot justify dropping half of an atomic correction.'
    $assessment.attempted_items = @($changed)
    Assert (@(Test-InlineSuggestionTriage @($prose) $triage) -match 'exact head/literals') 'Failure evidence cannot transfer to a different replacement.'
    $assessment.attempted_items = @($item)
    $assessment.command_receipt = $portableReceipt
    Assert (@(Test-InlineSuggestionTriage @($prose) $triage) -match 'missing or changed') 'Failure triage verifies retained logs rather than trusting a path.'
    $assessment.command_receipt = $failedReceipt
    $triage.head_sha = 'f' * 40
    Assert (@(Test-InlineSuggestionTriage @($prose) $triage) -match 'exact head/literals') 'A failed patch receipt is pinned to its upstream head.'
    $triage.head_sha = $head
    $mutatingProof = Join-Path $root 'mutating-proof.ps1'
    [IO.File]::WriteAllText($mutatingProof, 'Add-Content -LiteralPath $PSCommandPath -Value "# Changed during execution."')
    $mutatingArguments = $arguments.Clone()
    $mutatingArguments.OutputDirectory = Join-Path $root 'mutating-input'
    $mutatingArguments.ArgumentList = @('-NoProfile', '-File', $mutatingProof)
    Fails { & $runner @mutatingArguments } 'input changed during execution'
    $mutatingReceipt = Get-Content (Join-Path $mutatingArguments.OutputDirectory 'receipt.json') -Raw | ConvertFrom-Json
    Assert ($mutatingReceipt.result -eq 'failed' -and $mutatingReceipt.exit_code -eq 0) 'Exit zero cannot certify an input that changed while executing.'
    $assessment.command_receipt = Join-Path $mutatingArguments.OutputDirectory 'receipt.json'
    Assert (@(Test-InlineSuggestionTriage @($prose) $triage) -match 'failed execution') 'An input-integrity failure is not proof that the literal patch failed.'
    $headProof = Join-Path $root 'mutating-head.ps1'
    [IO.File]::WriteAllText($headProof, @'
& git -c user.name=Fixture -c user.email=fixture@example.invalid commit --allow-empty -qm "Changed validation HEAD`n`nCo-authored-by: Copilot <223556219+Copilot@users.noreply.github.com>"
if ($LASTEXITCODE) { exit $LASTEXITCODE }
'@)
    $headArguments = $arguments.Clone()
    $headArguments.OutputDirectory = Join-Path $root 'mutating-head'
    $headArguments.ArgumentList = @('-NoProfile', '-File', $headProof)
    Fails { & $runner @headArguments } 'HEAD changed from the pinned'
    & git -C $repo checkout -q --detach $head
    Assert ($LASTEXITCODE -eq 0) 'Restore the isolated fixture head after the rejected command.'
    $local = Copy-Value $quality
    $local.method = 'local_single_pass'
    Assert (@(Test-ReviewQuality @($item) $local $head) -match 'cannot claim cloud convergence') 'Local fallback cannot masquerade as cloud completion.'
    $local.completion_reason = 'cloud_unavailable'
    $local | Add-Member coverage_evidence 'Complete pinned diff and source coverage audit.'
    Assert (@(Test-ReviewQuality @($item) $local $head).Count -eq 0) 'Honest single-pass local findings use the same quality gates.'
    $anchor = @{ path = 'sample.ps1'; body = 'Exact body'; line = 2; side = 'RIGHT'; start_line = 1; start_side = 'RIGHT' }
    $legacy = @{ id = 81; position = 12; path = 'sample.ps1'; body = 'Exact body'; commit_id = $head; original_commit_id = $head }
    $script:modern = $anchor.Clone()
    $script:modern.id = 81; $script:modern.pull_request_review_id = 90; $script:modern.commit_id = $head
    $script:readCount = 0
    function Invoke-GhGet([string]$Endpoint) {
        if ($Endpoint -cne 'repos/microsoft/PowerToys/pulls/comments/81') { throw "Unexpected API read: $Endpoint" }
        $script:readCount++
        return $script:modern
    }
    Resolve-ReviewCommentAnchor $legacy $anchor $head microsoft/PowerToys 90 | Out-Null
    Assert ($script:readCount -eq 1) 'Legacy position-only response is re-read through the modern comment endpoint.'
    $script:modern.line = 3
    Fails { Resolve-ReviewCommentAnchor $legacy $anchor $head microsoft/PowerToys 90 } 'property line'
    $script:modern.line = 2; $script:modern.start_side = 'LEFT'
    Fails { Resolve-ReviewCommentAnchor $legacy $anchor $head microsoft/PowerToys 90 } 'multiline anchor'
    $script:modern.start_side = 'RIGHT'; $script:modern.pull_request_review_id = 91
    Fails { Resolve-ReviewCommentAnchor $legacy $anchor $head microsoft/PowerToys 90 } 'identity'
    $resume = @{ BranchExists = $true; ReviewPullRequestExists = $true; WorktreePath = $repo }
    foreach ($used in @(3, 8)) {
        Assert ((Get-ReviewResumeAction @resume -RequestsUsed $used -UnresolvedThreadCount 2) -eq 'finalize-review-limit') 'Capped resume keeps findings for terminal finalization, not a fresh loop.'
    }
    Assert ((Get-ReviewResumeAction @resume -CloudUnavailable $true) -eq 'local-review-once') 'Confirmed cloud limit selects a local pass.'
    Assert ((Get-ReviewResumeAction @resume -CloudUnavailable $true -LocalReviewCompleted $true) -eq 'validate-and-draft-local') 'Completed local pass is not repeated.'
} finally {
    $global:LASTEXITCODE = $savedExitCode
    Remove-Item -LiteralPath $root -Recurse -Force
}
Write-Host "Review quality tests passed ($script:assertions assertions)."
