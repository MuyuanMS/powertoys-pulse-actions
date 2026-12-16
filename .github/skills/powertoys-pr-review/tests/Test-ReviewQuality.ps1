$ErrorActionPreference = 'Stop'
$scripts = Join-Path $PSScriptRoot '..\scripts'
. (Join-Path $scripts 'ReviewPayload.Common.ps1')
$root = Join-Path ([IO.Path]::GetTempPath()) "pulse-quality-$([guid]::NewGuid().ToString('N'))"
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
    & git -C $repo init -q
    & git -C $repo add -- .gitattributes sample.ps1
    & git -C $repo -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm "Quality fixture`n`nCo-authored-by: Copilot <223556219+Copilot@users.noreply.github.com>"
    if ($LASTEXITCODE -ne 0) { throw 'Cannot create isolated fixture.' }
    $head = (& git -C $repo rev-parse HEAD).Trim()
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
    $mutatingProof = Join-Path $root 'mutating-proof.ps1'
    [IO.File]::WriteAllText($mutatingProof, 'Add-Content -LiteralPath $PSCommandPath -Value "# Changed during execution."')
    $mutatingArguments = $arguments.Clone()
    $mutatingArguments.OutputDirectory = Join-Path $root 'mutating-input'
    $mutatingArguments.ArgumentList = @('-NoProfile', '-File', $mutatingProof)
    Fails { & $runner @mutatingArguments } 'input changed during execution'
    $mutatingReceipt = Get-Content (Join-Path $mutatingArguments.OutputDirectory 'receipt.json') -Raw | ConvertFrom-Json
    Assert ($mutatingReceipt.result -eq 'failed' -and $mutatingReceipt.exit_code -eq 0) 'Exit zero cannot certify an input that changed while executing.'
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
