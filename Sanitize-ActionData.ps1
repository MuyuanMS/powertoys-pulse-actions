param(
  [string]$DataPath = (Join-Path $PSScriptRoot 'data'),
  [string]$PrivateStatePath,
  [switch]$PreserveJsonDateStrings
)

$ErrorActionPreference = 'Stop'
$jsonOptions = if ($PreserveJsonDateStrings) { @{ DateKind = 'String' } } else { @{} }
. (Join-Path $PSScriptRoot '.github\skills\powertoys-dashboard-update\scripts\PublicPrArtifact.ps1')
. (Join-Path $PSScriptRoot '.github\skills\powertoys-dashboard-update\scripts\PrAssessment.Common.ps1')
$downgradedPrs = [System.Collections.Generic.HashSet[int]]::new()
$proposedCommentCounts = @{}
$dashboardRoot = Split-Path -Parent (Resolve-Path $DataPath).Path
if (Test-Path (Join-Path $dashboardRoot '.git')) {
  & (Join-Path $dashboardRoot '.github\skills\powertoys-dashboard-update\scripts\Assert-CanonicalDashboardTarget.ps1') `
    -Dashboard $dashboardRoot | Out-Null
}
$blockedProperties = @(
  'internal_evidence',
  'internalEvidence',
  'worktree',
  'current_worktree',
  'suggestion_worktree',
  'local_worktree_branch',
  'worktree_head',
  'worktree_clean',
  'evidenceDirectory'
)

function Convert-PublicValue {
  param($Value)

  if ($null -eq $Value) {
    return $null
  }

  if ($Value -is [string]) {
    return $Value `
      -replace 'C:\\PowerToys-[^\\]+\\', '<PowerToysCheckout>\' `
      -replace 'C:\\PowerToys-[^\s"''\\]+', '<PowerToysCheckout>' `
      -replace 'C:\\\\PowerToys-[^\\]+\\\\', '<PowerToysCheckout>\\' `
      -replace 'C:\\PowerToys\\', '<PowerToysCheckout>\' `
      -replace 'C:\\Users\\muyuanli\\\.copilot\\[^"''\r\n]*', '<local-artifact>' `
      -replace 'C:\\powertoys-triage-board-source\\[^"''\r\n]*', '<local-artifact>' `
      -replace '(?i)\bworktree\b', 'local checkout'
  }

  if ($Value -is [System.Collections.IDictionary]) {
    $result = [ordered]@{}
    foreach ($key in $Value.Keys) {
      if ($blockedProperties -contains [string]$key) {
        continue
      }
      $result[$key] = Convert-PublicValue $Value[$key]
    }
    return [pscustomobject]$result
  }

  if ($Value -is [pscustomobject]) {
    $result = [ordered]@{}
    foreach ($property in $Value.PSObject.Properties) {
      if ($blockedProperties -contains $property.Name) {
        continue
      }
      $result[$property.Name] = Convert-PublicValue $property.Value
    }
    return [pscustomobject]$result
  }

  if ($Value -is [System.Collections.IEnumerable]) {
    $items = [System.Collections.Generic.List[object]]::new()
    foreach ($item in $Value) {
      $items.Add((Convert-PublicValue $item))
    }
    return ,$items.ToArray()
  }

  return $Value
}

function Get-PublicActions {
  param($Artifact)

  $kind = [string]$Artifact.kind
  $allowedTypes = if ($kind -eq 'pr') {
    @('approve', 'post_review', 'request_changes', 'trigger_ci', 'merge_pr')
  } elseif ($kind -eq 'issue') {
    @('request_info', 'approve_design', 'open_upstream_pr', 'post_comment', 'reproduce')
  } else {
    @()
  }

  $actions = @($Artifact.actions | Where-Object {
    $_ -and
    $_.type -in $allowedTypes -and
    $_.type -ne 'hold' -and
    $_.label -notmatch '(?i)^not now$'
  })

  if ($kind -eq 'pr') {
    foreach ($action in $actions | Where-Object { $_.type -eq 'trigger_ci' }) {
      if (-not $action.comment -or [string]$action.comment.body -ne '/azp run') {
        throw "PR $($Artifact.number) trigger_ci action must post exactly /azp run"
      }
    }
    $proposedComments = @($Artifact.proposed_comments | Where-Object {
      [string]$_.disposition -notin @('posted', 'withdrawn')
    })
    $inlineComments = @($proposedComments | Where-Object {
      $_.kind -eq 'inline' -or
      $_.in_diff -eq $true
    })
    $reviewActions = @($actions | Where-Object {
      $_.type -in @('post_review', 'request_changes')
    })
    $invalidReviewReasons = [System.Collections.Generic.List[string]]::new()
    foreach ($reason in @(Get-PublicPrReviewContentErrors $Artifact)) {
      $invalidReviewReasons.Add($reason)
    }
    if ($Artifact.stage -eq 'review_ready' -and
        ($proposedComments.Count -gt 0 -or $reviewActions.Count -gt 0)) {
      $invalidReviewReasons.Add("PR $($Artifact.number) stage review_ready cannot contain proposed comments or review actions")
    }
    foreach ($comment in $proposedComments) {
      $id = if ($comment.id) { [string]$comment.id } else { '<missing-id>' }
      if ($comment.kind -notin @('inline', 'companion')) {
        $invalidReviewReasons.Add("PR $($Artifact.number) comment $id must declare kind inline or companion")
        continue
      }
      if (($comment.kind -eq 'inline') -ne ($comment.in_diff -eq $true)) {
        $invalidReviewReasons.Add("PR $($Artifact.number) comment $id has inconsistent kind/in_diff metadata")
      }
      if ($comment.kind -eq 'companion') {
        if ([string]::IsNullOrWhiteSpace([string]$comment.out_of_diff_reason)) {
          $invalidReviewReasons.Add("PR $($Artifact.number) companion comment $id is missing out_of_diff_reason")
        }
        if (-not (Test-ActionableCompanionBody -Body ([string]$comment.body))) {
          $invalidReviewReasons.Add("PR $($Artifact.number) companion comment $id is not an implementation-ready general comment")
        }
        if (-not [string]::IsNullOrWhiteSpace([string]$comment.path) -or
            -not [string]::IsNullOrWhiteSpace([string]$comment.line) -or
            -not [string]::IsNullOrWhiteSpace([string]$comment.start_line) -or
            [string]$comment.body -match '(?i)```suggestion') {
          $invalidReviewReasons.Add("PR $($Artifact.number) companion comment $id contains inline location or suggestion data")
        }
      }
    }
    foreach ($group in @(
      $proposedComments |
        Where-Object { $null -ne $_.selection_group } |
        Group-Object { [string]$_.selection_group.id }
    )) {
      $members = @($group.Group)
      $groupId = [string]$group.Name
      $expectedTotal = [int]$members[0].selection_group.total
      $expectedTitle = [string]$members[0].selection_group.title
      $positions = @($members | ForEach-Object { [int]$_.selection_group.position })
      if ($groupId -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,79}$' -or
          [string]::IsNullOrWhiteSpace($expectedTitle) -or
          $members.Count -lt 2 -or
          $expectedTotal -ne $members.Count -or
          (@($positions | Sort-Object -Unique) -join ',') -ne (@(1..$members.Count) -join ',') -or
          @($members | Where-Object {
            $_.kind -ne 'inline' -or
            [string]$_.body -notmatch '(?i)```suggestion' -or
            $_.selection_group.atomic -ne $true -or
            [string]$_.selection_group.title -ne $expectedTitle -or
            [int]$_.selection_group.total -ne $expectedTotal
          }).Count -gt 0) {
        $invalidReviewReasons.Add("PR $($Artifact.number) atomic selection group '$groupId' is malformed or incomplete")
      }
    }
    $companionKeys = @{}
    foreach ($comment in @($proposedComments | Where-Object { $_.kind -eq 'companion' })) {
      $normalizedTitle = ([string]$comment.title).Trim().ToLowerInvariant()
      $normalizedBody = [regex]::Replace(([string]$comment.body).Trim().ToLowerInvariant(), '\s+', ' ')
      foreach ($key in @("title:$normalizedTitle", "body:$normalizedBody")) {
        if ($companionKeys.ContainsKey($key)) {
          $invalidReviewReasons.Add("PR $($Artifact.number) has duplicate companion findings $($companionKeys[$key]) and $($comment.id)")
        } else {
          $companionKeys[$key] = [string]$comment.id
        }
      }
    }
    $validInlineSuggestions = @($inlineComments | Where-Object {
      ([regex]::Matches([string]$_.body, '(?s)```suggestion\s*\r?\n.+?\r?\n```')).Count -eq 1
    })
    if ($validInlineSuggestions.Count -gt 0) {
      $expectedCommentIds = @($validInlineSuggestions | ForEach-Object {
        [string]$_.id
      } | Sort-Object -Unique)
      $expectedPaths = @($validInlineSuggestions | ForEach-Object {
        [string]$_.path
      } | Sort-Object -Unique)
      $checkedCommentIds = @($Artifact.validation.line_ending_safety.checked_comment_ids |
        ForEach-Object { [string]$_ } | Sort-Object -Unique)
      $fileResults = @($Artifact.validation.line_ending_safety.files)
      $checkedPaths = @($fileResults | ForEach-Object {
        [string]$_.path
      } | Sort-Object -Unique)
      if ([string]$Artifact.validation.line_ending_safety.head_sha -ne [string]$Artifact.head_sha -or
          [string]$Artifact.validation.line_ending_safety.result -ne 'passed' -or
          ($expectedCommentIds -join "`n") -cne ($checkedCommentIds -join "`n") -or
          ($expectedPaths -join "`n") -cne ($checkedPaths -join "`n") -or
          @($fileResults | Where-Object {
            [string]$_.result -ne 'passed' -or
            [string]$_.line_endings -notin @('lf', 'crlf', 'cr', 'none')
          }).Count -gt 0) {
        $invalidReviewReasons.Add("PR $($Artifact.number) apply-ready suggestions lack passing raw-blob line-ending validation")
      }
    }
    foreach ($action in $reviewActions) {
      if ("$($action.label) $($action.note)" -match '(?i)inline suggestion' -and
          $validInlineSuggestions.Count -eq 0) {
        $invalidReviewReasons.Add("PR $($Artifact.number) action '$($action.type)' claims inline suggestions but none are valid")
      }
    }
    if ($invalidReviewReasons.Count -gt 0) {
      Save-PrivatePrArtifact $Artifact $dashboardRoot $PrivateStatePath
      foreach ($reason in $invalidReviewReasons) {
        Write-Warning $reason
      }
      $actions = @($actions | Where-Object {
        $_.type -notin @('post_review', 'request_changes', 'approve', 'merge_pr')
      })
      $Artifact.proposed_comments = @($Artifact.proposed_comments | Where-Object {
        [string]$_.disposition -in @('posted', 'withdrawn')
      })
      $Artifact.stage = 'review_in_progress'
      if ($Artifact.PSObject.Properties['owes']) { $Artifact.owes = 'us' }
      if ($Artifact.PSObject.Properties['pending_author']) { $Artifact.pending_author = $false }
      if ($Artifact.PSObject.Properties['needs_revalidation']) {
        $Artifact.needs_revalidation = $true
      } else {
        $Artifact | Add-Member -NotePropertyName needs_revalidation -NotePropertyValue $true
      }
      [void]$downgradedPrs.Add([int]$Artifact.number)
    }
    foreach ($action in $actions | Where-Object { $_.type -eq 'post_review' }) {
      if ($action.review) {
        $action.review.event = 'COMMENT'
        if ($proposedComments.Count -gt 0 -and
            $inlineComments.Count -eq $proposedComments.Count -and
            $action.review.PSObject.Properties['body_prefix']) {
          $action.review.PSObject.Properties.Remove('body_prefix')
        }
      }
    }
  }

  $actions
}

$itemsPath = Join-Path $DataPath 'items'
if (-not (Test-Path $itemsPath)) {
  throw "Action-data items directory not found: $itemsPath"
}

$assessmentsPath = Join-Path $DataPath 'assessments'
if (Test-Path -LiteralPath $assessmentsPath) {
  foreach ($path in Get-ChildItem -LiteralPath $assessmentsPath -Filter '*.json' -File) {
    $r = Get-Content -LiteralPath $path.FullName -Raw | ConvertFrom-Json -DateKind String
    if ($r.kind -cne 'pr_assessment' -or [string]$r.number -cne $path.BaseName -or
        $r.number -le 0 -or
        (Get-ArtifactContentDigest $r) -cne (Get-ArtifactContentDigest (ConvertTo-PublicPrAssessment $r -Number $r.number)) -or
        ($r | ConvertTo-Json -Depth 60 -Compress) -match '(?i)[a-z]:\\\\|\\\\\\\\[^\\]|(?:token|secret|password)\s*[=:]') {
      throw "Independent assessment is not canonical public data: $($path.Name)."
    }
  }
}

$encoding = [System.Text.UTF8Encoding]::new($false)
$count = 0
$publicPrStages = @{}
$publicPrReadiness = @{}
$publicPrArtifacts = @{}
foreach ($path in Get-ChildItem $itemsPath -Filter '*.json') {
  $artifact = Get-Content $path.FullName -Raw | ConvertFrom-Json @jsonOptions
  if ($artifact.kind -eq 'pr') {
    $projection = ConvertTo-PublicPrArtifact $artifact
    if (($projection | ConvertTo-Json -Depth 60 -Compress) -cne
        ($artifact | ConvertTo-Json -Depth 60 -Compress)) {
      Save-PrivatePrArtifact $artifact $dashboardRoot $PrivateStatePath
    }
  }
  if ($artifact.kind -eq 'pr' -and -not $artifact.PSObject.Properties['proposed_comments']) {
    $artifact | Add-Member -NotePropertyName proposed_comments -NotePropertyValue @()
  }
  if ($artifact.PSObject.Properties.Name -contains 'actions') {
    $artifact.actions = @(Get-PublicActions $artifact)
  }
  if ($artifact.kind -eq 'pr') {
    $proposedCommentCounts[[int]$artifact.number] = @(
      $artifact.proposed_comments |
        Where-Object { [string]$_.disposition -notin @('posted', 'withdrawn') }
    ).Count
  }
  $publicArtifact = Convert-PublicValue (ConvertTo-PublicPrArtifact $artifact)
  if ($artifact.kind -eq 'pr') { $publicPrArtifacts[[int]$artifact.number] = $publicArtifact }
  if ($artifact.kind -eq 'pr') { $publicPrStages[[int]$artifact.number] = $publicArtifact.stage }
  $json = $publicArtifact | ConvertTo-Json -Depth 30
  [System.IO.File]::WriteAllText($path.FullName, $json, $encoding)
  $count++
}

if ($downgradedPrs.Count -gt 0 -or $proposedCommentCounts.Count -gt 0 -or (Test-Path -LiteralPath $assessmentsPath)) {
  $indexPath = Join-Path $DataPath 'index.json'
  if (Test-Path $indexPath) {
    $index = Get-Content $indexPath -Raw | ConvertFrom-Json @jsonOptions
    foreach ($row in @($index.items | Where-Object { $_.kind -eq 'pr' })) {
      $number = [int]$row.number
      if ($publicPrArtifacts[$number]) {
        $publicPrReadiness[$number] = Get-PrReadinessSummary $publicPrArtifacts[$number] -CurrentSourceUpdatedAt $row.updated_at
      }
      if ($publicPrReadiness[$number]) {
        $row | Add-Member -NotePropertyName review_readiness -NotePropertyValue $publicPrReadiness[$number] -Force
      } else {
        $row.PSObject.Properties.Remove('review_readiness')
      }
      if ($publicPrStages.ContainsKey($number)) {
        $row.stage = $publicPrStages[$number]
      }
      foreach ($name in @('blockers', 'workflow', 'summary', 'status', 'next_action', 'mirror', 'fork_pr', 'fork_branch')) {
        $row.PSObject.Properties.Remove($name)
      }
      if ($proposedCommentCounts.ContainsKey($number)) {
        if ($row.PSObject.Properties['proposed_open']) {
          $row.proposed_open = $proposedCommentCounts[$number]
        } else {
          $row | Add-Member -NotePropertyName proposed_open -NotePropertyValue $proposedCommentCounts[$number]
        }
      }
      if ($downgradedPrs.Contains($number)) {
        $row.stage = 'review_in_progress'
        if ($row.PSObject.Properties['owes']) { $row.owes = 'us' }
        if ($row.PSObject.Properties['pending_author']) { $row.pending_author = $false }
        if ($row.PSObject.Properties['needs_revalidation']) {
          $row.needs_revalidation = $true
        } else {
          $row | Add-Member -NotePropertyName needs_revalidation -NotePropertyValue $true
        }
        if ($row.PSObject.Properties['primary_action']) {
          $row.primary_action = $null
        }
      }
    }
    Update-PrAssessmentIndex -Index $index -DataPath $DataPath
    $indexJson = $index | ConvertTo-Json -Depth 30
    [System.IO.File]::WriteAllText($indexPath, $indexJson, $encoding)
    $indexJsPath = Join-Path $DataPath 'index.js'
    if (Test-Path $indexJsPath) {
      [System.IO.File]::WriteAllText(
        $indexJsPath,
        "window.BOARD_INDEX = $indexJson;`n",
        $encoding
      )
    }
  }
}

Write-Host "Sanitized $count public action artifact(s)."
