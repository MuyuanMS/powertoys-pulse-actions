[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$PacketRoot,
    [Parameter(Mandatory)][string]$ExpectedManifestSha256,
    [Parameter(Mandatory)][string]$ExpectedPacketCommit,
    [Parameter(Mandatory)][string]$CoordinatorLeaseId,
    [string]$InputRoot='D:\pr51918-transport',
    [string]$BuildRoot='D:\pr51918-author-ci'
)
$ErrorActionPreference='Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_OS -ne 'Windows' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted') {
    throw 'Coordinator-owned disposable Windows hosted guest only.'
}
if ($env:GITHUB_SHA -ne $ExpectedPacketCommit -or $ExpectedPacketCommit -notmatch '^[0-9a-f]{40}$' -or
    $CoordinatorLeaseId -notmatch '^[0-9a-fA-F-]{36}$' -or $env:COMPILER_LEASE_ID -ne $CoordinatorLeaseId) {
    throw 'The immutable coordinator commit and actual lease identity must match this dispatch.'
}
$PacketRoot=(Resolve-Path -LiteralPath $PacketRoot).Path
$manifestPath=Join-Path $PacketRoot 'transport.manifest.json'
if ((Get-FileHash -LiteralPath $manifestPath).Hash -ine $ExpectedManifestSha256) { throw 'Coordinator-approved transport manifest changed.' }
$manifest=Get-Content -LiteralPath $manifestPath -Raw|ConvertFrom-Json
if ($manifest.number -ne 51918 -or $manifest.head_sha -ne 'd6fd359a5a30806e5d742174c1beb3037895d5b9') { throw 'Wrong pinned upstream transport.' }
foreach ($entry in $manifest.files) {
    if ($entry.path -match '(^[\\/]|:|(^|[\\/])\.\.([\\/]|$))') { throw 'Unsafe transport entry.' }
    $path=Join-Path $PacketRoot ($entry.path.Replace('/','\'))
    if ((Get-Item -LiteralPath $path).Length -ne $entry.bytes -or (Get-FileHash -LiteralPath $path).Hash -ine $entry.sha256) {
        throw 'Transported script/policy/input metadata or chunk changed.'
    }
}
if (Test-Path -LiteralPath $InputRoot) { throw 'Use a fresh reconstruction root.' }
if (Test-Path -LiteralPath $BuildRoot) { throw 'Use a fresh native build root without old ABI outputs.' }
& python (Join-Path $PacketRoot 'Reconstruct-Inputs.py') --packet $PacketRoot --manifest $manifestPath --destination $InputRoot
if ($LASTEXITCODE) { throw 'Original input reconstruction failed; no native invocation.' }
$contract=Join-Path $PacketRoot 'frozen-inputs.json'
& python (Join-Path $PacketRoot 'Seal-GuestRoots.private.py') --verify-reused $InputRoot $contract
if ($LASTEXITCODE) { throw 'Reconstructed four original roots failed independent seal verification.' }
& (Join-Path $PacketRoot 'Invoke-GuestAuthorCILane.private.ps1') -InputPacket $InputRoot -FrozenInputContract $contract `
    -CoordinatorLeaseId $CoordinatorLeaseId -Root $BuildRoot
