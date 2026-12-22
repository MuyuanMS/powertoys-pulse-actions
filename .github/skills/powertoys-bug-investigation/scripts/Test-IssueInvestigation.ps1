[CmdletBinding()]
param([Parameter(Mandatory)][string[]]$Path)
$ErrorActionPreference = 'Stop'
$schema = Join-Path $PSScriptRoot '..\schemas\issue-investigation.schema.json'
foreach ($file in $Path) {
    $text = Get-Content -LiteralPath $file -Raw
    if (-not (Test-Json -Json $text -SchemaFile $schema)) { throw "Invalid schema: $file" }
    if ($text -match '(?i)github_pat_|ghp_[A-Za-z0-9]|Bearer\s+[A-Za-z0-9]|[A-Z]:\\\\|\\\\\\\\[^"]+') {
        throw "Private path or credential-like content in $file"
    }
    & node (Join-Path $PSScriptRoot 'Validate-Investigation.mjs') (Resolve-Path -LiteralPath $file).Path
    if ($LASTEXITCODE) { throw "Investigation semantics failed: $file" }
}
