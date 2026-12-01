#requires -Version 7.5
[CmdletBinding()]
param([switch]$ValidateOnly)

$ErrorActionPreference = 'Stop'
& (Join-Path $PSScriptRoot '.github\skills\powertoys-dashboard-update\scripts\Assert-CanonicalDashboardTarget.ps1') `
  -Dashboard $PSScriptRoot | Out-Null
. (Join-Path $PSScriptRoot 'Emit.PrStatus.ps1')
$snapshot = Get-OpenPrStatusSnapshot
Invoke-PrStatusGeneration -Dashboard $PSScriptRoot -Snapshot $snapshot -ValidateOnly:$ValidateOnly
