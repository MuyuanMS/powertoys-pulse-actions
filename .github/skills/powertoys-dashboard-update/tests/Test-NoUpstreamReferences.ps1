$ErrorActionPreference = 'Stop'
$guard = Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts\Assert-NoUpstreamReferences.ps1'
$assertions = 0
function Assert-Rejected($Arguments, [string]$Field) {
    $message = ''
    try { & $guard @Arguments } catch { $message = $_.Exception.Message }
    if (-not $message.StartsWith("$Field contains a prohibited GitHub reference.")) {
        throw "Expected $Field rejection; received '$message'."
    }
    $script:assertions++
}

& $guard -Title 'Publish current-head approval recommendation for PowerToys PR 51982' `
    -Body 'Publish the validated recommendation for microsoft/PowerToys PR 51982.' `
    -CommitMessages @('Update Issue 12345', 'Preserve PR 51982 metadata')
$assertions++
& $guard -Body "## Summary`nKeep the review private; no approval claimed."
$assertions++
& $guard -Body 'Related tooling: https://github.com/owner/tool/pull/12'
$assertions++

Assert-Rejected @{ Title = 'Publish current-head approval recommendation for PowerToys #51982' } 'Title'
Assert-Rejected @{ Body = 'Publish the validated recommendation for microsoft/PowerToys#51982.' } 'Body'
Assert-Rejected @{ Body = 'See #51982 and #52343.' } 'Body'
Assert-Rejected @{ Body = 'See #051982.' } 'Body'
Assert-Rejected @{ Body = 'Closes GH-51982' } 'Body'
Assert-Rejected @{ CommitMessages = @('Safe summary', 'Fixes microsoft/PowerToys#51982') } 'CommitMessages[1]'
Assert-Rejected @{ CommitMessages = @('Fixes #51982') } 'CommitMessages[0]'
foreach ($url in @(
    'https://github.com/microsoft/PowerToys/pull/51982',
    'http://github.com/microsoft/PowerToys/issues/12345#issuecomment-1',
    'https://www.GITHUB.com/MICROSOFT/powertoys/pull/51982',
    'github.com/microsoft/PowerToys/pull/51982',
    'https://github.com/microsoft/PowerToys/commit/abcdef0123456789',
    'https://api.github.com/repos/microsoft/PowerToys/pulls/51982',
    'https://github.com/microsoft/PowerToys/discussions/51982',
    'https://github.com/microsoft/PowerToys',
    'https://github.com/microsoft%2FPowerToys/pull/51982'
)) {
    Assert-Rejected @{ Body = "[Original]($url)" } 'Body'
}
Assert-Rejected @{ CommitMessages = @('Follow up microsoft/PowerToys@abcdef0') } 'CommitMessages[0]'
Assert-Rejected @{ Body = 'See &#35;51982' } 'Body'
& $guard -Body 'https://github.com/microsoft/PowerToysOther/pull/12'
$assertions++
Assert-Rejected @{ Title = 'Review gh-51982' } 'Title'
Assert-Rejected @{
    Body = 'https://github.com/example/project/pull/123'
    Upstream = 'example/project'
} 'Body'

Write-Host "Auxiliary reference guard: $assertions assertions passed."
