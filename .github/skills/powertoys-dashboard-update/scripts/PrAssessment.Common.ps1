. (Join-Path $PSScriptRoot '..\..\powertoys-pr-review\scripts\PrReadiness.Common.ps1')
. (Join-Path $PSScriptRoot 'ArtifactValidationReceipt.ps1')

function Assert-PrAssessmentHeldScopeEvidence {
    param([Parameter(Mandatory)]$Assessment, [Parameter(Mandatory)]$ReviewArtifact,
        [string]$HeldScopeEvidencePath)
    if (-not (Test-PrReadinessHeldScope $Assessment)) { return }
    $r = $Assessment
    if ($ReviewArtifact.kind -cne 'pr' -or $ReviewArtifact.number -ne $r.number -or
        $ReviewArtifact.head_sha -cne $r.head_sha -or $ReviewArtifact.proposed_comments -isnot [Array]) {
        throw 'Held companion verification requires the actual matching-head canonical review payload.'
    }
    if (-not $HeldScopeEvidencePath -or -not (Test-Path -LiteralPath $HeldScopeEvidencePath -PathType Leaf)) {
        throw 'Held scope requires a retained private companion manifest.'
    }
    $manifestPath = (Resolve-Path -LiteralPath $HeldScopeEvidencePath).Path
    $bytes = [IO.File]::ReadAllBytes($manifestPath)
    $digest = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
    if ($digest -cne $r.volume.held_scope_digest) { throw 'Held companion file SHA256 mismatch.' }
    $utf8 = [Text.UTF8Encoding]::new($false, $true)
    $m = $utf8.GetString($bytes).TrimStart([char]0xfeff) | ConvertFrom-Json -DateKind String
    if (($m.schema_version -isnot [int] -and $m.schema_version -isnot [long]) -or $m.schema_version -ne 1 -or
        $m.kind -cne 'pr_assessment_held_scope' -or
        ($m.number -isnot [int] -and $m.number -isnot [long]) -or $m.number -ne $r.number -or $m.head_sha -cne $r.head_sha -or
        $m.source_updated_at -cne $r.source_updated_at -or
        $m.proposal_digest -cne $r.proposal_digest -or
        $m.proposal_digest -cne (Get-PrReadinessProposalDigest $ReviewArtifact)) {
        throw 'Held companion identity/head/context/canonical proposal digest mismatch.'
    }
    $shapeErrors = @(Get-PrReadinessHeldScopeErrors $r $ReviewArtifact)
    if ($shapeErrors.Count) { throw ($shapeErrors -join '; ') }
    $public = @($ReviewArtifact.proposed_comments | Where-Object {
        $_ -and [string]$_.disposition -notin @('posted', 'withdrawn')
    })
    $held = @($r.volume.held_proposals)
    $ids = @($public | ForEach-Object id) + @($held | ForEach-Object id)
    if ($m.scope_complete -isnot [bool] -or -not $m.scope_complete -or
        $m.scope_member_ids -isnot [Array] -or
        @($m.scope_member_ids | Where-Object { $_ -isnot [string] -or [string]::IsNullOrWhiteSpace($_) }).Count -or
        (($m.scope_member_ids | Sort-Object) -join "`n") -cne (($ids | Sort-Object) -join "`n") -or
        $m.held_members -isnot [Array] -or $m.held_members.Count -ne $held.Count -or
        ((@($m.held_members.id) | Sort-Object) -join "`n") -cne ((@($held.id) | Sort-Object) -join "`n")) {
        throw 'Held companion requires a complete exact scope and unique held member count.'
    }
    $verifyEvidence = {
        param($Evidence)
        if ($Evidence -isnot [Array] -or -not $Evidence.Count) {
            throw 'Held companion requires nonempty actual private evidence.'
        }
        foreach ($proof in $Evidence) {
            if ($proof.path -isnot [string] -or [string]::IsNullOrWhiteSpace($proof.path) -or
                $proof.sha256 -isnot [string] -or $proof.sha256 -cnotmatch '^[a-f0-9]{64}$') {
                throw 'Held private evidence requires path and SHA256.'
            }
            $path = if ([IO.Path]::IsPathFullyQualified($proof.path)) { $proof.path } else {
                Join-Path (Split-Path -Parent $manifestPath) $proof.path
            }
            if (-not (Test-Path -LiteralPath $path -PathType Leaf) -or
                (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant() -cne $proof.sha256) {
                throw 'Held private evidence is missing or changed.'
            }
            if ((Resolve-Path -LiteralPath $path).Path -ieq $manifestPath) {
                throw 'Held companion cannot be its own scope audit evidence.'
            }
        }
    }
    & $verifyEvidence $m.scope_audit_evidence
    foreach ($p in $held) {
        $member = @($m.held_members | Where-Object id -CEQ $p.id)[0]
        if ($member.body -isnot [string] -or [string]::IsNullOrWhiteSpace($member.body) -or
            $member.concrete_author_change -isnot [bool] -or -not $member.concrete_author_change) {
            throw 'Held members must be concrete author changes, not operational-only diagnostics.'
        }
        $bodyDigest = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData(
            $utf8.GetBytes($member.body))).ToLowerInvariant()
        if ($member.body_sha256 -cne $p.body_sha256 -or $bodyDigest -cne $p.body_sha256) {
            throw 'Held member raw UTF8 decoded body SHA256 mismatch.'
        }
        & $verifyEvidence $member.evidence
    }
    if ($m.atomic_groups -isnot [Array]) { throw 'Held companion requires explicit full atomic groups.' }
    $scope = @($public) + @($held)
    $groups = @($scope | Where-Object { $_.selection_group.atomic } | Group-Object { $_.selection_group.id })
    if ($m.atomic_groups.Count -ne $groups.Count -or
        @($m.atomic_groups.id | Sort-Object -Unique).Count -ne $m.atomic_groups.Count) {
        throw 'Held companion atomic group count/identity mismatch.'
    }
    foreach ($g in $groups) {
        $matches = @($m.atomic_groups | Where-Object id -CEQ $g.Name)
        if ($matches.Count -ne 1 -or $matches[0].atomic -isnot [bool] -or -not $matches[0].atomic -or
            $matches[0].member_ids -isnot [Array] -or
            @($matches[0].member_ids | Where-Object { $_ -isnot [string] -or [string]::IsNullOrWhiteSpace($_) }).Count -or
            (($matches[0].member_ids | Sort-Object) -join "`n") -cne (($g.Group.id | Sort-Object) -join "`n")) {
            throw 'Held companion cannot omit or partially select a full atomic group.'
        }
    }
    return $digest
}

function ConvertTo-PublicPrAssessment {
    param([Parameter(Mandatory)]$Assessment, [Parameter(Mandatory)][int]$Number)
    $result = ConvertTo-PublicPrReadiness $Assessment
    $result | Add-Member -NotePropertyName number -NotePropertyValue $Number
    $result | Add-Member -NotePropertyName kind -NotePropertyValue 'pr_assessment'
    return $result
}

function ConvertFrom-LegacyPrReadiness {
    param([Parameter(Mandatory)]$Readiness, [Parameter(Mandatory)][int]$Number)
    $r = ConvertTo-PublicPrAssessment $Readiness -Number $Number
    $normalizations = @(
        foreach ($name in $script:PrReadinessDimensions) {
            $needed = $r.dimensions.$name.needed
            if ($needed -isnot [Array]) { continue }
            if (@($needed | Where-Object { $_ -isnot [string] }).Count) {
                throw "Legacy dimensions.$name.needed contains a non-string array entry."
            }
            $text = if ($needed.Count) { $needed -join "`n" } else { $null }
            $r.dimensions.$name.needed = $text
            [pscustomobject]@{ field = "dimensions.$name.needed"; original = $needed; normalized = $text }
        }
    )
    [pscustomobject]@{ assessment = $r; normalizations = $normalizations }
}

function Get-PrAssessmentErrors {
    param([Parameter(Mandatory)]$Assessment, $ReviewArtifact, $LiveMetadata)
    $r = $Assessment
    if (($r.number -isnot [int] -and $r.number -isnot [long]) -or $r.number -le 0 -or $r.kind -cne 'pr_assessment') {
        'Assessment requires a positive integer number and kind pr_assessment.'
    }
    if (($r.schema_version -isnot [int] -and $r.schema_version -isnot [long]) -or $r.schema_version -ne 1) {
        'Assessment schema_version must be integer 1.'
    }
    foreach ($name in $script:PrReadinessDimensions) {
        $dimension = $r.dimensions.$name
        if ($dimension.rationale -isnot [string] -or
            ($null -ne $dimension.needed -and $dimension.needed -isnot [string])) {
            "Assessment $name rationale/needed must be public strings."
        }
    }
    if ($null -ne $r.maintainer_summary -and $r.maintainer_summary -isnot [string]) {
        'Assessment maintainer_summary must be a public string or null.'
    }
    $public = ConvertTo-PublicPrAssessment $r -Number $r.number
    if ((Get-ArtifactContentDigest $r) -cne (Get-ArtifactContentDigest $public)) {
        'Assessment is not canonical public data; sanitize and validate before publication.'
    }
    # Preflight has no dependency on review artifacts, finding receipts or grounding.
    $context = [pscustomobject]@{
        head_sha = $r.head_sha; source_updated_at = $r.source_updated_at; proposed_comments = @()
    }
    if ($r.phase -eq 'post_review') {
        if (-not $ReviewArtifact -or $ReviewArtifact.kind -cne 'pr' -or
            $ReviewArtifact.number -ne $r.number -or $ReviewArtifact.head_sha -cne $r.head_sha -or
            $ReviewArtifact.proposed_comments -isnot [Array]) {
            'Post-review assessment requires the actual matching-head review proposal payload.'
        } else {
            $context.proposed_comments = @($ReviewArtifact.proposed_comments)
        }
    }
    Get-PrReadinessErrors -Readiness $r -Artifact $context
    if ($LiveMetadata) {
        $date = [datetimeoffset]::MinValue
        if ($LiveMetadata.number -ne $r.number -or $LiveMetadata.isDraft -isnot [bool] -or $LiveMetadata.isDraft -or
            ($LiveMetadata.state -and $LiveMetadata.state -ine 'open') -or
            [string]$LiveMetadata.headRefOid -cne [string]$r.head_sha -or
            [string]$LiveMetadata.updatedAt -cne [string]$r.source_updated_at -or
            -not [datetimeoffset]::TryParse([string]$LiveMetadata.updatedAt, [ref]$date)) {
            'Assessment does not match pinned eligible live head/context.'
        }
    }
}

function Get-PrAssessmentSummary {
    param([Parameter(Mandatory)]$Assessment, $ReviewArtifact, [string]$CurrentHeadSha, $CurrentSourceUpdatedAt)
    $contextChanged = $false
    if ($CurrentSourceUpdatedAt) {
        try {
            $contextChanged = [datetimeoffset]$Assessment.source_updated_at -ne [datetimeoffset]$CurrentSourceUpdatedAt
        } catch { $contextChanged = $true }
    }
    if (@(Get-PrAssessmentErrors $Assessment -ReviewArtifact $ReviewArtifact).Count -or
        ($CurrentHeadSha -and $Assessment.head_sha -cne $CurrentHeadSha) -or
        $contextChanged) {
        return [pscustomobject]@{ policy = 'pr-readiness-v1'; decision = 'needs_revalidation' }
    }
    $context = [pscustomobject]@{
        head_sha = $Assessment.head_sha; source_updated_at = $Assessment.source_updated_at
        proposed_comments = @($ReviewArtifact.proposed_comments); review_readiness = $Assessment
    }
    Get-PrReadinessSummary $context
}

function Get-PreferredPrAssessment {
    param([Parameter(Mandatory)][string]$DataPath, [Parameter(Mandatory)][int]$Number, $ReviewArtifact)
    $path = Join-Path $DataPath "assessments\$Number.json"
    if (Test-Path -LiteralPath $path) {
        # A corrupt sidecar must not silently resurrect a legacy assessment.
        return Get-Content -LiteralPath $path -Raw | ConvertFrom-Json -DateKind String
    }
    $indexPath = Join-Path $DataPath 'index.json'
    if (Test-Path -LiteralPath $indexPath) {
        $index = Get-Content -LiteralPath $indexPath -Raw | ConvertFrom-Json -DateKind String
        if ($Number -in @($index.assessment_numbers)) { throw "Declared independent assessment $Number is missing." }
    }
    if ($ReviewArtifact.review_readiness) {
        $errors = @(Get-PrReadinessErrors $ReviewArtifact.review_readiness $ReviewArtifact)
        if ($errors.Count) { throw ($errors -join '; ') }
        return (ConvertFrom-LegacyPrReadiness $ReviewArtifact.review_readiness -Number $Number).assessment
    }
}

function Assert-PrAssessmentManifest {
    param([Parameter(Mandatory)]$Index, [Parameter(Mandatory)][string]$DataPath)
    if (-not $Index.PSObject.Properties['assessment_numbers']) {
        if ($Index.counts.PSObject.Properties['assessments'] -and $Index.counts.assessments -ne 0) {
            throw 'Assessment count requires an assessment_numbers manifest.'
        }
        return
    }
    if ($Index.assessment_numbers -isnot [Array]) { throw 'assessment_numbers must be an array.' }
    $seen = [Collections.Generic.HashSet[int]]::new()
    foreach ($number in $Index.assessment_numbers) {
        if (($number -isnot [int] -and $number -isnot [long]) -or $number -le 0 -or
            $number -gt [int]::MaxValue -or -not $seen.Add([int]$number)) {
            throw 'assessment_numbers must contain distinct positive integers.'
        }
        $rows = @($Index.items | Where-Object { $_.number -eq $number -and $_.kind -ceq 'pr' })
        if ($rows.Count -ne 1 -or -not (Test-Path -LiteralPath (Join-Path $DataPath "assessments\$number.json"))) {
            throw "Assessment manifest $number requires one existing PR row and sidecar."
        }
    }
    if (($Index.counts.assessments -isnot [int] -and $Index.counts.assessments -isnot [long]) -or
        $Index.counts.assessments -ne $seen.Count) { throw 'Assessment manifest/count mismatch.' }
}

function Assert-PrAssessmentReplacement {
    param([Parameter(Mandatory)]$Candidate, [Parameter(Mandatory)]$Existing, $FinalityWithdrawal, $ReviewArtifact)
    if ((Get-ArtifactContentDigest $Candidate) -ceq (Get-ArtifactContentDigest $Existing)) {
        if ($FinalityWithdrawal) { throw 'Finality withdrawal applies only to a current final-to-preflight correction.' }
        return
    }
    $oldDate = [datetimeoffset]::MinValue
    $newDate = [datetimeoffset]::MinValue
    if (-not [datetimeoffset]::TryParse([string]$Existing.assessed_at, [ref]$oldDate) -or
        -not [datetimeoffset]::TryParse([string]$Candidate.assessed_at, [ref]$newDate) -or $newDate -le $oldDate) {
        throw 'Refusing older or conflicting assessment overwrite.'
    }
    $oldSource = [datetimeoffset]::MinValue
    $newSource = [datetimeoffset]::MinValue
    if (-not [datetimeoffset]::TryParse([string]$Existing.source_updated_at, [ref]$oldSource) -or
        -not [datetimeoffset]::TryParse([string]$Candidate.source_updated_at, [ref]$newSource) -or $newSource -lt $oldSource) {
        throw 'Refusing assessment overwrite from an older source context.'
    }

    if ($Existing.phase -eq 'post_review' -and $Candidate.phase -eq 'preflight' -and
        $Existing.head_sha -ceq $Candidate.head_sha -and
        $Existing.source_updated_at -ceq $Candidate.source_updated_at) {
        if (-not $FinalityWithdrawal) { throw 'Cannot replace a current final assessment with preflight.' }
        if ($FinalityWithdrawal.number -ne $Candidate.number -or
            $FinalityWithdrawal.head_sha -cne $Candidate.head_sha -or
            $FinalityWithdrawal.source_updated_at -cne $Candidate.source_updated_at -or
            $FinalityWithdrawal.reason -cne 'unsupported_final_proposal_scope' -or
            $FinalityWithdrawal.existing_content_sha256 -cne (Get-ArtifactContentDigest $Existing) -or
            $FinalityWithdrawal.candidate_content_sha256 -cne (Get-ArtifactContentDigest $Candidate) -or
            $null -ne $Candidate.volume -or $null -ne $Candidate.dimensions.volume.score -or
            $Candidate.PSObject.Properties['proposal_digest']) {
            throw 'Finality withdrawal must bind the exact existing and pending candidate assessments.'
        }
        if (-not $ReviewArtifact -or $ReviewArtifact.kind -cne 'pr' -or
            $ReviewArtifact.number -ne $Candidate.number -or
            $ReviewArtifact.head_sha -cne $Candidate.head_sha -or
            $ReviewArtifact.source_updated_at -cne $Candidate.source_updated_at -or
            $ReviewArtifact.stage -cnotin @('review_in_progress', 'needs_validation') -or
            $ReviewArtifact.needs_revalidation -ne $true -or $ReviewArtifact.primary_action -or
            $ReviewArtifact.actions -isnot [Array] -or $ReviewArtifact.actions.Count -or
            $ReviewArtifact.proposed_comments -isnot [Array] -or $ReviewArtifact.proposed_comments.Count) {
            throw 'Finality withdrawal requires the actual current incomplete neutral review.'
        }
        if ($FinalityWithdrawal.evidence -isnot [Array] -or -not $FinalityWithdrawal.evidence.Count) {
            throw 'Finality withdrawal requires sealed private evidence.'
        }
        foreach ($proof in $FinalityWithdrawal.evidence) {
            if ($proof.path -isnot [string] -or -not $proof.path -or
                $proof.sha256 -cnotmatch '^[a-f0-9]{64}$' -or
                -not (Test-Path -LiteralPath $proof.path -PathType Leaf) -or
                (Get-FileHash -LiteralPath $proof.path -Algorithm SHA256).Hash.ToLowerInvariant() -cne $proof.sha256) {
                throw 'Finality withdrawal evidence is missing or changed.'
            }
        }
    } elseif ($FinalityWithdrawal) {
        throw 'Finality withdrawal applies only to a current final-to-preflight correction.'
    }
}

function Update-PrAssessmentIndex {
    param([Parameter(Mandatory)]$Index, [Parameter(Mandatory)][string]$DataPath, [int[]]$Numbers)
    foreach ($row in @($Index.items | Where-Object { $_.kind -eq 'pr' -and (-not $Numbers -or $_.number -in $Numbers) })) {
        $number = [int]$row.number
        $sidecarPath = Join-Path $DataPath "assessments\$number.json"
        $reviewPath = Join-Path $DataPath "items\$number.json"
        try {
            $r = $null
            $review = $null
            if ($number -in @($Index.assessment_numbers) -and -not (Test-Path -LiteralPath $sidecarPath)) {
                throw 'Declared independent assessment is missing.'
            }
            if (Test-Path -LiteralPath $sidecarPath) {
                $r = Get-Content -LiteralPath $sidecarPath -Raw | ConvertFrom-Json -DateKind String
            }
            if ((-not $r -or $r.phase -eq 'post_review') -and (Test-Path -LiteralPath $reviewPath)) {
                $review = Get-Content -LiteralPath $reviewPath -Raw | ConvertFrom-Json -DateKind String
            }
            if (-not $r -and $review.review_readiness) {
                $errors = @(Get-PrReadinessErrors $review.review_readiness $review)
                if ($errors.Count) { throw ($errors -join '; ') }
                $r = (ConvertFrom-LegacyPrReadiness $review.review_readiness -Number $number).assessment
            }
            $summary = if ($r) {
                if ($r.number -ne $number) { throw 'Assessment filename/number mismatch.' }
                Get-PrAssessmentSummary $r -ReviewArtifact $review -CurrentHeadSha $row.head_sha -CurrentSourceUpdatedAt $row.updated_at
            }
        } catch { $summary = [pscustomobject]@{ policy = 'pr-readiness-v1'; decision = 'needs_revalidation' } }
        if ($summary) { $row | Add-Member -NotePropertyName assessment -NotePropertyValue $summary -Force }
        else { $row.PSObject.Properties.Remove('assessment') }
    }
    $manifest = @(
        foreach ($row in @($Index.items | Where-Object kind -EQ 'pr')) {
            if ($row.number -in @($Index.assessment_numbers) -or
                (Test-Path -LiteralPath (Join-Path $DataPath "assessments\$($row.number).json"))) { [int]$row.number }
        }
    )
    if ($manifest.Count -or $Index.PSObject.Properties['assessment_numbers']) {
        $Index | Add-Member -NotePropertyName assessment_numbers -NotePropertyValue $manifest -Force
        $Index.counts | Add-Member -NotePropertyName assessments -NotePropertyValue $manifest.Count -Force
    }
}
