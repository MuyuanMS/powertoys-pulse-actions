[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Dashboard,
    [Parameter(Mandatory)][int[]]$Numbers,
    [Parameter(Mandatory)][string]$CandidateDataPath,
    [switch]$ValidateOnly
)
$ErrorActionPreference = 'Stop'
& (Join-Path $PSScriptRoot '.github\skills\powertoys-dashboard-update\scripts\Assert-CanonicalDashboardTarget.ps1') -Dashboard $Dashboard | Out-Null
$skill = Join-Path $PSScriptRoot '.github\skills\powertoys-bug-investigation\scripts'
& (Join-Path $skill 'Test-IssueInvestigation.ps1') -Path @($Numbers | ForEach-Object {
    Join-Path $CandidateDataPath "issue-investigations\$_.json"
})
& node (Join-Path $skill 'Publish-IssueInvestigations.mjs') $Dashboard $CandidateDataPath ($Numbers -join ',') ([bool]$ValidateOnly).ToString()
if ($LASTEXITCODE) { throw 'Scoped issue investigation publication failed' }
