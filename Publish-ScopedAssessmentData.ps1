[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Dashboard,
    [Parameter(Mandatory)][int[]]$Numbers,
    [Parameter(Mandatory)][string]$CandidateDataPath,
    [Parameter(Mandatory)][string]$LiveMetadataPath,
    [string]$ValidationReceiptPath,
    [string]$FinalityWithdrawalReceiptPath,
    [hashtable]$HeldScopeEvidencePaths = @{},
    [switch]$IncludeCmdPal,
    [switch]$ValidateOnly
)
$ErrorActionPreference = 'Stop'
& (Join-Path $PSScriptRoot '.github\skills\powertoys-dashboard-update\scripts\Assert-CanonicalDashboardTarget.ps1') `
    -Dashboard $Dashboard | Out-Null
. (Join-Path $PSScriptRoot 'Emit.Assessments.ps1')
Invoke-ScopedAssessmentDataGeneration @PSBoundParameters
