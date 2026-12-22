$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem
$root = Join-Path $PSScriptRoot ".inspection-$([guid]::NewGuid().ToString('N'))"
New-Item -ItemType Directory -Path $root | Out-Null
$archive = Join-Path $root 'report.zip'
$output = Join-Path $root 'inspection.json'
$inspector = Join-Path $PSScriptRoot '..\scripts\Inspect-PowerToysBugReport.ps1'
function Assert-Failure([scriptblock]$Action, [string]$Pattern) {
    $failure = ''
    try { & $Action | Out-Null } catch { $failure = $_.Exception.Message }
    if ($failure -notmatch $Pattern) { throw "Expected $Pattern, got $failure" }
}
try {
    $zip = [IO.Compression.ZipFile]::Open($archive, [IO.Compression.ZipArchiveMode]::Create)
    foreach ($name in @('LightSwitch/settings.json', 'large.log', '../../escape.json', 'run.exe')) {
        $entry = $zip.CreateEntry($name)
        $writer = [IO.StreamWriter]::new($entry.Open())
        try { $writer.Write($(if ($name -eq 'large.log') { 'x' * 4096 } else { '{"safe":true}' })) }
        finally { $writer.Dispose() }
    }
    $zip.Dispose()
    & $inspector -Archive $archive -OutputPath $output -Entries 'LightSwitch/settings.json' | Out-Null
    $result = Get-Content -LiteralPath $output -Raw | ConvertFrom-Json
    if ($result.entries[0].lines[0].line -ne 1 -or $result.entries[0].lines[0].text -ne '{"safe":true}' -or
        $result.sha256 -ne (Get-FileHash -LiteralPath $archive).Hash.ToLowerInvariant()) { throw 'Incorrect locator/hash receipt' }
    & $inspector -Archive $archive -OutputPath $output -Entries 'large.log' -MaxEntryBytes 1024 | Out-Null
    if ((Get-Content -LiteralPath $output -Raw | ConvertFrom-Json).entries[0].status -ne 'not_inspected') { throw 'Oversized entry was not held' }
    Assert-Failure { & $inspector -Archive $archive -OutputPath $output -Entries '../../escape.json' } 'Unsafe'
    Assert-Failure { & $inspector -Archive $archive -OutputPath $output -Entries 'run.exe' } 'Unsafe'
    Assert-Failure { & $inspector -Archive $archive -OutputPath $output -Entries 'missing.log' } 'Missing'
    Assert-Failure { & $inspector -Archive $archive -OutputPath $output -MaxEntries 1 } 'entry limit'
    if (Test-Path -LiteralPath (Join-Path $root 'LightSwitch')) { throw 'Archive content was unexpectedly extracted' }
    'Report inspection passed: bounded text, exact locators/hash, size hold, traversal/executable rejection, missing/entry limits, no extraction.'
} finally {
    if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
}
