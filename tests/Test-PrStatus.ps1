$ErrorActionPreference = 'Stop'
$repository = Split-Path -Parent $PSScriptRoot
. (Join-Path $repository 'Emit.PrStatus.ps1')
$root = Join-Path $repository ('.pr-status-tests-' + [guid]::NewGuid().ToString('N'))
$script:assertions = 0
function Assert-True([bool]$Condition, [string]$Message) {
  $script:assertions++
  if (-not $Condition) { throw "Assertion failed: $Message" }
}
function Copy-Json($Value) {
  ConvertTo-Json -InputObject $Value -Depth 60 | ConvertFrom-Json -DateKind String
}
function New-Pr([int]$Number) {
  [pscustomobject]@{
    number=$Number;url="https://github.com/microsoft/PowerToys/pull/$Number";title="Live PR $Number"
    state='OPEN';isDraft=$false;headRefOid=('a' * 40);author=[pscustomobject]@{login='contributor'}
    authorAssociation='CONTRIBUTOR';createdAt='2026-11-01T00:00:00Z';updatedAt='2026-11-30T00:00:00Z'
    labels=[pscustomobject]@{nodes=@([pscustomobject]@{name='Product-FancyZones'});pageInfo=[pscustomobject]@{hasNextPage=$false}}
    assignees=[pscustomobject]@{nodes=@([pscustomobject]@{login='maintainer'});pageInfo=[pscustomobject]@{hasNextPage=$false}}
    comments=[pscustomobject]@{totalCount=4};reviewDecision='REVIEW_REQUIRED';mergeStateStatus='BLOCKED'
  }
}
function Read-Index {
  Get-Content (Join-Path $root 'data\index.json') -Raw | ConvertFrom-Json -DateKind String
}
function Get-Hashes {
  $hashes = @{}
  foreach ($file in Get-ChildItem (Join-Path $root 'data') -Recurse -File) {
    $hashes[$file.FullName] = (Get-FileHash -LiteralPath $file.FullName).Hash
  }
  return $hashes
}
function Assert-Unchanged($Hashes) {
  foreach ($path in $Hashes.Keys) {
    Assert-True ((Get-FileHash -LiteralPath $path).Hash -ceq $Hashes[$path]) "preserved $path"
  }
}
function Assert-Failure($Snapshot, [string]$Pattern) {
  $hashes = Get-Hashes
  $message = ''
  try { Invoke-PrStatusGeneration -Dashboard $root -Snapshot $Snapshot | Out-Null } catch { $message=$_.Exception.Message }
  Assert-True ($message -match $Pattern) "expected '$Pattern', received '$message'"
  Assert-Unchanged $hashes
}
function New-Page($Nodes, [int]$Total, [bool]$More, $Cursor) {
  [pscustomobject]@{data=[pscustomobject]@{repository=[pscustomobject]@{
    nameWithOwner='microsoft/PowerToys'
    pullRequests=[pscustomobject]@{totalCount=$Total;nodes=@($Nodes);pageInfo=[pscustomobject]@{hasNextPage=$More;endCursor=$Cursor}}
  }}}
}
function gh {
  $global:LASTEXITCODE = 0
  $page = $script:pages[$script:pageIndex++]
  $page | ConvertTo-Json -Depth 60
}
try {
  New-Item -ItemType Directory -Path (Join-Path $root 'data\items') -Force | Out-Null
  $review = [pscustomobject]@{
    number=100;kind='pr';stage='draft';track='review';pending_author=$false;owes='us'
    has_artifact=$true;proposed_open=1;primary_action=[pscustomobject]@{type='post_review';label='Review'}
    updated_at='2026-11-29T00:00:00Z';ci_state='passed';custom='retain'
    review_decision='CHANGES_REQUESTED';merge_state='DIRTY'
  }
  $issue = [pscustomobject]@{
    number=900;kind='issue';stage='design_ready';has_artifact=$true;is_community=$true
    custom=[pscustomobject]@{timestamp='2026-01-02T00:00:00+00:00'}
  }
  $index = [pscustomobject]@{
    upstream='microsoft/PowerToys';maintainer='maintainer';generated_at='2026-11-21T00:00:00Z'
    impact=[pscustomobject]@{as_of='2026-11-21T00:00:00Z';comments_drafted=7}
    artifact_numbers=@(100,101,900)
    items=@($review,[pscustomobject]@{number=101;kind='pr';has_artifact=$true},$issue)
    counts=[pscustomobject]@{open_prs=2;open_issues=1;community=1;artifacts=3}
  }
  $files = ConvertTo-BoardIndexFiles $index -Depth 60
  [IO.File]::WriteAllText((Join-Path $root 'data\index.json'), $files.json)
  [IO.File]::WriteAllText((Join-Path $root 'data\index.js'), $files.javascript)
  foreach ($number in @(100,101,900)) {
    [IO.File]::WriteAllBytes((Join-Path $root "data\items\$number.json"), [byte[]]@(0,255,13,10,5))
  }
  $assessment = Get-Content -LiteralPath (Join-Path $repository '.github\skills\powertoys-pr-review\assets\readiness-preflight.example.json') -Raw |
    ConvertFrom-Json -DateKind String
  $assessment.source_updated_at = '2026-11-30T00:00:00Z'
  $assessment | Add-Member decision (Get-PrReadinessDecision $assessment)
  $assessment = ConvertTo-PublicPrAssessment $assessment -Number 100
  $assessmentDirectory = Join-Path $root 'data\assessments'
  New-Item -ItemType Directory -Path $assessmentDirectory | Out-Null
  $assessment | ConvertTo-Json -Depth 60 | Set-Content -LiteralPath (Join-Path $assessmentDirectory '100.json')
  $assessmentHash = (Get-FileHash -LiteralPath (Join-Path $assessmentDirectory '100.json')).Hash
  $artifacts = @{}
  foreach ($path in (Get-ChildItem (Join-Path $root 'data\items')).FullName) { $artifacts[$path]=(Get-FileHash $path).Hash }
  $draft = New-Pr 200; $draft.isDraft=$true
  $cmdpal = New-Pr 201; $cmdpal.labels.nodes[0].name='Product-Command Palette'
  $snapshot = [pscustomobject]@{
    upstream='microsoft/PowerToys';complete=$true;total_count=3;captured_at='2026-12-01T00:00:00Z'
    items=@((New-Pr 100),$draft,$cmdpal)
  }
  $hashes = Get-Hashes
  $dry = Invoke-PrStatusGeneration -Dashboard $root -Snapshot $snapshot -ValidateOnly
  Assert-True ($dry.changed -and $dry.validated_only -and $dry.changed_files.Count -eq 0) 'preflight detects lifecycle changes without writes'
  Assert-Unchanged $hashes
  $result = Invoke-PrStatusGeneration -Dashboard $root -Snapshot $snapshot
  $after = Read-Index
  Assert-True ($result.changed_files.Count -eq 2 -and ($result.removed_numbers -join ',') -eq '101') 'closed PR removed from both active indexes only'
  Assert-True (($result.inserted_numbers -join ',') -eq '201,200') 'all new PRs included, including CmdPal and drafts'
  Assert-True ($after.items.Count -eq 4 -and ($after.artifact_numbers -join ',') -eq '100,900') 'closed artifacts leave active manifest, not the historical files'
  Assert-True ($after.counts.open_prs -eq 3 -and $after.counts.open_issues -eq 1 -and $after.counts.artifacts -eq 2) 'inventory and manifest counts agree'
  $row = $after.items | Where-Object number -eq 100
  Assert-True ($row.assessment.decision -eq 'awaiting_review' -and $after.counts.assessments -eq 1 -and
    $after.assessment_numbers[0] -eq 100) 'status reads independent preflight despite unreadable review bytes'
  Assert-True ((Get-FileHash -LiteralPath (Join-Path $assessmentDirectory '100.json')).Hash -ceq $assessmentHash) 'status preserves sidecar bytes'
  Assert-True ($row.title -eq 'Live PR 100' -and $row.comments -eq 4 -and $row.state -eq 'open') 'surviving PR display metadata refreshed'
  Assert-True ($row.stage -eq 'draft' -and $row.proposed_open -eq 1 -and $row.primary_action.type -eq 'post_review' -and $row.custom -eq 'retain' -and $row.ci_state -eq 'passed' -and $row.review_decision -eq 'CHANGES_REQUESTED' -and $row.merge_state -eq 'DIRTY') 'review fields and unqueried readiness snapshots preserved'
  foreach ($number in @(200,201)) {
    $row = $after.items | Where-Object number -eq $number
    Assert-True (-not $row.has_artifact -and -not $row.primary_action -and -not $row.stage -and $row.proposed_open -eq 0) 'new PR never receives invented review readiness'
  }
  Assert-True (($after.items|Where-Object number -eq 200).is_draft -and ($after.items|Where-Object number -eq 201).is_cmdpal) 'draft and CmdPal classification preserved'
  Assert-True ((Get-ArtifactContentDigest ($after.items|Where-Object number -eq 900)) -ceq (Get-ArtifactContentDigest $issue)) 'issue row untouched'
  Assert-True ($after.generated_at -ceq $index.generated_at -and (Get-ArtifactContentDigest $after.impact) -ceq (Get-ArtifactContentDigest $index.impact)) 'no false issue, impact, or review freshness'
  Assert-True ($after.pr_inventory_updated_at -ceq $snapshot.captured_at) 'PR inventory has its own freshness timestamp'
  Assert-Unchanged $artifacts
  $hashes = Get-Hashes
  $snapshot.captured_at='2026-12-01T00:01:00Z'
  $repeat = Invoke-PrStatusGeneration -Dashboard $root -Snapshot $snapshot
  Assert-True (-not $repeat.changed -and $repeat.changed_files.Count -eq 0) 'timestamp-only repeat is a byte-preserving no-op'
  Assert-Unchanged $hashes
  $snapshot.items[0].comments.totalCount=5
  $snapshot.items[0].updatedAt='2026-12-01T00:00:30Z'
  $metadata = Invoke-PrStatusGeneration -Dashboard $root -Snapshot $snapshot
  Assert-True ((Read-Index).items[0].assessment.decision -eq 'needs_revalidation') 'live context refresh invalidates only the assessment summary'
  Assert-True ($metadata.changed -and (Read-Index).items[0].comments -eq 5) 'metadata-only change writes even without insertion/removal'
  $js = Get-Content (Join-Path $root 'data\index.js') -Raw
  $jsIndex = ($js -replace '^window\.BOARD_INDEX = ', '' -replace ';$', '') | ConvertFrom-Json -DateKind String
  Assert-True ((Get-ArtifactContentDigest $jsIndex) -ceq (Get-ArtifactContentDigest (Read-Index))) 'JSON and JavaScript indexes agree'
  foreach ($case in @('incomplete','wrong-total','duplicate','closed','partial-labels','stale-snapshot','stale-pr')) {
    $bad = Copy-Json $snapshot
    switch ($case) {
      'incomplete' {$bad.complete=$false}
      'wrong-total' {$bad.total_count=2}
      'duplicate' {$bad.items[2]=$bad.items[1]}
      'closed' {$bad.items[0].state='MERGED'}
      'partial-labels' {$bad.items[0].labels.pageInfo.hasNextPage=$true}
      'stale-snapshot' {$bad.captured_at='2026-11-29T00:00:00Z'}
      'stale-pr' {$bad.items[0].updatedAt='2026-11-29T00:00:00Z'}
    }
    Assert-Failure $bad 'requires|requires a|requires an|Duplicate|Pinned inventory|complete|newer|fresh'
  }
  $lockPath = Join-Path $root '.scoped-generation.lock'
  [IO.File]::WriteAllText($lockPath, 'other publisher')
  try { Assert-Failure $snapshot 'already exists' } finally { Remove-Item -LiteralPath $lockPath }
  $script:pages=@((New-Page @((New-Pr 100)) 3 $true 'next'),(New-Page @($draft,$cmdpal) 3 $false $null))
  $script:pageIndex=0
  $collected = Get-OpenPrStatusSnapshot
  Assert-True ($collected.complete -and $collected.items.Count -eq 3 -and $script:pageIndex -eq 2) 'collector follows all pages and verifies total'
  foreach ($case in @('changed-total','duplicate-page','truncated','no-cursor','graphql-error')) {
    $script:pages=@((New-Page @((New-Pr 100)) 3 $true 'next'),(New-Page @($draft,$cmdpal) 3 $false $null))
    switch ($case) {
      'changed-total' {$script:pages[1].data.repository.pullRequests.totalCount=4}
      'duplicate-page' {$script:pages[1].data.repository.pullRequests.nodes[0]=New-Pr 100}
      'truncated' {$script:pages[1].data.repository.pullRequests.nodes=@($draft)}
      'no-cursor' {$script:pages[0].data.repository.pullRequests.pageInfo.endCursor=$null}
      'graphql-error' {$script:pages[0]|Add-Member -NotePropertyName errors -NotePropertyValue @('rate limited')}
    }
    $script:pageIndex=0;$message=''
    try { Get-OpenPrStatusSnapshot | Out-Null } catch { $message=$_.Exception.Message }
    Assert-True ($message -match 'changed|Duplicate|totalCount|advance|incomplete') "collector rejects $case"
  }
  $empty = [pscustomobject]@{upstream='microsoft/PowerToys';complete=$true;total_count=0;captured_at='2026-12-01T00:02:00Z';items=@()}
  Invoke-PrStatusGeneration -Dashboard $root -Snapshot $empty | Out-Null
  Assert-True ((Read-Index).items.Count -eq 1 -and ((Read-Index).artifact_numbers -join ',') -eq '900') 'a proven empty inventory removes all PRs but preserves issues'
  $reopened = Copy-Json $empty;$reopened.total_count=1;$reopened.items=@((New-Pr 100))
  Invoke-PrStatusGeneration -Dashboard $root -Snapshot $reopened | Out-Null
  Assert-True (-not ((Read-Index).items|Where-Object number -eq 100).has_artifact) 'reopened PR is neutral rather than reviving an obsolete reviewed action'
  Assert-Unchanged $artifacts
  Assert-True (-not (Test-Path $lockPath)) 'shared publication lock released'
  Write-Host "PR status tests passed ($script:assertions assertions)."
} finally {
  Remove-Item -LiteralPath $root -Recurse -Force
}
