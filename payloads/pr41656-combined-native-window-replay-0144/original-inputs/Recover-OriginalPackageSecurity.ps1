[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$feed = 'https://pkgs.dev.azure.com/shine-oss/62769a65-d989-45e3-803c-9ad21fcf2ea2/_packaging/9ee2f86b-0ab1-4ff1-b4fe-a24b67be265f/nuget/v3/flat2'
$packages = @(
    @{ id = 'microsoft.windows.cppwinrt'; version = '2.0.240111.5'; hash = '4677321a12bef84efe46e8f3145352f1091effa562c8b0a46799b2f7de13779b' },
    @{ id = 'microsoft.windows.implementationlibrary'; version = '1.0.231216.1'; hash = '5557b5c82d00db3bd539aa886058475be552ee09b538cef87cbcaff440baf5e8' },
    @{ id = 'microsoft.build.runvstest'; version = '1.0.319'; hash = '96d3003f3c2f95eeba478fe3ec405e2871fa6bfbb35320eab08ead180930f9e6' },
    @{ id = 'microsoft.build.copyonwrite'; version = '1.0.282'; hash = '584c7fb601cafedd81b76d45a731e30f09d152ade61cb404c945a83e0fe76348' }
)
$env:DOTNET_CLI_HOME = Join-Path $root 'dotnet-cli-home'
$env:DOTNET_NOLOGO = '1'
$env:DOTNET_CLI_TELEMETRY_OPTOUT = '1'
$env:DOTNET_SKIP_FIRST_TIME_EXPERIENCE = '1'
$env:NUGET_PACKAGES = Join-Path $root 'private-security-cache'
$env:NUGET_HTTP_CACHE_PATH = Join-Path $root 'private-security-http-cache'
$results = @()
foreach ($package in $packages) {
    $name = "$($package.id).$($package.version).nupkg"
    $path = Join-Path $root $name
    & curl.exe --silent --show-error --fail --location --max-time 90 "$feed/$($package.id)/$($package.version)/$name" --output $path
    if ($LASTEXITCODE -ne 0) { throw "Original-provider download failed: $name exit $LASTEXITCODE" }
    $hash = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($hash -ne $package.hash) { throw "Original-provider package bytes changed: $name" }
    $log = Join-Path $root "$name.security.log"
    & 'C:\Program Files\dotnet\dotnet.exe' nuget verify $path --all --verbosity detailed *> $log
    $exit = $LASTEXITCODE
    $result = [ordered]@{
        id = $package.id
        version = $package.version
        path = $path
        sha256 = $hash
        bytes = (Get-Item -LiteralPath $path).Length
        verify_command = 'dotnet nuget verify <exact-original-package> --all --verbosity detailed'
        verify_exit = $exit
        verify_log = $log
        restore_or_package_execution = $false
    }
    $results += $result
    $results | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $root 'package-security.actual.private.json') -Encoding utf8
    Get-Content -LiteralPath $log
    if ($exit -ne 0) { throw "Original package signature verification failed: $name exit $exit; retained actual log $log" }
}
