$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$schema = Join-Path $root 'schemas\bug-update.schema.json'
foreach ($number in @(52886, 53004, 52976, 53007)) {
    $path = Join-Path $root "examples\$number.json"
    if (-not (Test-Json -Json (Get-Content -LiteralPath $path -Raw) -SchemaFile $schema)) {
        throw "Invalid example $number"
    }
}

function Assert-Rejected {
    param([object]$Value, [string]$Case)
    $accepted = $false
    try {
        $accepted = Test-Json -Json ($Value | ConvertTo-Json -Depth 40) `
            -SchemaFile $schema -ErrorAction Stop
    } catch {
        $accepted = $false
    }
    if ($accepted) { throw "Schema unexpectedly accepted: $Case" }
}

$valid = Get-Content -LiteralPath (Join-Path $root 'examples\52976.json') -Raw
$bad = $valid | ConvertFrom-Json
$bad.actions[2].payload | Add-Member -NotePropertyName extra_write -NotePropertyValue 'close'
Assert-Rejected $bad 'hidden extra metadata effect'
$bad = $valid | ConvertFrom-Json
$bad.actions[2].payload.PSObject.Properties.Remove('before')
Assert-Rejected $bad 'missing title precondition'
$bad = $valid | ConvertFrom-Json
$bad.issue.classification = 'feature'
Assert-Rejected $bad 'feature request'
$bad = $valid | ConvertFrom-Json
$bad.coverage.snapshot_sha256.comments = 'not-a-digest'
Assert-Rejected $bad 'invalid provenance'
$bad = $valid | ConvertFrom-Json
$bad.actions[1].payload = @{ prompt = 'Unexpected freeform request without evidence gaps' }
Assert-Rejected $bad 'wrong capability payload'
$bad = $valid | ConvertFrom-Json
$bad.actions[0].type = 'merge_pr'
Assert-Rejected $bad 'unsupported capability'
$bad = $valid | ConvertFrom-Json
$bad.prototype = $false
Assert-Rejected $bad 'production-shaped artifact'
Write-Output 'PASS: four example schemas and seven rejection cases'
