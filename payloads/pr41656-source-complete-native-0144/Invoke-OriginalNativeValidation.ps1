[CmdletBinding()]
param(
    [Parameter(Mandatory)][guid]$CompilerLeaseId,
    [Parameter(Mandatory)][ValidatePattern('^[a-fA-F0-9]{64}$')][string]$ExpectedPacketManifestSha256
)
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_OS -ne 'Windows' -or
    $env:ImageOS -ne 'win22' -or $env:ImageVersion -ne '20261129.381.1' -or
    $CompilerLeaseId -eq [guid]::Empty) {
    throw 'This executable is only for the explicitly leased disposable original windows2022 guest.'
}
$packet = $PSScriptRoot
$manifestPath = Join-Path $packet 'manifest.private.json'
if ((Get-FileHash -LiteralPath $manifestPath).Hash -ne $ExpectedPacketManifestSha256) {
    throw 'Coordinator-frozen packet manifest mismatch'
}
$manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
foreach ($entry in $manifest.files | Where-Object packet_relative_path) {
    if ($entry.packet_relative_path -match '(^[\\/]|\.\.|:)') { throw 'Unsafe packet-relative path' }
    $path = Join-Path $packet $entry.packet_relative_path
    if ((Get-Item -LiteralPath $path).Length -ne $entry.bytes -or
        (Get-FileHash -LiteralPath $path).Hash -ne $entry.sha256) {
        throw "Frozen packet input mismatch: $($entry.packet_relative_path)"
    }
}
$inputs = Get-Content -LiteralPath (Join-Path $packet 'frozen-inputs.private.json') -Raw | ConvertFrom-Json
$tools = Get-Content -LiteralPath (Join-Path $packet 'tool-qualification.json') -Raw | ConvertFrom-Json
$includeAudit = Get-Content -LiteralPath (Join-Path $packet 'source-include-audit.private.json') -Raw | ConvertFrom-Json
if ($inputs.source_files.Count -ne 6523 -or -not $inputs.old_620_inputs_identical -or
    $includeAudit.head_sha -ne $inputs.head_sha -or $includeAudit.projects.Count -ne 8 -or
    $includeAudit.unresolved.Count -ne 0 -or $includeAudit.macro_include_directives.Count -ne 0) {
    throw 'Exact original full-source/include-closure packet is incomplete'
}
function Assert-LiveOriginalHead {
    $response = & curl.exe --silent --show-error --fail --max-time 45 'https://api.github.com/repos/microsoft/PowerToys/pulls/41656'
    if ($LASTEXITCODE -ne 0) { throw "Actual upstream gate API failed exit $LASTEXITCODE" }
    $pr = $response | ConvertFrom-Json
    if ($pr.head.sha -ne $inputs.head_sha -or $pr.state -ne 'open' -or
        $pr.draft -ne $false -or $pr.merged -ne $false) {
        throw 'Original upstream head/lifecycle changed; stop obsolete validation.'
    }
    return [ordered]@{ head_sha = $pr.head.sha; source_updated_at = $pr.updated_at; checked_at = [datetimeoffset]::UtcNow.ToString('o') }
}
$initialGate = Assert-LiveOriginalHead
$response = & curl.exe --silent --show-error --fail --max-time 45 'https://api.github.com/repos/microsoft/PowerToys/pulls/comments/3747214666'
if ($LASTEXITCODE -ne 0) { throw 'Actual literal comment API failed' }
$comment = $response | ConvertFrom-Json
$bodyHash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($comment.body))).ToLowerInvariant()
if ($bodyHash -ne '59b7bc5d14374f563da099f077d245a9cdf1f54d72e874a41c7689e37619d0f1') {
    throw 'Final posted literal suggestion body changed; stop obsolete literal validation.'
}
if ($tools.vs_version -ne '17.14.37906.3' -or $tools.vc_tools_version -ne '14.44.35207' -or
    $tools.sdk -ne '10.0.26100.0' -or $tools.image_os -ne $env:ImageOS -or
    $tools.image_version -ne $env:ImageVersion) { throw 'Original guest identity mismatch' }
foreach ($tool in $tools.tools) {
    if ((Get-FileHash -LiteralPath $tool.path).Hash -ne $tool.sha256) {
        throw "Actual original tool mismatch: $($tool.path)"
    }
}
$vs = 'C:\Program Files\Microsoft Visual Studio\2022\Enterprise'
$vswhere = 'C:\Program Files (x86)\Microsoft Visual Studio\Installer\vswhere.exe'
$installation = (& $vswhere -products '*' -version '[17.14,17.15)' -format json | ConvertFrom-Json) |
    Where-Object installationPath -eq $vs
if ($installation.installationVersion -ne '17.14.37906.3') { throw 'Actual VS installation differs' }
$msbuild = "$vs\MSBuild\Current\Bin\amd64\MSBuild.exe"
$nuget = 'C:\ProgramData\Chocolatey\bin\nuget.exe'
$vstest = "$vs\Common7\IDE\Extensions\TestPlatform\vstest.console.exe"
$vc = "$vs\VC\Tools\MSVC\14.44.35207"
$requiredToolFiles = @(
    "$vc\bin\Hostx64\x64\c1xx.dll", "$vc\bin\Hostx64\x64\c2.dll",
    "$vc\bin\Hostx64\x64\lib.exe", "$vc\include\yvals_core.h", "$vc\include\coroutine",
    "$vc\include\comutil.h", "$vs\VC\Auxiliary\VS\UnitTest\include\CppUnitTestLogger.h",
    "$vc\lib\spectre\x64\libcpmt.lib", "$vc\lib\spectre\x64\libvcruntime.lib",
    "$vc\lib\spectre\x64\libcmt.lib",
    'C:\Program Files (x86)\Windows Kits\10\bin\10.0.26100.0\x64\rc.exe',
    'C:\Program Files (x86)\Windows Kits\10\Lib\10.0.26100.0\um\x64\kernel32.lib',
    'C:\Program Files (x86)\Windows Kits\10\Lib\10.0.26100.0\ucrt\x64\libucrt.lib'
)
foreach ($path in $requiredToolFiles) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw "Actual original backend input missing: $path; do not disable Spectre or substitute a provider."
    }
    $unitTestLibraries = @(Get-ChildItem -LiteralPath "$vs\VC\Auxiliary\VS\UnitTest\lib" -Recurse -File -Filter 'Microsoft.VisualStudio.TestTools.CppUnitTestFramework.lib')
    if ($unitTestLibraries.Count -eq 0) { throw 'Original VS17 native UnitTest library provider is absent' }
    $requiredToolFiles += @($unitTestLibraries.FullName)
}
$profilePaths = @(
    "$env:WINDIR\System32\WindowsPowerShell\v1.0\profile.ps1",
    "$env:WINDIR\System32\WindowsPowerShell\v1.0\Microsoft.PowerShell_profile.ps1",
    (Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'WindowsPowerShell\profile.ps1'),
    (Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'WindowsPowerShell\Microsoft.PowerShell_profile.ps1')
)
foreach ($path in $profilePaths) {
    if (Test-Path -LiteralPath $path) { throw "Unqualified profile would execute in original resource target: $path" }
}
$localAppData = [Environment]::GetFolderPath('LocalApplicationData')
$ptProfile = Join-Path $localAppData 'Microsoft\PowerToys'
if (Test-Path -LiteralPath $ptProfile) {
    throw 'Original fixtures need an empty disposable guest profile; existing PowerToys data is not disposable.'
}
$owned = 'C:\PR41656Native'
if (Test-Path -LiteralPath $owned) { throw 'Original job writer root already exists' }
$results = Join-Path $owned 'results'
$null = New-Item -ItemType Directory -Path $results
$env:NUGET_PACKAGES = Join-Path $owned 'writers\nuget-global'
$env:NUGET_HTTP_CACHE_PATH = Join-Path $owned 'writers\nuget-http'
$env:NUGET_PLUGINS_CACHE_PATH = Join-Path $owned 'writers\nuget-plugins'
$env:DOTNET_CLI_HOME = Join-Path $owned 'writers\dotnet-cli-home'
$env:DOTNET_CLI_TELEMETRY_OPTOUT = '1'
$env:DOTNET_SKIP_FIRST_TIME_EXPERIENCE = '1'
$env:MSBUILDDISABLENODEREUSE = '1'
$receipt = [ordered]@{
    number = 41656
    head_sha = $inputs.head_sha
    packet_manifest_sha256 = $ExpectedPacketManifestSha256
    source_file_count = $inputs.source_files.Count
    source_archive_sha256 = ($inputs.archives | Where-Object path -eq $inputs.source_archive).sha256
    source_include_audit_sha256 = (Get-FileHash -LiteralPath (Join-Path $packet 'source-include-audit.private.json')).Hash
    literal_sha256 = $inputs.literal_sha256
    compiler_lease_id = $CompilerLeaseId.ToString()
    initial_gate = $initialGate
    image_os = $env:ImageOS
    image_version = $env:ImageVersion
    vs_version = $installation.installationVersion
    vc_tools_version = '14.44.35207'
    sdk = '10.0.26100.0'
    original_security_overrides = @()
    package_root = 'tree\packages'
    additional_tool_files = @($requiredToolFiles | ForEach-Object {
        [ordered]@{ path = $_; sha256 = (Get-FileHash -LiteralPath $_).Hash; bytes = (Get-Item -LiteralPath $_).Length }
    })
    trees = @()
    headless_methods = @($inputs.headless_tests)
    uncovered = @('Real HWND/AUMID lifecycle', 'Image lookup failure with successful real AUMID',
                  'Same executable/different real AUMID persistence', 'Once-only reposition',
                  'Six original WindowCreate/ShowWindow tests')
    complete_review_validation = $false
}
function Save-Receipt {
    $receipt | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath (Join-Path $results 'native-validation.actual.private.json') -Encoding utf8
}
function Expand-FrozenArchive([string]$Archive, [string]$Destination, [bool]$StripRoot) {
    $zip = [IO.Compression.ZipFile]::OpenRead($Archive)
    try {
        $sourceArchivePath = Join-Path $owned $inputs.source_archive
        $sourceStream = [IO.File]::Create($sourceArchivePath)
        try {
            foreach ($part in $inputs.source_archive_parts) {
                $partPath = Join-Path $packet $part.path
                if ((Get-Item -LiteralPath $partPath).Length -ne $part.bytes -or
                    (Get-FileHash -LiteralPath $partPath).Hash -ne $part.sha256) {
                    throw "Original source transport part differs: $($part.path)"
                }
                $partStream = [IO.File]::OpenRead($partPath)
                try { $partStream.CopyTo($sourceStream) } finally { $partStream.Dispose() }
            }
        } finally { $sourceStream.Dispose() }
        $sourceArchiveRecord = $inputs.archives | Where-Object path -eq $inputs.source_archive
        if ((Get-Item -LiteralPath $sourceArchivePath).Length -ne $sourceArchiveRecord.bytes -or
            (Get-FileHash -LiteralPath $sourceArchivePath).Hash -ne $sourceArchiveRecord.sha256) {
            throw 'Reconstructed full original source ZIP differs'
        }
        foreach ($entry in $zip.Entries) {
            if (-not $entry.Name) { continue }
            $name = $entry.FullName.Replace('/', '\')
            if ($StripRoot) { $name = $name.Substring($name.IndexOf('\') + 1) }
            $path = [IO.Path]::GetFullPath((Join-Path $Destination $name))
            if (-not $path.StartsWith($Destination.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) {
                throw 'Unsafe immutable archive entry'
            }
            $null = New-Item -ItemType Directory -Path (Split-Path $path) -Force
            [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $path, $false)
        }
    } finally { $zip.Dispose() }
}
function Assert-OriginalSource([string]$Tree, [bool]$Literal) {
    foreach ($entry in $inputs.source_files) {
        $expected = $entry.sha256
        if ($Literal -and $entry.path -eq $inputs.literal_path) { $expected = $inputs.literal_sha256 }
        if ((Get-FileHash -LiteralPath (Join-Path $Tree $entry.path)).Hash -ne $expected) {
            throw "Raw original/literal source mismatch: $($entry.path)"
        }
    }
}
function Invoke-OriginalBuildTool([string]$Tree, [string[]]$Arguments, [string]$Log) {
    $command = 'call "' + $vs + '\VC\Auxiliary\Build\vcvars64.bat" -vcvars_ver=14.44.35207 >nul && "' +
        $msbuild + '" ' + ($Arguments -join ' ')
    & $env:ComSpec /d /s /c $command *> $Log
    $exit = $LASTEXITCODE
    if ($exit -ne 0) { throw "Actual original MSBuild failed exit $exit; retained $Log" }
}
function Assert-PackageFiles([string]$Root, $Package) {
    foreach ($entry in $Package.code_files) {
        $path = Join-Path $Root $entry.path
        if (-not (Test-Path -LiteralPath $path) -or (Get-FileHash -LiteralPath $path).Hash -ne $entry.sha256) {
            throw "Original package imported/executable bytes differ or are absent: $path"
        }
    }
}
try {
    foreach ($package in $inputs.packages) {
        $archive = Join-Path $packet $package.archive
        $log = Join-Path $results "$($package.id)-security.log"
        & $nuget verify -All $archive -Verbosity detailed *> $log
        if ($LASTEXITCODE -ne 0) { throw "Original guest package security failed: $($package.id); $log" }
    }
    foreach ($label in @('exact', 'literal')) {
        $tree = Join-Path $owned $label
        $null = New-Item -ItemType Directory -Path $tree
        Expand-FrozenArchive $sourceArchivePath $tree $false
        foreach ($link in $inputs.gitlinks) {
            Expand-FrozenArchive (Join-Path $packet $link.archive) (Join-Path $tree $link.path) $true
        }
        if ($label -eq 'literal') {
            Copy-Item -LiteralPath (Join-Path $packet $inputs.literal_file) -Destination (Join-Path $tree $inputs.literal_path)
        }
        Assert-OriginalSource $tree ($label -eq 'literal')
        $treeResult = [ordered]@{ tree = $label; restores = @(); builds = @(); tests = $null }
        $receipt.trees += $treeResult
        Save-Receipt
        foreach ($project in $inputs.graph | Where-Object config_sha256) {
            $config = Join-Path $tree $project.config
            if ((Get-FileHash -LiteralPath $config).Hash -ne $project.config_sha256) { throw 'Own transitive config drift' }
            $log = Join-Path $results "$label-restore-$([IO.Path]::GetFileNameWithoutExtension($project.project)).log"
            & $nuget restore $config -PackagesDirectory (Join-Path $tree 'packages') -ConfigFile (Join-Path $tree 'nuget.config') -NonInteractive -Verbosity detailed *> $log
            $exit = $LASTEXITCODE
            $treeResult.restores += [ordered]@{ config = $project.config; exit_code = $exit; log = $log }
            Save-Receipt
            if ($exit -ne 0) { throw "Actual original transitive restore failed exit $exit; $log" }
        }
        foreach ($package in $inputs.packages | Where-Object { $_.id -like 'microsoft.windows.*' }) {
            Assert-PackageFiles (Join-Path $tree "packages\$($package.id).$($package.version)") $package
        }
        $properties = @('/m:1', '/nr:false', '/nologo', '/v:minimal', '/p:Configuration=Release',
            '/p:Platform=x64', '/p:PlatformToolset=v143', '/p:VCToolsVersion=14.44.35207',
            '/p:WindowsTargetPlatformVersion=10.0.26100.0', '/p:MSBuildCacheEnabled=false',
            '/p:UseSharedCompilation=false', '/p:ImportUserLocationsByWildcardBeforeMicrosoftCppProps=false',
            '/p:ImportUserLocationsByWildcardAfterMicrosoftCppProps=false',
            "/p:UserRootDir=$tree\private-user-props\", "/p:SolutionDir=$tree\")
        foreach ($project in $inputs.graph) {
            $path = Join-Path $tree $project.project
            $name = [IO.Path]::GetFileNameWithoutExtension($path)
            $expanded = Join-Path $results "$label-$name-expanded.xml"
            Invoke-OriginalBuildTool $tree (@(('"' + $path + '"'), "/pp:$expanded") + $properties) (Join-Path $results "$label-$name-import-preflight.log")
        }
        foreach ($package in $inputs.packages | Where-Object { $_.id -like 'microsoft.build.*' }) {
            Assert-PackageFiles (Join-Path $env:NUGET_PACKAGES "$($package.id)\$($package.version)") $package
            $archive = Join-Path $env:NUGET_PACKAGES "$($package.id)\$($package.version)\$($package.archive)"
            if ((Get-FileHash -LiteralPath $archive).Hash -ne $package.sha256) { throw 'Original SDK resolver archive differs' }
        }
        foreach ($project in $inputs.graph) {
            [xml]$xml = Get-Content -LiteralPath (Join-Path $tree $project.project) -Raw
            foreach ($import in $xml.SelectNodes("//*[local-name()='Import']")) {
                if ($import.Project -notmatch 'packages') { continue }
                $resolved = [IO.Path]::GetFullPath((Join-Path (Split-Path (Join-Path $tree $project.project)) $import.Project))
                if (-not $resolved.StartsWith("$tree\packages\", [StringComparison]::OrdinalIgnoreCase) -or
                    -not (Test-Path -LiteralPath $resolved)) { throw "Original transitive import missing: $resolved" }
            }
        }
        foreach ($project in @('src\modules\fancyzones\FancyZonesLib\FancyZonesLib.vcxproj',
                               'src\modules\fancyzones\FancyZonesTests\UnitTests\UnitTests.vcxproj')) {
            $treeResult.last_live_gate = Assert-LiveOriginalHead
            $path = Join-Path $tree $project
            $name = [IO.Path]::GetFileNameWithoutExtension($path)
            $log = Join-Path $results "$label-$name-build.log"
            $binlog = Join-Path $results "$label-$name.binlog"
            try {
                Invoke-OriginalBuildTool $tree (@(('"' + $path + '"'), '/t:Build', "/bl:$binlog") + $properties) $log
                $treeResult.builds += [ordered]@{ project = $project; exit_code = 0; log = $log; binlog = $binlog }
            } catch {
                $treeResult.builds += [ordered]@{ project = $project; exit_code = $LASTEXITCODE; log = $log; binlog = $binlog; error = $_.Exception.Message }
                Save-Receipt
                throw
            }
            Save-Receipt
        }
        Assert-OriginalSource $tree ($label -eq 'literal')
        $dll = Join-Path $tree 'x64\Release\tests\FancyZones.UnitTests\FancyZones.UnitTests.dll'
        if (-not (Test-Path -LiteralPath $dll)) { throw "Original native DLL was not emitted at original OutDir: $dll" }
        $listLog = Join-Path $results "$label-native-list.log"
        & $vstest $dll /Platform:x64 /ListTests *> $listLog
        if ($LASTEXITCODE -ne 0) { throw "Original native test listing failed: $listLog" }
        $listed = Get-Content -LiteralPath $listLog
        foreach ($method in $inputs.headless_tests) {
            $matches = @($listed | Where-Object { $_.Trim() -match "($([regex]::Escape($method)))$" })
            if ($matches.Count -ne 1) { throw "Original native method listing is not uniquely frozen: $method" }
        }
        $testLog = Join-Path $results "$label-headless-tests.log"
        $trxName = "$label-headless.trx"
        & $vstest $dll /Platform:x64 "/Tests:$($inputs.headless_tests -join ',')" "/Logger:trx;LogFileName=$trxName" "/ResultsDirectory:$results" *> $testLog
        $exit = $LASTEXITCODE
        $trx = Join-Path $results $trxName
        $treeResult.tests = [ordered]@{ exit_code = $exit; trx = $trx; log = $testLog; methods = @($inputs.headless_tests) }
        Save-Receipt
        if ($exit -ne 0 -or -not (Test-Path -LiteralPath $trx)) { throw "Actual original headless tests failed exit $exit; $testLog" }
        [xml]$testResults = Get-Content -LiteralPath $trx -Raw
        $rows = @($testResults.SelectNodes("//*[local-name()='UnitTestResult']"))
        if ($rows.Count -ne 6 -or @($rows | Where-Object outcome -ne 'Passed').Count -ne 0) {
            throw 'Native headless TRX must contain exactly six passing executed tests'
        }
        foreach ($row in $rows) {
            if (-not @($inputs.headless_tests | Where-Object { $row.testName -match "($([regex]::Escape($_)))$" })) {
                throw "Unexpected native test executed: $($row.testName)"
            }
        }
        foreach ($method in $inputs.headless_tests) {
            if (@($rows | Where-Object { $_.testName -match "($([regex]::Escape($method)))$" }).Count -ne 1) {
                throw "Original native method did not execute exactly once: $method"
            }
        }
        $counters = $testResults.SelectSingleNode("//*[local-name()='Counters']")
        if ($counters.executed -ne '6' -or $counters.passed -ne '6' -or $counters.failed -ne '0') {
            throw 'Original native TRX counters do not prove six executed passing cases'
        }
        $treeResult.tests.executed = 6
        Save-Receipt
    }
    $receipt.native_bounded_validation = 'passed_exact_and_literal_original_projects_and_six_headless_tests_each'
    Save-Receipt
} catch {
    $receipt.actual_failure = $_.Exception.Message
    $receipt.native_bounded_validation = 'failed_or_incomplete'
    Save-Receipt
    throw
}
