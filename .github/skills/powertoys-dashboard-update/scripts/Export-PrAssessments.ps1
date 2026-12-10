[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Dashboard,
    [Parameter(Mandatory)][string]$OutputDataPath,
    [int[]]$Numbers,
    [string]$LiveMetadataPath
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'PrAssessment.Common.ps1')
$sourceData = [IO.Path]::GetFullPath((Join-Path $Dashboard 'data')).TrimEnd('\')
$outputData = [IO.Path]::GetFullPath($OutputDataPath).TrimEnd('\')
if ($outputData -ieq $sourceData -or $outputData.StartsWith($sourceData + '\', [StringComparison]::OrdinalIgnoreCase)) {
    throw 'Migration requires a separate candidate data directory, never canonical data.'
}
if ($Numbers -and @($Numbers | Where-Object { $_ -le 0 }).Count) { throw 'Numbers must be positive.' }
$live = if ($LiveMetadataPath) { @(Get-Content -LiteralPath $LiveMetadataPath -Raw | ConvertFrom-Json -DateKind String) }
$paths = if ($Numbers) { @($Numbers | Sort-Object -Unique | ForEach-Object { Join-Path $sourceData "items\$_.json" }) }
    else { @(Get-ChildItem -LiteralPath (Join-Path $sourceData 'items') -Filter '*.json' -File | Select-Object -ExpandProperty FullName) }
$results = @(
    foreach ($path in $paths) {
        $number = [IO.Path]::GetFileNameWithoutExtension($path)
        try {
            $artifact = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json -DateKind String
            if ($artifact.kind -ne 'pr' -or -not $artifact.review_readiness) { continue }
            if ([string]$artifact.number -cne $number) { throw 'Original artifact filename/number mismatch.' }
            $errors = @(Get-PrReadinessErrors $artifact.review_readiness $artifact)
            if ($errors.Count) { throw ($errors -join '; ') }
            $conversion = ConvertFrom-LegacyPrReadiness $artifact.review_readiness -Number $artifact.number
            $r = $conversion.assessment
            $errors = @(Get-PrAssessmentErrors $r -ReviewArtifact $artifact)
            if ($errors.Count) { throw ($errors -join '; ') }
            $target = Join-Path $outputData "assessments\$number.json"
            $status = 'exported'
            foreach ($existingPath in @((Join-Path $sourceData "assessments\$number.json"), $target)) {
                if (-not (Test-Path -LiteralPath $existingPath)) { continue }
                $existing = Get-Content -LiteralPath $existingPath -Raw | ConvertFrom-Json -DateKind String
                if ((Get-ArtifactContentDigest $existing) -cne (Get-ArtifactContentDigest $r)) {
                    throw 'Existing independent assessment conflicts; preserve it rather than overwriting.'
                }
                if ($existingPath -eq $target) { $status = 'unchanged' }
            }
            if ($status -ne 'unchanged') {
                New-Item -ItemType Directory -Path (Split-Path -Parent $target) -Force | Out-Null
                $bytes = [Text.Encoding]::UTF8.GetBytes(($r | ConvertTo-Json -Depth 60))
                $stream = [IO.File]::Open($target, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
                try { $stream.Write($bytes, 0, $bytes.Length) } finally { $stream.Dispose() }
            }
            $freshness = 'historical'
            if ($LiveMetadataPath) {
                $metadata = @($live | Where-Object number -EQ $r.number)
                $freshness = if ($metadata.Count -eq 1 -and
                    @(Get-PrAssessmentErrors $r -ReviewArtifact $artifact -LiveMetadata $metadata[0]).Count -eq 0) { 'current' } else { 'stale' }
            }
            [pscustomobject]@{
                number = $artifact.number; status = $status; freshness = $freshness; path = $target
                normalizations = @($conversion.normalizations)
            }
        } catch {
            [pscustomobject]@{ number = $number; status = 'invalid_or_conflicting'; reason = $_.Exception.Message }
        }
    }
)
[pscustomobject]@{ assessments = $results } | ConvertTo-Json -Depth 20
