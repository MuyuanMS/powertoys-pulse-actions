<#
.SYNOPSIS
    Run one trusted validation command on an exact literal candidate; retain portable logs and a receipt.
.DESCRIPTION
    Caller owns isolation/build-slot authorization and has already applied the final suggestions.
    No GitHub writes, worktree creation, automatic remediation, or product-specific commands.
    Command arguments must be chosen by the reviewer, never copied blindly from PR content.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$DataPath,
    [Parameter(Mandatory)][int]$Number,
    [string[]]$ItemIds,
    [Parameter(Mandatory)][string]$CandidateRepository,
    [Parameter(Mandatory)][string]$FilePath,
    [string[]]$ArgumentList = @(),
    [string[]]$AdditionalInputPaths = @(),
    [Parameter(Mandatory)][ValidateSet('parser', 'test', 'build', 'runtime', 'documentation')][string]$ValidationKind,
    [Parameter(Mandatory)][string]$OutputDirectory
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'ReviewPayload.Common.ps1')
$rows = @((Read-JsonFile $DataPath).prs | Where-Object number -eq $Number)
if ($rows.Count -ne 1) { throw 'Select exactly one PR from the final review payload.' }
$pr = $rows[0]
$items = @(Get-ReviewAuthorItems $pr)
if ($ItemIds) {
    if (@($ItemIds | Select-Object -Unique).Count -ne $ItemIds.Count -or
        @($ItemIds | Where-Object { $_ -cnotin @($items.id) }).Count) { throw 'Unknown/duplicate validation item IDs.' }
    foreach ($group in @($items | Where-Object { $_.selectionGroup.atomic } | Group-Object { $_.selectionGroup.id })) {
        $chosen = @($group.Group | Where-Object { $_.id -cin $ItemIds })
        if ($chosen.Count -and $chosen.Count -ne $group.Count) { throw 'Cannot validate a partial atomic group.' }
    }
    $items = @($items | Where-Object { $_.id -cin $ItemIds })
}
foreach ($group in @($items | Where-Object { $_.selectionGroup.atomic } | Group-Object { $_.selectionGroup.id })) {
    if (@($group.Group.selectionGroup | Select-Object -ExpandProperty total -Unique).Count -ne 1 -or
        [int]$group.Group[0].selectionGroup.total -ne $group.Count -or
        (@($group.Group.selectionGroup.position | Sort-Object) -join ',') -cne ((1..$group.Count) -join ',')) {
        throw 'Final payload has an incomplete atomic group.'
    }
}
$actualHead = (& git -C $CandidateRepository rev-parse HEAD).Trim()
if ($LASTEXITCODE -ne 0 -or $actualHead -cne [string]$pr.headSha) { throw 'Candidate HEAD must be the pinned upstream head.' }
$files = @(Get-ReviewCandidateFiles $pr.headSha $items $CandidateRepository)
function Assert-ExactCandidate {
    $currentHead = (& git -C $CandidateRepository rev-parse HEAD).Trim()
    if ($LASTEXITCODE -ne 0 -or $currentHead -cne [string]$pr.headSha) {
        throw 'Candidate HEAD changed from the pinned upstream head.'
    }
    $changed = @(& git -C $CandidateRepository diff --name-only HEAD --)
    if ($LASTEXITCODE -ne 0) { throw 'Cannot inspect candidate changes.' }
    if (@($changed | Where-Object { $_ -cnotin @($files.path) }).Count) { throw 'Candidate includes changes outside the literal suggestions.' }
    $untracked = @(& git -C $CandidateRepository ls-files --others --exclude-standard)
    if ($LASTEXITCODE -ne 0 -or $untracked.Count) { throw 'Candidate has untracked inputs; move validation scripts/logs outside it.' }
    foreach ($file in $files) {
        $path = Join-Path $CandidateRepository $file.path.Replace('/', '\')
        if (-not (Test-Path -LiteralPath $path -PathType Leaf) -or
            (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant() -cne $file.sha256) {
            throw "Candidate '$($file.path)' differs from the literal final suggestion."
        }
    }
}
Assert-ExactCandidate
$candidateRoot = [IO.Path]::GetFullPath($CandidateRepository).TrimEnd('\')
$outputRoot = [IO.Path]::GetFullPath($OutputDirectory).TrimEnd('\')
if ($outputRoot.Equals($candidateRoot, [StringComparison]::OrdinalIgnoreCase) -or
    $outputRoot.StartsWith("$candidateRoot\", [StringComparison]::OrdinalIgnoreCase)) {
    throw 'Keep private validation receipts outside the candidate repository.'
}
if (Test-Path -LiteralPath $OutputDirectory) { throw 'Use a new receipt directory; never overwrite prior execution evidence.' }
New-Item -ItemType Directory -Path $OutputDirectory | Out-Null
$inputPaths = @($AdditionalInputPaths)
for ($i = 0; $i -lt $ArgumentList.Count - 1; $i++) {
    if ($ArgumentList[$i] -ieq '-File') { $inputPaths += $ArgumentList[$i + 1] }
}
$retainedInputs = @()
$observedInputs = @()
foreach ($inputPath in @($inputPaths | Select-Object -Unique)) {
    $resolvedInput = if ([IO.Path]::IsPathRooted($inputPath)) { $inputPath } else { Join-Path $CandidateRepository $inputPath }
    $inputName = "input-$($retainedInputs.Count).dat"
    [IO.File]::WriteAllBytes((Join-Path $OutputDirectory $inputName), [IO.File]::ReadAllBytes($resolvedInput))
    $retainedInputs += @{ path = $inputName; sha256 = (Get-FileHash (Join-Path $OutputDirectory $inputName)).Hash.ToLowerInvariant() }
    $observedInputs += @{ path = $resolvedInput; sha256 = $retainedInputs[-1].sha256 }
}
$command = Get-Command $FilePath -CommandType Application -ErrorAction Stop | Select-Object -First 1
$executableHash = (Get-FileHash -LiteralPath $command.Source).Hash.ToLowerInvariant()
$info = [Diagnostics.ProcessStartInfo]::new($command.Source)
$info.WorkingDirectory = (Resolve-Path -LiteralPath $CandidateRepository).Path
$info.UseShellExecute = $false
$info.RedirectStandardOutput = $true
$info.RedirectStandardError = $true
foreach ($arg in $ArgumentList) { $info.ArgumentList.Add($arg) }
$start = [datetimeoffset]::UtcNow
$process = [Diagnostics.Process]::Start($info)
try {
    $stdout = $process.StandardOutput.ReadToEndAsync()
    $stderr = $process.StandardError.ReadToEndAsync()
    $process.WaitForExit()
    $exitCode = $process.ExitCode
    [IO.File]::WriteAllText((Join-Path $OutputDirectory 'stdout.log'), $stdout.Result, [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText((Join-Path $OutputDirectory 'stderr.log'), $stderr.Result, [Text.UTF8Encoding]::new($false))
} finally { $process.Dispose() }
$finish = [datetimeoffset]::UtcNow
$candidateError = ''
try { Assert-ExactCandidate } catch { $candidateError = $_.Exception.Message }
try {
    if ((Get-FileHash -LiteralPath $command.Source).Hash.ToLowerInvariant() -cne $executableHash) {
        $candidateError += ' Validation executable changed during execution.'
    }
} catch { $candidateError += ' Cannot verify validation executable after execution.' }
foreach ($inputFile in $observedInputs) {
    try {
        if ((Get-FileHash -LiteralPath $inputFile.path).Hash.ToLowerInvariant() -cne $inputFile.sha256) {
            $candidateError += " Validation input changed during execution: $($inputFile.path)."
        }
    } catch { $candidateError += " Cannot verify validation input after execution: $($inputFile.path)." }
}
$logs = [ordered]@{}
foreach ($name in @('stdout', 'stderr')) {
    $logs[$name] = @{ path = "$name.log"; sha256 = (Get-FileHash (Join-Path $OutputDirectory "$name.log")).Hash.ToLowerInvariant() }
}
$receipt = [ordered]@{
    version = 1; kind = 'review-command'; head_sha = [string]$pr.headSha
    literal_digest = Get-ReviewLiteralDigest $pr.headSha $items
    applied_item_ids = @($items.id)
    candidate_files = @($files | Select-Object path, sha256)
    input_files = @($retainedInputs)
    validation_kind = $ValidationKind
    command = @{ executable = $command.Source; executable_sha256 = $executableHash; arguments = @($ArgumentList) }
    host = @{ os = [Environment]::OSVersion.VersionString; architecture = [Runtime.InteropServices.RuntimeInformation]::ProcessArchitecture.ToString() }
    started_at = $start.ToString('o'); finished_at = $finish.ToString('o')
    exit_code = $exitCode; result = if ($exitCode -eq 0 -and -not $candidateError) { 'passed' } else { 'failed' }
    candidate_error = $candidateError; logs = $logs
}
Write-JsonFileAtomically (Join-Path $OutputDirectory 'receipt.json') $receipt
if ($receipt.result -ne 'passed') { throw "Validation failed (exit $exitCode). $candidateError Retained: $OutputDirectory" }
[pscustomobject]$receipt
