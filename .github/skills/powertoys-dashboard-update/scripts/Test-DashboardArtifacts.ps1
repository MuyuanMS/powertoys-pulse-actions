param(
  [string]$Dashboard = $(if ($env:POWERTOYS_DASHBOARD_PATH) {
    $env:POWERTOYS_DASHBOARD_PATH
  } else {
    Join-Path $PSScriptRoot '..\..\..\..'
  }),
  [int[]]$Numbers,
  [switch]$RequireDetailedDesign,
  [switch]$RequireIssueContext,
  [switch]$RequireFindingGrounding,
  [switch]$RequireReviewQuality,
  [switch]$RequireReadiness,
  [string]$GroundingPath,
  [string]$SourceRepository,
  [string]$OutputReceiptPath
)

$ErrorActionPreference = 'Stop'
if ($OutputReceiptPath) { $RequireReviewQuality = $true }
if ($RequireReviewQuality -and (-not $RequireFindingGrounding -or -not $Numbers)) {
  throw 'Review quality requires scoped -Numbers, -RequireFindingGrounding and private evidence.'
}
. (Join-Path $PSScriptRoot 'PublicPrArtifact.ps1')
if ($OutputReceiptPath -and (-not $Numbers -or -not $RequireFindingGrounding)) {
  throw 'A publication receipt requires explicit -Numbers and -RequireFindingGrounding.'
}
if ($OutputReceiptPath -or $RequireReviewQuality) {
  . (Join-Path $PSScriptRoot 'ArtifactValidationReceipt.ps1')
}
$validatedReceiptRecords = [System.Collections.Generic.List[object]]::new()
$Dashboard = (Resolve-Path $Dashboard).Path
$itemsPath = Join-Path $Dashboard 'data\items'
if (-not (Test-Path $itemsPath)) {
  throw "Dashboard artifact directory not found: $itemsPath"
}

$allowedJudgments = @(
  'actionable_design',
  'reproducible',
  'needs_information',
  'duplicate_or_handled',
  'waiting_on_author',
  'not_actionable'
)

$errors = [System.Collections.Generic.List[string]]::new()
$groundingRecords = @()
if ($RequireFindingGrounding) {
  if (-not $Numbers) { throw 'Finding grounding requires explicit processed -Numbers; do not invalidate the entire legacy feed.' }
  . (Join-Path $PSScriptRoot '..\..\powertoys-pr-review\scripts\FindingGrounding.Common.ps1')
  if ($RequireReviewQuality) {
    . (Join-Path $PSScriptRoot '..\..\powertoys-pr-review\scripts\ReviewPayload.Common.ps1')
  }
  if ($GroundingPath) {
    $groundingRecords = @((Get-Content -LiteralPath $GroundingPath -Raw | ConvertFrom-Json).prs)
  }
}
$paths = if ($Numbers) {
  foreach ($number in $Numbers | Sort-Object -Unique) {
    $path = Join-Path $itemsPath "$number.json"
    if (-not (Test-Path $path)) {
      $errors.Add("Issue/PR $number has no artifact at $path")
    } else {
      Get-Item $path
    }
  }
} else {
  Get-ChildItem $itemsPath -Filter '*.json'
}

function Require-Text {
  param($Value, [string]$Field, [string]$Prefix)
  if ([string]::IsNullOrWhiteSpace([string]$Value)) {
    $script:errors.Add("$Prefix missing $Field")
  }
}

function Require-Date {
  param($Value, [string]$Field, [string]$Prefix)
  $parsed = [datetime]::MinValue
  if (-not [datetime]::TryParse([string]$Value, [ref]$parsed)) {
    $script:errors.Add("$Prefix has invalid or missing $Field")
  }
}

function Test-CompanionCommentBody {
  param([string]$Body, [string]$Prefix, [string]$Id)

  foreach ($section in @('Affected code', 'Problem', 'Why it matters', 'Suggested change', 'Verification')) {
    if ($Body -notmatch ('(?im)^\*\*' + [regex]::Escape($section) + ':\*\*')) {
      $script:errors.Add("$Prefix companion comment '$Id' must contain an **${section}:** section")
    }
  }
  if ($Body -notmatch '(?is)\*\*Affected code:\*\*.*?`[^`\r\n]+`.*?\*\*Problem:\*\*') {
    $script:errors.Add("$Prefix companion comment '$Id' must name at least one repository path or symbol in backticks")
  }
  if ($Body -notmatch '(?ims)\*\*Suggested change:\*\*.+?(?:^\s*(?:[-*]|\d+\.)\s+\S|```(?!suggestion)\w*)') {
    $script:errors.Add("$Prefix companion comment '$Id' must provide concrete implementation steps or an illustrative code block")
  }
}

function Test-FixConfidence {
  param($Confidence, [string]$Prefix)

  if (-not $Confidence) {
    $script:errors.Add("$Prefix missing proposed_fixes[].confidence")
    return
  }

  $score = 0
  if (-not [int]::TryParse([string]$Confidence.score, [ref]$score) -or
      $score -lt 0 -or $score -gt 100) {
    $script:errors.Add("$Prefix proposed_fixes[].confidence.score must be an integer from 0 to 100")
    return
  }

  $expectedLevel = if ($score -ge 85) {
    'green'
  } elseif ($score -ge 51) {
    'yellow'
  } else {
    'red'
  }
  if ([string]$Confidence.level -ne $expectedLevel) {
    $script:errors.Add("$Prefix proposed_fixes[].confidence.level must be '$expectedLevel' for score $score")
  }
  Require-Text $Confidence.rationale 'proposed_fixes[].confidence.rationale' $Prefix
}

function Test-ClearRequestInfo {
  param($Action, $InformationGaps, [string]$Prefix)

  $label = [string]$Action.label
  $commentBody = [string]$Action.comment.body
  $genericLabels = @(
    'request information',
    'request more information',
    'request targeted evidence',
    'ask for focused repro details',
    'ask for a narrower repro and fresh diagnostics',
    'reply with the missing-info request',
    'draft request for details'
  )
  if ([string]::IsNullOrWhiteSpace($label) -or
      $genericLabels -contains $label.Trim().ToLowerInvariant()) {
    $script:errors.Add("$Prefix request_info label must name the specific evidence being requested")
  }
  if ($commentBody -notmatch '(?i)\b(please|could you|can you|would you|share|provide|confirm|capture|attach|run|reproduce)\b') {
    $script:errors.Add("$Prefix request_info comment must contain a direct, plain-language request")
  }
  if (@($InformationGaps).Count -gt 1 -and
      $commentBody -notmatch '(?m)^\s*(?:[-*]|\d+[.)])\s+\S') {
    $script:errors.Add("$Prefix request_info comment must list multiple requested items as bullets or numbered questions")
  }
  if ($commentBody -match '(?i)\b(?:PowerToys\s+)?(?:diagnostic|bug[- ]report)\s+(?:archive|report|zip)|\bPowerToys\s+logs?\b' -and
      $commentBody -notmatch '(?i)/bugreport') {
    $script:errors.Add("$Prefix request_info must use /bugreport when asking for PowerToys diagnostics")
  }
}

foreach ($path in @($paths)) {
  try {
    $jsonOptions = if ($OutputReceiptPath) { @{ DateKind = 'String' } } else { @{} }
    $artifact = Get-Content $path.FullName -Raw | ConvertFrom-Json @jsonOptions
  } catch {
    $errors.Add("$($path.Name) is not valid JSON: $($_.Exception.Message)")
    continue
  }

  $prefix = $path.Name
  if ($OutputReceiptPath) {
    $validatedReceiptRecords.Add([pscustomobject]@{
      number = [int]$artifact.number
      kind = [string]$artifact.kind
      head_sha = [string]$artifact.head_sha
      content_sha256 = Get-ArtifactContentDigest $artifact
    })
  }
  $fileNumber = 0
  [void][int]::TryParse($path.BaseName, [ref]$fileNumber)
  if ([int]$artifact.number -ne $fileNumber) {
    $errors.Add("$prefix number does not match its filename")
  }
  if ($artifact.kind -notin @('issue', 'pr')) {
    $errors.Add("$prefix kind must be issue or pr")
  }
  Require-Date $artifact.generated_at 'generated_at' $prefix
  Require-Date $artifact.evaluated_at 'evaluated_at' $prefix
  Require-Date $artifact.source_updated_at 'source_updated_at' $prefix
  if ($artifact.kind -eq 'pr') {
    if ($RequireReadiness -and -not $artifact.review_readiness) {
      $errors.Add("$prefix missing review_readiness")
    }
    if ($artifact.review_readiness) {
      foreach ($reason in @(Get-PrReadinessErrors -Readiness $artifact.review_readiness -Artifact $artifact)) {
        $errors.Add("$prefix $reason")
      }
    }
    foreach ($reason in @(Get-PublicPrReviewContentErrors $artifact)) {
      $errors.Add($reason)
    }
    if ($RequireReviewQuality -and
        (Get-ArtifactContentDigest $artifact) -cne (Get-ArtifactContentDigest (ConvertTo-PublicPrArtifact $artifact))) {
      $errors.Add("$prefix contains non-public PR fields; sanitize before strict publication validation")
    }
    foreach ($field in @('blockers', 'workflow', 'summary', 'status', 'next_action', 'fork_pr', 'fork_branch', 'fork_issue')) {
      if ($artifact.PSObject.Properties[$field]) {
        $errors.Add("$prefix contains private PR operator field '$field'; run Sanitize-ActionData.ps1 before publication")
      }
    }
  }
  foreach ($action in @($artifact.actions)) {
    if ($action.type -eq 'hold' -or $action.label -match '(?i)^not now$') {
      $errors.Add("$prefix exposes a non-actionable hold/Not now action")
    }
    $allowedActionTypes = if ($artifact.kind -eq 'pr') {
      @('approve', 'post_review', 'request_changes', 'trigger_ci', 'merge_pr')
    } else {
      @('request_info', 'approve_design', 'open_upstream_pr', 'post_comment', 'reproduce')
    }
    if ($action.type -notin $allowedActionTypes) {
      $errors.Add("$prefix exposes unsupported $($artifact.kind) action '$($action.type)'")
    }
    if ($action.type -eq 'trigger_ci' -and
        [string]$action.comment.body -ne '/azp run') {
      $errors.Add("$prefix trigger_ci action must post exactly /azp run")
    }
    if ($action.type -eq 'reproduce') {
      if (-not $action.reproduce) {
        $errors.Add("$prefix reproduce action missing reproduce payload")
      }
      if (@($action.reproduce.steps).Count -eq 0) {
        $errors.Add("$prefix reproduce action missing reproduce.steps")
      }
    }
  }

  if ($artifact.kind -eq 'pr' -and $artifact.track -eq 'review') {
    Require-Text $artifact.head_sha 'head_sha' $prefix

    $proposedComments = @(
      $artifact.proposed_comments |
        Where-Object { [string]$_.disposition -notin @('posted', 'withdrawn') }
    )
    $inlineComments = @(
      $proposedComments |
        Where-Object {
          $_.kind -eq 'inline' -or
          $_.in_diff -eq $true
        }
    )
    $reviewActions = @(
      $artifact.actions |
        Where-Object { $_.type -in @('post_review', 'request_changes') }
    )
    if ($RequireFindingGrounding) {
      $groundedItems = @($proposedComments)
      foreach ($action in $reviewActions) {
        if (-not [string]::IsNullOrWhiteSpace([string]$action.review.body_prefix)) {
          $groundedItems += [pscustomobject]@{ id = "review-body:$($action.id)"; body = $action.review.body_prefix }
        }
      }
      $records = @($groundingRecords | Where-Object { $_.number -eq $artifact.number })
      if ($groundedItems.Count -gt 0 -and $records.Count -ne 1) {
        $errors.Add("$prefix requires exactly one private grounding record in -GroundingPath")
      } elseif ($groundedItems.Count -gt 0) {
        if ($RequireReviewQuality) {
          $qualityItems = @($proposedComments | ForEach-Object {
            [pscustomobject]@{
              id = $_.id; kind = $_.kind; body = $_.body; path = $_.path
              side = $_.side; line = $_.line; startLine = $_.start_line
              selectionGroup = $_.selection_group
            }
          })
          $qualityItems += @($groundedItems | Where-Object { $_.id -like 'review-body:*' })
          $receiptItemIdMap = @{}
          foreach ($context in @($qualityItems | Where-Object { $_.id -like 'review-body:*' })) {
            $receiptItemIdMap[[string]$context.id] = 'review-context'
          }
          foreach ($message in Test-ReviewQuality -Items $qualityItems `
            -Quality $records[0].reviewQuality -HeadSha $artifact.head_sha `
            -CheckSources -SourceRepository $SourceRepository -ReceiptItemIdMap $receiptItemIdMap) {
            $errors.Add("$prefix $message")
          }
        }
        foreach ($message in Test-FindingGrounding -Items $groundedItems `
          -Grounding $records[0].findingGrounding -HeadSha $artifact.head_sha `
          -CheckSources -SourceRepository $SourceRepository) {
          $errors.Add("$prefix $message")
        }
        foreach ($message in Test-InlineSuggestionTriage -Items $proposedComments `
          -Grounding $records[0].findingGrounding -CheckSources -SourceRepository $SourceRepository) {
          $errors.Add("$prefix $message")
        }
      }
    }
    if ($artifact.stage -eq 'review_ready' -and
        ($proposedComments.Count -gt 0 -or $reviewActions.Count -gt 0)) {
      $errors.Add("$prefix stage review_ready requires zero proposed comments and no post_review/request_changes action")
    }
    if ($artifact.stage -eq 'review_ready') {
      if ($RequireReviewQuality) {
        $approvalRecords = @($groundingRecords | Where-Object { $_.number -eq $artifact.number })
        if ($approvalRecords.Count -ne 1 -or $approvalRecords[0].reviewQuality.method -cne 'cloud') {
          $errors.Add("$prefix approval-ready output requires cloud evidence; local-only coverage cannot approve")
        } else {
          foreach ($message in Test-ReviewQuality -Items @() -Quality $approvalRecords[0].reviewQuality `
            -HeadSha $artifact.head_sha) { $errors.Add("$prefix $message") }
        }
      }
      if ([string]$artifact.validation.upstream_head.head_sha -ne [string]$artifact.head_sha -or
          [string]$artifact.validation.upstream_head.result -ne 'passed') {
        $errors.Add("$prefix stage review_ready requires passing validation of the exact upstream head")
      }
    }
    foreach ($comment in $proposedComments) {
      if ($comment.kind -notin @('inline', 'companion')) {
        $errors.Add("$prefix comment '$($comment.id)' must declare kind inline or companion")
        continue
      }
      if (($comment.kind -eq 'inline') -ne ($comment.in_diff -eq $true)) {
        $errors.Add("$prefix comment '$($comment.id)' kind and in_diff must agree")
      }
      if ($comment.kind -eq 'companion') {
        Require-Text $comment.out_of_diff_reason 'proposed_comments[].out_of_diff_reason' $prefix
        Require-Text $comment.body 'proposed_comments[].body' $prefix
        Test-CompanionCommentBody ([string]$comment.body) $prefix ([string]$comment.id)
        if (-not [string]::IsNullOrWhiteSpace([string]$comment.path) -or
            [int]$comment.line -gt 0 -or
            [int]$comment.start_line -gt 0) {
          $errors.Add("$prefix companion comment '$($comment.id)' cannot contain inline coordinates")
        }
      }
      $companionKeys = @{}
      foreach ($comment in @($proposedComments | Where-Object { $_.kind -eq 'companion' })) {
        $normalizedTitle = ([string]$comment.title).Trim().ToLowerInvariant()
        $normalizedBody = [regex]::Replace(([string]$comment.body).Trim().ToLowerInvariant(), '\s+', ' ')
        foreach ($key in @("title:$normalizedTitle", "body:$normalizedBody")) {
          if ($companionKeys.ContainsKey($key)) {
            $errors.Add("$prefix has duplicate companion findings '$($companionKeys[$key])' and '$($comment.id)'; consolidate overlapping author guidance")
          } else {
            $companionKeys[$key] = [string]$comment.id
          }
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
      if ($groupId -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,79}$' -or
          [string]::IsNullOrWhiteSpace($expectedTitle) -or
          $members.Count -lt 2 -or
          $expectedTotal -ne $members.Count) {
        $errors.Add("$prefix atomic selection group '$groupId' has invalid identity, title, or size")
      }
      $positions = @()
      foreach ($member in $members) {
        if ($member.kind -ne 'inline' -or
            [string]$member.body -notmatch '(?i)```suggestion' -or
            $member.selection_group.atomic -ne $true -or
            [string]$member.selection_group.title -ne $expectedTitle -or
            [int]$member.selection_group.total -ne $expectedTotal) {
          $errors.Add("$prefix atomic selection group '$groupId' must contain consistent apply-ready inline suggestions")
        }
        $positions += [int]$member.selection_group.position
      }
      if ((@($positions | Sort-Object -Unique) -join ',') -ne (@(1..$members.Count) -join ',')) {
        $errors.Add("$prefix atomic selection group '$groupId' positions must cover 1 through $($members.Count)")
      }
    }
    foreach ($comment in $inlineComments) {
      Require-Text $comment.path 'proposed_comments[].path' $prefix
      Require-Text $comment.body 'proposed_comments[].body' $prefix
      if ([int]$comment.line -lt 1) {
        $errors.Add("$prefix inline comment '$($comment.id)' has an invalid line")
      }
      if ($comment.side -and $comment.side -ne 'RIGHT') {
        $errors.Add("$prefix inline comment '$($comment.id)' must target side RIGHT")
      }
      $suggestionStarts = ([regex]::Matches([string]$comment.body, '(?i)```suggestion')).Count
      $validSuggestions = ([regex]::Matches([string]$comment.body, '(?s)```suggestion\s*\r?\n.+?\r?\n```')).Count
      if ($suggestionStarts -gt 0 -and
          ($suggestionStarts -ne 1 -or $validSuggestions -ne 1)) {
        $errors.Add("$prefix inline comment '$($comment.id)' has an invalid suggestion block")
      }
    }
    $validInlineSuggestions = @(
      $inlineComments |
        Where-Object {
          ([regex]::Matches([string]$_.body, '(?s)```suggestion\s*\r?\n.+?\r?\n```')).Count -eq 1
        }
    )
    if ($validInlineSuggestions.Count -gt 0) {
      $expectedCommentIds = @($validInlineSuggestions | ForEach-Object {
        [string]$_.id
      } | Sort-Object -Unique)
      $appliedCommentIds = @($artifact.validation.suggestion_patch.applied_comment_ids |
        ForEach-Object { [string]$_ } | Sort-Object -Unique)
      if ([string]$artifact.validation.suggestion_patch.head_sha -ne [string]$artifact.head_sha -or
          [string]$artifact.validation.suggestion_patch.result -ne 'passed' -or
          $artifact.validation.suggestion_patch.minimal_ranges_reviewed -ne $true -or
          ($expectedCommentIds -join "`n") -cne ($appliedCommentIds -join "`n")) {
        $errors.Add("$prefix apply-ready suggestions require passing exact-patch validation for every suggestion comment")
      }
      $checkedCommentIds = @($artifact.validation.line_ending_safety.checked_comment_ids |
        ForEach-Object { [string]$_ } | Sort-Object -Unique)
      $expectedPaths = @($validInlineSuggestions | ForEach-Object {
        [string]$_.path
      } | Sort-Object -Unique)
      $fileResults = @($artifact.validation.line_ending_safety.files)
      $checkedPaths = @($fileResults | ForEach-Object {
        [string]$_.path
      } | Sort-Object -Unique)
      if ([string]$artifact.validation.line_ending_safety.head_sha -ne [string]$artifact.head_sha -or
          [string]$artifact.validation.line_ending_safety.result -ne 'passed' -or
          ($expectedCommentIds -join "`n") -cne ($checkedCommentIds -join "`n") -or
          ($expectedPaths -join "`n") -cne ($checkedPaths -join "`n") -or
          @($fileResults | Where-Object {
            [string]$_.result -ne 'passed' -or
            [string]$_.line_endings -notin @('lf', 'crlf', 'cr', 'none')
          }).Count -gt 0) {
        $errors.Add("$prefix apply-ready suggestions require passing raw-blob line-ending validation for every suggestion target")
      }
    }
    foreach ($comment in $proposedComments | Where-Object { $null -ne $_.confidence }) {
      $confidenceScore = 0
      if (-not [int]::TryParse([string]$comment.confidence.score, [ref]$confidenceScore) -or
          $confidenceScore -lt 50 -or $confidenceScore -gt 100) {
        $errors.Add("$prefix comment '$($comment.id)' confidence.score must be an integer from 50 to 100")
      }
      Require-Text $comment.confidence.rationale 'proposed_comments[].confidence.rationale' $prefix
    }

    $reviewAction = $reviewActions | Select-Object -First 1
    if ($reviewAction.type -eq 'post_review' -and
        $reviewAction.review.event -and
        $reviewAction.review.event -ne 'COMMENT') {
      $errors.Add("$prefix post_review action must use review event COMMENT")
    }
    if ($reviewAction -and $proposedComments.Count -gt 0 -and
        $inlineComments.Count -eq $proposedComments.Count -and
        -not [string]::IsNullOrWhiteSpace([string]$reviewAction.review.body_prefix)) {
      $errors.Add("$prefix inline-only post_review action must omit review.body_prefix")
    }
    if ($reviewAction -and $proposedComments.Count -gt 0 -and $inlineComments.Count -eq 0) {
      $presentationText = "$($reviewAction.label) $($reviewAction.note)"
      if ($presentationText -notmatch '(?i)general|no inline|separate|conversation') {
        $errors.Add("$prefix companion-only review action must disclose that it posts separate general PR comments")
      }
    }
    foreach ($action in $reviewActions) {
      $presentationText = "$($action.label) $($action.note)"
      if ($presentationText -match '(?i)inline suggestion' -and
          $validInlineSuggestions.Count -eq 0) {
        $errors.Add("$prefix action '$($action.type)' claims inline suggestions but proposed_comments has no valid inline suggestion")
      }
    }
  }

  if ($artifact.kind -ne 'issue') {
    continue
  }

  $issueAction = @($artifact.actions | Where-Object {
    $_.type -in @('request_info', 'approve_design', 'open_upstream_pr', 'post_comment', 'reproduce')
  }) | Select-Object -First 1
  $allowsNoAction = $artifact.judgment.status -in @(
    'duplicate_or_handled',
    'not_actionable'
  ) -or $artifact.stage -eq 'design_in_progress'
  if (-not $issueAction -and -not $artifact.pending_author -and -not $allowsNoAction) {
    $errors.Add("$prefix issue artifact has no meaningful maintainer action")
  }

  if (-not $artifact.judgment) {
    $errors.Add("$prefix missing judgment")
  } else {
    if ($artifact.judgment.status -notin $allowedJudgments) {
      $errors.Add("$prefix has invalid judgment.status '$($artifact.judgment.status)'")
    }
    Require-Text $artifact.judgment.rationale 'judgment.rationale' $prefix
    Require-Text $artifact.judgment.recommended_action 'judgment.recommended_action' $prefix
    if (@($artifact.judgment.evidence).Count -eq 0) {
      $errors.Add("$prefix missing judgment.evidence")
    }
  }

  if ([int]$artifact.schemaVersion -lt 5) {
    $errors.Add("$prefix open bug artifact must use schemaVersion 5")
  } else {
    if (-not $artifact.fix_assessment) {
      $errors.Add("$prefix missing fix_assessment")
    } else {
      $fixStatus = [string]$artifact.fix_assessment.status
      if ($fixStatus -notin @('proposed', 'existing_fix', 'not_applicable')) {
        $errors.Add("$prefix has invalid fix_assessment.status '$fixStatus'")
      }
      Require-Text $artifact.fix_assessment.rationale 'fix_assessment.rationale' $prefix

      $proposedFixes = @($artifact.proposed_fixes | Where-Object { $null -ne $_ })
      if ($fixStatus -eq 'proposed' -and $proposedFixes.Count -eq 0) {
        $errors.Add("$prefix fix_assessment.status proposed requires proposed_fixes")
      }
      if ($fixStatus -eq 'existing_fix' -and
          @($artifact.fix_assessment.existing_fix_urls | Where-Object {
            -not [string]::IsNullOrWhiteSpace([string]$_)
          }).Count -eq 0) {
        $errors.Add("$prefix fix_assessment.status existing_fix requires existing_fix_urls")
      }
      if ($fixStatus -ne 'proposed' -and $proposedFixes.Count -gt 0) {
        $errors.Add("$prefix proposed_fixes are only valid when fix_assessment.status is proposed")
      }

      foreach ($fix in $proposedFixes) {
        Require-Text $fix.title 'proposed_fixes[].title' $prefix
        Require-Text $fix.root_cause 'proposed_fixes[].root_cause' $prefix
        if (@($fix.plan | Where-Object {
          -not [string]::IsNullOrWhiteSpace([string]$_)
        }).Count -eq 0) {
          $errors.Add("$prefix proposed_fixes[].plan must contain at least one step")
        }
        if (@($fix.verification | Where-Object {
          -not [string]::IsNullOrWhiteSpace([string]$_)
        }).Count -eq 0) {
          $errors.Add("$prefix proposed_fixes[].verification must contain at least one check")
        }
        Test-FixConfidence $fix.confidence $prefix
      }
    }
  }

  $requestInfoAction = @($artifact.actions | Where-Object {
    $_.type -eq 'request_info'
  }) | Select-Object -First 1
  $approveDesignAction = @($artifact.actions | Where-Object {
    $_.type -eq 'approve_design'
  }) | Select-Object -First 1
  if ($fixStatus -eq 'proposed') {
    if (-not $approveDesignAction) {
      $errors.Add("$prefix proposed fix requires an approve_design action")
    }

    $nonGreenFixes = @($proposedFixes | Where-Object {
      [string]$_.confidence.level -in @('yellow', 'red')
    })
    $reproduceAction = @($artifact.actions | Where-Object {
      $_.type -eq 'reproduce'
    }) | Select-Object -First 1
    if ($nonGreenFixes.Count -gt 0 -and
        -not $requestInfoAction -and
        -not $reproduceAction) {
      $errors.Add("$prefix yellow/red proposed fix requires request_info or reproduce")
    }
    if ($nonGreenFixes.Count -gt 0 -and $requestInfoAction -and
        @($artifact.issue_context.information_gaps).Count -eq 0) {
      $errors.Add("$prefix request_info action requires issue_context.information_gaps")
    }
  }

  $requiresIssueContext = $RequireIssueContext -or [int]$artifact.schemaVersion -ge 4
  if ($requiresIssueContext -and $issueAction) {
    if (-not $artifact.issue_context) {
      $errors.Add("$prefix missing issue_context for an actionable issue")
    } else {
      Require-Text $artifact.issue_context.summary 'issue_context.summary' $prefix
      Require-Text $artifact.issue_context.analysis 'issue_context.analysis' $prefix
      if (@($artifact.issue_context.known_information).Count -eq 0) {
        $errors.Add("$prefix missing issue_context.known_information")
      }
      if (-not $artifact.issue_context.PSObject.Properties['inferences']) {
        $errors.Add("$prefix missing issue_context.inferences")
      }
      if (@($artifact.issue_context.initial_investigation).Count -eq 0) {
        $errors.Add("$prefix missing issue_context.initial_investigation")
      }
    }
  }

  if ($requestInfoAction -and $requiresIssueContext) {
    $commentBody = [string]$requestInfoAction.comment.body
    Require-Text $commentBody 'request_info comment.body' $prefix
    if ($commentBody.Trim().Length -lt 160) {
      $errors.Add("$prefix request_info comment is too generic; acknowledge current evidence, explain the gap, and ask for exact information")
    }

    $informationGaps = @($artifact.issue_context.information_gaps)
    if ($informationGaps.Count -eq 0) {
      $errors.Add("$prefix request_info action requires issue_context.information_gaps")
    }
    Test-ClearRequestInfo $requestInfoAction $informationGaps $prefix
    $allowedEvidenceTypes = @(
      'bugreport_zip',
      'repro_steps',
      'screenshot_image',
      'gif_video',
      'sample_file',
      'event_viewer',
      'crash_dump',
      'module_trace',
      'installer_log',
      'powertoys_version',
      'windows_version',
      'install_scope',
      'settings_permissions',
      'configuration_export',
      'keyboard_layout',
      'monitor_topology',
      'other_software',
      'behavior_confirmation'
    )
    foreach ($gap in $informationGaps) {
      if ([string]$gap.evidence_type -notin $allowedEvidenceTypes) {
        $errors.Add("$prefix issue_context.information_gaps[].evidence_type is missing or unsupported")
      }
      Require-Text $gap.information 'issue_context.information_gaps[].information' $prefix
      Require-Text $gap.why_needed 'issue_context.information_gaps[].why_needed' $prefix
      Require-Text $gap.how_to_collect 'issue_context.information_gaps[].how_to_collect' $prefix
      if ([string]$gap.evidence_type -eq 'bugreport_zip' -and
          ([string]$gap.how_to_collect -notmatch '(?i)/bugreport' -or
           $commentBody -notmatch '(?i)/bugreport')) {
        $errors.Add("$prefix bugreport_zip evidence must instruct the reporter to comment /bugreport")
      }
    }
  }

  $requiresDesign = $RequireDetailedDesign -and (
    $artifact.design -or
    $artifact.stage -in @('awaiting_design_approval', 'design_approved', 'pr_open_fork', 'awaiting_pr_approval')
  )
  if (-not $requiresDesign) {
    continue
  }

  if (-not $artifact.design) {
    $errors.Add("$prefix is at a design stage but has no design")
    continue
  }

  Require-Text $artifact.design.root_cause 'design.root_cause' $prefix
  if (@($artifact.design.evidence).Count -eq 0) {
    $errors.Add("$prefix missing design.evidence")
  }
  if (@($artifact.design.affected_files).Count -eq 0) {
    $errors.Add("$prefix missing design.affected_files")
  }
  foreach ($file in @($artifact.design.affected_files)) {
    Require-Text $file.path 'design.affected_files[].path' $prefix
    Require-Text $file.purpose 'design.affected_files[].purpose' $prefix
    if (@($file.symbols).Count -eq 0) {
      $errors.Add("$prefix affected file '$($file.path)' has no symbols")
    }
  }

  $steps = @($artifact.design.implementation_steps)
  if ($steps.Count -eq 0) {
    $errors.Add("$prefix missing design.implementation_steps")
  }
  foreach ($step in $steps) {
    Require-Text $step.file 'design.implementation_steps[].file' $prefix
    if (@($step.symbols).Count -eq 0) {
      $errors.Add("$prefix implementation step $($step.order) has no symbols")
    }
    Require-Text $step.current_behavior 'design.implementation_steps[].current_behavior' $prefix
    Require-Text $step.change 'design.implementation_steps[].change' $prefix
    Require-Text $step.code_block 'design.implementation_steps[].code_block' $prefix
    if (@($step.tests).Count -eq 0) {
      $errors.Add("$prefix implementation step $($step.order) has no tests")
    }
  }

  if (@($artifact.design.verify).Count -eq 0) {
    $errors.Add("$prefix missing design.verify")
  }
  if (@($artifact.design.risks).Count -eq 0) {
    $errors.Add("$prefix missing design.risks")
  }
  if (@($artifact.design.alternatives).Count -eq 0) {
    $errors.Add("$prefix missing design.alternatives")
  }
}

if ($errors.Count -gt 0) {
  $errors | ForEach-Object { Write-Error $_ -ErrorAction Continue }
  throw "Dashboard artifact validation failed with $($errors.Count) error(s)."
}

Write-Host "Validated $(@($paths).Count) dashboard artifact(s)."
if ($OutputReceiptPath) {
  foreach ($path in @($paths)) {
    $current = Get-Content -LiteralPath $path.FullName -Raw | ConvertFrom-Json -DateKind String
    $record = @($validatedReceiptRecords | Where-Object { $_.number -eq $current.number })
    if ($record.Count -ne 1 -or (Get-ArtifactContentDigest $current) -cne $record[0].content_sha256) {
      throw 'An artifact changed during validation; no publication receipt was issued.'
    }
  }
  $receipt = [ordered]@{
    schemaVersion = 1
    validator = 'Test-DashboardArtifacts.ps1'
    finding_grounding_required = $true
    review_quality_required = [bool]$RequireReviewQuality
    artifacts = $validatedReceiptRecords.ToArray()
  }
  [IO.File]::WriteAllText([IO.Path]::GetFullPath($OutputReceiptPath),
    ($receipt | ConvertTo-Json -Depth 10), [Text.UTF8Encoding]::new($false))
}
