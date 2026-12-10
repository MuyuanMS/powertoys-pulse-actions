[CmdletBinding()]
param(
    [string]$Dashboard = $PSScriptRoot,
    [Parameter(Mandatory)][int[]]$Numbers,
    [Parameter(Mandatory)][string]$CandidateDataPath,
    [Parameter(Mandatory)][string]$ValidationReceiptPath,
    [Parameter(Mandatory)][string]$LiveMetadataPath,
    [switch]$IncludeCmdPal,
    [switch]$ValidateOnly
)

$ErrorActionPreference = 'Stop'
& (Join-Path $PSScriptRoot '.github\skills\powertoys-dashboard-update\scripts\Assert-CanonicalDashboardTarget.ps1') `
    -Dashboard $Dashboard | Out-Null
. (Join-Path $PSScriptRoot 'Emit.Scoped.ps1')
Invoke-ScopedActionDataGeneration -Dashboard $Dashboard -Numbers $Numbers `
    -CandidateDataPath $CandidateDataPath -ValidationReceiptPath $ValidationReceiptPath `
    -LiveMetadataPath $LiveMetadataPath -IncludeCmdPal:$IncludeCmdPal -ValidateOnly:$ValidateOnly
