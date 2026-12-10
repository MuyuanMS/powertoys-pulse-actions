#requires -Version 7.5
. (Join-Path $PSScriptRoot 'Emit.PrInventory.ps1')

function Get-OpenPrStatusSnapshot {
  $query = @'
query($cursor:String) {
  repository(owner:"microsoft",name:"PowerToys") {
    nameWithOwner
    pullRequests(first:50,after:$cursor,states:OPEN,orderBy:{field:CREATED_AT,direction:DESC}) {
      totalCount
      pageInfo { hasNextPage endCursor }
      nodes {
        number url title state isDraft headRefOid createdAt updatedAt authorAssociation
        author { login }
        comments { totalCount }
        labels(first:100) { nodes { name } pageInfo { hasNextPage } }
        assignees(first:100) { nodes { login } pageInfo { hasNextPage } }
      }
    }
  }
}
'@
  $records = [Collections.Generic.List[object]]::new()
  $cursors = [Collections.Generic.HashSet[string]]::new()
  $numbers = [Collections.Generic.HashSet[int]]::new()
  $cursor = $null
  $total = $null
  do {
    $arguments = @('api', 'graphql', '-f', "query=$query")
    if ($cursor) { $arguments += @('-f', "cursor=$cursor") }
    $raw = & gh @arguments
    if ($LASTEXITCODE -ne 0) { throw 'GitHub open-PR status query failed; inventory was not changed.' }
    $response = ($raw -join "`n") | ConvertFrom-Json -DateKind String
    $repository = $response.data.repository
    $page = $repository.pullRequests
    $count = 0
    if ($response.errors -or $repository.nameWithOwner -ine 'microsoft/PowerToys' -or
        $page.nodes -isnot [Array] -or $page.pageInfo.hasNextPage -isnot [bool] -or
        -not [int]::TryParse([string]$page.totalCount, [ref]$count) -or $count -lt 0) {
      throw 'GitHub returned an incomplete open-PR page; inventory was not changed.'
    }
    if ($null -eq $total) { $total = $count }
    if ($total -ne $count) { throw 'The open-PR count changed during pagination; retry a fresh snapshot.' }
    foreach ($record in $page.nodes) {
      if (-not $numbers.Add([int]$record.number)) { throw 'Duplicate PR across pages; retry a fresh snapshot.' }
      $records.Add($record)
    }
    $cursor = $page.pageInfo.endCursor
    if ($page.pageInfo.hasNextPage -and
        ([string]::IsNullOrWhiteSpace($cursor) -or -not $cursors.Add($cursor) -or $page.nodes.Count -eq 0)) {
      throw 'GitHub open-PR pagination did not advance; inventory was not changed.'
    }
  } while ($page.pageInfo.hasNextPage)
  if ($records.Count -ne $total) { throw 'Open-PR snapshot does not match totalCount; inventory was not changed.' }
  return [pscustomobject]@{
    upstream='microsoft/PowerToys'; complete=$true; total_count=$total
    captured_at=[datetimeoffset]::UtcNow.ToString('o'); items=$records.ToArray()
  }
}

function Invoke-PrStatusGeneration {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string]$Dashboard,
    [Parameter(Mandatory)]$Snapshot,
    [switch]$ValidateOnly
  )
  $ErrorActionPreference = 'Stop'
  $total = 0
  $captured = [datetimeoffset]::MinValue
  if ($Snapshot.upstream -cne 'microsoft/PowerToys' -or $Snapshot.complete -isnot [bool] -or
      -not $Snapshot.complete -or $Snapshot.items -isnot [Array] -or
      -not [int]::TryParse([string]$Snapshot.total_count, [ref]$total) -or $total -lt 0 -or
      $Snapshot.items.Count -ne $total -or
      $Snapshot.captured_at -isnot [string] -or
      $Snapshot.captured_at -notmatch '^\d{4}-\d{2}-\d{2}T.+(?:Z|[+-]\d{2}:\d{2})$' -or
      -not [datetimeoffset]::TryParse($Snapshot.captured_at, [ref]$captured)) {
    throw 'Status refresh requires a complete, timestamped, all-open-PR snapshot with matching total_count.'
  }
  $Dashboard = (Resolve-Path -LiteralPath $Dashboard).Path
  $paths = @((Join-Path $Dashboard 'data\index.json'), (Join-Path $Dashboard 'data\index.js'))
  $originals = @{}
  foreach ($path in $paths) { $originals[$path] = [IO.File]::ReadAllBytes($path) }
  $index = [Text.Encoding]::UTF8.GetString($originals[$paths[0]]).TrimStart([char]0xfeff) | ConvertFrom-Json -DateKind String
  $js = [Text.Encoding]::UTF8.GetString($originals[$paths[1]]).TrimStart([char]0xfeff)
  if ($js -notmatch '(?s)^\s*window\.BOARD_INDEX\s*=\s*(.*?);\s*$' -or
      (Get-ArtifactContentDigest ($Matches[1] | ConvertFrom-Json -DateKind String)) -cne (Get-ArtifactContentDigest $index)) {
    throw 'Existing index.json and index.js disagree; inventory was not changed.'
  }
  if ($index.items -isnot [Array] -or $index.artifact_numbers -isnot [Array] -or
      $index.upstream -cne 'microsoft/PowerToys' -or [string]::IsNullOrWhiteSpace([string]$index.maintainer)) {
    throw 'Status refresh requires the existing canonical manifest and maintainer.'
  }
  if ($index.pr_inventory_updated_at -and $captured -lt [datetimeoffset]$index.pr_inventory_updated_at) {
    throw 'The PR inventory already has a newer snapshot; fetch fresh metadata.'
  }
  $live = @{}
  foreach ($record in $Snapshot.items) {
    $item = Convert-PinnedPrInventoryItem $record $index.maintainer -AllowDraftAndCmdPal
    if ($live.ContainsKey($item.number)) { throw 'Duplicate PR in status snapshot.' }
    if ([datetimeoffset]$item.updated_at -gt $captured) { throw 'Snapshot capture precedes a PR update.' }
    $live[$item.number] = $item
  }
  $seen = [Collections.Generic.HashSet[int]]::new()
  foreach ($row in $index.items) {
    if ($row.kind -notin @('pr','issue') -or [int]$row.number -le 0 -or -not $seen.Add([int]$row.number)) {
      throw 'Existing inventory has invalid or duplicate items.'
    }
    if ($row.kind -eq 'issue' -and $live.ContainsKey([int]$row.number)) { throw 'Live PR conflicts with an existing issue.' }
  }
  $manifest = [Collections.Generic.HashSet[int]]::new()
  foreach ($number in $index.artifact_numbers) {
    if (-not $seen.Contains([int]$number) -or -not $manifest.Add([int]$number)) {
      throw 'Existing artifact manifest contains missing or duplicate inventory entries.'
    }
  }
  $before = Get-ArtifactContentDigest $index
  $rows = [Collections.Generic.List[object]]::new()
  $removed = [Collections.Generic.List[int]]::new()
  $added = [Collections.Generic.List[int]]::new()
  $displayFields = @('id','kind','number','url','title','author','state','is_draft','is_community',
    'mine','is_cmdpal','labels','assignees','created_at','updated_at','comments')
  foreach ($row in $index.items) {
    if ($row.kind -eq 'pr') {
      if (-not $live.ContainsKey([int]$row.number)) { $removed.Add([int]$row.number); continue }
      $item = $live[[int]$row.number]
      if ($row.updated_at -and [datetimeoffset]$row.updated_at -gt [datetimeoffset]$item.updated_at) {
        throw "PR $($row.number) has newer indexed activity; fetch a fresh snapshot."
      }
      foreach ($field in $displayFields) {
        $row | Add-Member -NotePropertyName $field -NotePropertyValue $item.$field -Force
      }
    }
    $rows.Add($row)
  }
  foreach ($number in @($live.Keys | Sort-Object -Descending)) {
    if ($seen.Contains($number)) { continue }
    $item = $live[$number]
    $rows.Add((New-BoardIndexEntry -Item $item -Track $null -Stage $null -Owes 'us' `
      -PendingAuthor $false -HasArtifact $false -AgentStatus 'none' -ProposedOpen 0))
    $added.Add($number)
  }
  $index.items = $rows.ToArray()
  $index.artifact_numbers = @($index.artifact_numbers | Where-Object { [int]$_ -notin $removed })
  $counts = Get-BoardIndexCounts -Items $index.items -ArtifactCount $index.artifact_numbers.Count
  foreach ($name in $counts.Keys) {
    $index.counts | Add-Member -NotePropertyName $name -NotePropertyValue $counts[$name] -Force
  }
  Update-PrAssessmentIndex -Index $index -DataPath (Join-Path $Dashboard 'data')
  # Normalize projected PowerShell values before comparing the serialized feed.
  $index = $index | ConvertTo-Json -Depth 60 | ConvertFrom-Json -DateKind String
  $changed = $before -cne (Get-ArtifactContentDigest $index)
  $lock = $null
  $lockPath = Join-Path $Dashboard '.scoped-generation.lock'
  $written = [Collections.Generic.List[string]]::new()
  try {
    $lock = [IO.File]::Open($lockPath, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
    foreach ($path in $paths) {
      if ([Convert]::ToBase64String([IO.File]::ReadAllBytes($path)) -cne [Convert]::ToBase64String($originals[$path])) {
        throw 'Publication indexes changed during status generation; retry from the new baseline.'
      }
    }
    if ($changed -and -not $ValidateOnly) {
      $index | Add-Member -NotePropertyName pr_inventory_updated_at -NotePropertyValue $Snapshot.captured_at -Force
      $files = ConvertTo-BoardIndexFiles $index -Depth 60
      $outputs = @($files.json, $files.javascript)
      for ($i=0; $i -lt $paths.Count; $i++) {
        $written.Add($paths[$i])
        [IO.File]::WriteAllText($paths[$i], $outputs[$i], [Text.UTF8Encoding]::new($false))
      }
    }
    return [pscustomobject]@{
      open_prs=$total; removed_numbers=$removed.ToArray(); inserted_numbers=$added.ToArray()
      changed=$changed; validated_only=[bool]$ValidateOnly; changed_files=$written.ToArray()
    }
  } catch {
    foreach ($path in $written) { [IO.File]::WriteAllBytes($path, $originals[$path]) }
    throw
  } finally {
    if ($lock) { $lock.Dispose(); Remove-Item -LiteralPath $lockPath -Force }
  }
}
