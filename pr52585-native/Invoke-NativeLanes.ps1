param([Parameter(Mandatory)][string]$OwnedRoot, [Parameter(Mandatory)][string]$TestToolsRoot)
$ErrorActionPreference = 'Stop'
$head = 'b35ffc4ef03897c2dcca7dd5c2e051e038829330'
$result = Join-Path $OwnedRoot 'result'
New-Item $result -ItemType Directory -Force | Out-Null
@{ original_head = $head; producer_sha = $env:GITHUB_SHA; image_os = $env:ImageOS
    image_version = $env:ImageVersion; ui_runtime_executed = $false } |
    ConvertTo-Json | Set-Content "$result\native-start.private.json"
if ($env:ImageOS -ne 'win25-vs2026' -or $env:ImageVersion -ne '20261129.326.1') {
    throw 'Actual original-compatible VS2026 runner identity changed.'
}
function Download-Verified($url, $path, $algorithm, $hash) {
    Invoke-WebRequest -Uri $url -OutFile $path
    if ((Get-FileHash $path -Algorithm $algorithm).Hash -ine $hash) {
        throw "Original provider bytes changed: $url."
    }
}
$sdk = Get-Content "$PSScriptRoot\sdk11-archive-binary-identities.private.json" -Raw | ConvertFrom-Json
$sdkArchive = Join-Path $OwnedRoot 'sdk.tar.gz'
Download-Verified $sdk.original_url $sdkArchive SHA512 $sdk.sha512
$sdkRoot = Join-Path $OwnedRoot 'sdk'
New-Item $sdkRoot -ItemType Directory -Force | Out-Null
tar -xzf $sdkArchive -C $sdkRoot
if ($LASTEXITCODE) { throw 'Original SDK archive extraction failed.' }
$nuget = Get-Content "$PSScriptRoot\nuget-original6.6.1\original-url-binary.private.json" -Raw | ConvertFrom-Json
$nugetExe = Join-Path $OwnedRoot 'nuget.exe'
Download-Verified $nuget.url $nugetExe SHA256 $nuget.sha256
$packages = Get-Content "$PSScriptRoot\native-package-provider-audit.private.json" -Raw | ConvertFrom-Json
$packageRoot = Join-Path $PSScriptRoot 'packages-audit'
New-Item $packageRoot -ItemType Directory -Force | Out-Null
foreach ($package in @($packages | Where-Object http_status -eq 200)) {
    Download-Verified $package.endpoint (Join-Path $packageRoot $package.archive_path) SHA512 $package.sha512
}
$toolManifest = Get-Content "$TestToolsRoot\tools.private.json" -Raw | ConvertFrom-Json
if ($toolManifest.producer_sha -ne 'd0600ab13164011fe26fdbf7cc592e333ea006b5' -or
    $toolManifest.image_os -ne 'win22' -or $toolManifest.image_version -ne '20261129.381.1') {
    throw 'Reused native test tools are not the successful original provider artifact.'
}
foreach ($file in $toolManifest.files) {
    if ((Get-FileHash (Join-Path $TestToolsRoot $file.relative_path)).Hash -ine $file.sha256) {
        throw 'Immutable original VSTest transport changed.'
    }
}
$vstest = Join-Path $TestToolsRoot 'TestPlatform\vstest.console.exe'
$env:DOTNET_ROOT = $sdkRoot
$env:DOTNET_HOST_PATH = Join-Path $sdkRoot 'dotnet.exe'
$env:PATH = "$sdkRoot;$env:PATH"
$lanes = @(
    @{ name = 'original'; platform = 'x64'; helper = $true },
    @{ name = 'original'; platform = 'ARM64'; helper = $false },
    @{ name = 'literal'; platform = 'x64'; helper = $false },
    @{ name = 'literal'; platform = 'ARM64'; helper = $false },
    @{ name = 'original-regression'; platform = 'x64'; helper = $false },
    @{ name = 'candidate-regression'; platform = 'x64'; helper = $false }
)
$completed = @()
try {
    foreach ($lane in $lanes) {
        $name = "$($lane.name)-$($lane.platform)"
        $receipt = Join-Path $result $name
        New-Item $receipt -ItemType Directory -Force | Out-Null
        $live = Invoke-RestMethod 'https://api.github.com/repos/microsoft/PowerToys/pulls/52585'
        if ($live.state -ne 'open' -or $live.draft -or $live.head.sha -ne $head -or
            $live.updated_at -ne '2026-12-07T06:30:59Z') {
            throw 'Original source head or discussion changed before the next native lane.'
        }
        $source = Join-Path $OwnedRoot $name
        git -c core.autocrlf=false -c core.eol=lf init --quiet $source
        if ($LASTEXITCODE) { throw 'Original checkout initialization failed.' }
        git -C $source remote add origin https://github.com/microsoft/PowerToys.git
        if ($LASTEXITCODE) { throw 'Original remote configuration failed.' }
        git -C $source -c core.autocrlf=false -c core.eol=lf fetch --quiet --depth 1 origin $head
        if ($LASTEXITCODE) { throw 'Pinned original source fetch failed.' }
        git -C $source -c core.autocrlf=false -c core.eol=lf checkout --quiet --detach FETCH_HEAD
        if ($LASTEXITCODE) { throw 'Pinned raw original checkout failed.' }
        git -C $source -c core.autocrlf=false -c core.eol=lf submodule update --init --recursive
        if ($LASTEXITCODE) { throw 'Original gitlink initialization failed.' }
        & "$PSScriptRoot\current\Invoke-PR52585NativeQualification.ps1" `
            -SourceRoot $source -ReceiptRoot $receipt -NuGetExe $nugetExe `
            -DotNetExe $env:DOTNET_HOST_PATH -VSTestExe $vstest `
            -Lane $lane.name -Platform $lane.platform -CompileManagedHelper:$lane.helper
        $completed += $name
        @{ completed_lanes = $completed; original_head = $head; producer_sha = $env:GITHUB_SHA
            ui_runtime_executed = $false; original_ui_failure_remains_failed = $true } |
            ConvertTo-Json | Set-Content "$result\lane-progress.private.json"
    }
}
catch {
    @{ error = $_.Exception.Message; completed_lanes = $completed; original_head = $head
        producer_sha = $env:GITHUB_SHA; ui_runtime_executed = $false } |
        ConvertTo-Json | Set-Content "$result\actual-failure.private.json"
    throw
}
