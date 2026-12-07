[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$SourceRoot,
    [Parameter(Mandatory)][string]$ReceiptRoot,
    [Parameter(Mandatory)][string]$NuGetExe,
    [Parameter(Mandatory)][string]$DotNetExe,
    [ValidateSet('original', 'literal', 'original-regression', 'candidate-regression')][string]$Lane = 'original',
    [ValidateSet('x64', 'ARM64')][string]$Platform = 'x64',
    [string]$VSRoot = 'C:\Program Files\Microsoft Visual Studio\18\Enterprise',
    [string]$SDKRoot = 'C:\Program Files (x86)\Windows Kits\10',
    [string]$VSTestExe = 'C:\Program Files\Microsoft Visual Studio\2022\Enterprise\Common7\IDE\Extensions\TestPlatform\vstest.console.exe',
    [switch]$CompileManagedHelper
)

$ErrorActionPreference = 'Stop'
$OriginalHead = 'b35ffc4ef03897c2dcca7dd5c2e051e038829330'
$Inputs = $PSScriptRoot
$SharedInputs = Split-Path $PSScriptRoot -Parent
$Trees = Get-Content (Join-Path $Inputs 'literal-apply-reverse-eol-receipt.private.json') -Raw | ConvertFrom-Json
$ExpectedTree = switch ($Lane) {
    original { $Trees.original_tree_sha }
    literal { $Trees.literal_tree_sha }
    original-regression { $Trees.original_regression_only_tree_sha }
    candidate-regression { $Trees.candidate_regression_tree_sha }
}
$Commands = [System.Collections.Generic.List[object]]::new()
$Tools = [System.Collections.Generic.List[object]]::new()
$ProducerWorkflowSHA = $env:GITHUB_SHA
New-Item $ReceiptRoot -ItemType Directory -Force | Out-Null
Push-Location $SourceRoot

function Invoke-RecordedTool {
    param([string]$Executable, [string[]]$Arguments, [string]$Name, [int[]]$AllowedCodes = @(0))
    $LogName = $Name -replace '[^A-Za-z0-9_.-]', '-'
    $Log = Join-Path $ReceiptRoot "$LogName.log"
    & $Executable @Arguments 2>&1 | Out-File $Log -Encoding utf8
    $Code = $LASTEXITCODE
    $Commands.Add([pscustomobject]@{ executable = $Executable; arguments = $Arguments; exit_code = $Code; log = $Log })
    if ($Code -notin $AllowedCodes) { throw "$Name failed ($Code); retain $Log." }
    return [IO.File]::ReadAllText($Log)
}

function Record-Tool {
    param([string]$Path)
    $File = Get-Item $Path
    $Signature = Get-AuthenticodeSignature $Path
    $Tools.Add([pscustomobject]@{
        path = $Path; bytes = $File.Length; sha256 = (Get-FileHash $Path -Algorithm SHA256).Hash.ToLowerInvariant()
        file_version = $File.VersionInfo.FileVersion; product_version = $File.VersionInfo.ProductVersion
        authenticode_status = [string]$Signature.Status
        signer_thumbprint = if ($Signature.SignerCertificate) { $Signature.SignerCertificate.Thumbprint } else { $null }
    })
    if ($Signature.Status -ne 'Valid') { throw "Tool signing/trust not verified: $Path. Do not bypass or change trust." }
}

try {
    if ($Lane -in @('original-regression', 'candidate-regression') -and $Platform -ne 'x64') { throw 'The two named regression tests require x64 execution; ARM64 is crosscompile-only, not runtime evidence.' }
    if ([Environment]::OSVersion.Version.Build -lt 26100) { throw 'Original-compatible Windows 2025 / build >=26100 required; Windows2022 is not a substitute.' }
    if ($env:POWERTOYS_DISABLE_SPECTRE) { throw 'Unexpected Spectre override: preserve original security configuration.' }
    $Live = Invoke-RestMethod 'https://api.github.com/repos/microsoft/PowerToys/pulls/52585'
    $Live | ConvertTo-Json -Depth 30 | Set-Content (Join-Path $ReceiptRoot 'upstream-gate.private.json') -Encoding utf8
    if ($Live.state -ne 'open' -or $Live.draft -or $Live.head.sha -ne $OriginalHead) { throw 'Upstream changed: repin/reassess without another cloud request.' }
    $Head = (Invoke-RecordedTool git @('-c', 'core.autocrlf=false', '-c', 'core.eol=lf', 'rev-parse', 'HEAD') 'head').Trim()
    if ($Head -ne $OriginalHead) { throw 'Supply a clean full checkout at the original head, not a synthetic merge or altered fork.' }
    Invoke-RecordedTool git @('diff', '--quiet') 'initial-worktree-clean' | Out-Null
    Invoke-RecordedTool git @('diff', '--cached', '--quiet') 'initial-index-clean' | Out-Null
    if ((Invoke-RecordedTool git @('write-tree') 'initial-full-tree').Trim() -ne $Trees.original_tree_sha) { throw 'Initial full Git tree mismatch.' }
    foreach ($Patch in @(
        if ($Lane -in @('literal', 'candidate-regression')) { 'literal-corrections.patch' }
        if ($Lane -in @('original-regression', 'candidate-regression')) { 'test-only-overlay.patch' }
    )) {
        $Path = Join-Path $Inputs "literal-inputs\$Patch"
        $Expected = if ($Patch -eq 'literal-corrections.patch') { $Trees.literal_patch_sha256 } else { $Trees.test_overlay_patch_sha256 }
        if ((Get-FileHash $Path -Algorithm SHA256).Hash.ToLowerInvariant() -ne $Expected) { throw 'Sealed literal patch changed.' }
        Invoke-RecordedTool git @('-c', 'core.autocrlf=false', '-c', 'core.eol=lf', 'apply', '--index', '--check', $Path) "check-$Patch" | Out-Null
        Invoke-RecordedTool git @('-c', 'core.autocrlf=false', '-c', 'core.eol=lf', 'apply', '--index', $Path) "apply-$Patch" | Out-Null
    }
    if ((Invoke-RecordedTool git @('write-tree') 'qualified-full-tree').Trim() -ne $ExpectedTree) { throw 'Literal/regression FULL tree mismatch.' }
    Invoke-RecordedTool git @('diff', '--quiet') 'qualified-raw-worktree' | Out-Null
    Invoke-RecordedTool git @('ls-files', '--stage') 'all-original-raw-git-inputs' | Out-Null
    $MSBuild = Join-Path $VSRoot 'MSBuild\Current\Bin\amd64\MSBuild.exe'
    $Compiler = Join-Path $VSRoot "VC\Tools\MSVC\14.52.37025\bin\HostX64\$Platform\cl.exe"
    $Vcpkg = Join-Path $VSRoot 'VC\vcpkg\vcpkg.exe'
    $SDKBin = Join-Path $SDKRoot 'bin\10.0.26100.0\x64'
    foreach ($Tool in @($MSBuild, $Compiler, $NuGetExe, $DotNetExe, (Join-Path $SDKBin 'MakeAppx.exe'), (Join-Path $SDKBin 'rc.exe'))) {
        Record-Tool $Tool
    }
    $VcpkgFile = Get-Item $Vcpkg
    $Tools.Add([pscustomobject]@{ path = $Vcpkg; bytes = $VcpkgFile.Length; sha256 = (Get-FileHash $Vcpkg -Algorithm SHA256).Hash.ToLowerInvariant(); signature_requirement = 'Original vcpkg binary signature/version not established; retain actual provenance, do not assert original binary equivalence.' })
    Invoke-RecordedTool $Vcpkg @('version') 'vcpkg-version' | Out-Null
    $MSBuildVersion = Invoke-RecordedTool $MSBuild @('-version', '-nologo') 'msbuild-version'
    if ($MSBuildVersion.Trim() -notmatch '^18\.') { throw 'Original source requires MSBuild18; no VS17/v143 substitution.' }
    $DotNetVersion = Invoke-RecordedTool $DotNetExe @('--version') 'dotnet-version'
    if ($DotNetVersion.Trim() -ne '11.0.100') { throw 'global.json requires exact SDK11.0.100, rollForward disabled.' }
    $SDKIdentity = Get-Content (Join-Path $SharedInputs 'sdk11-archive-binary-identities.private.json') -Raw | ConvertFrom-Json
    $DotNetIdentity = @($SDKIdentity.entries | Where-Object { ($_.path -replace '^\./', '') -eq 'dotnet.exe' })
    if ($DotNetIdentity.Count -ne 1 -or (Get-FileHash $DotNetExe -Algorithm SHA256).Hash.ToLowerInvariant() -ne $DotNetIdentity[0].sha256) { throw 'Actual dotnet.exe differs from sealed original-URL SDK11 archive.' }
    $NuGetVersion = Invoke-RecordedTool $NuGetExe @('help') 'nuget-version'
    if ($NuGetVersion -notmatch 'NuGet Version:\s*6\.6\.1(?:\.|\s)') { throw 'Original packages.config writer was NuGet6.6.1.' }
    $NuGetIdentity = Get-Content (Join-Path $SharedInputs 'nuget-original6.6.1\original-url-binary.private.json') -Raw | ConvertFrom-Json
    if ((Get-FileHash $NuGetExe -Algorithm SHA256).Hash.ToLowerInvariant() -ne $NuGetIdentity.sha256) { throw 'Actual NuGet tool differs from recovered original6.6.1 URL/signature identity.' }
    if ($Platform -eq 'x64') {
        Record-Tool $VSTestExe
        $TestVersion = Invoke-RecordedTool $VSTestExe @('/?') 'actual-native-vstest-version'
        if ($TestVersion -notmatch 'VSTest version\s+17\.14\.0') { throw 'Original executed VSTest17.14.0 from VS2022; installed18.12 was not the native runner. Supply this original native tool before compilation.' }
    }
    $env:PATH = "$SDKBin;$(Join-Path $VSRoot 'Common7\IDE');$env:PATH"
    $env:NUGET_PACKAGES = Join-Path $ReceiptRoot 'nuget-sdk-packages'
    $env:TEMP = Join-Path $ReceiptRoot 'fixture-temp'
    $env:TMP = $env:TEMP
    New-Item $env:TEMP -ItemType Directory -Force | Out-Null
    $env:BUILD_SOURCEVERSION = $OriginalHead
    $PackageAudit = Get-Content (Join-Path $SharedInputs 'native-package-provider-audit.private.json') -Raw | ConvertFrom-Json
    $NativePackages = @($PackageAudit | Where-Object { $_.http_status -eq 200 })
    $Configs = @($NativePackages.original_configs | ForEach-Object { $_ } |
        Where-Object { $_ -match '(^|[/\\])packages\.config$' } | Sort-Object -Unique)
    if (-not $Configs.Count) { throw 'No original packages.config inputs were recovered.' }
    foreach ($Config in $Configs) {
        $ConfigPath = Join-Path $SourceRoot $Config.Replace('/', '\')
        [xml]$ConfigXml = Get-Content $ConfigPath -Raw
        if ($ConfigXml.DocumentElement.Name -ne 'packages') { throw "Invalid original package config: $Config." }
        Invoke-RecordedTool $NuGetExe @('restore', $ConfigPath, '-PackagesDirectory', (Join-Path $SourceRoot 'packages'), '-NonInteractive', '-Verbosity', 'detailed') ("restore-" + ($Config -replace '[\\/.]', '-')) | Out-Null
    }
    foreach ($Package in $NativePackages) {
        $ArchivePath = Join-Path $SharedInputs ("packages-audit\" + [IO.Path]::GetFileName($Package.archive_path))
        if ((Get-FileHash $ArchivePath -Algorithm SHA512).Hash.ToLowerInvariant() -ne $Package.sha512) { throw 'Audited original-feed archive changed.' }
        Invoke-RecordedTool $NuGetExe @('verify', '-Signatures', $ArchivePath, '-Verbosity', 'detailed') ("signature-" + $Package.id) | Out-Null
    }
    $Projects = @('src\modules\NewPlus\Tests\NewPlus.UnitTests\NewPlus.UnitTests.vcxproj')
    $ProjectionPowerShell = [Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
    if ($PSVersionTable.PSVersion.Major -lt 7 -or [IO.Path]::GetFileName($ProjectionPowerShell) -ine 'pwsh.exe') {
        throw 'Use the existing hosted PowerShell7 qualification process for the projection helper; do not fall back to Windows PowerShell.'
    }
    $HashCommand = Get-Command Get-FileHash -CommandType Cmdlet -ErrorAction Stop
    Record-Tool $ProjectionPowerShell
    [pscustomobject]@{
        executable = $ProjectionPowerShell
        executable_sha256 = (Get-FileHash $ProjectionPowerShell -Algorithm SHA256).Hash.ToLowerInvariant()
        ps_version = $PSVersionTable.PSVersion.ToString()
        ps_home = $PSHOME
        hash_cmdlet_source = $HashCommand.Source
        hash_cmdlet_module_path = $HashCommand.Module.Path
        helper_uses_same_already_functional_interpreter = $true
    } | ConvertTo-Json | Set-Content (Join-Path $ReceiptRoot 'projection-helper-runtime-binding.private.json') -Encoding utf8
    $Common = @('/p:RestorePackagesConfig=true', '/p:CIBuild=true', '/p:BuildTests=True', "/p:platform=$Platform", '/p:configuration=Release', '/p:VisualStudioVersion=18.0', "/p:SourceCommit=$OriginalHead")
    $Common += "/p:PR52585ProjectionPowerShell=$ProjectionPowerShell"
    $Common += @("/p:ForceImportAfterCppTargets=$(Join-Path $SharedInputs 'RegressionProjectionClosure.targets')", "/p:PR52585ProjectionHelper=$(Join-Path $SharedInputs 'Ensure-CppWinRTProjectionClosure.ps1')", "/p:PR52585ProjectionEvidence=$(Join-Path $ReceiptRoot 'projection-closure')", '/p:PR52585GeneratorSHA256=36d0569bf8a6447219970d163c56e629bba8ccaffe92b0bf345c3ff34065296b')
    foreach ($Project in $Projects) {
        $ProjectPath = Join-Path $SourceRoot $Project
        $Name = [IO.Path]::GetFileNameWithoutExtension($ProjectPath)
        $Properties = Invoke-RecordedTool $MSBuild (@($ProjectPath) + $Common + @('-getProperty:PlatformToolset,VCToolsVersion,WindowsTargetPlatformVersion,SpectreMitigation,VcpkgRoot,VcpkgEnableManifest,OutDir,TargetPath')) "$Name-effective-properties"
        $Effective = ($Properties | ConvertFrom-Json).Properties
        if ($Effective.PlatformToolset -ne 'v145' -or $Effective.VCToolsVersion -ne '14.52.37025' -or $Effective.WindowsTargetPlatformVersion -ne '10.0.26100.0') { throw 'Effective source toolchain drift: no v180/v143 rewrite, SDK downgrade, or compiler override allowed.' }
        if ($Effective.VcpkgEnableManifest -ne 'true') { throw 'Source vcpkg manifest must remain enabled.' }
        if ($Effective.VcpkgRoot.TrimEnd([char[]]'\/') -ine (Join-Path $VSRoot 'VC\vcpkg').TrimEnd([char[]]'\/')) { throw 'Actual imported vcpkg provider differs from recorded original VS18 component; qualify it explicitly rather than misattribute tool receipts.' }
        Invoke-RecordedTool $MSBuild (@($ProjectPath) + $Common + @("/pp:$(Join-Path $ReceiptRoot "$Name-expanded.xml")")) "$Name-expanded-imports" | Out-Null
        Invoke-RecordedTool $MSBuild (@($ProjectPath) + $Common + @('-restore', '-graph', '/t:Build', '/m:1', '/nr:false', "/bl:$(Join-Path $ReceiptRoot "$Name.binlog")")) "$Name-build" | Out-Null
    }
    if ($CompileManagedHelper) {
        Invoke-RecordedTool $MSBuild (@((Join-Path $SourceRoot 'src\modules\NewPlus\Tests\NewPlus.UITests\NewPlus.UITests.csproj')) + $Common + @('-restore', '-graph', '/t:Build', "/bl:$(Join-Path $ReceiptRoot 'managed-helper-compile-only.binlog')")) 'managed-helper-compile-only' | Out-Null
    }
    $ImportedFiles = @(
        Get-ChildItem $ReceiptRoot -Filter '*-expanded.xml' -File | ForEach-Object {
            [regex]::Matches([IO.File]::ReadAllText($_.FullName), '(?m)^\s*([A-Za-z]:[\\/][^<>\r\n]+(?:\.props|\.targets|\.vcxproj|\.csproj))\s*$') | ForEach-Object { $_.Groups[1].Value.Trim() }
        } | Sort-Object -Unique | Where-Object { Test-Path $_ -PathType Leaf } | ForEach-Object {
            [pscustomobject]@{ path = $_; bytes = (Get-Item $_).Length; sha256 = (Get-FileHash $_ -Algorithm SHA256).Hash.ToLowerInvariant() }
        }
    )
    $ImportedFiles | ConvertTo-Json -Depth 10 | Set-Content (Join-Path $ReceiptRoot 'actual-transitive-import-hashes.private.json') -Encoding utf8
    $RestoredArchives = @(Get-ChildItem (Join-Path $SourceRoot 'packages'), $env:NUGET_PACKAGES -Recurse -File -Filter '*.nupkg' | ForEach-Object {
        [pscustomobject]@{ path = $_.FullName; name = $_.Name; bytes = $_.Length; sha512 = (Get-FileHash $_.FullName -Algorithm SHA512).Hash.ToLowerInvariant() }
    })
    foreach ($Package in $NativePackages) {
        $ArchiveName = "$($Package.id).$($Package.version).nupkg"
        $Actual = @($RestoredArchives | Where-Object { $_.name -ieq $ArchiveName })
        if ($Actual.Count -eq 0 -or @($Actual | Where-Object { $_.sha512 -ne $Package.sha512 }).Count) { throw "Actual restored original-source archive missing/mismatched: $ArchiveName; do not bypass SDK/package refs." }
    }
    foreach ($Archive in $RestoredArchives) {
        Invoke-RecordedTool $NuGetExe @('verify', '-Signatures', $Archive.path, '-Verbosity', 'detailed') ("actual-signature-" + $Archive.name) | Out-Null
    }
    $RestoredArchives | ConvertTo-Json -Depth 10 | Set-Content (Join-Path $ReceiptRoot 'actual-restored-archive-hashes.private.json') -Encoding utf8
    if ($Platform -eq 'x64') {
        $Dll = Join-Path $SourceRoot 'x64\Release\tests\NewPlus\NewPlus.UnitTests.dll'
        $Selector = 'FullyQualifiedName~UnsafeScanIsNotReusedAfterItsTimestampBecomesCacheable|FullyQualifiedName~UnsafeCustomIconIsNotReusedAfterItsTimestampBecomesCacheable'
        $Arguments = @($Dll, '/Platform:x64', "/TestAdapterPath:$SourceRoot", "/ResultsDirectory:$ReceiptRoot", '/Logger:trx;LogFileName=native.trx')
        $Codes = @(0)
        if ($Lane -in @('original-regression', 'candidate-regression')) { $Arguments += "/TestCaseFilter:$Selector" }
        if ($Lane -eq 'original-regression') { $Codes = @(1) }
        Invoke-RecordedTool $VSTestExe $Arguments 'native-tests' $Codes | Out-Null
        [xml]$TRX = Get-Content (Join-Path $ReceiptRoot 'native.trx') -Raw
        $Results = @($TRX.SelectNodes("//*[local-name()='UnitTestResult']"))
        if ($Results.Count -eq 0) { throw 'No native tests executed.' }
        if ($Lane -in @('original-regression', 'candidate-regression')) {
            if ($Results.Count -ne 2) { throw 'Regression selector must execute exactly both authored tests.' }
            foreach ($Name in @('UnsafeScanIsNotReusedAfterItsTimestampBecomesCacheable', 'UnsafeCustomIconIsNotReusedAfterItsTimestampBecomesCacheable')) {
                if (@($Results | Where-Object { $_.testName.Contains($Name) }).Count -ne 1) { throw "Regression result missing/duplicated: $Name" }
            }
        }
        $ExpectedOutcome = if ($Lane -eq 'original-regression') { 'Failed' } else { 'Passed' }
        if (@($Results | Where-Object { $_.outcome -ne $ExpectedOutcome }).Count) { throw "Unexpected native TRX outcome; expected $ExpectedOutcome." }
    }
    Invoke-RecordedTool git @('diff', '--quiet') 'final-tracked-source-clean' | Out-Null
    $FinalLive = Invoke-RestMethod 'https://api.github.com/repos/microsoft/PowerToys/pulls/52585'
    $FinalLive | ConvertTo-Json -Depth 30 | Set-Content (Join-Path $ReceiptRoot 'upstream-final-gate.private.json') -Encoding utf8
    if ($FinalLive.state -ne 'open' -or $FinalLive.draft -or $FinalLive.head.sha -ne $OriginalHead -or $FinalLive.updated_at -ne $Live.updated_at) { throw 'Upstream head/state/context changed: preserve old-head receipts and return for reassessment.' }
    $Generated = @(Get-ChildItem (Join-Path $SourceRoot 'src\modules\NewPlus'), (Join-Path $SourceRoot 'src\common\version') -Recurse -File | Where-Object { $_.FullName -match '[\\/]Generated Files[\\/]' } | ForEach-Object { [pscustomobject]@{ path = $_.FullName; bytes = $_.Length; sha256 = (Get-FileHash $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant() } })
    $Assets = @(Get-ChildItem (Join-Path $SourceRoot 'src') -Filter project.assets.json -Recurse -File | ForEach-Object { [pscustomobject]@{ path = $_.FullName; sha256 = (Get-FileHash $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant() } })
    [pscustomobject]@{ phase = if ($Lane -eq 'original-regression') { 'two_expected_failed_outcomes_observed_pending_failure_site_adjudication' } else { 'native_checks_completed' }; original_head_sha = $OriginalHead; source_updated_at = $FinalLive.updated_at; tree_sha = $ExpectedTree; lane = $Lane; platform = $Platform; tools = $Tools; commands = $Commands; generated_files = $Generated; restored_assets = $Assets; managed_helper_compile_only = [bool]$CompileManagedHelper; ui_runtime_executed = $false; original_ado_ui_failure_remains_failed = $true; original_ui_failure_causality_proven = $false; arm64_runtime_qualified = $false; generated_source_commit = $OriginalHead; producer_workflow_sha = $ProducerWorkflowSHA; original_ado_generated_binary_equivalence_claimed = $false } | ConvertTo-Json -Depth 30 | Set-Content (Join-Path $ReceiptRoot 'native-receipt.private.json') -Encoding utf8
}
catch {
    [pscustomobject]@{ phase = 'actual_native_failure'; error = $_.Exception.Message; original_head_sha = $OriginalHead; tree_sha = $ExpectedTree; lane = $Lane; commands = $Commands; tools = $Tools; ui_runtime_executed = $false } | ConvertTo-Json -Depth 30 | Set-Content (Join-Path $ReceiptRoot 'native-failure.private.json') -Encoding utf8
    throw
}
finally { Pop-Location }
