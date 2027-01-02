function Get-ReviewAuthorItems {
    param($PullRequest)
    @($PullRequest.publicPayload.items | Where-Object { $_ })
    if (-not [string]::IsNullOrWhiteSpace([string]$PullRequest.publicPayload.contextBody)) {
        [pscustomobject]@{
            id = 'review-context'; kind = 'companion'; body = [string]$PullRequest.publicPayload.contextBody
        }
    }
}

function Get-ReviewLiterals {
    param([AllowEmptyCollection()][object[]]$Items)
    foreach ($item in @($Items | Where-Object { [string]$_.body -match '```suggestion' })) {
        $body = ([string]$item.body).Replace("`r`n", "`n")
        $blocks = [regex]::Matches($body, '(?ms)^```suggestion[ \t]*\n(?<text>.*?)^```[ \t]*(?:\n|$)')
        if ($blocks.Count -ne 1 -or $item.kind -ne 'inline' -or $item.side -cne 'RIGHT') {
            throw "Item '$($item.id)' needs one native RIGHT-side literal suggestion."
        }
        $path = [string]$item.path
        if (-not $path -or $path -match '[:\\]' -or $path.StartsWith('/') -or
            @($path -split '/' | Where-Object { $_ -in @('', '.', '..') }).Count) {
            throw "Unsafe suggestion path '$path'."
        }
        $text = $blocks[0].Groups['text'].Value
        if ($text -and -not $text.EndsWith("`n")) { throw "Unterminated suggestion '$($item.id)'." }
        [pscustomobject][ordered]@{
            id = [string]$item.id; path = $path
            start_line = if ($item.startLine) { [int]$item.startLine } else { [int]$item.line }
            line = [int]$item.line; text = $text
        }
    }
}

function Get-ReviewLiteralDigest {
    param([string]$HeadSha, [AllowEmptyCollection()][object[]]$Items)
    $value = [ordered]@{
        head_sha = $HeadSha
        literals = @(Get-ReviewLiterals $Items | Sort-Object path, start_line, id)
    }
    Get-TextSha256 (ConvertTo-Json -InputObject $value -Depth 20 -Compress)
}

function Get-ReviewPinnedBytes {
    param([string]$HeadSha, [string]$Path, [string]$SourceRepository)
    if ($SourceRepository) {
        $info = [Diagnostics.ProcessStartInfo]::new('git')
        foreach ($arg in @('-C', $SourceRepository, 'show', "${HeadSha}:$Path")) { $info.ArgumentList.Add($arg) }
        $info.UseShellExecute = $false
        $info.RedirectStandardOutput = $true
        $info.RedirectStandardError = $true
        $process = [Diagnostics.Process]::Start($info)
        try {
            $errorTask = $process.StandardError.ReadToEndAsync()
            $stream = [IO.MemoryStream]::new()
            try {
                $process.StandardOutput.BaseStream.CopyTo($stream)
                $process.WaitForExit()
                if ($process.ExitCode -ne 0) { throw "Cannot read pinned blob ${HeadSha}:$Path : $($errorTask.Result)" }
                return ,$stream.ToArray()
            } finally { $stream.Dispose() }
        } finally { $process.Dispose() }
    }
    $encoded = (($Path -split '/') | ForEach-Object { [uri]::EscapeDataString($_) }) -join '/'
    $blob = Invoke-GhGet "repos/microsoft/PowerToys/contents/${encoded}?ref=$HeadSha"
    if ($blob.encoding -ne 'base64' -or -not $blob.content) { throw "Missing pinned blob ${HeadSha}:$Path." }
    return ,[Convert]::FromBase64String($blob.content)
}

function Get-ReviewCandidateFiles {
    param([string]$HeadSha, [object[]]$Items, [string]$SourceRepository)
    foreach ($group in @(Get-ReviewLiterals $Items | Group-Object path)) {
        $bytes = Get-ReviewPinnedBytes $HeadSha $group.Name $SourceRepository
        $utf8 = [Text.UTF8Encoding]::new($false, $true)
        $text = $utf8.GetString($bytes)
        $bom = $text.StartsWith([string][char]0xfeff, [StringComparison]::Ordinal)
        if ($bom) { $text = $text.Substring(1) }
        if ($text -match "`r(?!`n)" -or ($text.Contains("`r`n") -and $text -match "(?<!`r)`n")) {
            throw "Mixed/unsupported line endings in '$($group.Name)'; retain inline prose instead."
        }
        $eol = if ($text.Contains("`r`n")) { "`r`n" } else { "`n" }
        $terminated = $text.EndsWith($eol)
        if ($terminated) { $text = $text.Substring(0, $text.Length - $eol.Length) }
        $lines = [Collections.Generic.List[string]]::new()
        if ($bytes.Length) { $lines.AddRange([string[]]($text -split '\r?\n')) }
        $previousStart = $lines.Count + 1
        foreach ($literal in @($group.Group | Sort-Object start_line -Descending)) {
            if ($literal.start_line -lt 1 -or $literal.line -lt $literal.start_line -or
                $literal.line -ge $previousStart -or $literal.line -gt $lines.Count) {
                throw "Invalid/overlapping literal range for '$($literal.id)'."
            }
            $lines.RemoveRange($literal.start_line - 1, $literal.line - $literal.start_line + 1)
            if ($literal.text.Length) {
                $replacement = [string[]]($literal.text.Substring(0, $literal.text.Length - 1) -split "`n")
                $lines.InsertRange($literal.start_line - 1, $replacement)
            }
            $previousStart = $literal.start_line
        }
        $rendered = ($lines -join $eol) + $(if ($terminated -and $lines.Count) { $eol })
        if ($bom) { $rendered = [string][char]0xfeff + $rendered }
        $candidate = $utf8.GetBytes($rendered)
        [pscustomobject]@{
            path = $group.Name; bytes = $candidate
            sha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($candidate)).ToLowerInvariant()
        }
    }
}

function Get-ReviewCommandReceiptErrors {
    param([string]$Path, [string]$HeadSha, [string]$LiteralDigest, [object[]]$ExpectedFiles,
        [ValidateSet('passed', 'failed')][string]$ExpectedResult = 'passed')
    try {
        $receipt = Read-JsonFile $Path
        $validExit = if ($ExpectedResult -eq 'failed') { $receipt.exit_code -ne 0 } else { $receipt.exit_code -eq 0 }
        if ($receipt.version -ne 1 -or $receipt.kind -cne 'review-command' -or
            $receipt.head_sha -cne $HeadSha -or $receipt.literal_digest -cne $LiteralDigest -or
            ($receipt.exit_code -isnot [long] -and $receipt.exit_code -isnot [int]) -or
            -not $validExit -or $receipt.result -cne $ExpectedResult -or
            -not [string]::IsNullOrWhiteSpace([string]$receipt.candidate_error)) {
            $description = if ($ExpectedResult -eq 'failed') { 'failed' } else { 'passing' }
            "Command receipt does not prove a $description execution for the exact head/literals."
        }
        $start = [datetimeoffset]::MinValue
        $end = [datetimeoffset]::MinValue
        if (-not [datetimeoffset]::TryParse([string]$receipt.started_at, [ref]$start) -or
            -not [datetimeoffset]::TryParse([string]$receipt.finished_at, [ref]$end) -or
            $end -lt $start -or $end -gt [datetimeoffset]::UtcNow.AddMinutes(1) -or
            [string]::IsNullOrWhiteSpace([string]$receipt.command.executable) -or
            $receipt.command.executable_sha256 -cnotmatch '^[a-f0-9]{64}$') {
            'Command receipt needs observed execution times and executable identity.'
        }
        if ($receipt.validation_kind -notin @('parser', 'test', 'build', 'runtime', 'documentation')) {
            'Command receipt needs a concrete validation_kind.'
        }
        $root = [IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($Path))
        foreach ($name in @('stdout', 'stderr')) {
            $log = $receipt.logs.$name
            if ([string]$log.path -cne "$name.log" -or $log.sha256 -cnotmatch '^[a-f0-9]{64}$') {
                "Command receipt needs a retained $name log."; continue
            }
            $file = Join-Path $root $log.path
            if (-not (Test-Path -LiteralPath $file -PathType Leaf) -or
                (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash.ToLowerInvariant() -cne $log.sha256) {
                "Command receipt $name log is missing or changed."
            }
        }
        foreach ($inputFile in @($receipt.input_files)) {
            if ([string]$inputFile.path -notmatch '^input-\d+\.dat$' -or
                $inputFile.sha256 -cnotmatch '^[a-f0-9]{64}$') {
                'Command receipt has an invalid retained input.'; continue
            }
            $inputPath = Join-Path $root $inputFile.path
            if (-not (Test-Path -LiteralPath $inputPath -PathType Leaf) -or
                (Get-FileHash -LiteralPath $inputPath).Hash.ToLowerInvariant() -cne $inputFile.sha256) {
                'Command receipt validation script/input is missing or changed.'
            }
        }
        $recorded = @($receipt.candidate_files)
        if ($null -ne $ExpectedFiles) {
            if ($recorded.Count -ne @($ExpectedFiles).Count) { 'Command receipt candidate-file coverage changed.' }
            foreach ($file in $ExpectedFiles) {
                if (@($recorded | Where-Object { $_.path -ceq $file.path -and $_.sha256 -ceq $file.sha256 }).Count -ne 1) {
                    "Command receipt does not match the exact candidate '$($file.path)'."
                }
            }
        }
    } catch { "Cannot verify retained command receipt: $($_.Exception.Message)" }
}

function Test-ReviewQuality {
    param([object[]]$Items, $Quality, [string]$HeadSha, [switch]$CheckSources, [string]$SourceRepository,
        [hashtable]$ReceiptItemIdMap = @{})
    if ($Quality.version -ne 1 -or $Quality.head_sha -cne $HeadSha -or
        $Quality.method -notin @('cloud', 'local_single_pass', 'focused_source') -or
        $Quality.completion_reason -notin @('adjudicated', 'converged', 'request_cap', 'cloud_unavailable')) {
        'Review quality requires a pinned method and honest completion reason.'; return
    }
    $expectedIds = @($Items.id | Sort-Object)
    $actualIds = @($Quality.findings.id | Sort-Object)
    if (($expectedIds -join "`n") -cne ($actualIds -join "`n") -or
        @($actualIds | Select-Object -Unique).Count -ne $actualIds.Count) {
        'Review quality must cover every final finding exactly once.'
    }
    if ($Quality.method -eq 'local_single_pass' -and
        ($Quality.completion_reason -ne 'cloud_unavailable' -or
            [string]::IsNullOrWhiteSpace([string]$Quality.coverage_evidence))) {
        'Local review requires coverage evidence and cannot claim cloud convergence.'
    }
    if ($Quality.method -eq 'focused_source') {
        if ($Quality.completion_reason -cne 'adjudicated' -or -not @($Items).Count -or
            [string]::IsNullOrWhiteSpace([string]$Quality.coverage_evidence)) {
            'Focused source review requires supported author changes and cannot claim clean approval or cloud convergence.'
        }
        try {
            if ($Quality.coverage_evidence_path -isnot [string] -or
                [string]::IsNullOrWhiteSpace($Quality.coverage_evidence_path) -or
                [string]$Quality.coverage_evidence_sha256 -cnotmatch '^[a-f0-9]{64}$' -or
                -not (Test-Path -LiteralPath $Quality.coverage_evidence_path -PathType Leaf) -or
                (Get-FileHash -LiteralPath $Quality.coverage_evidence_path -Algorithm SHA256).Hash.ToLowerInvariant() -cne
                    $Quality.coverage_evidence_sha256) {
                throw 'Missing or changed SHA-bound focused source coverage.'
            }
            $coverage = Read-JsonFile $Quality.coverage_evidence_path
            if ($coverage.schema_version -ne 1 -or $coverage.kind -cne 'focused_author_changes' -or
                $coverage.head_sha -cne $HeadSha -or $coverage.findings -isnot [Array] -or
                $coverage.findings.Count -ne @($Items).Count -or
                @($coverage.findings.id | Sort-Object -Unique).Count -ne $coverage.findings.Count -or
                $coverage.evidence -isnot [Array] -or -not $coverage.evidence.Count) {
                throw 'Focused source coverage must bind the pinned head and every final author-change body.'
            }
            foreach ($item in $Items) {
                $id = if ($ReceiptItemIdMap.ContainsKey([string]$item.id)) {
                    $ReceiptItemIdMap[[string]$item.id]
                } else { $item.id }
                $matches = @($coverage.findings | Where-Object id -CEQ $id)
                if ($matches.Count -ne 1 -or
                    $matches[0].body_sha256 -cne (Get-FindingBodyHash ([string]$item.body))) {
                    throw 'Focused source coverage differs from a final finding body or identity.'
                }
            }
            foreach ($proof in $coverage.evidence) {
                if ($proof.path -isnot [string] -or [string]::IsNullOrWhiteSpace($proof.path) -or
                    [string]$proof.sha256 -cnotmatch '^[a-f0-9]{64}$' -or
                    -not (Test-Path -LiteralPath $proof.path -PathType Leaf) -or
                    (Get-FileHash -LiteralPath $proof.path -Algorithm SHA256).Hash.ToLowerInvariant() -cne $proof.sha256) {
                    throw 'Focused source coverage input is missing or changed.'
                }
            }
        } catch { "Cannot verify focused source coverage: $($_.Exception.Message)" }
    }
    foreach ($id in $ReceiptItemIdMap.Keys) {
        $mappedItems = @($Items | Where-Object id -CEQ $id)
        if ($id -cnotlike 'review-body:*' -or $ReceiptItemIdMap[$id] -cne 'review-context' -or
            $mappedItems.Count -ne 1 -or [string]$mappedItems[0].body -match '```suggestion') {
            'Only a projected non-literal review introduction may retain the review-context receipt identity.'
            return
        }
    }
    $receiptCache = @{}
    foreach ($item in $Items) {
        $rows = @($Quality.findings | Where-Object id -CEQ $item.id)
        if ($rows.Count -ne 1) { continue }
        $q = $rows[0]
        if ($q.body_sha256 -cne (Get-FindingBodyHash ([string]$item.body)) -or
            $q.classification -notin @('defect', 'validation_request', 'optional', 'context') -or
            $q.editorial_checked -ne $true) {
            "Finding '$($item.id)' lacks final literal-body editorial/semantic adjudication."
        }
        foreach ($field in @('author_action', 'severity_rationale', 'counterevidence_disposition')) {
            if ([string]::IsNullOrWhiteSpace([string]$q.$field)) { "Finding '$($item.id)' missing quality $field." }
        }
        $receipts = @($q.command_receipts | Where-Object { $_ })
        if ([string]$item.body -match '```suggestion' -and -not $receipts.Count) {
            "Finding '$($item.id)' needs retained exact-literal command receipts, not passed flags."
        }
        $kinds = @()
        foreach ($path in $receipts) {
            try {
                if (-not $receiptCache.ContainsKey([string]$path)) {
                    $r = Read-JsonFile ([string]$path)
                    $selected = @($Items | Where-Object {
                        $receiptId = if ($ReceiptItemIdMap.ContainsKey([string]$_.id)) { $ReceiptItemIdMap[[string]$_.id] } else { $_.id }
                        [string]$receiptId -cin @($r.applied_item_ids)
                    })
                    $selectedIds = @($selected | ForEach-Object {
                        if ($ReceiptItemIdMap.ContainsKey([string]$_.id)) { $ReceiptItemIdMap[[string]$_.id] } else { $_.id }
                    } | Sort-Object -Unique)
                    if ($selectedIds.Count -ne @($r.applied_item_ids).Count -or
                        @($r.applied_item_ids | Select-Object -Unique).Count -ne @($r.applied_item_ids).Count) {
                        throw 'Command receipt has unknown or duplicate item IDs.'
                    }
                    foreach ($group in @($Items | Where-Object { $_.selectionGroup.atomic } | Group-Object { $_.selectionGroup.id })) {
                        $chosen = @($selected | Where-Object { $_.id -cin @($group.Group.id) })
                        if ($chosen.Count -and $chosen.Count -ne $group.Count) {
                            throw 'Command receipt covers only part of an atomic group.'
                        }
                    }
                    $selectedDigest = Get-ReviewLiteralDigest $HeadSha $selected
                    $files = if ($CheckSources) { @(Get-ReviewCandidateFiles $HeadSha $selected $SourceRepository) } else { $null }
                    $receiptCache[[string]$path] = @{
                        receipt = $r
                        errors = @(Get-ReviewCommandReceiptErrors ([string]$path) $HeadSha $selectedDigest $files)
                    }
                }
                $entry = $receiptCache[[string]$path]
                $entry.errors
                $itemReceiptId = if ($ReceiptItemIdMap.ContainsKey([string]$item.id)) { $ReceiptItemIdMap[[string]$item.id] } else { $item.id }
                if ([string]$itemReceiptId -cnotin @($entry.receipt.applied_item_ids)) {
                    "Finding '$($item.id)' cites a command receipt for other items."
                } elseif (-not $entry.errors.Count) { $kinds += [string]$entry.receipt.validation_kind }
            } catch { "Cannot verify finding '$($item.id)' receipt: $($_.Exception.Message)" }
        }
        if ([string]$item.body -match '```suggestion' -and -not @($q.validation_requirements).Count) {
            "Finding '$($item.id)' needs explicit claim-appropriate validation requirements."
        }
        if ([string]$item.body -match '```suggestion' -and
            [IO.Path]::GetExtension([string]$item.path) -in @('.c', '.cc', '.cpp', '.cxx', '.h', '.hpp', '.hxx', '.cs') -and
            'build' -cnotin @($q.validation_requirements)) {
            "Finding '$($item.id)' native/managed code suggestion requires actual compiler build evidence, not parser-only proof."
        }
        foreach ($kind in @($q.validation_requirements | Where-Object { $_ })) {
            if ($kind -notin @('parser', 'test', 'build', 'runtime', 'documentation') -or $kind -cnotin $kinds) {
                "Finding '$($item.id)' lacks passing retained $kind evidence."
            }
        }
        foreach ($claim in @($q.executed_validation_claims | Where-Object { $_ })) {
            if ([string]::IsNullOrWhiteSpace([string]$claim.text) -or
                [string]$claim.receipt -cnotin @($receipts)) {
                "Finding '$($item.id)' execution claims must cite a verified retained command receipt."
            }
        }
    }
}

function Assert-ReviewCommentAnchor {
    param($Actual, $Expected, [string]$HeadSha)
    foreach ($name in @('path', 'body', 'line', 'side')) {
        if ($null -eq $Actual.$name -or [string]$Actual.$name -cne [string]$Expected.$name) {
            throw "Pending comment changed property $name; modern exact coordinates are required."
        }
    }
    if ([string]$Actual.commit_id -cne $HeadSha -or
        [string]$Actual.start_line -cne [string]$Expected.start_line -or
        ($null -ne $Expected.start_line -and [string]$Actual.start_side -cne [string]$Expected.start_side)) {
        throw 'Pending comment changed commit or multiline anchor.'
    }
}

function Resolve-ReviewCommentAnchor {
    param($Actual, $Expected, [string]$HeadSha, [string]$Repository, [long]$ReviewId)
    if ($null -eq $Actual.line -or -not $Actual.side) {
        if ([long]$Actual.id -le 0) { throw 'Legacy pending comment lacks an ID for modern anchor verification.' }
        $modern = Invoke-GhGet "repos/$Repository/pulls/comments/$($Actual.id)"
        if ([long]$modern.id -ne [long]$Actual.id -or [long]$modern.pull_request_review_id -ne $ReviewId) {
            throw 'Modern comment identity does not match the pending review.'
        }
        $Actual = $modern
    }
    Assert-ReviewCommentAnchor $Actual $Expected $HeadSha
    $Actual
}
