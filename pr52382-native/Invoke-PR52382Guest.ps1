[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$SourceRoot,
    [Parameter(Mandatory)][string]$InputRoot,
    [Parameter(Mandatory)][string]$ReceiptRoot,
    [Parameter(Mandatory)][string]$DotNetRoot
)
$ErrorActionPreference = 'Stop'
$Head = '8521c40d6ac95cea2e28a5e3fc012bd4ebe78474'
$Tree = '127cf5e7dba99c3d10d738987472cbb3637ecfe3'
$VS = 'C:\Program Files\Microsoft Visual Studio\18\Enterprise'
$MSBuild = "$VS\MSBuild\Current\Bin\amd64\MSBuild.exe"
$VcpkgRoot = "$VS\VC\vcpkg"
$NuGet = Join-Path $InputRoot 'payloads\nuget.exe'
$Commands = [Collections.Generic.List[object]]::new()
$ActualInputs = [Collections.Generic.List[object]]::new()
$ExpectedOutputs = [Collections.Generic.List[object]]::new()
$WriterBindings = [Collections.Generic.List[object]]::new()

function Seal([string]$Path) {
    $item = Get-Item -LiteralPath $Path
    [pscustomobject]@{ path = $item.FullName; bytes = $item.Length; sha256 = (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() }
}
function Save([string]$Name, $Value) {
    $Value | ConvertTo-Json -Depth 45 | Set-Content -LiteralPath (Join-Path $ReceiptRoot $Name) -Encoding utf8
}
function Run([string]$Exe, [string[]]$Arguments, [string]$Name) {
    $log = Join-Path $ReceiptRoot "$Name.log"
    & $Exe @Arguments 2>&1 | Out-File -LiteralPath $log -Encoding utf8
    $code = $LASTEXITCODE
    $Commands.Add([pscustomobject]@{ executable = $Exe; arguments = $Arguments; exit_code = $code; log = $log })
    if ($code -ne 0) { throw "$Name failed ($code); exact log $log" }
    return Get-Content -LiteralPath $log -Raw
}
function AuditImports([string]$ExpandedFile) {
    $text = Get-Content -LiteralPath $ExpandedFile -Raw
    $paths = @([regex]::Matches($text, '(?m)^\s*([A-Za-z]:[\\/][^<>\r\n]+(?:\.props|\.targets|\.task|\.vcxproj|\.csproj))\s*$') |
        ForEach-Object { $_.Groups[1].Value.Trim() } | Sort-Object -Unique)
    foreach ($path in $paths) {
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Named expanded import missing: $path" }
        $ActualInputs.Add((Seal $path))
    }
    [xml]$xml = $text
    $edges = @($xml.SelectNodes("//*[local-name()='Exec' or local-name()='MSBuild' or local-name()='UsingTask' or local-name()='WriteLinesToFile' or local-name()='MakeDir' or local-name()='Copy' or local-name()='Delete']") |
        ForEach-Object { $_.OuterXml })
    Save (([IO.Path]::GetFileNameWithoutExtension($ExpandedFile)) + '-child-writer-edges.json') $edges
    if ($text -match '(?i)<Exec\b[^>]*Command="[^"]*(?:SendInput|SetClipboard|PowerToys\.exe\s|Register-ScheduledTask|regsvr32|rundll32)') {
        throw "Unexpected app/UI/registration activation in original expanded source: $ExpandedFile"
    }
}

if ($env:PR52382_OWNED_GUEST -ne 'github-windows-2025-vs2026-20261129.326.1' -or
    [Environment]::OSVersion.Version.Build -lt 26100 -or
    $SourceRoot -notmatch '^D:\\a\\') {
    throw 'This executable is only for the explicitly assigned fresh disposable GitHub-hosted guest, never the shared host.'
}
New-Item -ItemType Directory -Path $ReceiptRoot -Force | Out-Null
Push-Location -LiteralPath $SourceRoot
try {
    $envNames = @([Environment]::GetEnvironmentVariables().Keys | ForEach-Object { [string]$_ })
    if (@($envNames | Where-Object { $_ -match '^(GH_TOKEN|GITHUB_TOKEN|ACTIONS_|NUGET_AUTH_TOKEN|VSS_NUGET|AZURE_|AWS_|GIT_ASKPASS|GIT_SSH|SSH_AUTH_SOCK|SSH_AGENT_PID)' }).Count) {
        throw 'Unexpected workflow/auth credential route reached product child; no values read or logged.'
    }
    if ($env:VCPKG_KEEP_ENV_VARS -or $env:CscToolExe -or $env:VbcToolExe -or $env:POWERTOYS_DISABLE_SPECTRE) {
        throw 'Unexpected compiler/environment/security override; preserve original providers and mitigation.'
    }
    if ((Run git @('rev-parse', 'HEAD') 'head').Trim() -ne $Head -or
        (Run git @('rev-parse', 'HEAD^{tree}') 'tree').Trim() -ne $Tree) { throw 'Original exact head/tree changed' }
    $Live = Invoke-RestMethod -Uri 'https://api.github.com/repos/microsoft/PowerToys/pulls/52382'
    Save 'upstream-gate.private.json' $Live
    if ($Live.state -ne 'open' -or $Live.draft -or $Live.merged -or $Live.head.sha -ne $Head -or
        $Live.updated_at -ne '2026-11-26T18:28:01Z') { throw 'Upstream head/activity changed; stop obsolete original job' }
    $raw = Get-Content -LiteralPath (Join-Path $InputRoot 'original-full-raw-source.private.json') -Raw | ConvertFrom-Json
    foreach ($file in $raw.files) {
        $path = Join-Path $SourceRoot ($file.relative_path.Replace('/', '\'))
        if ((Seal $path).sha256 -ne $file.sha256) { throw "Raw original source drift: $($file.relative_path)" }
    }
    $expected = Get-Content -LiteralPath (Join-Path $InputRoot 'expected-guest-tools.private.json') -Raw | ConvertFrom-Json
    foreach ($tool in $expected.tools) {
        $actual = Seal $tool.path
        if ($actual.sha256 -ne $tool.sha256 -or $actual.bytes -ne $tool.bytes) { throw "Actual guest tool changed: $($tool.path)" }
        $ActualInputs.Add($actual)
        if ($tool.path -notlike '*\vcpkg.exe' -and (Get-AuthenticodeSignature -LiteralPath $tool.path).Status -ne 'Valid') {
            throw "Actual guest original tool signature failed: $($tool.path)"
        }
    }
    $sdk = Get-Content -LiteralPath (Join-Path $InputRoot 'sdk11-original-archive.private.json') -Raw | ConvertFrom-Json
    foreach ($entry in $sdk.entries) {
        $path = Join-Path $DotNetRoot ($entry.path -replace '^\./', '' -replace '/', '\')
        if ((Seal $path).sha256 -ne $entry.sha256) { throw "Original SDK archive member mismatch: $($entry.path)" }
    }
    $nugetReceipt = Get-Content -LiteralPath (Join-Path $InputRoot 'nuget-original6.6.1.private.json') -Raw | ConvertFrom-Json
    if ((Seal $NuGet).sha256 -ne $nugetReceipt.sha256 -or (Get-AuthenticodeSignature -LiteralPath $NuGet).Status -ne 'Valid') {
        throw 'Original NuGet6.6.1 identity/signature mismatch'
    }
    if ((Get-AuthenticodeSignature -LiteralPath (Join-Path $DotNetRoot 'dotnet.exe')).Status -ne 'Valid') {
        throw 'Original SDK host signature mismatch'
    }
    $env:DOTNET_ROOT = $DotNetRoot
    $env:DOTNET_MSBUILD_SDK_RESOLVER_CLI_DIR = $DotNetRoot
    $env:PATH = "$DotNetRoot;$(Split-Path $NuGet);$env:PATH"
    $env:BuildTests = 'true'
    $env:BUILD_SOURCEVERSION = $Head
    if ((Run (Join-Path $DotNetRoot 'dotnet.exe') @('--version') 'dotnet-version').Trim() -ne '11.0.100') {
        throw 'Own original global.json SDK identity mismatch'
    }
    if ((Run "$VcpkgRoot\vcpkg.exe" @('version') 'vcpkg-version') -notmatch '2026-09-26-51bf87ca6e9bf3e622d84ff323bd202ab1ca0c0b') {
        throw 'Actual selected vcpkg implementation commit changed'
    }
    $vp = "$VcpkgRoot\scripts\buildsystems\msbuild"
    $nativeSourceWhitelist = Get-Content -LiteralPath (Join-Path $InputRoot 'installed-native-source-whitelist.private.json') -Raw | ConvertFrom-Json
    foreach ($source in $nativeSourceWhitelist.files) {
        $actual = Seal (Join-Path $VcpkgRoot $source.vcpkg_relative_path)
        $ActualInputs.Add($actual)
        if ($actual.sha256 -ne $source.sha256 -or $actual.bytes -ne $source.bytes) {
            throw "Actual installed native source drift before evaluation: $($actual.path); expected $($source.sha256), actual $($actual.sha256); do not redirect/bypass"
        }
    }
    $targets = Get-Content -LiteralPath "$vp\vcpkg.targets" -Raw
    $install = Get-Content -LiteralPath "$vp\support\InstallImplementation.targets" -Raw
    if (-not $targets.Contains('RemoveProperties="$(_ZVcpkgGlobalPropertyNames)"') -or
        -not $install.Contains('--x-install-root=$(_ZVcpkgInstalledDir)') -or
        -not $install.Contains('RestoreEnvVars')) { throw 'Actual installed child whitelist/restore/install source differs from audited implementation' }
    if (Test-Path -LiteralPath "$VcpkgRoot\bootstrap-vcpkg.bat") {
        $ActualInputs.Add((Seal "$VcpkgRoot\bootstrap-vcpkg.bat"))
        throw "Newly present named bootstrap source requires exact audit before evaluating activation: $VcpkgRoot\bootstrap-vcpkg.bat; no bootstrap disabled or bypassed"
    }
    $userVcpkgConfig = Join-Path $env:LOCALAPPDATA 'vcpkg\vcpkg-configuration.json'
    if (Test-Path -LiteralPath $userVcpkgConfig) {
        throw "Unexpected original guest vcpkg global provider input: $userVcpkgConfig; do not bypass or delete it"
    }
    $factoryAssembly = "$VS\MSBuild\Current\Bin\amd64\Microsoft.Build.Tasks.Core.dll"
    $factory = Get-Item -LiteralPath $factoryAssembly
    $ActualInputs.Add((Seal $factoryAssembly))
    if ($factory.VersionInfo.ProductVersion -notlike '*8df097b6fde5c4f0c66326c9a68d450cfa1810c6*' -or
        (Get-AuthenticodeSignature -LiteralPath $factoryAssembly).Status -ne 'Valid') {
        throw "Actual factory source/signing identity differs: $factoryAssembly, product $($factory.VersionInfo.ProductVersion); audited commit 8df097b6fde5c4f0c66326c9a68d450cfa1810c6"
    }
    foreach ($compilerPath in @("$VS\MSBuild\Current\Bin\Roslyn\csc.exe", "$VS\MSBuild\Current\Bin\amd64\MSBuildTaskHost.exe")) {
        $ActualInputs.Add((Seal $compilerPath))
        if ((Get-AuthenticodeSignature -LiteralPath $compilerPath).Status -ne 'Valid') { throw "Actual original factory child signing failed: $compilerPath" }
    }
    foreach ($path in @(
        Get-ChildItem -LiteralPath $vp -File -Recurse | Where-Object Extension -In '.props', '.targets', '.task', '.ps1' | Select-Object -ExpandProperty FullName
        "$VS\MSBuild\Current\Bin\amd64\Microsoft.Build.Tasks.Core.dll"
        "$VS\MSBuild\Current\Bin\amd64\Microsoft.Build.Framework.dll"
        "$VS\MSBuild\Current\Bin\amd64\Microsoft.Build.Utilities.Core.dll"
        Get-ChildItem -LiteralPath "$VS\MSBuild\Current\Bin\Roslyn" -File -Recurse | Select-Object -ExpandProperty FullName
    )) { $ActualInputs.Add((Seal $path)) }
    $nativePlatformInputRoots = @(
        "$VS\VC\Tools\MSVC\14.52.37025",
        "${env:ProgramFiles(x86)}\Windows Kits\10\Include\10.0.26100.0",
        "${env:ProgramFiles(x86)}\Windows Kits\10\Lib\10.0.26100.0",
        "${env:ProgramFiles(x86)}\Windows Kits\10\References\10.0.26100.0",
        "${env:ProgramFiles(x86)}\Windows Kits\10\UnionMetadata\10.0.26100.0",
        "${env:ProgramFiles(x86)}\Windows Kits\10\bin\10.0.26100.0"
    )
    foreach ($root in $nativePlatformInputRoots) {
        if (-not (Test-Path -LiteralPath $root -PathType Container)) { throw "Named original platform input root missing: $root" }
        Get-ChildItem -LiteralPath $root -File -Recurse | ForEach-Object { $ActualInputs.Add((Seal $_.FullName)) }
    }
    Save 'actual-original-tool-native-child-inputs.private.json' $ActualInputs
    Save 'owned-guest-writer-roots.private.json' @{
        source = $SourceRoot; profile = $env:USERPROFILE; local_app_data = $env:LOCALAPPDATA; roaming_app_data = $env:APPDATA
        temp = $env:TEMP; tmp = $env:TMP; vs_root = $VS; vcpkg_root = $VcpkgRoot
        original_vcpkg_installed_root = "$SourceRoot\vcpkg_installed\x64"
        dotnet_root = $DotNetRoot; receipts = $ReceiptRoot
        user_profile_and_known_folders_not_redirected = $true
        entire_guest_task_owned = $true; product_credential_environment_values_read = $false
        original_app_ui_hook_clipboard_runtime = $false
    }
    $packages = Get-Content -LiteralPath (Join-Path $InputRoot 'native-package-payloads.private.json') -Raw | ConvertFrom-Json
    foreach ($package in $packages) {
        $archive = Join-Path $InputRoot ("payloads\" + [IO.Path]::GetFileName($package.path))
        if ((Get-FileHash -LiteralPath $archive -Algorithm SHA512).Hash.ToLowerInvariant() -ne $package.sha512) {
            throw "Recovered exact package payload changed: $($package.id)"
        }
        Run $NuGet @('verify', '-Signatures', $archive, '-Verbosity', 'detailed') ("signature-" + $package.id) | Out-Null
    }
    $configs = Get-Content -LiteralPath (Join-Path $InputRoot 'original-packages-config-union.private.json') -Raw | ConvertFrom-Json
    foreach ($config in $configs) {
        $path = Join-Path $SourceRoot $config.relative_path
        if ([IO.Path]::GetFileName($path) -ne 'packages.config' -or $path.Contains(':SDK')) { throw 'Invalid packages.config input; SDK annotations must not be sent to NuGet' }
        Run $NuGet @('restore', $path, '-PackagesDirectory', "$SourceRoot\packages", '-NonInteractive', '-Verbosity', 'detailed') ("restore-" + ($config.relative_path -replace '[\\/.]', '-')) | Out-Null
    }
    foreach ($package in $packages) {
        $actual = Join-Path $SourceRoot ("packages\$($package.id).$($package.version)\$($package.id).$($package.version).nupkg")
        if ((Get-FileHash -LiteralPath $actual -Algorithm SHA512).Hash.ToLowerInvariant() -ne $package.sha512) {
            throw "Original-provider restored package differs from frozen payload: $($package.id)"
        }
        $ActualInputs.Add((Seal $actual))
        foreach ($entry in $package.contents) {
            if ($entry.path -notmatch '\.(props|targets|tasks|h|hpp|cpp|c|dll|exe|lib|winmd|json|config|ps1|cmd|bat|idl|tlb|natvis|natstepfilter)$') { continue }
            $extracted = Join-Path (Split-Path $actual) $entry.path.Replace('/', '\')
            $seal = Seal $extracted
            if ($seal.sha256 -ne $entry.sha256 -or $seal.bytes -ne $entry.bytes) { throw "Restored original native input differs: $($package.id):$($entry.path)" }
            $ActualInputs.Add($seal)
        }
    }
    $projects = Get-Content -LiteralPath (Join-Path $InputRoot 'original-22-project-closure.private.json') -Raw | ConvertFrom-Json
    $common = @('/nologo', '/p:Platform=x64', '/p:Configuration=Debug', '/p:VisualStudioVersion=18.0', '/p:BuildTests=true', "/p:SolutionDir=$SourceRoot\")
    $rootProject = Join-Path $SourceRoot 'src\modules\launcher\Wox.Test\Wox.Test.csproj'
    Run $MSBuild (@($rootProject) + $common + @('/t:Restore', '/p:RestorePackagesConfig=true', "/bl:$ReceiptRoot\original-restore.binlog")) 'original-root-restore' | Out-Null
    foreach ($project in $projects) {
        $path = Join-Path $SourceRoot $project.relative_path
        $name = [IO.Path]::GetFileNameWithoutExtension($path)
        $expanded = Join-Path $ReceiptRoot "$name-expanded.xml"
        Run $MSBuild (@($path) + $common + @("/pp:$expanded")) "$name-expanded-imports" | Out-Null
        AuditImports $expanded
        if ($path.EndsWith('.vcxproj')) {
            $props = Run $MSBuild (@($path) + $common + @('-getProperty:PlatformToolset,VCToolsVersion,WindowsTargetPlatformVersion,VcpkgRoot,VcpkgApplocalDeps,VcpkgInstalledDir,VcpkgEnableManifest,VcpkgAdditionalInstallOptions,OutDir,IntDir,TLogLocation,TargetPath,CppWinRTOutputDir,CompilerGeneratedFilesOutputPath')) "$name-effective-properties"
            $p = ($props | ConvertFrom-Json).Properties
            if ($p.PlatformToolset -ne 'v145' -or $p.VCToolsVersion -ne '14.52.37025' -or
                $p.WindowsTargetPlatformVersion -ne '10.0.26100.0' -or $p.VcpkgRoot.TrimEnd('\') -ne $VcpkgRoot -or
                $p.VcpkgApplocalDeps -ne 'false' -or $p.VcpkgEnableManifest -ne 'true' -or
                $p.VcpkgAdditionalInstallOptions -or
                $p.VcpkgInstalledDir.TrimEnd('\') -ne "$SourceRoot\vcpkg_installed\x64") {
                throw "Own original effective native provider/tool/child binding differs: $name"
            }
        } else {
            $props = Run $MSBuild (@($path) + $common + @('-getProperty:TargetPath,OutDir,IntermediateOutputPath,ProjectAssetsFile,TargetFramework,OutputType,CompilerGeneratedFilesOutputPath')) "$name-effective-properties"
            $p = ($props | ConvertFrom-Json).Properties
        }
        if ($p.TargetPath) { $ExpectedOutputs.Add([pscustomobject]@{ project = $project.relative_path; path = $p.TargetPath }) }
        $WriterBindings.Add([pscustomobject]@{ project = $project.relative_path; directory = Split-Path $path; properties = $p })
    }
    Save 'actual-original-project-writer-bindings.private.json' $WriterBindings
    $archiveRoots = @("$SourceRoot\packages", (Join-Path $env:USERPROFILE '.nuget\packages'))
    $archives = @($archiveRoots | Where-Object { Test-Path -LiteralPath $_ } | ForEach-Object {
        Get-ChildItem -LiteralPath $_ -File -Filter '*.nupkg' -Recurse
    })
    foreach ($archive in $archives) {
        Run $NuGet @('verify', '-Signatures', $archive.FullName, '-Verbosity', 'detailed') ("restored-signature-" + $archive.Name) | Out-Null
        $ActualInputs.Add((Seal $archive.FullName))
    }
    Save 'actual-prebuild-import-package-hashes.private.json' $ActualInputs
    $build = Join-Path $SourceRoot 'tools\build\build.cmd'
    Push-Location -LiteralPath (Split-Path $rootProject)
    try { Run $build @('-Platform', 'x64', '-Configuration', 'Debug') 'original-Wox-Test-build' | Out-Null }
    finally { Pop-Location }
    $outputHashes = @($ExpectedOutputs | ForEach-Object {
        if (-not (Test-Path -LiteralPath $_.path -PathType Leaf)) { throw "Original graph output missing after root build: $($_.project):$($_.path)" }
        [pscustomobject]@{ project = $_.project; output = Seal $_.path }
    })
    Save 'actual-original-graph-output-hashes.private.json' $outputHashes
    $generatedRoots = @($WriterBindings | ForEach-Object {
        $binding = $_
        @($binding.properties.IntDir, $binding.properties.IntermediateOutputPath,
            $binding.properties.CppWinRTOutputDir, $binding.properties.CompilerGeneratedFilesOutputPath,
            (Join-Path $binding.directory 'obj'), (Join-Path $binding.directory 'Generated Files')) |
            Where-Object { $_ } | ForEach-Object {
                if ([IO.Path]::IsPathRooted($_)) { [IO.Path]::GetFullPath($_) }
                else { [IO.Path]::GetFullPath((Join-Path $binding.directory $_)) }
            }
    } | Sort-Object -Unique)
    $generatedHashes = @($generatedRoots | Where-Object { Test-Path -LiteralPath $_ -PathType Container } |
        ForEach-Object { Get-ChildItem -LiteralPath $_ -File -Recurse | ForEach-Object { Seal $_.FullName } })
    Save 'actual-original-generated-intermediate-hashes.private.json' $generatedHashes
    $versionHeader = Join-Path $SourceRoot 'src\common\version\Generated Files\version_gen.h'
    Save 'actual-original-version-generator-output.private.json' (Seal $versionHeader)
    $nativeClosureRoots = @(
        "$SourceRoot\vcpkg_installed\x64",
        (Join-Path $env:LOCALAPPDATA 'vcpkg\registries'),
        (Join-Path $env:LOCALAPPDATA 'vcpkg\downloads'),
        (Join-Path $env:LOCALAPPDATA 'vcpkg\archives'),
        "$VcpkgRoot\buildtrees", "$VcpkgRoot\packages", "$VcpkgRoot\downloads"
    )
    $nativeClosure = @($nativeClosureRoots | Where-Object { Test-Path -LiteralPath $_ } | ForEach-Object {
        Get-ChildItem -LiteralPath $_ -File -Recurse | ForEach-Object { Seal $_.FullName }
    })
    Save 'actual-original-native-registry-port-artifact-hashes.private.json' $nativeClosure
    $baseline = Get-Content -LiteralPath (Join-Path $InputRoot 'vcpkg-baseline-closure.private.json') -Raw | ConvertFrom-Json
    $portRoots = @((Join-Path $env:LOCALAPPDATA 'vcpkg\registries\git-trees'), "$VcpkgRoot\ports") |
        Where-Object { Test-Path -LiteralPath $_ }
    $actualPortFiles = @($portRoots | ForEach-Object { Get-ChildItem -LiteralPath $_ -File -Recurse })
    $portBindings = @($baseline.raw_inputs | ForEach-Object {
        $expectedPort = $_
        $leaf = [IO.Path]::GetFileName($_.path)
        $matched = @($actualPortFiles | Where-Object Name -EQ $leaf | Where-Object {
            (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant() -eq $expectedPort.sha256
        } | ForEach-Object { Seal $_.FullName })
        if (-not $matched.Count) { throw "Selected native registry port source not proven against frozen baseline: $($expectedPort.path)" }
        [pscustomobject]@{ original_repository_path = $expectedPort.repository_path; expected_sha256 = $expectedPort.sha256; actual_matches = $matched }
    })
    Save 'actual-frozen-baseline-port-bindings.private.json' $portBindings
    Save 'native-result.private.json' @{
        number = 52382; head_sha = $Head; tree_sha = $Tree; phase = 'original_headless_build_passed'
        commands = $Commands; original_root = $rootProject; original_project_graph_count = 22
        original_native_project_count = 6; source_literal_lane = 'unchanged original'
        product_runtime_tests_executed = $false; clipboard_ui_hooks_executed = $false
        passing_runtime_or_trx_claimed = $false; remaining_eight_original_builds_complete = $false
        outputs = $outputHashes
    }
} catch {
    Save 'native-failure.private.json' @{
        number = 52382; head_sha = $Head; tree_sha = $Tree; phase = 'actual_named_native_input_or_headless_build_failure'
        error = $_.Exception.Message; commands = $Commands; actual_input_hashes = $ActualInputs
        product_runtime_tests_executed = $false; clipboard_ui_hooks_executed = $false
    }
    throw
} finally {
    Save 'actual-command-receipts.private.json' $Commands
    Pop-Location
}
