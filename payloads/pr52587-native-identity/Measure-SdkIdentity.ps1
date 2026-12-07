param(
    [Parameter(Mandatory)][string]$SdkRoot,
    [Parameter(Mandatory)][string]$OutputPath
)
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or
    $env:ImageVersion -ne '20261129.326.1' -or $SdkRoot -notmatch '^D:\\a\\') {
    throw 'SDK metadata requires the explicitly owned hosted guest.'
}
if (Test-Path -LiteralPath $OutputPath) { throw 'SDK metadata receipt already exists.' }
$identity = Get-Content -LiteralPath "$PSScriptRoot\sdk-identity.private.json" -Raw | ConvertFrom-Json
$files = foreach ($expected in $identity.entries) {
    $relative = $expected.path -replace '^\./', ''
    $path = Join-Path $SdkRoot $relative
    $file = Get-Item -LiteralPath $path
    $hash = (Get-FileHash -LiteralPath $path).Hash.ToLowerInvariant()
    if ($hash -ne $expected.sha256 -or $file.Length -ne $expected.bytes) {
        throw "SDK archive member differs: $relative"
    }
    $signature = Get-AuthenticodeSignature -LiteralPath $path
    if ($signature.Status -ne 'Valid' -or -not $signature.SignerCertificate) {
        throw "SDK member signature is not qualified: $relative"
    }
    $assembly = if ($file.Extension -eq '.dll') {
        [Reflection.AssemblyName]::GetAssemblyName($path).FullName
    } else { $null }
    [ordered]@{
        path = $relative
        sha256 = $hash
        bytes = $file.Length
        file_version = $file.VersionInfo.FileVersion
        product_version = $file.VersionInfo.ProductVersion
        assembly_identity = $assembly
        authenticode_status = [string]$signature.Status
        signer_thumbprint = $signature.SignerCertificate.Thumbprint
    }
}
[ordered]@{
    scope = 'original-sdk-host-and-engine-metadata-only'
    image_version = $env:ImageVersion
    run_id = $env:GITHUB_RUN_ID
    original_archive_sha512 = $identity.official_sha512
    files = @($files)
    compiler_or_msbuild_executed = $false
    complete_product_provider_qualification = $false
} | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $OutputPath
