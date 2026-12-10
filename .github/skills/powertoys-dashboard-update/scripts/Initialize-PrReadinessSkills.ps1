[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$SourcePath,
    [string]$Destination = (Join-Path $HOME '.copilot\skills'),
    [switch]$Update,
    [string]$ReceiptPath
)
$ErrorActionPreference = 'Stop'
$source = (Resolve-Path -LiteralPath $SourcePath).Path
$names = @('powertoys-pr-review', 'powertoys-dashboard-update')
$installer = Join-Path $source 'Install-Skills.ps1'
if (-not (Test-Path -LiteralPath $installer)) { throw 'Explicit skill-source checkout lacks Install-Skills.ps1.' }
if ($Update) { & $installer -Destination $Destination -Update -SkillNames $names }
& $installer -Destination $Destination -VerifyOnly -SkillNames $names
$head = & git -C $source rev-parse HEAD
if ($LASTEXITCODE -ne 0) { throw 'Skill source must have a recoverable git revision.' }
$files = @()
foreach ($skillName in $names) {
    $root = Join-Path $source ".github\skills\$skillName"
    foreach ($file in Get-ChildItem -LiteralPath $root -Recurse -File | Sort-Object FullName) {
        $files += [pscustomobject]@{
            path = "$skillName\$([IO.Path]::GetRelativePath($root, $file.FullName))"
            sha256 = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
        }
    }
}
foreach ($helper in @('Install-Skills.ps1', 'Publish-ScopedActionData.ps1', 'Emit.Scoped.ps1', 'Sanitize-ActionData.ps1',
    'Publish-ScopedAssessmentData.ps1', 'Emit.Assessments.ps1')) {
    $files += [pscustomobject]@{
        path = $helper
        sha256 = (Get-FileHash -LiteralPath (Join-Path $source $helper) -Algorithm SHA256).Hash.ToLowerInvariant()
    }
}
$result = [pscustomobject]@{
    source_path = $source; source_head = [string]$head; destination = [IO.Path]::GetFullPath($Destination)
    review_skill = Join-Path $Destination $names[0]
    update_skill = Join-Path $Destination $names[1]
    files = $files
}
if ($ReceiptPath) {
    if (Test-Path -LiteralPath $ReceiptPath) {
        $saved = Get-Content -LiteralPath $ReceiptPath -Raw | ConvertFrom-Json
        if ($saved.source_path -ine $result.source_path -or $saved.source_head -cne $result.source_head -or
            ($saved.files | ConvertTo-Json -Compress) -cne ($files | ConvertTo-Json -Compress)) {
            throw 'Skill source changed since the saved run receipt; start an explicit new run, do not mix revisions.'
        }
    } else {
        $result | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $ReceiptPath -Encoding utf8
    }
}
$env:POWERTOYS_SKILL_SOURCE_PATH = $source
$result
