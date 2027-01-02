$script:PrReadinessDimensions = @('feature_behavior', 'architecture', 'completeness', 'volume')

function Get-PrReadinessProposalDigest {
    param([Parameter(Mandatory)]$Artifact)
    $proposals = @($Artifact.proposed_comments | Where-Object { $_ -and [string]$_.disposition -notin @('posted', 'withdrawn') })
    $json = ConvertTo-Json -InputObject $proposals -Depth 60 -Compress
    $bytes = [Text.Encoding]::UTF8.GetBytes($json)
    return [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
}

function Test-PrReadinessHeldScope {
    param($Readiness)
    return @('held_proposals', 'held_distinct_new', 'held_scope_digest' | Where-Object {
        $null -ne $Readiness.volume -and
        $(if ($Readiness.volume -is [Collections.IDictionary]) { $Readiness.volume.Contains($_) }
            else { $null -ne $Readiness.volume.PSObject.Properties[$_] })
    }).Count -gt 0
}

function Get-PrReadinessHeldScopeErrors {
    param([Parameter(Mandatory)]$Readiness, [Parameter(Mandatory)]$Artifact)
    if (-not (Test-PrReadinessHeldScope $Readiness)) { return }
    $v = $Readiness.volume
    if ($Readiness.phase -cne 'post_review' -or $v.held_proposals -isnot [Array] -or
        -not $v.held_proposals.Count -or
        ($v.held_distinct_new -isnot [int] -and $v.held_distinct_new -isnot [long]) -or
        $v.held_distinct_new -ne @($v.held_proposals | Where-Object decision -CEQ 'new').Count -or
        $v.held_scope_digest -isnot [string] -or $v.held_scope_digest -cnotmatch '^[a-f0-9]{64}$') {
        'Held scope requires final explicit members, derived distinct count and immutable SHA256 digest.'
    }
    $public = @($Artifact.proposed_comments | Where-Object { $_ -and [string]$_.disposition -notin @('posted', 'withdrawn') })
    $allIds = @($public | ForEach-Object id) + @($v.held_proposals | ForEach-Object id)
    if (@($allIds | Sort-Object -Unique).Count -ne $allIds.Count) {
        'Held and canonical proposal IDs must be globally unique.'
    }
    foreach ($p in @($v.held_proposals)) {
        if ($p.id -isnot [string] -or $p.id -cnotmatch '^[a-zA-Z0-9._:-]{1,128}$' -or
            $p.body_sha256 -isnot [string] -or $p.body_sha256 -cnotmatch '^[a-f0-9]{64}$' -or
            $p.decision -cnotin @('new', 'duplicate') -or
            ($p.decision -ceq 'new' -and ($p.reason -cne 'concrete_author_change' -or $null -ne $p.duplicate_of)) -or
            ($p.decision -ceq 'duplicate' -and $p.reason -cne 'same_finding')) {
            'Held members require safe IDs, body hashes and concrete_author_change/same_finding decisions.'
        }
        if (@($p.PSObject.Properties.Name | Where-Object {
            $_ -cnotin @('id', 'body_sha256', 'decision', 'reason', 'duplicate_of', 'selection_group')
        }).Count) { 'Held members must contain only public-safe scope fields.' }
        if ($p.decision -ceq 'duplicate' -and
            @(@($v.proposals) + @($v.held_proposals) | Where-Object {
                $_.id -ceq $p.duplicate_of -and $_.decision -ceq 'new'
            }).Count -ne 1 -and
            [string]$p.duplicate_of -notmatch '^https://github\.com/microsoft/PowerToys/pull/\d+#(?:discussion_r|pullrequestreview-|issuecomment-)\d+$') {
            'Held duplicate must identify a retained new member or existing public comment.'
        }
        if ($null -ne $p.selection_group -and
            ($p.selection_group.id -isnot [string] -or $p.selection_group.id -cnotmatch '^[a-zA-Z0-9._:-]{1,128}$' -or
            $p.selection_group.atomic -isnot [bool] -or
            @($p.selection_group.PSObject.Properties.Name | Where-Object { $_ -cnotin @('id', 'atomic') }).Count)) {
            'Held selection_group requires only a safe ID and boolean atomic.'
        }
    }
    foreach ($group in @(@($public) + @($v.held_proposals) | Where-Object { $_.selection_group.atomic } |
        Group-Object { $_.selection_group.id })) {
        if (@(@($public) + @($v.held_proposals) | Where-Object {
            $_.selection_group.id -ceq $group.Name -and $_.selection_group.atomic -ne $true
        }).Count) { 'Held scope cannot mix atomic and non-atomic members in the same group.' }
        $decisions = @(@($v.proposals) + @($v.held_proposals) | Where-Object { $_.id -in $group.Group.id } |
            Select-Object -ExpandProperty decision -Unique)
        if ($decisions.Count -ne 1) { "Readiness cannot partially select atomic group $($group.Name)." }
    }
    if ($null -ne $Readiness.feedback_scope) {
        'Held scope does not authorize the localized public feedback exception.'
    }
}

function Get-PrReadinessFeedbackScopeErrors {
    param([Parameter(Mandatory)]$Readiness)
    $r = $Readiness
    $scope = $r.feedback_scope
    if ($scope.unresolved_dimensions -isnot [Array] -or $scope.findings -isnot [Array]) {
        'Scoped feedback requires explicit dimension and finding arrays.'
    }
    if ($r.policy -cnotin @('pr-readiness-v2', 'pr-readiness-v3') -or $r.phase -cne 'post_review' -or
        $scope.kind -cne 'localized_existing_behavior') {
        'Scoped feedback requires final v2/v3 localized_existing_behavior evidence.'
    }
    $uncertain = @(@('feature_behavior', 'architecture', 'completeness') |
        Where-Object { $r.dimensions.$_.score -eq 3 })
    if (-not $uncertain.Count -or
        (($uncertain | Sort-Object) -join "`n") -cne ((@($scope.unresolved_dimensions) | Sort-Object) -join "`n")) {
        'Scoped feedback must identify exactly the score-3 direction dimensions.'
    }
    $ids = @($r.volume.proposals | Where-Object decision -eq 'new' | ForEach-Object { [string]$_.id })
    $scopedIds = @($scope.findings | ForEach-Object { [string]$_.id })
    if (-not $ids.Count -or (($ids | Sort-Object) -join "`n") -cne (($scopedIds | Sort-Object) -join "`n")) {
        'Scoped feedback must cover every distinct new proposal exactly once.'
    }
    foreach ($finding in @($scope.findings)) {
        if ($finding.id -isnot [string] -or $finding.independence_rationale -isnot [string] -or
            $finding.counterevidence_disposition -isnot [string] -or
            [string]::IsNullOrWhiteSpace([string]$finding.independence_rationale) -or
            [string]::IsNullOrWhiteSpace([string]$finding.counterevidence_disposition)) {
            'Each scoped finding requires independence rationale and counterevidence disposition.'
        }
        if ($finding.evidence -isnot [Array]) { 'Scoped finding evidence must be an explicit URL array.' }
        $pinnedSource = '^https://github\.com/microsoft/PowerToys/blob/' + [regex]::Escape([string]$r.head_sha) + '/\S+#L\d+(?:-L\d+)?$'
        if (-not @($finding.evidence | Where-Object { [string]$_ -match $pinnedSource }).Count) {
            'Each scoped finding requires pinned upstream source-line evidence.'
        }
        foreach ($url in @($finding.evidence)) {
            if ([string]$url -notmatch '^https://github\.com/microsoft/PowerToys/(?:pull|issues|blob)/\S+$') {
                'Scoped finding evidence must use public upstream URLs.'
            }
        }
    }
    if ([string]::IsNullOrWhiteSpace([string]$r.maintainer_summary)) {
        'Scoped feedback requires a consolidated summary retaining the unresolved direction decisions.'
    }
}

function Get-PrReadinessDecision {
    param([Parameter(Mandatory)]$Readiness)
    $first = @('feature_behavior', 'architecture', 'completeness')
    if (@($first | Where-Object { $null -ne $Readiness.dimensions.$_.score -and $Readiness.dimensions.$_.score -le 2 }).Count) {
        return 'hold'
    }
    $missing = @($first | Where-Object { $null -eq $Readiness.dimensions.$_.score })
    $uncertain = @($first | Where-Object { $Readiness.dimensions.$_.score -eq 3 })
    if ($missing.Count -or ($uncertain.Count -and @(Get-PrReadinessFeedbackScopeErrors $Readiness).Count)) {
        return 'needs_context'
    }
    if ($Readiness.phase -eq 'preflight') { return 'awaiting_review' }
    $volumeMinimum = if ($Readiness.policy -ceq 'pr-readiness-v2') { 3 } else { 4 }
    if ($Readiness.dimensions.volume.score -lt $volumeMinimum) { return 'hold' }
    if (($Readiness.volume.distinct_new + $Readiness.volume.held_distinct_new) -eq 0) { return 'nothing_to_post' }
    return 'eligible'
}

function Get-PrReadinessErrors {
    param([Parameter(Mandatory)]$Readiness, [Parameter(Mandatory)]$Artifact)
    $r = $Readiness
    if ($r.schema_version -ne 1 -or $r.policy -cnotin @('pr-readiness-v1', 'pr-readiness-v2', 'pr-readiness-v3')) { 'Unsupported review_readiness schema/policy.' }
    if (($r | ConvertTo-Json -Depth 60 -Compress) -match '(?i)[a-z]:\\\\|\\\\\\\\[^\\]|(?:token|secret|password)\s*[=:]') {
        'Readiness must not contain local paths or credential-like text.'
    }
    if ($r.phase -notin @('preflight', 'post_review')) { 'Readiness phase must be preflight or post_review.' }
    if ([string]$r.head_sha -notmatch '^[0-9a-fA-F]{40}$' -or $r.head_sha -ine $Artifact.head_sha) {
        'Readiness must match the artifact head.'
    }
    foreach ($name in @('assessed_at', 'source_updated_at')) {
        $date = [datetimeoffset]::MinValue
        if (-not [datetimeoffset]::TryParse([string]$r.$name, [ref]$date)) { "Readiness missing valid $name." }
    }
    if ([string]$r.source_updated_at -cne [string]$Artifact.source_updated_at) {
        'Readiness must match the artifact source_updated_at.'
    }
    $assessed = [datetimeoffset]::MinValue
    $updated = [datetimeoffset]::MinValue
    if ([datetimeoffset]::TryParse([string]$r.assessed_at, [ref]$assessed) -and
        [datetimeoffset]::TryParse([string]$r.source_updated_at, [ref]$updated) -and $assessed -lt $updated) {
        'Readiness cannot predate its source context.'
    }
    if (@($r.dimensions.PSObject.Properties).Count -ne 4) { 'Readiness requires exactly four dimensions.' }
    foreach ($name in $script:PrReadinessDimensions) {
        $d = $r.dimensions.$name
        if (-not $d) { "Readiness missing dimension $name."; continue }
        $pending = $name -eq 'volume' -and $r.phase -eq 'preflight'
        if ($pending) {
            if ($null -ne $d.score) { 'Preflight volume score must be null, not zero or a passing score.' }
        } elseif ($d.score -isnot [int] -and $d.score -isnot [long] -or $d.score -notin 1..5) {
            "Readiness $name score must be an integer from 1 to 5."
        }
        if ([string]::IsNullOrWhiteSpace([string]$d.rationale)) { "Readiness $name requires a rationale." }
        if (-not $pending -and @($d.evidence).Count -eq 0) { "Readiness $name requires evidence." }
        foreach ($evidence in @($d.evidence)) {
            if ([string]$evidence -notmatch '^https://github\.com/microsoft/PowerToys/(?:pull|issues|blob)/\S+$') {
                "Readiness $name evidence must be public upstream issue, review or source URLs."
            }
        }
        $minimum = if ($name -eq 'volume' -and $r.policy -ceq 'pr-readiness-v2') { 3 } else { 4 }
        if (-not $pending -and $d.score -lt $minimum -and [string]::IsNullOrWhiteSpace([string]$d.needed)) {
            "Readiness $name below $minimum requires the clarification or change needed."
        }
    }
    foreach ($agreement in @($r.agreements)) {
        if ([string]$agreement.maintainer -notmatch '^[A-Za-z0-9][A-Za-z0-9-]*$' -or
            [string]$agreement.url -notmatch '^https://github\.com/microsoft/PowerToys/(?:pull|issues|blob)/\S+$' -or
            [string]::IsNullOrWhiteSpace([string]$agreement.evidence) -or
            @($agreement.scope).Count -eq 0 -or
            @($agreement.scope | Where-Object { $_ -notin @('behavior', 'architecture') }).Count) {
            'Readiness agreement requires a maintainer, upstream URL, evidence and behavior/architecture scope.'
        }
    }
    if ($null -ne $r.feedback_scope) { Get-PrReadinessFeedbackScopeErrors $r }
    $v = $r.volume
    if ($r.phase -eq 'preflight') {
        if ($null -ne $v -or $r.proposal_digest) { 'Preflight cannot claim final volume or a validated proposal bundle.' }
    } elseif ($r.phase -eq 'post_review') {
        Get-PrReadinessHeldScopeErrors $r $Artifact
        $proposals = @($Artifact.proposed_comments | Where-Object { $_ -and [string]$_.disposition -notin @('posted', 'withdrawn') })
        if (@($proposals.id | Select-Object -Unique).Count -ne $proposals.Count) { 'Readiness proposal IDs must be unique.' }
        foreach ($name in @('raw_proposed', 'distinct_new', 'existing_unresolved_automatic', 'combined')) {
            if (($v.$name -isnot [int] -and $v.$name -isnot [long]) -or $v.$name -lt 0) {
                "Readiness volume.$name must be a nonnegative integer."
            }
        }
        if ($v.raw_proposed -ne $proposals.Count -or @($v.proposals).Count -ne $proposals.Count) {
            'Readiness volume must cover every proposed comment.'
        }
        foreach ($p in $proposals) {
            $rows = @($v.proposals | Where-Object id -CEQ $p.id)
            if (-not $p.id -or $rows.Count -ne 1 -or $rows[0].decision -notin @('new', 'duplicate') -or
                [string]::IsNullOrWhiteSpace([string]$rows[0].reason)) {
                "Readiness proposal $($p.id) requires one new/duplicate decision and reason."
            } elseif ($rows[0].decision -eq 'duplicate' -and -not $rows[0].duplicate_of) {
                "Readiness duplicate $($p.id) requires duplicate_of evidence."
            } elseif ($rows[0].decision -eq 'duplicate' -and
                @($v.proposals | Where-Object { $_.id -ceq $rows[0].duplicate_of -and $_.decision -eq 'new' }).Count -ne 1 -and
                [string]$rows[0].duplicate_of -notmatch '^https://github\.com/microsoft/PowerToys/pull/\d+#(?:discussion_r|pullrequestreview-|issuecomment-)\d+$') {
                "Readiness duplicate $($p.id) must identify a retained new proposal or an existing public comment."
            }
        }
        foreach ($group in @($proposals | Where-Object { $_.selection_group.atomic } | Group-Object { $_.selection_group.id })) {
            $decisions = @($v.proposals | Where-Object { $_.id -in $group.Group.id } | Select-Object -ExpandProperty decision -Unique)
            if ($decisions.Count -ne 1) { "Readiness cannot partially select atomic group $($group.Name)." }
        }
        if ($v.distinct_new -ne @($v.proposals | Where-Object decision -eq 'new').Count -or
            $v.existing_unresolved_automatic -ne @($v.existing_comments).Count -or
            $v.combined -ne ($v.distinct_new + $v.existing_unresolved_automatic +
                $(if (Test-PrReadinessHeldScope $r) { $v.held_distinct_new } else { 0 }))) {
            'Readiness volume counts do not match decisions and existing comments.'
        }
        $identities = @{}
        foreach ($comment in @($v.existing_comments)) {
            if ([string]$comment.url -notmatch '^https://github\.com/microsoft/PowerToys/pull/\d+#(?:discussion_r|pullrequestreview-|issuecomment-)\d+$' -or
                $comment.is_resolved -ne $false -or
                [string]::IsNullOrWhiteSpace([string]$comment.automation_evidence)) {
                'Existing automatic comments require a public URL, is_resolved=false and automation evidence.'
            }
            $findingId = [string]$comment.finding_id
            if ($null -ne $comment.finding_id -and
                ($comment.finding_id -isnot [string] -or $findingId -notmatch '^[a-zA-Z0-9._:-]{1,128}$' -or
                    [string]$comment.url -notmatch '#pullrequestreview-\d+$')) {
                'Existing finding_id requires a stable identifier for an independent standalone-review finding.'
            }
            $url = [string]$comment.url
            if ($identities.ContainsKey($url) -and
                (-not $findingId -or '' -in $identities[$url] -or $findingId -in $identities[$url])) {
                'Duplicate existing-comment URL in volume count.'
            }
            $identities[$url] = @($identities[$url]) + @($findingId)
        }
        $fourScoreLimit = if ($r.policy -ceq 'pr-readiness-v3') { 4 } else { 5 }
        $expected = if ($v.combined -le 3) { 5 } elseif ($v.combined -le $fourScoreLimit) { 4 } elseif ($v.combined -le 10) { 3 } elseif ($v.combined -le 20) { 2 } else { 1 }
        if ($r.dimensions.volume.score -ne $expected) { 'Readiness volume score does not follow count thresholds.' }
        if ($r.proposal_digest -cne (Get-PrReadinessProposalDigest $Artifact)) {
            'Readiness proposal_digest does not match the current proposed-comment bundle.'
        }
        if ($v.combined -gt $fourScoreLimit -and [string]::IsNullOrWhiteSpace([string]$r.maintainer_summary)) {
            'Excessive volume requires a consolidated maintainer summary.'
        }
    }
    if ($r.dimensions.completeness.score -le 2 -and [string]::IsNullOrWhiteSpace([string]$r.maintainer_summary)) {
        'Foundational incompleteness requires a consolidated maintainer summary.'
    }
    if ($r.decision -cne (Get-PrReadinessDecision $r)) { 'Readiness decision does not follow the four-dimension rule.' }
}

function Get-PrReadinessSummary {
    param($Artifact, [string]$CurrentSourceUpdatedAt)
    if (-not $Artifact.review_readiness) { return $null }
    $r = $Artifact.review_readiness
    if (@(Get-PrReadinessErrors $r $Artifact).Count) {
        return [pscustomobject]@{ policy = $r.policy; decision = 'needs_revalidation' }
    }
    if ($CurrentSourceUpdatedAt) {
        try {
            if ([datetimeoffset]$r.source_updated_at -ne [datetimeoffset]$CurrentSourceUpdatedAt) {
                return [pscustomobject]@{ policy = $r.policy; decision = 'needs_revalidation' }
            }
        } catch { return [pscustomobject]@{ policy = $r.policy; decision = 'needs_revalidation' } }
    }
    $scores = [ordered]@{}
    foreach ($name in $script:PrReadinessDimensions) { $scores[$name] = $r.dimensions.$name.score }
    return [pscustomobject]@{
        policy = $r.policy; phase = $r.phase; decision = $r.decision
        head_sha = $r.head_sha; assessed_at = $r.assessed_at
        source_updated_at = $r.source_updated_at; scores = [pscustomobject]$scores
        eligibility_scope = if ($r.decision -ceq 'eligible' -and $null -ne $r.feedback_scope) { 'localized_feedback' } else { 'standard' }
    }
}

function ConvertTo-PublicPrReadiness {
    param([Parameter(Mandatory)]$Readiness)
    $result = [ordered]@{}
    foreach ($name in @('schema_version', 'policy', 'phase', 'head_sha', 'assessed_at', 'source_updated_at',
        'decision', 'proposal_digest', 'maintainer_summary')) {
        if ($Readiness.PSObject.Properties[$name]) { $result[$name] = $Readiness.$name }
    }
    $dimensions = [ordered]@{}
    foreach ($name in $script:PrReadinessDimensions) {
        $d = $Readiness.dimensions.$name
        $dimensions[$name] = [ordered]@{ score = $d.score; rationale = $d.rationale; evidence = @($d.evidence); needed = $d.needed }
    }
    $result.dimensions = [pscustomobject]$dimensions
    $result.agreements = @($Readiness.agreements | ForEach-Object {
        [pscustomobject]@{ maintainer = $_.maintainer; url = $_.url; scope = @($_.scope); evidence = $_.evidence }
    })
    if ($null -ne $Readiness.feedback_scope) {
        $result.feedback_scope = [pscustomobject]@{
            kind = $Readiness.feedback_scope.kind
            unresolved_dimensions = @($Readiness.feedback_scope.unresolved_dimensions)
            findings = @($Readiness.feedback_scope.findings | ForEach-Object {
                [pscustomobject]@{ id = $_.id; independence_rationale = $_.independence_rationale
                    counterevidence_disposition = $_.counterevidence_disposition; evidence = @($_.evidence) }
            })
        }
    }
    $result.volume = if ($null -eq $Readiness.volume) { $null } else {
        $v = $Readiness.volume
        $volume = [ordered]@{
            raw_proposed = $v.raw_proposed; distinct_new = $v.distinct_new
            existing_unresolved_automatic = $v.existing_unresolved_automatic; combined = $v.combined
            proposals = @($v.proposals | ForEach-Object {
                [pscustomobject]@{ id = $_.id; decision = $_.decision; reason = $_.reason; duplicate_of = $_.duplicate_of }
            })
            existing_comments = @($v.existing_comments | ForEach-Object {
                $entry = [ordered]@{ url = $_.url; is_resolved = $_.is_resolved; automation_evidence = $_.automation_evidence }
                if ($null -ne $_.finding_id) { $entry.finding_id = $_.finding_id }
                [pscustomobject]$entry
            })
        }
        if (Test-PrReadinessHeldScope $Readiness) {
            $volume.held_proposals = @($v.held_proposals | ForEach-Object {
                $entry = [ordered]@{ id = $_.id; body_sha256 = $_.body_sha256; decision = $_.decision
                    reason = $_.reason; duplicate_of = $_.duplicate_of }
                if ($null -ne $_.selection_group) {
                    $entry.selection_group = [pscustomobject]@{ id = $_.selection_group.id; atomic = $_.selection_group.atomic }
                }
                [pscustomobject]$entry
            })
            $volume.held_distinct_new = $v.held_distinct_new
            $volume.held_scope_digest = $v.held_scope_digest
        }
        $volume
    }
    return [pscustomobject]$result
}
