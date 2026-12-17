<#
.SYNOPSIS
    Fast-forward the local clone's main from upstream and push it to the fork.
.DESCRIPTION
    Assumes 'origin' points at microsoft/PowerToys (upstream) and a separate
    remote points at the personal fork. Fetches upstream main, fast-forwards the
    local main (never a merge commit), and pushes main to the fork so mirror
    branches can be rebased on current main.
.PARAMETER ClonePath
    Path to the local PowerToys clone. Defaults to the current directory.
.PARAMETER ForkRemote
    Name of the git remote that points at the fork. Default 'fork'.
.PARAMETER UpstreamRemote
    Name of the git remote that points at microsoft/PowerToys. Default 'origin'.
.EXAMPLE
    ./Sync-ForkMain.ps1 -ClonePath C:\PowerToys -ForkRemote fork
#>
[CmdletBinding()]
param(
    [string] $ClonePath = (Get-Location).Path,
    [string] $ForkRemote = 'fork',
    [string] $UpstreamRemote = 'origin'
)

$ErrorActionPreference = 'Stop'
Push-Location $ClonePath
try {
    git fetch $UpstreamRemote main
    if ($LASTEXITCODE -ne 0) { throw "Cannot fetch $UpstreamRemote main; fork main was not pushed." }
    git checkout main
    if ($LASTEXITCODE -ne 0) { throw 'Cannot check out main; fork main was not pushed.' }
    git merge "$UpstreamRemote/main" --ff-only
    if ($LASTEXITCODE -ne 0) { throw 'Cannot fast-forward main; preserve divergent history and use an isolated review base.' }
    git push $ForkRemote main
    if ($LASTEXITCODE -ne 0) { throw "Cannot push main to $ForkRemote; fork main is not synchronized." }
    Write-Host "Synced main from $UpstreamRemote and pushed to $ForkRemote."
}
finally {
    Pop-Location
}
