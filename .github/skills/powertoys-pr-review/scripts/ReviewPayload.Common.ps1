. (Join-Path $PSScriptRoot 'FindingGrounding.Common.ps1')
. (Join-Path $PSScriptRoot 'ReviewQuality.Common.ps1')

$script:AllowedReviewActions = @('comment', 'request-changes', 'hold', 'close', 'custom')
$script:AllowedItemKinds = @('inline', 'companion')
$script:AllowedSeverities = @('critical', 'high', 'medium', 'low')
$script:ForbiddenPublicPatterns = [ordered]@{
    'fork reference' = '(?i)\bfork(?:\s+PR|\s+repository|\s+repo)?\b'
    'non-upstream PowerToys URL' = '(?i)github\.com/(?!microsoft/PowerToys(?:/|$))[^/\s]+/PowerToys(?:/|$)'
    'worktree reference' = '(?i)\bworktree\b'
    'internal review reference' = '(?i)\binternal[- ]review\b|\breview loop\b|\bconverged\b'
    'private validation reference' = '(?i)\breview validation\b|\bvalidated implementation\b'
    'local validation provenance' = '(?i)\bvalidated locally\b|\bverified locally\b|\blocal build\b|\bbuilds locally\b|\btested in my\b'
    'internal local path' = '(?i)(?:[A-Z]:\\(?:Users\\[^\\\s]+|PowerToys(?:-[^\\\s]+)?)\\|\\\\localhost\\)'
    'PowerShell serialization artifact' = '(?is)@\{.*?\}\.contextComment|System\.Management\.Automation\.PSCustomObject'
    'property interpolation artifact' = '(?i)\.contextComment\b'
}

function Read-JsonFile {
    param([Parameter(Mandatory)][string]$Path)

    if (-not (Test-Path -LiteralPath $Path)) {
        throw "JSON file not found: $Path"
    }

    try {
        return Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
    }
    catch {
        throw "Invalid JSON in ${Path}: $($_.Exception.Message)"
    }
}

function Write-JsonFileAtomically {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)]$Value
    )

    $temporaryPath = "$Path.tmp"
    $Value | ConvertTo-Json -Depth 30 | Set-Content -LiteralPath $temporaryPath -Encoding utf8
    Move-Item -LiteralPath $temporaryPath -Destination $Path -Force
}

function Get-ReviewDataHash {
    param([Parameter(Mandatory)][string]$Path)

    $text = [IO.File]::ReadAllText((Resolve-Path -LiteralPath $Path))
    return Get-TextSha256 -Text $text
}

function Get-TextSha256 {
    param([Parameter(Mandatory)][string]$Text)

    $bytes = [Text.Encoding]::UTF8.GetBytes($Text)
    $hash = [Security.Cryptography.SHA256]::HashData($bytes)
    return [Convert]::ToHexString($hash).ToLowerInvariant()
}

function ConvertTo-ReviewTimestamp {
    param([Parameter(Mandatory)]$Value)

    $timestamp = if ($Value -is [datetimeoffset]) {
        [datetimeoffset]$Value
    }
    elseif ($Value -is [datetime]) {
        [datetimeoffset]([datetime]$Value)
    }
    else {
        [datetimeoffset]::Parse(
            [string]$Value,
            [Globalization.CultureInfo]::InvariantCulture,
            [Globalization.DateTimeStyles]::AssumeUniversal
        )
    }

    return $timestamp.ToUniversalTime().ToString('o', [Globalization.CultureInfo]::InvariantCulture)
}

function Get-PublicTextErrors {
    param(
        [AllowNull()][string]$Text,
        [Parameter(Mandatory)][string]$Label
    )

    $errors = [System.Collections.Generic.List[string]]::new()
    if ([string]::IsNullOrWhiteSpace($Text)) {
        return $errors.ToArray()
    }

    foreach ($entry in $script:ForbiddenPublicPatterns.GetEnumerator()) {
        if ($Text -match $entry.Value) {
            $errors.Add("$Label contains a forbidden $($entry.Key).")
        }
    }

    return $errors.ToArray()
}

function Test-SuggestionBody {
    param(
        [AllowNull()][string]$Body,
        [Parameter(Mandatory)][string]$Label,
        [Parameter(Mandatory)][string]$Severity
    )

    $errors = [System.Collections.Generic.List[string]]::new()
    if ([string]::IsNullOrWhiteSpace($Body)) {
        $errors.Add("$Label is empty.")
        return $errors.ToArray()
    }

    foreach ($errorMessage in Test-ReviewItemBody -Body $Body -Label $Label -Severity $Severity) {
        $errors.Add($errorMessage)
    }

    $suggestionStarts = [regex]::Matches($Body, '(?i)```suggestion').Count
    $matches = [regex]::Matches($Body, '(?ms)```suggestion[ \t]*\r?\n(.+?)\r?\n```')
    if ($suggestionStarts -ne 1 -or $matches.Count -ne 1) {
        $errors.Add("$Label must contain exactly one non-empty suggestion block.")
    }
    elseif ([string]::IsNullOrWhiteSpace($matches[0].Groups[1].Value)) {
        $errors.Add("$Label contains an empty suggestion block.")
    }

    if ($Body -match '(?i)<(?:corrected code|code|use [^>]+|placeholder)[^>]*>') {
        $errors.Add("$Label contains a placeholder.")
    }

    foreach ($errorMessage in Get-PublicTextErrors -Text $Body -Label $Label) {
        $errors.Add($errorMessage)
    }

    return $errors.ToArray()
}

function Test-ReviewItemBody {
    param(
        [AllowNull()][string]$Body,
        [Parameter(Mandatory)][string]$Label,
        [Parameter(Mandatory)][string]$Severity
    )

    $errors = [System.Collections.Generic.List[string]]::new()
    if ([string]::IsNullOrWhiteSpace($Body)) {
        $errors.Add("$Label is empty.")
        return $errors.ToArray()
    }

    if ($Body -notmatch '(?m)^###\s+\S') {
        $errors.Add("$Label must start with an author-facing Markdown heading.")
    }

    $severityPattern = '(?im)^\*\*Severity:\*\*\s+`' + [regex]::Escape($Severity) + '`\s*$'
    if ($Body -notmatch $severityPattern) {
        $errors.Add("$Label must contain **Severity:** ``$Severity``.")
    }

    foreach ($errorMessage in Get-PublicTextErrors -Text $Body -Label $Label) {
        $errors.Add($errorMessage)
    }

    return $errors.ToArray()
}

function Test-CompanionItemBody {
    param(
        [AllowNull()][string]$Body,
        [Parameter(Mandatory)][string]$Label
    )

    $errors = [System.Collections.Generic.List[string]]::new()
    $requiredSections = @(
        'Affected code',
        'Problem',
        'Why it matters',
        'Suggested change',
        'Verification'
    )
    foreach ($section in $requiredSections) {
        if ($Body -notmatch ('(?im)^\*\*' + [regex]::Escape($section) + ':\*\*')) {
            $errors.Add("$Label must contain an **${section}:** section.")
        }
    }
    if ($Body -notmatch '(?is)\*\*Affected code:\*\*.*?`[^`\r\n]+`.*?\*\*Problem:\*\*') {
        $errors.Add("$Label must name at least one repository path or symbol in backticks under **Affected code:**.")
    }
    if ($Body -notmatch '(?ims)\*\*Suggested change:\*\*.+?(?:^\s*(?:[-*]|\d+\.)\s+\S|```(?!suggestion)\w*)') {
        $errors.Add("$Label must provide concrete implementation steps or an illustrative non-suggestion code block under **Suggested change:**.")
    }

    return $errors.ToArray()
}

function Get-RightSideHunkMap {
    param([AllowNull()][string]$Patch)

    $map = @{}
    if ([string]::IsNullOrEmpty($Patch)) {
        return $map
    }

    $hunk = -1
    $newLine = 0
    foreach ($patchLine in ($Patch -split "`r?`n")) {
        $header = [regex]::Match($patchLine, '^@@ -\d+(?:,\d+)? \+(\d+)(?:,\d+)? @@')
        if ($header.Success) {
            $hunk++
            $newLine = [int]$header.Groups[1].Value
            continue
        }

        if ($hunk -lt 0 -or $patchLine.StartsWith('\ No newline')) {
            continue
        }

        if ($patchLine.StartsWith('+') -and -not $patchLine.StartsWith('+++')) {
            $map[$newLine] = [pscustomobject]@{
                hunk = $hunk
                content = $patchLine.Substring(1)
            }
            $newLine++
        }
        elseif ($patchLine.StartsWith('-') -and -not $patchLine.StartsWith('---')) {
            continue
        }
        else {
            $content = if ($patchLine.StartsWith(' ')) {
                $patchLine.Substring(1)
            }
            else {
                $patchLine
            }
            $map[$newLine] = [pscustomobject]@{
                hunk = $hunk
                content = $content
            }
            $newLine++
        }
    }

    return $map
}

function Test-RightSideRange {
    param(
        [Parameter(Mandatory)][hashtable]$HunkMap,
        [Parameter(Mandatory)][int]$StartLine,
        [Parameter(Mandatory)][int]$Line
    )

    if ($StartLine -lt 1 -or $Line -lt $StartLine) {
        return $false
    }

    if (-not $HunkMap.ContainsKey($StartLine) -or -not $HunkMap.ContainsKey($Line)) {
        return $false
    }

    return $HunkMap[$StartLine].hunk -eq $HunkMap[$Line].hunk
}

function Test-SuggestionRangeIsMinimal {
    param(
        [Parameter(Mandatory)][hashtable]$HunkMap,
        [Parameter(Mandatory)][int]$StartLine,
        [Parameter(Mandatory)][int]$Line,
        [Parameter(Mandatory)][string]$Body
    )

    $match = [regex]::Match($Body, '(?ms)```suggestion[ \t]*\r?\n(.+?)\r?\n```')
    if (-not $match.Success) {
        return $true
    }

    $original = @($StartLine..$Line | ForEach-Object {
        [string]$HunkMap[$_].content
    })
    $replacement = @($match.Groups[1].Value -split "`r?`n")
    if ($original.Count -le 1) {
        return $true
    }

    $commonPrefix = 0
    while ($commonPrefix -lt $original.Count -and
           $commonPrefix -lt $replacement.Count -and
           $original[$commonPrefix] -ceq $replacement[$commonPrefix]) {
        $commonPrefix++
    }

    $commonSuffix = 0
    while ($commonSuffix -lt ($original.Count - $commonPrefix) -and
           $commonSuffix -lt ($replacement.Count - $commonPrefix) -and
           $original[$original.Count - 1 - $commonSuffix] -ceq
             $replacement[$replacement.Count - 1 - $commonSuffix]) {
        $commonSuffix++
    }

    return ($commonPrefix + $commonSuffix) -eq 0
}

function Invoke-GhGet {
    param([Parameter(Mandatory)][string]$Endpoint, [switch]$RequireArray)

    $output = & gh api $Endpoint
    if ($LASTEXITCODE -ne 0) {
        throw "GitHub API request failed: $Endpoint"
    }

    if ([string]::IsNullOrWhiteSpace($output)) {
        if ($RequireArray) { throw "Empty GitHub collection response: $Endpoint" }
        return $null
    }

    $parsed = $output | ConvertFrom-Json -NoEnumerate
    if ($RequireArray) {
        if ($null -eq $parsed -or $parsed -isnot [array]) {
            throw "Expected a GitHub collection array: $Endpoint"
        }
        return ,$parsed
    }
    return $parsed
}

function Invoke-GhJsonInput {
    param(
        [Parameter(Mandatory)][string]$Endpoint,
        [Parameter(Mandatory)]$Payload,
        [ValidateSet('POST', 'PATCH', 'PUT', 'DELETE')][string]$Method = 'POST'
    )

    $inputPath = Join-Path (Get-Location).Path ("powertoys-pr-review-{0}.json" -f [guid]::NewGuid())
    try {
        $Payload | ConvertTo-Json -Depth 30 | Set-Content -LiteralPath $inputPath -Encoding utf8
        $output = & gh api $Endpoint --method $Method --input $inputPath
        if ($LASTEXITCODE -ne 0) {
            throw "GitHub API request failed: $Method $Endpoint"
        }

        if ([string]::IsNullOrWhiteSpace($output)) {
            return $null
        }

        return $output | ConvertFrom-Json
    }
    finally {
        if (Test-Path -LiteralPath $inputPath) {
            Remove-Item -LiteralPath $inputPath
        }
    }
}

function Get-GhPagedItems {
    param([Parameter(Mandatory)][string]$Endpoint)

    $items = [System.Collections.Generic.List[object]]::new()
    for ($page = 1; ; $page++) {
        $separator = if ($Endpoint.Contains('?')) { '&' } else { '?' }
        $batch = Invoke-GhGet -Endpoint "$Endpoint${separator}per_page=100&page=$page" -RequireArray
        foreach ($item in $batch) {
            $items.Add($item)
        }

        if ($batch.Count -lt 100) {
            break
        }
    }

    return $items.ToArray()
}

function Test-CopilotReviewer {
    param([AllowNull()]$Reviewer)

    return $null -ne $Reviewer -and (
        $Reviewer.id -eq 175728472 -or
        $Reviewer.databaseId -eq 175728472 -or
        $Reviewer.login -in @('copilot-pull-request-reviewer[bot]', 'copilot-pull-request-reviewer')
    )
}

function Get-LatestCopilotReview {
    param(
        [AllowEmptyCollection()][object[]]$Reviews,
        [Parameter(Mandatory)][string]$HeadSha,
        [datetimeoffset]$RequestedAt = [datetimeoffset]::MinValue,
        [long]$AfterReviewId = 0
    )

    $Reviews | Where-Object {
        (Test-CopilotReviewer -Reviewer $_.user) -and
        $_.state -in @('COMMENTED', 'APPROVED', 'CHANGES_REQUESTED') -and
        $_.submitted_at -and
        [string]$_.commit_id -ceq $HeadSha -and
        [long]$_.id -gt $AfterReviewId -and
        [datetimeoffset]$_.submitted_at -ge $RequestedAt
    } | Sort-Object -Property `
        @{ Expression = { [datetimeoffset]$_.submitted_at }; Descending = $true },
        @{ Expression = { [long]$_.id }; Descending = $true } |
        Select-Object -First 1
}

function Get-GitHubReviewState {
    param(
        [Parameter(Mandatory)][string]$Repository,
        [Parameter(Mandatory)][int]$PullRequestNumber,
        [switch]$IncludeFiles
    )

    $pullRequest = Invoke-GhGet -Endpoint "repos/$Repository/pulls/$PullRequestNumber"
    $issueComments = @(Get-GhPagedItems -Endpoint "repos/$Repository/issues/$PullRequestNumber/comments")
    $reviewComments = @(Get-GhPagedItems -Endpoint "repos/$Repository/pulls/$PullRequestNumber/comments")
    $reviews = @(Get-GhPagedItems -Endpoint "repos/$Repository/pulls/$PullRequestNumber/reviews")
    $files = if ($IncludeFiles) {
        @(Get-GhPagedItems -Endpoint "repos/$Repository/pulls/$PullRequestNumber/files")
    }
    else {
        @()
    }

    return [pscustomobject]@{
        headSha = [string]$pullRequest.head.sha
        state = [string]$pullRequest.state
        draft = $pullRequest.draft
        updatedAt = ConvertTo-ReviewTimestamp -Value $pullRequest.updated_at
        issueCommentCount = $issueComments.Count
        reviewCommentCount = $reviewComments.Count
        reviewCount = $reviews.Count
        files = $files
    }
}

function Test-ReviewDataDocument {
    param(
        [Parameter(Mandatory)]$Document,
        [switch]$AllowIncomplete,
        [switch]$CheckGitHub,
        [switch]$RequireFindingGrounding,
        [switch]$RequireReviewQuality,
        [hashtable]$LiveData
    )

    $errors = [System.Collections.Generic.List[string]]::new()
    if ($Document.schemaVersion -ne 2) {
        $errors.Add('review-data.json must use schemaVersion 2.')
    }

    if ([string]::IsNullOrWhiteSpace([string]$Document.repository)) {
        $errors.Add('review-data.json must define repository.')
    }
    elseif ([string]$Document.repository -ne 'microsoft/PowerToys') {
        $errors.Add('review-data.json repository must be microsoft/PowerToys.')
    }

    $pullRequests = @($Document.prs)
    if ($pullRequests.Count -eq 0) {
        $errors.Add('review-data.json must contain at least one PR.')
        return $errors.ToArray()
    }

    $duplicateNumbers = @($pullRequests | Group-Object number | Where-Object Count -gt 1)
    foreach ($duplicate in $duplicateNumbers) {
        $errors.Add("PR $($duplicate.Name) appears more than once.")
    }

    foreach ($pullRequest in $pullRequests) {
        $prefix = "PR $($pullRequest.number)"
        if ([int]$pullRequest.number -lt 1) {
            $errors.Add("$prefix must use a positive PR number.")
        }

        $phase = ([string]$pullRequest.phase).ToLowerInvariant()
        $isComplete = $phase -in @('ready', 'held', 'error')
        if (-not $isComplete) {
            if (-not $AllowIncomplete) {
                $errors.Add("$prefix is still in phase '$phase'.")
            }

            continue
        }

        if ($phase -ne 'ready') {
            continue
        }
        if ($RequireReviewQuality) {
            foreach ($qualityError in @(Test-ReviewQuality -Items @(Get-ReviewAuthorItems $pullRequest) `
                -Quality $pullRequest.internalEvidence.validation.reviewQuality `
                -HeadSha $pullRequest.headSha -CheckSources:$CheckGitHub)) {
                $errors.Add("$prefix $qualityError")
            }
        }

        if ([string]$pullRequest.headSha -notmatch '^[0-9a-fA-F]{40}$') {
            $errors.Add("$prefix must pin a 40-character headSha.")
        }

        if ($null -eq $pullRequest.snapshot) {
            $errors.Add("$prefix is missing its activity snapshot.")
        }
        else {
            try {
                ConvertTo-ReviewTimestamp -Value $pullRequest.snapshot.updatedAt | Out-Null
            }
            catch {
                $errors.Add("$prefix snapshot has an invalid updatedAt.")
            }
            foreach ($propertyName in @('issueCommentCount', 'reviewCommentCount', 'reviewCount')) {
                if ($null -eq $pullRequest.snapshot.$propertyName -or [int]$pullRequest.snapshot.$propertyName -lt 0) {
                    $errors.Add("$prefix snapshot has an invalid $propertyName.")
                }
            }
        }

        if ($null -eq $pullRequest.publicPayload) {
            $errors.Add("$prefix is missing publicPayload.")
            continue
        }

        foreach ($errorMessage in Get-PublicTextErrors -Text ([string]$pullRequest.publicPayload.contextBody) -Label "$prefix contextBody") {
            $errors.Add($errorMessage)
        }

        $items = @($pullRequest.publicPayload.items)
        foreach ($duplicate in @($items | Group-Object id | Where-Object Count -gt 1)) {
            $errors.Add("$prefix has duplicate item id '$($duplicate.Name)'.")
        }

        foreach ($group in @(
            $items |
                Where-Object { $null -ne $_.selectionGroup } |
                Group-Object { [string]$_.selectionGroup.id }
        )) {
            $members = @($group.Group)
            $groupId = [string]$group.Name
            $groupPrefix = "$prefix selection group '$groupId'"
            if ($groupId -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,79}$') {
                $errors.Add("$groupPrefix id must use 1-80 safe identifier characters.")
            }
            $expectedTotal = [int]$members[0].selectionGroup.total
            $expectedTitle = [string]$members[0].selectionGroup.title
            if ($members.Count -lt 2 -or $expectedTotal -ne $members.Count) {
                $errors.Add("$groupPrefix must contain exactly its declared total of at least two items.")
            }
            if ([string]::IsNullOrWhiteSpace($expectedTitle)) {
                $errors.Add("$groupPrefix is missing a shared title.")
            }
            $positions = @()
            foreach ($member in $members) {
                $selectionGroup = $member.selectionGroup
                if ($member.kind -ne 'inline' -or
                    [string]$member.body -notmatch '(?i)```suggestion') {
                    $errors.Add("$groupPrefix may contain only inline apply-ready suggestions.")
                }
                if ($selectionGroup.atomic -ne $true) {
                    $errors.Add("$groupPrefix must set atomic to true.")
                }
                if ([string]$selectionGroup.title -ne $expectedTitle -or
                    [int]$selectionGroup.total -ne $expectedTotal) {
                    $errors.Add("$groupPrefix members must use the same title and total.")
                }
                $positions += [int]$selectionGroup.position
            }
            $expectedPositions = @(1..$members.Count)
            if ((@($positions | Sort-Object -Unique) -join ',') -ne ($expectedPositions -join ',')) {
                $errors.Add("$groupPrefix positions must be unique and cover 1 through $($members.Count).")
            }
        }

        foreach ($item in $items) {
            $label = "$prefix item '$($item.id)'"
            $kind = ([string]$item.kind).ToLowerInvariant()
            if ([string]::IsNullOrWhiteSpace([string]$item.id)) {
                $errors.Add("$prefix has an item without an id.")
            }
            elseif ([string]$item.id -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,79}$') {
                $errors.Add("$label id must use 1-80 safe identifier characters.")
            }

            if ($kind -notin $script:AllowedItemKinds) {
                $errors.Add("$label has unsupported kind '$kind'.")
            }

            if (([string]$item.severity).ToLowerInvariant() -notin $script:AllowedSeverities) {
                $errors.Add("$label has invalid severity '$($item.severity)'.")
            }

            if ($null -eq $item.confidence) {
                $errors.Add("$label is missing confidence metadata.")
            }
            else {
                $confidenceScore = 0
                if (-not [int]::TryParse([string]$item.confidence.score, [ref]$confidenceScore) -or
                    $confidenceScore -lt 50 -or $confidenceScore -gt 100) {
                    $errors.Add("$label confidence.score must be an integer from 50 to 100.")
                }
                if ([string]::IsNullOrWhiteSpace([string]$item.confidence.rationale)) {
                    $errors.Add("$label is missing confidence.rationale.")
                }
            }

            if ([string]::IsNullOrWhiteSpace([string]$item.title)) {
                $errors.Add("$label is missing a title.")
            }

            if ($kind -eq 'inline') {
                foreach ($errorMessage in Test-ReviewItemBody -Body ([string]$item.body) -Label "$label body" -Severity ([string]$item.severity).ToLowerInvariant()) {
                    $errors.Add($errorMessage)
                }
                if ([string]$item.body -match '(?i)```suggestion') {
                    foreach ($errorMessage in Test-SuggestionBody -Body ([string]$item.body) -Label "$label body" -Severity ([string]$item.severity).ToLowerInvariant()) {
                        $errors.Add($errorMessage)
                    }
                }

                if ([string]::IsNullOrWhiteSpace([string]$item.path)) {
                    $errors.Add("$label is missing path.")
                }

                $line = [int]$item.line
                $startLine = if ($null -ne $item.startLine) { [int]$item.startLine } else { $line }
                if ($line -lt 1 -or $startLine -lt 1 -or $startLine -gt $line) {
                    $errors.Add("$label has an invalid line range.")
                }

                if (([string]$item.side).ToUpperInvariant() -ne 'RIGHT') {
                    $errors.Add("$label must target side RIGHT.")
                }
            }
            else {
                foreach ($errorMessage in Test-ReviewItemBody -Body ([string]$item.body) -Label "$label body" -Severity ([string]$item.severity).ToLowerInvariant()) {
                    $errors.Add($errorMessage)
                }
                foreach ($errorMessage in Test-CompanionItemBody -Body ([string]$item.body) -Label "$label body") {
                    $errors.Add($errorMessage)
                }

                if ([string]$item.body -match '```suggestion') {
                    $errors.Add("$label is a companion note and cannot contain a suggestion block.")
                }
                if ([string]::IsNullOrWhiteSpace([string]$item.outOfDiffReason)) {
                    $errors.Add("$label is a companion note and must include outOfDiffReason.")
                }
                if (-not [string]::IsNullOrWhiteSpace([string]$item.path) -or
                    [int]$item.line -gt 0 -or
                    [int]$item.startLine -gt 0) {
                    $errors.Add("$label is a companion note and cannot contain inline coordinates.")
                }
            }
        }

        $companionKeys = @{}
        foreach ($item in @($items | Where-Object { $_.kind -eq 'companion' })) {
            $normalizedTitle = ([string]$item.title).Trim().ToLowerInvariant()
            $normalizedBody = ([regex]::Replace(([string]$item.body).Trim().ToLowerInvariant(), '\s+', ' '))
            foreach ($key in @("title:$normalizedTitle", "body:$normalizedBody")) {
                if ($companionKeys.ContainsKey($key)) {
                    $errors.Add("$prefix has duplicate companion findings '$($companionKeys[$key])' and '$($item.id)'; consolidate overlapping author guidance.")
                }
                else {
                    $companionKeys[$key] = [string]$item.id
                }
            }
        }

        $suggestionItems = @($items | Where-Object {
            [string]$_.body -match '(?i)```suggestion'
        })
        $validation = $pullRequest.internalEvidence.validation
        if ($RequireFindingGrounding) {
            $groundedItems = if ($RequireReviewQuality) { @(Get-ReviewAuthorItems $pullRequest) } else { $items }
            foreach ($errorMessage in Test-FindingGrounding -Items $groundedItems `
                -Grounding $validation.findingGrounding -HeadSha $pullRequest.headSha `
                -CheckSources:$CheckGitHub) {
                $errors.Add("$prefix $errorMessage")
            }
            foreach ($errorMessage in Test-InlineSuggestionTriage -Items $items `
                -Grounding $validation.findingGrounding) {
                $errors.Add("$prefix $errorMessage")
            }
        }
        if ($suggestionItems.Count -gt 0) {
            $suggestionPatch = $validation.suggestionPatch
            $lineEndingSafety = $validation.lineEndingSafety
            if ($null -eq $suggestionPatch) {
                $errors.Add("$prefix is ready with apply-ready suggestions but is missing internalEvidence.validation.suggestionPatch.")
            }
            else {
                if ([string]$suggestionPatch.headSha -ne [string]$pullRequest.headSha) {
                    $errors.Add("$prefix suggestionPatch.headSha must match the pinned upstream headSha.")
                }
                if ([string]$suggestionPatch.result -ne 'passed') {
                    $errors.Add("$prefix suggestionPatch.result must be 'passed'.")
                }
                if ($suggestionPatch.minimalRangesReviewed -ne $true) {
                    $errors.Add("$prefix suggestionPatch.minimalRangesReviewed must be true.")
                }
                $expectedItemIds = @($suggestionItems | ForEach-Object { [string]$_.id } | Sort-Object -Unique)
                $appliedItemIds = @($suggestionPatch.appliedItemIds | ForEach-Object { [string]$_ } | Sort-Object -Unique)
                if (($expectedItemIds -join "`n") -cne ($appliedItemIds -join "`n")) {
                    $errors.Add("$prefix suggestionPatch.appliedItemIds must exactly match every public suggestion item.")
                }
                if (@($suggestionPatch.commands | Where-Object {
                    -not [string]::IsNullOrWhiteSpace([string]$_)
                }).Count -eq 0) {
                    $errors.Add("$prefix suggestionPatch.commands must record at least one syntax or build command.")
                }
            }
            if ($null -eq $lineEndingSafety) {
                $errors.Add("$prefix is ready with apply-ready suggestions but is missing internalEvidence.validation.lineEndingSafety.")
            }
            else {
                if ([string]$lineEndingSafety.headSha -ne [string]$pullRequest.headSha) {
                    $errors.Add("$prefix lineEndingSafety.headSha must match the pinned upstream headSha.")
                }
                if ([string]$lineEndingSafety.result -ne 'passed') {
                    $errors.Add("$prefix lineEndingSafety.result must be 'passed'.")
                }
                $expectedItemIds = @($suggestionItems | ForEach-Object { [string]$_.id } | Sort-Object -Unique)
                $checkedItemIds = @($lineEndingSafety.checkedItemIds | ForEach-Object { [string]$_ } | Sort-Object -Unique)
                if (($expectedItemIds -join "`n") -cne ($checkedItemIds -join "`n")) {
                    $errors.Add("$prefix lineEndingSafety.checkedItemIds must exactly match every public suggestion item.")
                }
                $expectedPaths = @($suggestionItems | ForEach-Object { [string]$_.path } | Sort-Object -Unique)
                $fileResults = @($lineEndingSafety.files)
                $checkedPaths = @($fileResults | ForEach-Object { [string]$_.path } | Sort-Object -Unique)
                if (($expectedPaths -join "`n") -cne ($checkedPaths -join "`n")) {
                    $errors.Add("$prefix lineEndingSafety.files must exactly cover every suggestion target path.")
                }
                foreach ($fileResult in $fileResults) {
                    if ([string]$fileResult.result -ne 'passed' -or
                        [string]$fileResult.lineEndings -notin @('lf', 'crlf', 'cr', 'none')) {
                        $errors.Add("$prefix lineEndingSafety rejects '$($fileResult.path)' because its pinned blob has mixed or unverified line endings.")
                    }
                }
            }
        }
        elseif ($items.Count -eq 0) {
            $upstreamHead = $validation.upstreamHead
            if ($null -eq $upstreamHead) {
                $errors.Add("$prefix is a clean zero-item review but is missing internalEvidence.validation.upstreamHead.")
            }
            else {
                if ([string]$upstreamHead.headSha -ne [string]$pullRequest.headSha) {
                    $errors.Add("$prefix upstreamHead.headSha must match the pinned upstream headSha.")
                }
                if ([string]$upstreamHead.result -ne 'passed') {
                    $errors.Add("$prefix upstreamHead.result must be 'passed'.")
                }
                if (@($upstreamHead.commands | Where-Object {
                    -not [string]::IsNullOrWhiteSpace([string]$_)
                }).Count -eq 0) {
                    $errors.Add("$prefix upstreamHead.commands must record at least one syntax or build command.")
                }
            }
        }

        if ($CheckGitHub) {
            $live = if ($null -ne $LiveData -and $LiveData.ContainsKey([int]$pullRequest.number)) {
                $LiveData[[int]$pullRequest.number]
            }
            else {
                Get-GitHubReviewState -Repository ([string]$Document.repository) -PullRequestNumber ([int]$pullRequest.number) -IncludeFiles
            }

            if ([string]$live.headSha -ne [string]$pullRequest.headSha) {
                $errors.Add("$prefix head moved from $($pullRequest.headSha) to $($live.headSha).")
                continue
            }

            $patches = @{}
            foreach ($file in @($live.files)) {
                $patches[[string]$file.filename] = Get-RightSideHunkMap -Patch ([string]$file.patch)
            }

            foreach ($item in @($items | Where-Object kind -eq 'inline')) {
                $label = "$prefix item '$($item.id)'"
                if (-not $patches.ContainsKey([string]$item.path)) {
                    $errors.Add("$label path '$($item.path)' is not in the current PR diff.")
                    continue
                }

                $line = [int]$item.line
                $startLine = if ($null -ne $item.startLine) { [int]$item.startLine } else { $line }
                if (-not (Test-RightSideRange -HunkMap $patches[[string]$item.path] -StartLine $startLine -Line $line)) {
                    $errors.Add("$label range $startLine-$line is not inside one current RIGHT-side diff hunk.")
                }
                elseif ([string]$item.body -match '(?i)```suggestion' -and
                        -not (Test-SuggestionRangeIsMinimal `
                            -HunkMap $patches[[string]$item.path] `
                            -StartLine $startLine -Line $line `
                            -Body ([string]$item.body))) {
                    $errors.Add("$label suggestion range contains unchanged leading or trailing lines that must be trimmed.")
                }
            }
        }
    }

    return $errors.ToArray()
}

function Test-ReviewDecisionDocument {
    param(
        [Parameter(Mandatory)]$Decisions,
        [Parameter(Mandatory)]$ReviewData,
        [Parameter(Mandatory)][string]$ExpectedHash
    )

    $errors = [System.Collections.Generic.List[string]]::new()
    if ($Decisions.schemaVersion -ne 2) {
        $errors.Add('review-decisions.json must use schemaVersion 2.')
    }

    if ([string]$Decisions.reviewDataHash -ne $ExpectedHash) {
        $errors.Add('review-decisions.json does not match the current review-data.json hash.')
    }

    foreach ($duplicate in @($Decisions.prs | Group-Object number | Where-Object Count -gt 1)) {
        $errors.Add("review-decisions.json contains duplicate PR $($duplicate.Name).")
    }

    foreach ($pullRequest in @($ReviewData.prs | Where-Object phase -eq 'ready')) {
        if (@($Decisions.prs | Where-Object number -eq $pullRequest.number).Count -ne 1) {
            $errors.Add("review-decisions.json must contain exactly one decision for ready PR $($pullRequest.number).")
        }
    }

    foreach ($decision in @($Decisions.prs)) {
        $pullRequest = @($ReviewData.prs | Where-Object number -eq $decision.number)
        if ($pullRequest.Count -ne 1) {
            $errors.Add("Decision for PR $($decision.number) does not map to exactly one review-data entry.")
            continue
        }

        $pullRequest = $pullRequest[0]
        $prefix = "PR $($decision.number) decision"
        if (([string]$pullRequest.phase).ToLowerInvariant() -ne 'ready') {
            $errors.Add("$prefix targets a PR that is not ready.")
            continue
        }

        if ([string]$decision.headSha -ne [string]$pullRequest.headSha) {
            $errors.Add("$prefix headSha does not match review-data.json.")
        }

        $action = ([string]$decision.action).ToLowerInvariant()
        if ($action -notin $script:AllowedReviewActions) {
            $errors.Add("$prefix has unsupported action '$action'.")
        }

        if ($action -eq 'approve') {
            $errors.Add("$prefix cannot approve an upstream PR.")
        }

        foreach ($errorMessage in Get-PublicTextErrors -Text ([string]$decision.contextBody) -Label "$prefix contextBody") {
            $errors.Add($errorMessage)
        }
        if ($decision.postContext -and $null -ne $pullRequest.internalEvidence.validation.reviewQuality -and
            [string]$decision.contextBody -cne [string]$pullRequest.publicPayload.contextBody) {
            $errors.Add("$prefix edited context requires fresh grounding and quality adjudication in review-data.json.")
        }

        $knownIds = @($pullRequest.publicPayload.items.id)
        foreach ($property in @($decision.items.PSObject.Properties)) {
            if ($property.Name -notin $knownIds) {
                $errors.Add("$prefix selects unknown item '$($property.Name)'.")
            }

            if ([string]$property.Value -notin @('post', 'hold')) {
                $errors.Add("$prefix item '$($property.Name)' must be post or hold.")
            }
        }

        foreach ($knownId in $knownIds) {
            if ($knownId -notin @($decision.items.PSObject.Properties.Name)) {
                $errors.Add("$prefix is missing item '$knownId'.")
            }
        }

        foreach ($group in @(
            $pullRequest.publicPayload.items |
                Where-Object { $null -ne $_.selectionGroup } |
                Group-Object { [string]$_.selectionGroup.id }
        )) {
            $groupDecisions = @(
                $group.Group |
                    ForEach-Object { [string]$decision.items.($_.id) } |
                    Sort-Object -Unique
            )
            if ($groupDecisions.Count -ne 1) {
                $errors.Add("$prefix must post or hold every member of atomic selection group '$($group.Name)' together.")
            }
        }

        if ($action -eq 'request-changes') {
            $selectedCompanions = @(
                $pullRequest.publicPayload.items |
                    Where-Object {
                        $_.kind -eq 'companion' -and
                        [string]$decision.items.($_.id) -eq 'post'
                    }
            )
            if (-not $decision.postContext -and $selectedCompanions.Count -eq 0) {
                $errors.Add("$prefix requires a public review body for request-changes.")
            }
        }
    }

    return $errors.ToArray()
}

function Get-ApprovedReviewPlan {
    param(
        [Parameter(Mandatory)]$ReviewData,
        [Parameter(Mandatory)]$Decision
    )

    $pullRequest = @($ReviewData.prs | Where-Object number -eq $Decision.number)[0]
    $selectedIds = @(
        $Decision.items.PSObject.Properties |
            Where-Object { [string]$_.Value -eq 'post' } |
            ForEach-Object Name
    )
    $selectedItems = @($pullRequest.publicPayload.items | Where-Object id -in $selectedIds)
    $inlineComments = @(
        foreach ($item in @($selectedItems | Where-Object kind -eq 'inline')) {
            $comment = [ordered]@{
                path = [string]$item.path
                line = [int]$item.line
                side = 'RIGHT'
                body = [string]$item.body
            }
            if ($null -ne $item.startLine -and [int]$item.startLine -ne [int]$item.line) {
                $comment.start_line = [int]$item.startLine
                $comment.start_side = 'RIGHT'
            }

            [pscustomobject]$comment
        }
    )

    $bodyParts = [System.Collections.Generic.List[string]]::new()
    if ($Decision.postContext -and -not [string]::IsNullOrWhiteSpace([string]$Decision.contextBody)) {
        $bodyParts.Add(([string]$Decision.contextBody).Trim())
    }

    foreach ($item in @($selectedItems | Where-Object kind -eq 'companion')) {
        $bodyParts.Add(([string]$item.body).Trim())
    }

    return [pscustomobject]@{
        number = [int]$Decision.number
        headSha = [string]$pullRequest.headSha
        action = ([string]$Decision.action).ToLowerInvariant()
        event = if (([string]$Decision.action).ToLowerInvariant() -eq 'request-changes') { 'REQUEST_CHANGES' } else { 'COMMENT' }
        body = $bodyParts -join "`n`n---`n`n"
        comments = $inlineComments
        snapshot = $pullRequest.snapshot
    }
}

function Test-CopilotRefusalBody {
    param([string]$Body)
    # Only an unambiguous refusal sentence is automatic fallback evidence.
    # A quoted warning or multi-paragraph review may also contain real analysis.
    $Body.Trim() -match '(?is)^(?:(?:I|Copilot)\s+)?(?:cannot|can.t|(?:(?:am|is|was)\s+)?unable to|could not|couldn.t) (?:review|analy[sz]e) (?:this|the|these) (?:pull request|changes|diff)\b[^.!?\r\n]{0,400}\b(?:limit|too many|too large|unsupported|not supported|unavailable|disabled)\b[^.!?\r\n]*[.!]?$'
}

function Get-CopilotRequestState {
    param(
        [Parameter(Mandatory)]$PullRequest,
        [AllowEmptyCollection()][object[]]$Reviews = @(),
        [AllowEmptyCollection()][object[]]$Timeline = @(),
        [int]$RequestsUsed = 0
    )
    $requests = @($Timeline | Where-Object {
        $_.event -eq 'review_requested' -and (Test-CopilotReviewer $_.requested_reviewer)
    })
    $copilotReviews = @($Reviews | Where-Object {
        (Test-CopilotReviewer $_.user) -and $_.submitted_at -and
        $_.state -in @('COMMENTED', 'APPROVED', 'CHANGES_REQUESTED')
    })
    $matchedRequests = [Collections.Generic.HashSet[int]]::new()
    foreach ($review in @($copilotReviews | Sort-Object { [datetimeoffset]$_.submitted_at })) {
        $eligibleRequests = @(for ($i = 0; $i -lt $requests.Count; $i++) {
            if (-not $matchedRequests.Contains($i) -and
                [datetimeoffset]$requests[$i].created_at -le [datetimeoffset]$review.submitted_at) {
                [pscustomobject]@{ index = $i; at = [datetimeoffset]$requests[$i].created_at }
            }
        })
        $match = @($eligibleRequests | Sort-Object at -Descending | Select-Object -First 1)
        if ($match.Count) { $null = $matchedRequests.Add($match[0].index) }
    }
    # A submitted automatic review without a matching native event still consumes allowance.
    $observedUsed = $requests.Count + $copilotReviews.Count - $matchedRequests.Count
    $used = [Math]::Max($RequestsUsed, $observedUsed)
    $pending = @($PullRequest.requested_reviewers | Where-Object { Test-CopilotReviewer $_ }).Count -gt 0
    $latest = $requests | Sort-Object `
        @{ Expression = { [datetimeoffset]$_.created_at }; Descending = $true },
        @{ Expression = { [long]$_.id }; Descending = $true } | Select-Object -First 1
    $outstanding = $pending
    if ($latest) {
        $at = [datetimeoffset]$latest.created_at
        $completed = @($copilotReviews | Where-Object { [datetimeoffset]$_.submitted_at -ge $at }).Count -gt 0
        $removed = @($Timeline | Where-Object {
            $_.event -eq 'review_request_removed' -and (Test-CopilotReviewer $_.requested_reviewer) -and
            [datetimeoffset]$_.created_at -gt $at
        }).Count -gt 0
        $outstanding = $pending -or (-not $completed -and -not $removed)
    }
    if ($outstanding -and -not $latest) { $used = [Math]::Max($used, $copilotReviews.Count + 1) }
    [pscustomobject]@{
        RequestsUsed = $used
        RequestObserved = $outstanding
        RequestedAt = if ($latest -and $outstanding) { ConvertTo-ReviewTimestamp $latest.created_at } else { $null }
        AfterReviewId = if ($latest -and $outstanding) {
            $before = @($copilotReviews | Where-Object {
                [datetimeoffset]$_.submitted_at -lt [datetimeoffset]$latest.created_at
            } | Sort-Object { [long]$_.id } -Descending | Select-Object -First 1)
            if ($before.Count) { [long]$before[0].id } else { 0L }
        } else { 0L }
        CloudUnavailable = $null -ne $PullRequest.changed_files -and [int]$PullRequest.changed_files -gt 500
        Limitation = if ($null -ne $PullRequest.changed_files -and [int]$PullRequest.changed_files -gt 500) {
            'changed_file_limit'
        } else { $null }
    }
}

function Get-ReviewResumeAction {
    param(
        [Parameter(Mandatory)][bool]$BranchExists,
        [bool]$LocalBranchExists,
        [Parameter(Mandatory)][bool]$ReviewPullRequestExists,
        [bool]$ReviewPullRequestOpen = $true,
        [AllowEmptyString()][string]$WorktreePath,
        [int]$CopilotReviewCount,
        [int]$UnresolvedThreadCount,
        [AllowNull()][Nullable[datetime]]$LatestCopilotReviewAt,
        [AllowNull()][Nullable[datetime]]$NewestCommitAt,
        [int]$RequestsUsed = 0,
        [bool]$CloudUnavailable = $false,
        [bool]$LocalReviewCompleted = $false
    )

    if ($CloudUnavailable) {
        if ($LocalReviewCompleted) { return 'validate-and-draft-local' }
        return 'local-review-once'
    }
    if ([Math]::Max($RequestsUsed, $CopilotReviewCount) -ge 3) {
        return 'finalize-review-limit'
    }
    if (-not $BranchExists -and -not $ReviewPullRequestExists -and
        ($LocalBranchExists -or -not [string]::IsNullOrWhiteSpace($WorktreePath))) {
        return 'push-and-create-review-pr'
    }
    if (-not $BranchExists -and -not $ReviewPullRequestExists) {
        return 'fresh-mirror'
    }
    if ($BranchExists -and -not $ReviewPullRequestExists) {
        return 'create-review-pr'
    }
    if ($ReviewPullRequestExists -and -not $ReviewPullRequestOpen) {
        return 'reopen-or-create-review-pr'
    }
    if ([string]::IsNullOrWhiteSpace($WorktreePath)) {
        return 'create-worktree'
    }
    if ($CopilotReviewCount -eq 0 -or $UnresolvedThreadCount -gt 0) {
        return 'resume-review-loop'
    }
    if ($null -eq $LatestCopilotReviewAt -or $null -eq $NewestCommitAt -or $NewestCommitAt -gt $LatestCopilotReviewAt) {
        return 'resume-review-loop'
    }

    return 'rebuild-and-draft'
}
