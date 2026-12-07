[CmdletBinding()]
param([Parameter(Mandatory)][string]$LeaseId)

. (Join-Path $PSScriptRoot 'Hosted.Common.ps1')
Assert-IsolatedLease $LeaseId
$packet = Assert-Packet
Assert-LiveSource $packet
$tools = Read-Json (Join-Path $PSScriptRoot 'frozen-tools.private.json')
if ($env:ImageOS -cne $tools.image_os -or $env:ImageVersion -cne $tools.image_version) {
    throw 'Hosted compile image differs from actual qualified Windows2022 metadata.'
}
foreach ($tool in $tools.tools) {
    Assert-Seal -Path $tool.path -Sha256 $tool.sha256
}
$vs = & 'C:\Program Files (x86)\Microsoft Visual Studio\Installer\vswhere.exe' -latest -products '*' -format json |
    ConvertFrom-Json -DateKind String
if ($LASTEXITCODE -ne 0 -or @($vs).Count -ne 1 -or $vs.installationVersion -cne $tools.vs_version) {
    throw 'Actual Visual Studio version does not match the qualified compiler venue.'
}
$root = Join-Path $env:GITHUB_WORKSPACE 'pr52582-owned'
if (Test-Path -LiteralPath $root) { throw 'Refusing to reuse an unsealed compile writer root.' }
New-Item -ItemType Directory -Path $root | Out-Null
$source = Join-Path $root 'source'
$writers = Join-Path $root 'writers'
$result = Join-Path $root 'result'
New-Item -ItemType Directory -Path $source, $writers, $result | Out-Null
foreach ($name in @('nuget-global', 'nuget-http', 'nuget-plugins', 'vcpkg-downloads', 'vcpkg-cache', 'vcpkg-registries', 'tool-work')) {
    New-Item -ItemType Directory -Path (Join-Path $writers $name) | Out-Null
}
$env:NUGET_PACKAGES = Join-Path $writers 'nuget-global'
$env:NUGET_HTTP_CACHE_PATH = Join-Path $writers 'nuget-http'
$env:NUGET_PLUGINS_CACHE_PATH = Join-Path $writers 'nuget-plugins'
$env:VCPKG_DOWNLOADS = Join-Path $writers 'vcpkg-downloads'
$env:VCPKG_DEFAULT_BINARY_CACHE = Join-Path $writers 'vcpkg-cache'
$env:VCPKG_REGISTRIES_CACHE = Join-Path $writers 'vcpkg-registries'
$env:TEMP = Join-Path $writers 'tool-work'
$env:TMP = $env:TEMP
$providerRoot = 'C:\Program Files\Microsoft Visual Studio\2022\Enterprise\VC\vcpkg'
if ($env:POWERTOYS_DISABLE_SPECTRE -or
    ($env:VCPKG_ROOT -and $env:VCPKG_ROOT.TrimEnd('\') -ine $providerRoot) -or
    $env:VCPKG_BINARY_SOURCES) {
    throw 'An inherited security override or replacement vcpkg provider is not permitted.'
}
$providerInputs = @(
    foreach ($relative in @('scripts\buildsystems\msbuild\vcpkg.props',
        'scripts\buildsystems\msbuild\vcpkg.targets', 'triplets\x64-windows-static.cmake')) {
        $path = Join-Path $providerRoot $relative
        if (!(Test-Path -LiteralPath $path -PathType Leaf)) {
            throw 'The source-declared original vcpkg integration input is absent.'
        }
        @{ path = $path; bytes = (Get-Item $path).Length; sha256 = (Get-FileHash $path -Algorithm SHA256).Hash.ToLowerInvariant() }
    }
)
$providerTargets = Get-Content (Join-Path $providerRoot 'scripts\buildsystems\msbuild\vcpkg.targets') -Raw
if ($providerTargets -notmatch '\$\(VcpkgAdditionalInstallOptions\)') {
    throw 'The actual original provider cannot accept the frozen exclusive buildtree/package writers.'
}

& git -C $source init --quiet
if ($LASTEXITCODE -ne 0) { throw 'Source repository initialization failed.' }
& git -C $source fetch --quiet --depth 1 'https://github.com/microsoft/PowerToys.git' $packet.head_sha
if ($LASTEXITCODE -ne 0) { throw 'Exact upstream source fetch failed.' }
& git -C $source -c core.autocrlf=false -c core.eol=lf checkout --quiet --detach FETCH_HEAD
if ($LASTEXITCODE -ne 0) { throw 'Exact upstream source checkout failed.' }
$actualHead = & git -C $source rev-parse HEAD
$actualTree = & git -C $source rev-parse 'HEAD^{tree}'
if ($LASTEXITCODE -ne 0 -or $actualHead -cne $packet.head_sha -or $actualTree -cne $packet.tree_sha) {
    throw 'Original source commit/tree identity changed.'
}
foreach ($file in $packet.source_inputs) {
    Assert-Seal -Path (Join-Path $source $file.relative_path) -Sha256 $file.sha256 -Bytes $file.bytes
}
$build = Join-Path $PSScriptRoot 'LifecycleObserver.vcxproj'
$msbuild = 'C:\Program Files\Microsoft Visual Studio\2022\Enterprise\MSBuild\Current\Bin\amd64\MSBuild.exe'
$vcvars = 'C:\Program Files\Microsoft Visual Studio\2022\Enterprise\VC\Auxiliary\Build\vcvars64.bat'
$binlog = Join-Path $result 'observer-build.binlog'
$log = Join-Path $result 'observer-build.log'
$vcpkgInstalled = Join-Path $writers 'vcpkg-installed'
$buildtrees = Join-Path $writers 'vcpkg-buildtrees'
$packages = Join-Path $writers 'vcpkg-packaging'
if ($root -match '[ "&|<>]') { throw 'The frozen native command requires the ordinary unspaced hosted workspace path.' }
$command = 'call "{0}" -vcvars_ver=14.44.35207 >nul && "{1}" "{2}" /restore /m:1 /nologo /v:minimal /p:Configuration=Release /p:Platform=x64 /p:PowerToysRoot="{3}\\" /p:HarnessWriterRoot="{4}\\" /p:VcpkgInstalledDir="{5}\\" /p:VcpkgAdditionalInstallOptions="--x-buildtrees-root={7} --x-packages-root={8}" /bl:"{6}"' -f
    $vcvars, $msbuild, $build, $source, $writers, $vcpkgInstalled, $binlog, $buildtrees, $packages
Write-Json -Value @{
    number = 52582
    head_sha = $actualHead
    tree_sha = $actualTree
    lease_id = $LeaseId
    command = $command
    original_project_imports = $true
    compiler_role = 'Separate source-declared VS17/v143 observer; original production DLLs are not rebuilt.'
    security_or_provider_overrides = @()
    writers = @($writers, $result, (Join-Path $source '.git'))
    actual_tools = $tools
    actual_original_provider_imports = $providerInputs
    source_checkout_filter = 'core.autocrlf=false; core.eol=lf; immutable original .gitattributes retained'
    job_source_sha = $env:GITHUB_SHA
    job_run_id = $env:GITHUB_RUN_ID
} -Path (Join-Path $result 'compile-start.private.json')
Assert-LiveSource $packet
& $env:ComSpec /d /c $command 2>&1 | Tee-Object -FilePath $log
$exitCode = $LASTEXITCODE
if ($exitCode -ne 0) { throw "Original-import observer compilation failed with exit code $exitCode." }
$executable = Join-Path $writers 'bin\x64\Release\PR52582LifecycleObserver.exe'
if (!(Test-Path -LiteralPath $executable -PathType Leaf)) { throw 'Expected observer executable was not produced.' }
Copy-Item -LiteralPath $executable -Destination (Join-Path $result 'PR52582LifecycleObserver.exe')
Copy-Item -LiteralPath (Join-Path $writers 'verified-original-nuget.private.json') -Destination $result
$packageSeals = @(
    foreach ($file in Get-ChildItem -LiteralPath $writers -Recurse -File |
        Where-Object { $_.Name -like '*.nupkg' -or $_.Name -like '*.nupkg.sha512' -or
            $_.Name -eq 'project.assets.json' -or $_.Name -eq 'vcpkg-lock.json' }) {
        @{ path = $file.FullName; bytes = $file.Length; sha256 = (Get-FileHash $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant() }
    }
)
Write-Json -Value @{
    number = 52582
    head_sha = $actualHead
    tree_sha = $actualTree
    lease_id = $LeaseId
    job_source_sha = $env:GITHUB_SHA
    job_run_id = $env:GITHUB_RUN_ID
    compiler_exit_code = $exitCode
    observer_sha256 = (Get-FileHash $executable -Algorithm SHA256).Hash.ToLowerInvariant()
    observer_bytes = (Get-Item $executable).Length
    restored_package_receipts = $packageSeals
    lifecycle_executed = $false
} -Path (Join-Path $result 'compile-result.private.json')
