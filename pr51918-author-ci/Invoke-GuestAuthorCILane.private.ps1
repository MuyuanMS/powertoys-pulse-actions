[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$InputPacket,
    [Parameter(Mandatory)][string]$FrozenInputContract,
    [Parameter(Mandatory)][string]$CoordinatorLeaseId,
    [string]$Root='D:\p51918-author-ci'
)
$ErrorActionPreference='Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_OS -ne 'Windows' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted') {
    throw 'Separate coordinator-owned disposable hosted Windows guest only.'
}
if ([string]::IsNullOrWhiteSpace($CoordinatorLeaseId)) { throw 'An actual new sole native lease is required.' }
if (Test-Path -LiteralPath $Root) { throw 'Use an empty fresh lane root; never reuse historical outputs.' }
$InputPacket=(Resolve-Path -LiteralPath $InputPacket).Path
$FrozenInputContract=(Resolve-Path -LiteralPath $FrozenInputContract).Path
$contract=Get-Content -LiteralPath $FrozenInputContract -Raw|ConvertFrom-Json
if ($contract.number -ne 51918 -or $contract.head_sha -ne 'd6fd359a5a30806e5d742174c1beb3037895d5b9') { throw 'Wrong pinned source contract.' }
$python=(Get-Command python.exe -ErrorAction Stop).Source
$pwsh=(Get-Command pwsh.exe -ErrorAction Stop).Source
$git=(Get-Command git.exe -ErrorAction Stop).Source
$windows=[Environment]::GetFolderPath([Environment+SpecialFolder]::Windows)
$profile=[Environment]::GetFolderPath([Environment+SpecialFolder]::UserProfile)
$roaming=[Environment]::GetFolderPath([Environment+SpecialFolder]::ApplicationData)
$local=[Environment]::GetFolderPath([Environment+SpecialFolder]::LocalApplicationData)
$source="$Root\source"
$packages="$Root\packages"
$null=New-Item -ItemType Directory -Path $Root,"$Root\logs","$Root\scratch","$Root\binary-cache","$Root\tools",$source,$packages
$deadline=[datetimeoffset]::UtcNow.AddMinutes(90)
$environment=@{
    SystemRoot=$windows; WINDIR=$windows; OS='Windows_NT'; PROCESSOR_ARCHITECTURE='AMD64'
    SystemDrive=[IO.Path]::GetPathRoot($windows).TrimEnd('\'); ComSpec="$windows\System32\cmd.exe"
    ProgramFiles=[Environment]::GetFolderPath([Environment+SpecialFolder]::ProgramFiles)
    'ProgramFiles(x86)'=[Environment]::GetFolderPath([Environment+SpecialFolder]::ProgramFilesX86)
    ProgramW6432=[Environment]::GetFolderPath([Environment+SpecialFolder]::ProgramFiles)
    ProgramData=[Environment]::GetFolderPath([Environment+SpecialFolder]::CommonApplicationData)
    USERPROFILE=$profile; APPDATA=$roaming; LOCALAPPDATA=$local
    TEMP="$Root\scratch"; TMP="$Root\scratch"; NUGET_SCRATCH="$Root\scratch"
    NUGET_PACKAGES=$packages; NUGET_HTTP_CACHE_PATH="$Root\nuget-http"; NUGET_PLUGINS_CACHE_PATH="$Root\nuget-plugins"
    PATH="$(Split-Path $python -Parent);$(Split-Path $git -Parent);$windows\System32;$windows\System32\WindowsPowerShell\v1.0"
    PYTHONUTF8='1'; VCPKG_BINARY_SOURCES='clear'; VCPKG_DEFAULT_BINARY_CACHE="$Root\binary-cache"
    VCPKG_DOWNLOADS="$Root\vcpkg-downloads"; VCPKG_REGISTRIES_CACHE="$Root\vcpkg-registries"
    VCPKG_DISABLE_METRICS='1'
    VcpkgAdditionalInstallOptions="--x-buildtrees-root=$Root\vcpkg-buildtrees --x-packages-root=$Root\vcpkg-packages"
}
function Run([string]$Name,[string]$Executable,[string[]]$Arguments) {
    $remaining=$deadline-[datetimeoffset]::UtcNow
    if ($remaining.TotalSeconds -le 0) { throw 'Bounded author-CI lane expired.' }
    $info=[Diagnostics.ProcessStartInfo]::new()
    $info.FileName=$Executable; $info.WorkingDirectory=$source; $info.UseShellExecute=$false; $info.CreateNoWindow=$true
    $info.RedirectStandardOutput=$true; $info.RedirectStandardError=$true; $info.Environment.Clear()
    foreach ($entry in $environment.GetEnumerator()) { $info.Environment[$entry.Key]=[string]$entry.Value }
    foreach ($argument in $Arguments) { $info.ArgumentList.Add($argument) }
    $process=[Diagnostics.Process]::new()
    $process.StartInfo=$info
    try {
        $started=[datetimeoffset]::UtcNow.ToString('o')
        $null=$process.Start()
        $stdout=$process.StandardOutput.ReadToEndAsync()
        $stderr=$process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit([int][Math]::Min($remaining.TotalMilliseconds,5400000))) {
            $process.Kill($true); $process.WaitForExit()
            throw "Actual bounded operation timed out: $Name"
        }
        $text=$stdout.GetAwaiter().GetResult()
        $text|Set-Content -LiteralPath "$Root\logs\$Name.stdout.log"
        $stderr.GetAwaiter().GetResult()|Set-Content -LiteralPath "$Root\logs\$Name.stderr.log"
        @{name=$Name;executable=$Executable;arguments=$Arguments;pid=$process.Id;started_at=$started;exit_code=$process.ExitCode}|
            ConvertTo-Json -Depth 5|Set-Content -LiteralPath "$Root\logs\$Name.exit.private.json"
        if ($process.ExitCode) { throw "Actual author-CI lane failure: $Name; retain receipts, no substitutions." }
        return $text
    } finally { $process.Dispose() }
}
function Copy-Tree([string]$From,[string]$To) {
    $null=New-Item -ItemType Directory -Path $To -Force
    foreach ($file in Get-ChildItem -LiteralPath $From -Recurse -File -Force) {
        $relative=$file.FullName.Substring($From.TrimEnd('\').Length+1)
        $target=Join-Path $To $relative
        $null=New-Item -ItemType Directory -Path (Split-Path $target -Parent) -Force
        $hash=(Get-FileHash -LiteralPath $file.FullName).Hash
        if (-not(Test-Path -LiteralPath $target)) { Copy-Item -LiteralPath $file.FullName -Destination $target }
        if ((Get-Item -LiteralPath $target).Length -ne $file.Length -or (Get-FileHash -LiteralPath $target).Hash -ne $hash) {
            throw "Conflicting or corrupted licensed/source copy: $relative"
        }
    }
}
function Microsoft-Signed([string]$Path) {
    $signature=Get-AuthenticodeSignature -LiteralPath $Path
    if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch 'O=Microsoft Corporation') {
        throw "Current producer signature not qualified: $Path; status=$($signature.Status)"
    }
}
function Seal([string]$Name,[string]$Path) {
    $null=Run $Name $python @("$PSScriptRoot\Seal-GuestRoots.private.py",$Path)
}
$null=Run 'VerifyReusedSourceAndLicensedPackages' $python @("$PSScriptRoot\Seal-GuestRoots.private.py",'--verify-reused',$InputPacket,$FrozenInputContract)
Copy-Tree "$InputPacket\inputs\source" $source
foreach ($set in @('packages-base','packages-three','packages-two')) { Copy-Tree "$InputPacket\inputs\$set" $packages }
if (Test-Path -LiteralPath "$source\vcpkg_installed") { throw 'No historical installed native inputs may enter this lane.' }
foreach ($project in $contract.projects) {
    if (-not(Test-Path -LiteralPath (Join-Path $source $project) -PathType Leaf)) { throw "Missing original project: $project" }
}
[xml]$legacy=Get-Content -LiteralPath "$source\packages.config" -Raw
foreach ($package in $legacy.packages.package) {
    $cache=Join-Path $packages "$(([string]$package.id).ToLowerInvariant())\$($package.version)"
    if (Test-Path -LiteralPath $cache) { Copy-Tree $cache "$source\packages\$($package.id).$($package.version)" }
}
foreach ($package in @(
    @{id='microsoft.windows.cppwinrt';version='2.0.250303.1';directory='Microsoft.Windows.CppWinRT.2.0.250303.1'},
    @{id='microsoft.windows.implementationlibrary';version='1.0.260126.7';directory='Microsoft.Windows.ImplementationLibrary.1.0.260126.7'}
)) {
    Copy-Tree "$packages\$($package.id)\$($package.version)" "$source\packages\$($package.directory)"
}
foreach ($directory in @("$source\packages\Microsoft.Windows.CppWinRT.2.0.250303.1","$source\packages\Microsoft.Windows.ImplementationLibrary.1.0.260126.7")) {
    if (-not(Test-Path -LiteralPath $directory)) { throw "Genuine late native import missing: $directory" }
}
& "$PSScriptRoot\Get-GuestOriginalSDK.private.ps1" -InputPacket $Root
Expand-Archive -LiteralPath "$Root\inputs\dotnet-sdk-10.0.403-win-x64.zip" -DestinationPath "$Root\dotnet"
$environment.DOTNET_ROOT="$Root\dotnet"; $environment.DOTNET_ROOT_X64="$Root\dotnet"
$environment.DOTNET_CLI_HOME="$Root\dotnet-home"; $environment.DOTNET_MSBUILD_SDK_RESOLVER_CLI_DIR="$Root\dotnet"
$environment.PATH="$Root\dotnet;$($environment.PATH)"
Microsoft-Signed $pwsh
$vswhere='C:\Program Files (x86)\Microsoft Visual Studio\Installer\vswhere.exe'
Microsoft-Signed $vswhere
$vs=(Run 'AuthorVS18Selection' $vswhere @('-latest','-version','[18.0,19.0)','-requires','Microsoft.VisualStudio.Component.VC.Tools.x86.x64','-property','installationPath')).Trim()
if (-not $vs -or -not(Test-Path -LiteralPath $vs)) { throw 'Current hosted guest lacks source-required stable VS18 native component.' }
$environment.VSINSTALLDIR="$vs\"; $environment.VisualStudioVersion='18.0'
$instances=Run 'CurrentVS18ProducerInventory' $vswhere @('-latest','-version','[18.0,19.0)','-requires','Microsoft.VisualStudio.Component.VC.Tools.x86.x64','-include','packages','-format','json')
$instance=($instances|ConvertFrom-Json)[0]
$metadata=@()
foreach ($name in @('catalog.json','state.packages.json')) {
    $path="C:\ProgramData\Microsoft\VisualStudio\Packages\_Instances\$($instance.instanceId)\$name"
    if (Test-Path -LiteralPath $path -PathType Leaf) {
        $metadata+=@{path=$path;sha256=(Get-FileHash -LiteralPath $path).Hash;bytes=(Get-Item -LiteralPath $path).Length}
    }
}
@{
    instance_id=$instance.instanceId;installation_version=$instance.installationVersion
    installation_path=$vs;catalog=$instance.catalog
    packages=$instance.packages|Select-Object id,version,type
    producer_metadata_seals=$metadata;provider_origin='Actual licensed current hosted guest image, not a shared-host installed tree upload'
}|ConvertTo-Json -Depth 10|Set-Content -LiteralPath "$Root\logs\current-producer-inventory.private.json"
$policy=Run 'OriginalAuthorCompilerPolicy' $pwsh @('-NoProfile','-File',"$source\.pipelines\verifyAndSetLatestVCToolsVersion.ps1")
if ($policy -notmatch 'Skipping VCToolsVersion override' -or $policy -match 'task.setvariable variable=VCToolsVersion') {
    throw 'Original author policy did not permit natural current MSVC selection on this guest.'
}
$vcpkgVs=(Run 'AuthorVcpkgSelection' $vswhere @('-latest','-requires','Microsoft.VisualStudio.Component.Vcpkg','-property','installationPath')).Trim()
if ($vcpkgVs) {
    $vcpkg=Join-Path $vcpkgVs 'VC\vcpkg'
} else {
    $null=Run 'AuthorVcpkgClone' $git @('clone','https://github.com/microsoft/vcpkg',"$source\deps\vcpkg")
    $vcpkg="$source\deps\vcpkg"
    $null=Run 'AuthorVcpkgBootstrap' "$windows\System32\cmd.exe" @('/d','/c',"`"$vcpkg\bootstrap-vcpkg.bat`" -disableMetrics")
    $null=Run 'AuthorVcpkgCommit' $git @('-C',$vcpkg,'rev-parse','HEAD')
}
if (-not(Test-Path -LiteralPath "$vcpkg\scripts\buildsystems\msbuild\vcpkg.props")) { throw 'Actual original vcpkg integration provider missing.' }
$environment.VCPKG_ROOT=$vcpkg
$msbuild=Join-Path $vs 'MSBuild\Current\Bin\amd64\MSBuild.exe'
Microsoft-Signed $msbuild
$properties=@('/m:1','/nr:false','/nologo','/p:Configuration=Release','/p:Platform=x64',
    '/p:CIBuild=true','/p:BuildTests=true','/p:RestorePackagesConfig=true',
    '/p:UseSharedCompilation=false',
    '/p:SourceCommit=d6fd359a5a30806e5d742174c1beb3037895d5b9')
$native="$source\src\common\interop\PowerToys.Interop.vcxproj"
$configs=[Collections.Generic.List[string]]::new()
foreach ($relative in $contract.projects) {
    $directory=Split-Path (Join-Path $source $relative) -Parent
    while ($directory) { $configs.Add((Join-Path $directory 'NuGet.Config')); $directory=Split-Path $directory -Parent }
}
$configs.Add("$roaming\NuGet\NuGet.Config")
foreach ($directory in @("$roaming\NuGet\Config",'C:\Program Files (x86)\NuGet\Config')) {
    if (Test-Path -LiteralPath $directory) { foreach ($file in Get-ChildItem -LiteralPath $directory -Filter '*.config' -File -Recurse) { $configs.Add($file.FullName) } }
}
$settings=@()
foreach ($path in $configs|Select-Object -Unique) {
    if (-not(Test-Path -LiteralPath $path -PathType Leaf)) { continue }
    [xml]$xml=Get-Content -LiteralPath $path -Raw
    if ($xml.SelectNodes('//packageSourceCredentials|//clientCertificates').Count) { throw "Credential-bearing guest settings: $path; values withheld." }
    foreach ($add in $xml.SelectNodes('//add[@value]')) {
        $uri=$null
        if ([string]$add.key -match '(?i)password|token|apikey|credential|http_proxy\.user' -or
            ([Uri]::TryCreate([string]$add.value,[UriKind]::Absolute,[ref]$uri) -and $uri.UserInfo)) { throw "Credential-bearing guest setting: $path; values withheld." }
    }
    $settings+=@{path=$path;sha256=(Get-FileHash -LiteralPath $path).Hash}
}
$settings|ConvertTo-Json -Depth 5|Set-Content -LiteralPath "$Root\logs\guest-settings.private.json"
$selection=Run 'ActualNativePropertySelection' $msbuild (@($native,'/getProperty:VCToolsVersion,VCToolsInstallDir,PlatformToolset,WindowsTargetPlatformVersion,VcpkgRoot')+$properties)
$selected=($selection|ConvertFrom-Json).Properties
if ($selected.PlatformToolset -ne 'v145' -or $selected.WindowsTargetPlatformVersion -ne '10.0.26100.0' -or
    [version]$selected.VCToolsVersion -lt [version]'14.50') { throw 'Actual source evaluation did not preserve required VS18/v145/Windows26100 constraints.' }
$compiler=Join-Path $selected.VCToolsInstallDir 'bin\Hostx64\x64\cl.exe'
Microsoft-Signed $compiler
foreach ($name in @('link.exe','lib.exe','c1xx.dll','c2.dll')) {
    Microsoft-Signed (Join-Path (Split-Path $compiler -Parent) $name)
}
@{
    number=51918;head_sha=$contract.head_sha;lane='separate-author-ci-natural-current-VS18'
    coordinator_lease_id=$CoordinatorLeaseId;ImageOS=$env:ImageOS;ImageVersion=$env:ImageVersion
    OS=[Environment]::OSVersion.Version.ToString();actual_selected_native_properties=$selected
    compiler=@{path=$compiler;sha256=(Get-FileHash -LiteralPath $compiler).Hash;sha1=(Get-FileHash -LiteralPath $compiler -Algorithm SHA1).Hash}
    git=@{path=$git;sha256=(Get-FileHash -LiteralPath $git).Hash;file_version=(Get-Item -LiteralPath $git).VersionInfo.FileVersion}
    historical_native_142_and_metadata_reused=$false;historical_installed_tool_trees_reused=$false
    native_binary_cache='fresh empty, VCPKG_BINARY_SOURCES=clear; original manifest install stays enabled'
    actual_known_folders=@{profile=$profile;roaming=$roaming;local=$local}
    original_source_NuGet_config_unchanged=$true;security_disabled=$false
}|ConvertTo-Json -Depth 8|Set-Content -LiteralPath "$Root\logs\new-lane-provider-selection.private.json"
Seal 'SelectedMSBuildRoot' "$vs\MSBuild"
Seal 'SelectedCompilerRoot' ($selected.VCToolsInstallDir.TrimEnd('\'))
Seal 'SelectedNuGetResolverRoot' "$vs\Common7\IDE\CommonExtensions\Microsoft\NuGet"
Seal 'SelectedVcpkgProviderRoot' $vcpkg
Seal 'CurrentGuestGitRoot' (Split-Path (Split-Path $git -Parent) -Parent)
Seal 'CurrentWindows26100Includes' 'C:\Program Files (x86)\Windows Kits\10\Include\10.0.26100.0'
Seal 'CurrentWindows26100Libs' 'C:\Program Files (x86)\Windows Kits\10\Lib\10.0.26100.0'
Seal 'CurrentWindows26100Tools' 'C:\Program Files (x86)\Windows Kits\10\bin\10.0.26100.0'
Seal 'CurrentWindowsReferences' 'C:\Program Files (x86)\Windows Kits\10\References'
Seal 'CurrentWindowsUnionMetadata' 'C:\Program Files (x86)\Windows Kits\10\UnionMetadata'
Seal 'CurrentWindowsRedist' 'C:\Program Files (x86)\Windows Kits\10\Redist'
Seal 'ExactPrivateSDK' "$Root\dotnet"
Seal 'CurrentFramework64Provider' "$windows\Microsoft.NET\Framework64\v4.0.30319"
$project="$source\src\settings-ui\Settings.UI\PowerToys.Settings.csproj"
$null=Run 'OriginalAuthorCIRestore' $msbuild (@($project,'/t:Restore','/v:diagnostic',"/bl:$Root\logs\OriginalAuthorCIRestore.binlog")+$properties)
$null=Run 'OriginalAuthorCIImports' $msbuild (@($project,"/pp:$Root\logs\OriginalAuthorCIImports.xml")+$properties)
$null=Run 'OriginalAuthorCIBuild' $msbuild (@($project,'-graph','/t:Build','/v:diagnostic',"/bl:$Root\logs\OriginalAuthorCIBuild.binlog")+$properties)
$compilerCaches=Get-ChildItem -LiteralPath "$Root\vcpkg-buildtrees" -Filter CMakeCache.txt -Recurse -File -ErrorAction Stop
$observedCompilerPaths=@()
foreach ($cache in $compilerCaches) {
    foreach ($line in Get-Content -LiteralPath $cache.FullName) {
        if ($line -match '^CMAKE_C(?:XX)?_COMPILER:FILEPATH=(.+)$') {
            $observed=$Matches[1].Replace('/','\')
            if ([IO.Path]::GetFullPath($observed) -ine [IO.Path]::GetFullPath($compiler)) { throw 'Native dependency compiler differs from actual source-selected compiler; do not mix ABIs.' }
            $observedCompilerPaths+=$observed
        }
    }
}
if (-not $observedCompilerPaths.Count) { throw 'Fresh original native dependency compiler receipts missing; a passing managed build is insufficient.' }
Seal 'FreshNativeInstalledOutputs' "$source\vcpkg_installed\x64"
Seal 'PostBuildVcpkgProviderRoot' $vcpkg
if (Test-Path -LiteralPath "$Root\vcpkg-downloads") { Seal 'AcquiredNativeToolAndSourceInputs' "$Root\vcpkg-downloads" }
Seal 'GeneratedSourceAssetsAndOutputs' $source
@{
    number=51918;head_sha=$contract.head_sha;lane='separate-author-ci-natural-current-VS18'
    original_build_exit_code=0;native_dependency_compiler_paths=$observedCompilerPaths|Select-Object -Unique
    historical_packet_reused_for_native_or_tools=$false;approval_recommended=$false
    validation_scope='Focused original Settings.UI 20-project source graph, fresh native dependencies; no historical-environment PASS, tests, MWB UI/pairing or full upstream CI equivalence claimed.'
    completed_at=[datetimeoffset]::UtcNow.ToString('o')
}|ConvertTo-Json -Depth 6|Set-Content -LiteralPath "$Root\logs\validation-result.private.json"
