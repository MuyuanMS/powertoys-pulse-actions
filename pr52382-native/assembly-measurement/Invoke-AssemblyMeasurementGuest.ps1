[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$InputRoot,
    [Parameter(Mandatory)][string]$ReceiptRoot
)
$ErrorActionPreference = 'Stop'
$vs = 'C:\Program Files\Microsoft Visual Studio\18\Enterprise'
$msbuild = "$vs\MSBuild\Current\Bin\amd64\MSBuild.exe"
if ($env:PR52382_OWNED_GUEST -ne 'github-windows-2025-vs2026-20261129.326.1' -or $InputRoot -notmatch '^D:\\a\\') {
    throw 'Measurement executes only in coordinator-leased disposable hosted guest, never shared host.'
}
New-Item -ItemType Directory -Path $ReceiptRoot -Force | Out-Null
function Seal([string]$Path) {
    $file = Get-Item -LiteralPath $Path
    @{
        path = $file.FullName
        bytes = $file.Length
        sha256 = (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
        file_version = $file.VersionInfo.FileVersion
        product_version = $file.VersionInfo.ProductVersion
        signature_status = [string](Get-AuthenticodeSignature -LiteralPath $Path).Status
    }
}
function Save([string]$Name, $Value) {
    $Value | ConvertTo-Json -Depth 25 | Set-Content -LiteralPath (Join-Path $ReceiptRoot $Name) -Encoding utf8
}
$commands = [Collections.Generic.List[object]]::new()
try {
    $names = @([Environment]::GetEnvironmentVariables().Keys | ForEach-Object { [string]$_ })
    if (@($names | Where-Object { $_ -match '^(GH_TOKEN|GITHUB_TOKEN|ACTIONS_|VSS_NUGET|NUGET_AUTH_TOKEN|AZURE_|AWS_|GIT_ASKPASS|GIT_SSH|SSH_AUTH_SOCK|HTTP_PROXY|HTTPS_PROXY|ALL_PROXY)' }).Count) {
        throw 'Unexpected auth/proxy route entered measurement process; no values read or logged.'
    }
    if ($env:CscToolExe -or $env:VbcToolExe -or $env:MSBUILDENABLEALLPROPERTYFUNCTIONS) {
        throw 'Unexpected compiler/property-function override; do not bypass factory/runtime resolution.'
    }
    $live = Invoke-RestMethod -Uri 'https://api.github.com/repos/microsoft/PowerToys/pulls/52382'
    Save 'upstream-gate.private.json' @{
        state = $live.state; draft = $live.draft; merged = $live.merged
        head_sha = $live.head.sha; updated_at = $live.updated_at
    }
    if ($live.state -ne 'open' -or $live.draft -or $live.merged -or
        $live.head.sha -ne '8521c40d6ac95cea2e28a5e3fc012bd4ebe78474' -or $live.updated_at -ne '2026-11-26T18:28:01Z') {
        throw 'Upstream obsolete; do not measure against stale head.'
    }
    $tool = Seal $msbuild
    if ($tool.sha256 -ne 'f3637e4f3bc0d9130b16995c4fabc6a965f4080f49e045a156bca4635be03255' -or $tool.signature_status -ne 'Valid') {
        throw 'Named observed MSBuild18 executable identity/signature changed.'
    }
    $factoryPath = Join-Path (Split-Path $msbuild) 'Microsoft.Build.Tasks.Core.dll'
    $factory = Seal $factoryPath
    if ($factory.product_version -notlike '*8df097b6fde5c4f0c66326c9a68d450cfa1810c6*' -or $factory.signature_status -ne 'Valid') {
        throw 'Actual built-in measurement/factory assembly does not bind audited MSBuild commit.'
    }
    Save 'actual-measurement-engine.private.json' @{ msbuild = $tool; factory = $factory }
    $receipt = Join-Path $ReceiptRoot 'actual-msbuild-runtime.txt'
    $arguments = @(
        (Join-Path $InputRoot 'Measure-MSBuildRuntime.proj'), '/nologo', '/nr:false', '/t:Measure',
        "/p:MeasurementReceipt=$receipt", '/v:diagnostic', "/bl:$ReceiptRoot\assembly-measurement.binlog"
    )
    & $msbuild @arguments 2>&1 | Out-File -LiteralPath (Join-Path $ReceiptRoot 'assembly-measurement.log') -Encoding utf8
    $exit = $LASTEXITCODE
    $commands.Add(@{ executable = $msbuild; arguments = $arguments; exit_code = $exit })
    if ($exit) { throw "Built-in runtime measurement failed ($exit); no inline task or compiler used." }
    $runtime = @{}
    foreach ($line in Get-Content -LiteralPath $receipt) {
        $parts = $line.Split('=', 2)
        if ($parts.Count -eq 2) { $runtime[$parts[0]] = $parts[1] }
    }
    if ($runtime.MSBuildRuntimeType -notin @('Full','Core')) { throw 'Actual MSBuild runtime identity missing/unknown; do not infer Framework or Core.' }
    $bin = Split-Path $factoryPath
    $roots = @(
        @{ role = 'factory-short-name-reference-search-first'; path = "$bin\ref" },
        @{ role = 'factory-short-name-reference-search-second'; path = $bin }
    )
    foreach ($key in @('InstalledFrameworkLatestPath','InstalledFramework40Path','InstalledFramework48Path')) {
        if ($runtime[$key]) { $roots += @{ role = "built-in-GetFrameworkPath-$key-candidate-not-runtime-proof"; path = $runtime[$key] } }
    }
    $catalog = @($roots | ForEach-Object {
        $root = $_
        if (-not (Test-Path -LiteralPath $root.path -PathType Container)) {
            @{ role = $root.role; path = $root.path; actual_directory_exists = $false }
        } else {
            $files = @(Get-ChildItem -LiteralPath $root.path -File -Filter '*.dll' |
                Where-Object Name -Match '^(System\.Xml.*|mscorlib|netstandard|System\.Runtime|Microsoft\.Build.*)\.dll$' |
                ForEach-Object {
                    $seal = Seal $_.FullName
                    try {
                        # Manifest inspection only: no candidate assembly is loaded or referenced by the helper.
                        $identity = [Reflection.AssemblyName]::GetAssemblyName($_.FullName)
                        $seal.assembly_identity = $identity.FullName
                        $seal.public_key_token = [Convert]::ToHexString($identity.GetPublicKeyToken()).ToLowerInvariant()
                    } catch { $seal.manifest_error = $_.Exception.Message }
                    $seal
                })
            @{ role = $root.role; path = $root.path; actual_directory_exists = $true; files = $files }
        }
    })
    $configPath = "$msbuild.config"
    $config = $null
    if (Test-Path -LiteralPath $configPath) {
        [xml]$xml = Get-Content -LiteralPath $configPath -Raw
        $config = @{ file = Seal $configPath; supported_runtime = @($xml.SelectNodes('//supportedRuntime') | ForEach-Object OuterXml) }
    }
    Save 'actual-runtime-reference-catalog.private.json' @{
        number = 52382; head_sha = '8521c40d6ac95cea2e28a5e3fc012bd4ebe78474'
        runtime = $runtime; executable_runtime_config = $config; candidate_roots = $catalog
        selected_xml_reference = $null
        qualification = 'Actual runtime and file-manifest measurements only. Installed Framework paths are candidates, not proof of loaded runtime or compatible compile references. No PowerShell-runtime assemblies are supplied to MSBuild.'
        inline_task_compiled = $false; original_project_evaluated = $false; product_build_or_registration = $false
    }
} catch {
    Save 'measurement-failure.private.json' @{ error = $_.Exception.Message; commands = $commands; inline_task_compiled = $false; product_executed = $false }
    throw
} finally {
    Save 'measurement-command-receipts.private.json' $commands
}
