[CmdletBinding()]
param(
    [Parameter(Mandatory)][guid]$CompilerLeaseId,
    [Parameter(Mandatory)][ValidatePattern('^[a-fA-F0-9]{64}$')][string]$ExpectedPacketManifestSha256
)
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_OS -ne 'Windows' -or
    $env:ImageOS -ne 'win22' -or $env:ImageVersion -ne '20261129.381.1' -or
    $CompilerLeaseId -eq [guid]::Empty -or $env:GITHUB_RUN_ID -eq '47792505726') {
    throw 'Only a newly identified, explicitly leased whole disposable original guest may replay.'
}
$manifestPath = Join-Path $PSScriptRoot 'manifest.private.json'
if ((Get-FileHash -LiteralPath $manifestPath).Hash -ne $ExpectedPacketManifestSha256) { throw 'Combined packet manifest mismatch' }
$manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
foreach ($file in $manifest.files | Where-Object packet_relative_path) {
    if ($file.packet_relative_path -match '(^[\\/]|\.\.|:)') { throw 'Unsafe portable input path' }
    $path = Join-Path $PSScriptRoot $file.packet_relative_path
    if ((Get-Item -LiteralPath $path).Length -ne $file.bytes -or
        (Get-FileHash -LiteralPath $path).Hash -ne $file.sha256) { throw "Portable input differs: $path" }
}
$proof = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'unchanged-input-equivalence.private.json') -Raw | ConvertFrom-Json
if ($proof.portable_input_count -ne 38 -or -not $proof.all_38_inputs_byte_identical -or
    $proof.coordinator_baseline_commit -ne '4f661f3aa23847853dbbce7c458c55f6cc74dd5e') { throw 'Exact original input equivalence missing' }
$source = & git -C $env:GITHUB_WORKSPACE rev-parse HEAD
if ($LASTEXITCODE -ne 0 -or $source -notmatch '^[a-fA-F0-9]{40}$' -or $source -eq $proof.coordinator_baseline_commit) {
    throw 'Fresh staged combined-job source identity is missing'
}
$state = [ordered]@{
    number=41656; head_sha=$proof.head_sha; fresh_run_id=$env:GITHUB_RUN_ID; fresh_run_attempt=$env:GITHUB_RUN_ATTEMPT
    fresh_source_sha=$source; combined_manifest_sha256=$ExpectedPacketManifestSha256
    original_manifest_sha256=$proof.original_manifest_sha256; original_inputs_identical=38
    previous_reference_run=47792505726; previous_guest_disposed=$true
    justification='One original/literal replay to recreate genuinely lost outputs, followed by same-guest capture and original six-window tests.'
    complete_review_validation=$false
}
try {
    & (Join-Path $PSScriptRoot 'original-inputs\Invoke-OriginalNativeValidation.ps1') `
        -CompilerLeaseId $CompilerLeaseId -ExpectedPacketManifestSha256 $proof.original_manifest_sha256
    $path = 'C:\PR41656Native\results\native-validation.actual.private.json'
    $native = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
    if ($native.native_bounded_validation -ne 'passed_exact_and_literal_original_projects_and_six_headless_tests_each') {
        throw 'Fresh original native replay did not qualify'
    }
    $state.fresh_native_receipt_sha256 = (Get-FileHash -LiteralPath $path).Hash.ToLowerInvariant()
    $state.replay_outcome='passed_original_literal_builds_and_headless_tests'
} catch {
    $state.replay_outcome='failed'
    $state.error=$_.ToString()
    throw
} finally {
    $path = Join-Path $env:GITHUB_WORKSPACE 'pr41656-replay.actual.private.json'
    $state | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $path -Encoding utf8
}
