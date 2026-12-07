[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$GeneratedDirectory,
    [Parameter(Mandatory)][string]$ResponseFile,
    [Parameter(Mandatory)][string]$CppWinRTExe,
    [Parameter(Mandatory)][string]$SourceRoot,
    [Parameter(Mandatory)][string]$ProjectFile,
    [Parameter(Mandatory)][string]$EvidenceDirectory,
    [Parameter(Mandatory)][string]$ExpectedGeneratorSHA256
)
$ErrorActionPreference = 'Stop'
$SourceRoot = [IO.Path]::GetFullPath($SourceRoot).TrimEnd('\') + '\'
$GeneratedDirectory = [IO.Path]::GetFullPath($GeneratedDirectory)
$ResponseFile = [IO.Path]::GetFullPath($ResponseFile)
if (-not $GeneratedDirectory.StartsWith($SourceRoot, [StringComparison]::OrdinalIgnoreCase) -or
    -not $ResponseFile.StartsWith($SourceRoot, [StringComparison]::OrdinalIgnoreCase)) {
    throw 'Projection output/response must belong to this disposable pinned source checkout.'
}
if ((Get-FileHash $CppWinRTExe -Algorithm SHA256).Hash -ine $ExpectedGeneratorSHA256) {
    throw 'CppWinRT generator differs from the exact original 2.0.250303.1 package member.'
}
$ResponseBytes = [IO.File]::ReadAllBytes($ResponseFile)
$ResponseHash = (Get-FileHash $ResponseFile -Algorithm SHA256).Hash.ToLowerInvariant()
$Response = [IO.File]::ReadAllText($ResponseFile)
if ($Response -notmatch 'References\\10\.0\.26100\.0\\' -or
    $Response -notmatch 'Windows\.ApplicationModel\.Activation\.ActivatedEventsContract' -or
    $Response -match '(?i)-(?:filter|include|exclude)\s') {
    throw 'Expected unfiltered original SDK26100 platform projection response changed.'
}
function Get-MissingProjectionHeaders {
    $Missing = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $HeaderRoot = Join-Path $GeneratedDirectory 'winrt'
    $Headers = @(if (Test-Path $HeaderRoot -PathType Container) {
        Get-ChildItem $HeaderRoot -Filter '*.h' -Recurse -File
    })
    if ($Headers.Count -eq 0) { $Missing.Add('winrt (no generated platform headers)') | Out-Null }
    foreach ($Header in $Headers) {
        foreach ($Match in [regex]::Matches([IO.File]::ReadAllText($Header.FullName), '#\s*include\s*[<"](winrt/impl/[^">]+\.h)[">]')) {
            $Relative = $Match.Groups[1].Value.Replace('/', '\')
            if (-not (Test-Path (Join-Path $GeneratedDirectory $Relative) -PathType Leaf)) {
                $Missing.Add($Relative) | Out-Null
            }
        }
    }
    return @($Missing)
}
New-Item $EvidenceDirectory -ItemType Directory -Force | Out-Null
$Name = [IO.Path]::GetFileNameWithoutExtension($ProjectFile) + '-' + [Guid]::NewGuid().ToString('N')
$Before = @(Get-MissingProjectionHeaders)
$Code = $null
if ($Before.Count) {
    & $CppWinRTExe "@$ResponseFile" 2>&1 | Out-File (Join-Path $EvidenceDirectory "$Name-generator-replay.log") -Encoding utf8
    $Code = $LASTEXITCODE
}
if ((Get-FileHash $ResponseFile -Algorithm SHA256).Hash.ToLowerInvariant() -ne $ResponseHash) {
    throw 'Do not change the original SDK input/output/generation response during replay.'
}
$After = @(Get-MissingProjectionHeaders)
$WinMDInputs = @([regex]::Matches($Response, '-in\s+"([^"]+\.winmd)"') | ForEach-Object {
    $Path = $_.Groups[1].Value
    [pscustomobject]@{ path = $Path; bytes = (Get-Item $Path).Length; sha256 = (Get-FileHash $Path -Algorithm SHA256).Hash.ToLowerInvariant() }
})
$Headers = @(if (Test-Path (Join-Path $GeneratedDirectory 'winrt') -PathType Container) {
    Get-ChildItem (Join-Path $GeneratedDirectory 'winrt') -Filter '*.h' -Recurse -File | ForEach-Object {
    [pscustomobject]@{ path = $_.FullName; bytes = $_.Length; sha256 = (Get-FileHash $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant() }
    }
})
[IO.File]::WriteAllBytes((Join-Path $EvidenceDirectory "$Name-original-platform.rsp"), $ResponseBytes)
[pscustomobject]@{
    project_file = $ProjectFile; original_response_sha256 = $ResponseHash
    generator = $CppWinRTExe; generator_sha256 = $ExpectedGeneratorSHA256
    missing_before = $Before; generator_replay_exit_code = $Code; missing_after = $After
    original_sdk_inputs = $WinMDInputs; generated_headers = $Headers
    package_or_header_versions_altered = $false; generated_stubs_inserted = $false
} | ConvertTo-Json -Depth 15 | Set-Content (Join-Path $EvidenceDirectory "$Name-projection-closure.private.json") -Encoding utf8
if ($Code) { throw "Exact original generator replay failed ($Code)." }
if ($After.Count) { throw "Original generator still leaves missing namespace closure: $($After -join ', ')." }
