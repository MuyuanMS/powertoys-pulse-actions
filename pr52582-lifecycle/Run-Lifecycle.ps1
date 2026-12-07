[CmdletBinding()]
param([Parameter(Mandatory)][string]$LeaseId)

. (Join-Path $PSScriptRoot 'Hosted.Common.ps1')
Assert-IsolatedLease $LeaseId
$packet = Assert-Packet
Assert-LiveSource $packet
if ($env:ImageOS -cne 'win25') { throw 'This stage requires the actual Windows2025 runtime venue.' }
$compileRoot = Join-Path $env:GITHUB_WORKSPACE 'compiled-observer'
$compile = Read-Json (Join-Path $compileRoot 'compile-result.private.json')
if ($compile.head_sha -cne $packet.head_sha -or $compile.tree_sha -cne $packet.tree_sha -or
    $compile.lease_id -cne $LeaseId -or $compile.compiler_exit_code -ne 0) {
    throw 'The separate observer compilation has no matching successful receipt.'
}
$observer = Join-Path $compileRoot 'PR52582LifecycleObserver.exe'
Assert-Seal -Path $observer -Sha256 $compile.observer_sha256 -Bytes $compile.observer_bytes
$root = Join-Path $env:GITHUB_WORKSPACE 'pr52582-owned'
if (Test-Path -LiteralPath $root) { throw 'Refusing to reuse an unsealed runtime writer root.' }
New-Item -ItemType Directory -Path $root | Out-Null
$result = Join-Path $root 'result'
$payload = Join-Path $root 'payload'
New-Item -ItemType Directory -Path $result, (Join-Path $payload 'WinUI3Apps') | Out-Null
$profileRoot = Join-Path $env:LOCALAPPDATA 'Microsoft\PowerToys'
if (Test-Path -LiteralPath $profileRoot) {
    throw 'Refusing to execute original module methods against an existing PowerToys user profile.'
}
$producer = Read-Json (Join-Path $PSScriptRoot 'frozen-producer.private.json')
$downloaded = @(
    foreach ($file in $producer.files) {
        if ($file.relative_path -notmatch '^WinUI3Apps\\[^\\]+\.(dll|msix)$') {
            throw 'The original producer download escaped the frozen eleven-file scope.'
        }
        $destination = Join-Path $payload $file.relative_path
        $url = $producer.artifact_url + '&fileId=' + [uri]::EscapeDataString($file.producer_blob_id) +
            '&fileName=' + [uri]::EscapeDataString($file.repo_artifact_path)
        Invoke-WebRequest -Uri $url -OutFile $destination
        Assert-Seal -Path $destination -Sha256 $file.sha256 -Bytes $file.bytes
        @{ path = $destination; sha256 = $file.sha256; bytes = $file.bytes; producer_blob_id = $file.producer_blob_id }
    }
)
Write-Json -Value @{
    number = 52582
    head_sha = $packet.head_sha
    lease_id = $LeaseId
    image_os = $env:ImageOS
    image_version = $env:ImageVersion
    observed_os_version = [Environment]::OSVersion.Version.ToString()
    original_build_id = 395426
    files = $downloaded
    normal_registration_flags = @('ExternalLocationUri', 'ForceUpdateFromAnyVersion=true')
    allow_unsigned_added = $false
    signing_or_trust_changes = $false
    apps_or_surrogate_activation = $false
    allowed_profile_writer = $profileRoot
    module_owned_registry_writes_only = $true
    package_manager_probe = 'Original observer probes PackageManager before loading each module; version gate uses RtlGetVersion.'
} -Path (Join-Path $result 'runtime-start.private.json')
$cases = @()
foreach ($module in @('PowerRename', 'FileLocksmith', 'ImageResizer', 'NewPlus')) {
    Assert-LiveSource $packet
    $stdout = Join-Path $result "$module.stdout.jsonl"
    $stderr = Join-Path $result "$module.stderr.jsonl"
    & $observer --isolated-hosted $module (Join-Path $payload 'WinUI3Apps') $LeaseId 1> $stdout 2> $stderr
    $exitCode = $LASTEXITCODE
    $lines = @(
        foreach ($file in @($stdout, $stderr)) {
            foreach ($line in Get-Content -LiteralPath $file) {
                if ($line.Trim()) {
                    try { $line | ConvertFrom-Json -DateKind String }
                    catch { @{ non_json_native_output = $line } }
                }
            }
        }
    )
    $cases += @{ module = $module; exit_code = $exitCode; observations = $lines }
    if ($exitCode -ne 0) {
        Write-Json -Value @{
            number = 52582
            head_sha = $packet.head_sha
            lease_id = $LeaseId
            result = 'REQUIRES_ADJUDICATION'
            product_defect_established = $false
            remaining_modules_not_executed = $true
            observations = $cases
        } -Path (Join-Path $result 'lifecycle-result.private.json')
        throw 'Actual runtime qualification or lifecycle observation failed; inspect original logs, not a proxy or signature workaround.'
    }
}
Write-Json -Value @{
    number = 52582
    head_sha = $packet.head_sha
    tree_sha = $packet.tree_sha
    lease_id = $LeaseId
    result = 'PASS'
    production_source_modified = $false
    original_producer_build = 395426
    observations = $cases
} -Path (Join-Path $result 'lifecycle-result.private.json')
