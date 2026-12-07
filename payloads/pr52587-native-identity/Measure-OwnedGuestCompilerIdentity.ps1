[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$GuestComputerName,
    [Parameter(Mandatory)][string]$ClExe,
    [Parameter(Mandatory)][string]$OutputPath
)
$ErrorActionPreference = 'Stop'
$binding = Get-Content (Join-Path $PSScriptRoot 'compiler-identity-binding.private.json') -Raw | ConvertFrom-Json
if (!$env:COMPUTERNAME -or $env:COMPUTERNAME -ne $GuestComputerName -or
    $env:COMPUTERNAME -eq $binding.disallowed_shared_host -or
    $env:ImageVersion -ne $binding.image_version -or
    $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or !$env:GITHUB_RUN_ID) {
    throw 'Metadata must come from the named owned hosted image, not a current shared installation.'
}
if (Test-Path $OutputPath) { throw 'Do not overwrite an existing guest measurement.' }
$tools = @()
foreach ($expected in $binding.compiler_components) {
    $path = Join-Path (Split-Path $ClExe) $expected.name
    $file = Get-Item $path
    $hash = (Get-FileHash $path -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($hash -ne $expected.sha256 -or $file.Length -ne $expected.bytes) {
        throw "Preserved original-image binary differs: $($expected.name)"
    }
    $signature = Get-AuthenticodeSignature $path
    $version = $file.VersionInfo
    if ($signature.Status -ne 'Valid' -or !$signature.SignerCertificate -or
        !$version.FileVersion -or !$version.ProductVersion) {
        throw "Actual signed executable metadata unavailable: $($expected.name)"
    }
    if ($expected.name -eq 'cl.exe' -and
        ($version.FileVersion -ne $expected.file_version -or
         $version.ProductVersion -ne $expected.product_version -or
         $signature.SignerCertificate.Thumbprint -ne $expected.signer_thumbprint)) {
        throw 'CL must match the authentic preserved signed receipt, not its directory version.'
    }
    $tools += @{
        name=$expected.name; path=$path; bytes=$file.Length; sha256=$hash;
        file_version=$version.FileVersion; product_version=$version.ProductVersion;
        authenticode_status=[string]$signature.Status;
        signer_thumbprint=$signature.SignerCertificate.Thumbprint
    }
}
@{
    complete=$true; provider_identity_complete=$false; scope='compiler-components-only';
    image='windows-2025-vs2026'; image_version=$env:ImageVersion;
    guest_computer_name=$env:COMPUTERNAME; run_id=$env:GITHUB_RUN_ID; tools=$tools;
    compiler_or_msbuild_executed=$false
} | ConvertTo-Json -Depth 7 | Set-Content $OutputPath -Encoding utf8
