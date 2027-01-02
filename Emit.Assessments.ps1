. (Join-Path $PSScriptRoot '.github\skills\powertoys-dashboard-update\scripts\PrAssessment.Common.ps1')

function Invoke-ScopedAssessmentDataGeneration {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Dashboard,
        [Parameter(Mandatory)][int[]]$Numbers,
        [Parameter(Mandatory)][string]$CandidateDataPath,
        [Parameter(Mandatory)][string]$LiveMetadataPath,
        [string]$ValidationReceiptPath,
        [string]$FinalityWithdrawalReceiptPath,
        [hashtable]$HeldScopeEvidencePaths = @{},
        [switch]$IncludeCmdPal,
        [switch]$ValidateOnly
    )
    $ErrorActionPreference = 'Stop'
    if (-not $Numbers.Count -or @($Numbers | Where-Object { $_ -le 0 }).Count) {
        throw 'Assessment publication requires explicit positive numbers.'
    }
    $Numbers = @($Numbers | Sort-Object -Unique)
    $Dashboard = (Resolve-Path -LiteralPath $Dashboard).Path
    $data = Join-Path $Dashboard 'data'
    $CandidateDataPath = (Resolve-Path -LiteralPath $CandidateDataPath).Path
    if ($CandidateDataPath.TrimEnd('\') -ieq $data.TrimEnd('\')) { throw 'Candidates must be separate from publication data.' }
    $live = @(Get-Content -LiteralPath $LiveMetadataPath -Raw | ConvertFrom-Json -DateKind String)
    $receipt = if ($ValidationReceiptPath) {
        Get-Content -LiteralPath $ValidationReceiptPath -Raw | ConvertFrom-Json -DateKind String
    }
    if ($ValidationReceiptPath -and ($receipt.schemaVersion -ne 1 -or $receipt.validator -cne 'Test-PrAssessment.ps1' -or
        $receipt.assessments -isnot [Array])) { throw 'A strict assessment validation receipt is required.' }
    $withdrawals = @()
    if ($FinalityWithdrawalReceiptPath) {
        $withdrawalReceipt = Get-Content -LiteralPath $FinalityWithdrawalReceiptPath -Raw | ConvertFrom-Json -DateKind String
        $withdrawals = @($withdrawalReceipt.assessments)
        if (-not $ValidationReceiptPath -or $withdrawalReceipt.schemaVersion -ne 1 -or
            $withdrawalReceipt.operation -cne 'withdraw_invalid_assessment_finality' -or
            $withdrawalReceipt.assessments -isnot [Array] -or $withdrawals.Count -ne $Numbers.Count -or
            @($withdrawals.number | Sort-Object -Unique).Count -ne $Numbers.Count -or
            @($withdrawals | Where-Object { $_.number -notin $Numbers }).Count) {
            throw 'Finality withdrawal requires strict validation and one explicit receipt per selected assessment.'
        }
    }
    $originals = [ordered]@{}
    $outputs = [ordered]@{}
    $heldChecks = @{}
    $written = [Collections.Generic.List[string]]::new()
    $readOriginal = {
        param([string]$Path)
        $originals[$Path] = if (Test-Path -LiteralPath $Path) { [IO.File]::ReadAllBytes($Path) } else { $null }
        if ($null -ne $originals[$Path]) {
            [Text.Encoding]::UTF8.GetString($originals[$Path]).TrimStart([char]0xfeff)
        }
    }
    $indexPath = Join-Path $data 'index.json'
    $jsPath = Join-Path $data 'index.js'
    $index = (& $readOriginal $indexPath) | ConvertFrom-Json -DateKind String
    $js = & $readOriginal $jsPath
    if ($js -notmatch '(?s)^\s*window\.BOARD_INDEX\s*=\s*(.*?);\s*$' -or
        (Get-ArtifactContentDigest ($Matches[1] | ConvertFrom-Json -DateKind String)) -cne (Get-ArtifactContentDigest $index)) {
        throw 'Existing index.json and index.js disagree.'
    }
    if ($index.items -isnot [Array] -or $index.artifact_numbers -isnot [Array] -or -not $index.counts) {
        throw 'Existing canonical index manifest is required.'
    }
    Assert-PrAssessmentManifest -Index $index -DataPath $data
    $candidateIndexPath = Join-Path $CandidateDataPath 'index.json'
    if (Test-Path -LiteralPath $candidateIndexPath) {
        $candidateIndex = Get-Content -LiteralPath $candidateIndexPath -Raw | ConvertFrom-Json -DateKind String
        Assert-PrAssessmentManifest $candidateIndex $CandidateDataPath
        $candidateJsPath = Join-Path $CandidateDataPath 'index.js'
        if (Test-Path -LiteralPath $candidateJsPath) {
            $candidateJs = Get-Content -LiteralPath $candidateJsPath -Raw
            if ($candidateJs -notmatch '(?s)^\s*window\.BOARD_INDEX\s*=\s*(.*?);\s*$' -or
                (Get-ArtifactContentDigest ($Matches[1] | ConvertFrom-Json -DateKind String)) -cne
                (Get-ArtifactContentDigest $candidateIndex)) { throw 'Candidate JSON/JS indexes disagree.' }
        }
    }
    $manifest = [Collections.Generic.List[int]]::new()
    foreach ($number in @($index.assessment_numbers)) { if ($null -ne $number) { $manifest.Add($number) } }
    foreach ($number in $Numbers) {
        $rows = @($index.items | Where-Object number -EQ $number)
        if ($rows.Count -ne 1 -or $rows[0].kind -cne 'pr' -or
            ($rows[0].is_cmdpal -eq $true -and -not $IncludeCmdPal)) {
            throw "PR $number requires one existing eligible canonical PR index row."
        }
        $metadata = @($live | Where-Object number -EQ $number)
        if ($metadata.Count -ne 1) { throw "PR $number requires exactly one live metadata record." }
        $labels = if ($metadata[0].labels.nodes) { $metadata[0].labels.nodes } else { $metadata[0].labels }
        $labelNames = @($labels | ForEach-Object { if ($_ -is [string]) { $_ } else { $_.name } })
        if (-not $IncludeCmdPal -and ($metadata[0].is_cmdpal -eq $true -or
            ($labelNames -join '|') -match '(?i)Command Palette|CmdPal' -or
            [string]$metadata[0].title -match '(?i)\bCmdPal\b|Command Palette')) { throw "PR $number requires CmdPal opt-in." }
        $candidatePath = Join-Path $CandidateDataPath "assessments\$number.json"
        $r = Get-Content -LiteralPath $candidatePath -Raw | ConvertFrom-Json -DateKind String
        if ($r.number -ne $number) { throw "Assessment filename/number mismatch: $number." }
        $review = $null
        if ($r.phase -eq 'post_review') {
            $reviewPath = Join-Path $data "items\$number.json"
            $review = (& $readOriginal $reviewPath) | ConvertFrom-Json -DateKind String
        }
        $errors = @(Get-PrAssessmentErrors $r -ReviewArtifact $review -LiveMetadata $metadata[0])
        if ($errors.Count) { throw "Assessment $number invalid: $($errors -join '; ')" }
        if (Test-PrReadinessHeldScope $r) {
            $heldDigest = Assert-PrAssessmentHeldScopeEvidence $r $review `
                -HeldScopeEvidencePath $HeldScopeEvidencePaths[[string]$number]
            $heldChecks[[string]$number] = @{ Assessment = $r; ReviewArtifact = $review
                HeldScopeEvidencePath = $HeldScopeEvidencePaths[[string]$number] }
        }
        if ($ValidationReceiptPath) {
            $records = @($receipt.assessments | Where-Object number -EQ $number)
            if ($records.Count -ne 1 -or $records[0].kind -cne 'pr_assessment' -or
                $records[0].head_sha -cne $r.head_sha -or $records[0].source_updated_at -cne $r.source_updated_at -or
                $records[0].content_sha256 -cne (Get-ArtifactContentDigest $r)) {
                throw "Assessment $number does not match its validation receipt."
            }
            if ((Test-PrReadinessHeldScope $r) -and $records[0].held_scope_digest -cne $heldDigest) {
                throw "Assessment $number does not match its verified held receipt digest."
            }
        }
        $target = Join-Path $data "assessments\$number.json"
        $oldText = & $readOriginal $target
        $withdrawal = @($withdrawals | Where-Object number -EQ $number)
        if ($withdrawal.Count) {
            if (-not $oldText) { throw 'Finality withdrawal requires an existing independent assessment.' }
            $review = (& $readOriginal (Join-Path $data "items\$number.json")) | ConvertFrom-Json -DateKind String
        }
        if ($oldText) {
            $replacement = @{ Candidate = $r; Existing = ($oldText | ConvertFrom-Json -DateKind String) }
            if ($withdrawal.Count) { $replacement.FinalityWithdrawal = $withdrawal[0]; $replacement.ReviewArtifact = $review }
            Assert-PrAssessmentReplacement @replacement
        }
        # A legacy current final score is protected too, until migration has produced a sidecar.
        if (-not $oldText -and $rows[0].review_readiness.phase -eq 'post_review' -and
            $rows[0].review_readiness.head_sha -ceq $r.head_sha -and
            $rows[0].review_readiness.source_updated_at -ceq $r.source_updated_at -and $r.phase -eq 'preflight') {
            throw 'Cannot replace a current final assessment with preflight.'
        }
        if ($oldText -and (Get-ArtifactContentDigest ($oldText | ConvertFrom-Json -DateKind String)) -ceq (Get-ArtifactContentDigest $r)) {
            $outputs[$target] = $originals[$target]
        } else {
            $outputs[$target] = [Text.Encoding]::UTF8.GetBytes(($r | ConvertTo-Json -Depth 60))
        }
        $rows[0] | Add-Member -NotePropertyName assessment -NotePropertyValue (Get-PrAssessmentSummary $r -ReviewArtifact $review) -Force
        if (-not $manifest.Contains($number)) { $manifest.Add($number) }
    }
    $index | Add-Member -NotePropertyName assessment_numbers -NotePropertyValue @($manifest.ToArray()) -Force
    $index.counts | Add-Member -NotePropertyName assessments -NotePropertyValue $manifest.Count -Force
    $json = $index | ConvertTo-Json -Depth 60
    $outputs[$indexPath] = [Text.Encoding]::UTF8.GetBytes($json)
    $outputs[$jsPath] = [Text.Encoding]::UTF8.GetBytes("window.BOARD_INDEX = $json;")
    $lock = $null
    $lockPath = Join-Path $Dashboard '.scoped-generation.lock'
    $assessmentDirectory = Join-Path $data 'assessments'
    $createdDirectory = $false
    try {
        if (-not $ValidateOnly) {
            $lock = [IO.File]::Open($lockPath, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
        }
        foreach ($path in $originals.Keys) {
            $current = if (Test-Path -LiteralPath $path) { [IO.File]::ReadAllBytes($path) } else { $null }
            if ([Convert]::ToBase64String(@($current)) -cne [Convert]::ToBase64String(@($originals[$path]))) {
                throw 'Publication baseline changed; retry with fresh validation.'
            }
        }
        foreach ($check in $heldChecks.Values) {
            Assert-PrAssessmentHeldScopeEvidence @check | Out-Null
        }
        if ($ValidateOnly) {
            return [pscustomobject]@{ numbers = $Numbers; validated_only = $true; changed_files = @() }
        }
        foreach ($path in $outputs.Keys) {
            if ([Convert]::ToBase64String(@($outputs[$path])) -ceq [Convert]::ToBase64String(@($originals[$path]))) { continue }
            if (-not (Test-Path -LiteralPath $assessmentDirectory)) {
                New-Item -ItemType Directory -Path $assessmentDirectory | Out-Null
                $createdDirectory = $true
            }
            $stage = $path + '.assessment-' + [guid]::NewGuid().ToString('N')
            try {
                [IO.File]::WriteAllBytes($stage, $outputs[$path])
                $written.Add($path)
                [IO.File]::Move($stage, $path, $true)
            } finally { if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Force } }
        }
        [pscustomobject]@{ numbers = $Numbers; changed_files = $written.ToArray() }
    } catch {
        foreach ($path in $written) {
            $current = if (Test-Path -LiteralPath $path) { [IO.File]::ReadAllBytes($path) } else { $null }
            if ([Convert]::ToBase64String(@($current)) -ceq [Convert]::ToBase64String(@($originals[$path]))) { continue }
            if ($null -eq $originals[$path]) { Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue }
            else { [IO.File]::WriteAllBytes($path, $originals[$path]) }
        }
        if ($createdDirectory -and -not @(Get-ChildItem -LiteralPath $assessmentDirectory).Count) {
            Remove-Item -LiteralPath $assessmentDirectory -Force
        }
        throw
    } finally { if ($lock) { $lock.Dispose(); Remove-Item -LiteralPath $lockPath -Force } }
}
