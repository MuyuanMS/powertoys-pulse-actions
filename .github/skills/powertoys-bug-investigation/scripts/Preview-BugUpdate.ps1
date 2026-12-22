[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Bundle,
    [string[]]$Select = @(),
    [switch]$CommitToFix,
    [switch]$ConfirmDuplicate
)

$ErrorActionPreference = 'Stop'
$file = (Resolve-Path -LiteralPath $Bundle).Path
$schema = Join-Path $PSScriptRoot '..\schemas\bug-update.schema.json'
$raw = Get-Content -LiteralPath $file -Raw
if (-not (Test-Json -Json $raw -SchemaFile $schema -ErrorAction Stop)) {
    throw 'Invalid prototype bundle'
}

$selectedIds = @($Select | ForEach-Object { $_ -split ',' } | Where-Object { $_ })
$arguments = @(
    (Join-Path $PSScriptRoot 'preview.mjs'),
    $file,
    (ConvertTo-Json -InputObject $selectedIds -Compress)
)
if ($CommitToFix) { $arguments += '--commit-to-fix' }
if ($ConfirmDuplicate) { $arguments += '--confirm-duplicate' }
& node @arguments
if ($LASTEXITCODE -ne 0) { throw 'Prototype preview rejected the selection' }
