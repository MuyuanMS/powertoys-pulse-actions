$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_OS -ne 'Windows' -or
    [IO.Path]::GetPathRoot($env:GITHUB_WORKSPACE) -ne 'D:\') { throw 'Owned D-workspace hosted guest only' }
$target = Join-Path $env:GITHUB_WORKSPACE 'pr41656-delivery'
$null = New-Item -ItemType Directory -Path $target -Force
$record = [ordered]@{number=41656;fresh_run_id=$env:GITHUB_RUN_ID;files=@();complete_review_validation=$false}
try {
    if (Test-Path -LiteralPath 'C:\PR41656Native\results') {
        Copy-Item -LiteralPath 'C:\PR41656Native\results' -Destination $target -Recurse
    }
    foreach ($name in 'pr41656-entry.actual.log','pr41656-capture.actual.log','pr41656-window-entry.actual.log','pr41656-replay.actual.private.json') {
        $path = Join-Path $env:GITHUB_WORKSPACE $name
        if (Test-Path -LiteralPath $path) { Copy-Item -LiteralPath $path -Destination $target }
    }
    $manifestPath = 'C:\PR41656Native\results\built-native-inputs.private.json'
    if (-not (Test-Path -LiteralPath $manifestPath)) {
        $record.retention_state='not_captured'
        $record.error='Replay/capture did not produce a sealed built-input manifest; no binary success claimed.'
    } else {
        $built = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
        if ($built.captured_run_id -ne $env:GITHUB_RUN_ID -or $built.files.Count -eq 0) { throw 'Same-guest complete binary seal missing' }
        $binaryRoot = Join-Path $target 'built-native'
        foreach ($file in $built.files) {
            if ($file.path -match '(^[\\/]|\.\.|:)') { throw 'Unsafe built artifact path' }
            $source = Join-Path 'C:\PR41656Native' $file.path
            $destination = Join-Path $binaryRoot $file.path
            if ((Get-Item -LiteralPath $source).Length -ne $file.bytes -or
                (Get-FileHash -LiteralPath $source).Hash -ne $file.sha256) { throw "Actual captured bytes changed: $source" }
            $null = New-Item -ItemType Directory -Path (Split-Path $destination) -Force
            Copy-Item -LiteralPath $source -Destination $destination
            if ((Get-Item -LiteralPath $destination).Length -ne $file.bytes -or
                (Get-FileHash -LiteralPath $destination).Hash -ne $file.sha256) { throw "D-workspace retained bytes differ: $destination" }
            $record.files += [ordered]@{path=$file.path;sha256=$file.sha256;bytes=$file.bytes}
        }
        $record.retention_state='all_captured_release_files_byte_verified_under_D_workspace'
        $record.built_manifest_sha256=(Get-FileHash -LiteralPath $manifestPath).Hash.ToLowerInvariant()
        $record.native_receipt_sha256=$built.native_receipt_sha256
        $record.fresh_source_sha=$built.captured_source_sha
    }
} catch {
    $record.retention_state='failed'
    $record.error=$_.ToString()
    throw
} finally {
    $record | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath (Join-Path $target 'binary-retention.actual.private.json') -Encoding utf8
}
