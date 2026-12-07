param([Parameter(Mandatory)][string]$ExpectedNativeReceiptSha256)
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or -not $IsWindows -or $env:ImageOS -ne 'win22') {
    throw 'Execute only inside the original whole disposable hosted Windows guest.'
}
$root = 'C:\PR41656Native'
$receiptPath = Join-Path $root 'results\native-validation.actual.private.json'
if ((Get-FileHash -LiteralPath $receiptPath).Hash -ne $ExpectedNativeReceiptSha256) { throw 'Native receipt mismatch' }
$receipt = Get-Content -LiteralPath $receiptPath -Raw | ConvertFrom-Json
if ($receipt.native_bounded_validation -ne 'passed_exact_and_literal_original_projects_and_six_headless_tests_each' -or
    $receipt.head_sha -ne 'f0d6c56baab7843e38eff6e8c92dbca5e7b70450' -or $receipt.source_file_count -ne 6523) {
    throw 'Original exact/literal native proof missing'
}
$files = @()
foreach ($tree in 'exact','literal') {
    $release = Join-Path $root "$tree\x64\Release"
    $dll = Join-Path $release 'tests\FancyZones.UnitTests\FancyZones.UnitTests.dll'
    if (-not (Test-Path -LiteralPath $dll -PathType Leaf)) { throw "Actual already-built DLL unavailable: $dll" }
    foreach ($file in Get-ChildItem -LiteralPath $release -Recurse -File) {
        $files += [ordered]@{
            path = $file.FullName.Substring($root.Length + 1)
            sha256 = (Get-FileHash -LiteralPath $file.FullName).Hash.ToLowerInvariant()
            bytes = $file.Length
        }
    }
}
$manifest = [ordered]@{
    number = 41656; head_sha = $receipt.head_sha; native_receipt_sha256 = $ExpectedNativeReceiptSha256
    captured_run_id = $env:GITHUB_RUN_ID; files = $files
    provenance = 'Captured actual existing outputs in the same original owned guest, not rebuilt or a substitute DLL.'
}
$source = & git -C $env:GITHUB_WORKSPACE rev-parse HEAD
if ($LASTEXITCODE -ne 0 -or $source -notmatch '^[a-fA-F0-9]{40}$' -or $env:GITHUB_RUN_ID -eq '47792505726') {
    throw 'Fresh replay run/source identity missing; never relabel old binaries'
}
$manifest.captured_source_sha=$source
$manifest.captured_run_attempt=$env:GITHUB_RUN_ATTEMPT
$manifest.source_archive_sha256=$receipt.source_archive_sha256
$manifest.literal_sha256=$receipt.literal_sha256
$manifest.image_os=$env:ImageOS
$manifest.image_version=$env:ImageVersion
$path = Join-Path $root 'results\built-native-inputs.private.json'
if (Test-Path -LiteralPath $path) { throw 'Do not overwrite a retained binary seal' }
$manifest | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $path -Encoding utf8
Get-FileHash -LiteralPath $path
