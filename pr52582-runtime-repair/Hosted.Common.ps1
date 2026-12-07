[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

function Assert-IsolatedLease {
    param([Parameter(Mandatory)][string]$LeaseId)
    if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or
        $env:RUNNER_OS -ne 'Windows' -or $LeaseId -notmatch '^[A-Za-z0-9_.-]{8,120}$' -or
        $env:PR52582_HEADLESS_ISOLATED_LEASE_ID -cne $LeaseId) {
        throw 'This executable operation requires an explicitly assigned isolated hosted lease.'
    }
}

function Assert-Seal {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Sha256, [long]$Bytes = -1)
    if (!(Test-Path -LiteralPath $Path -PathType Leaf) -or
        ($Bytes -ge 0 -and (Get-Item -LiteralPath $Path).Length -ne $Bytes) -or
        (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash -ine $Sha256) {
        throw "Frozen input mismatch: $Path"
    }
}

function Read-Json {
    param([Parameter(Mandatory)][string]$Path)
    Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -DateKind String
}

function Write-Json {
    param([Parameter(Mandatory)]$Value, [Parameter(Mandatory)][string]$Path)
    $Value | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $Path -Encoding utf8
}

function Assert-Packet {
    $packet = Read-Json (Join-Path $PSScriptRoot 'executable-inputs.private.json')
    foreach ($file in $packet.files) {
        Assert-Seal -Path (Join-Path $PSScriptRoot $file.relative_path) -Sha256 $file.sha256 -Bytes $file.bytes
    }
    return $packet
}

function Assert-LiveSource {
    param([Parameter(Mandatory)]$Packet)
    $pr = (Invoke-WebRequest -Uri 'https://api.github.com/repos/microsoft/PowerToys/pulls/52582').Content |
        ConvertFrom-Json -DateKind String
    if ($pr.state -cne 'open' -or $pr.draft -or $pr.merged -or
        $pr.head.sha -cne $Packet.head_sha -or $pr.updated_at -cne $Packet.source_updated_at) {
        throw 'Upstream lifecycle, head, or discussion changed; reassessment is required before execution.'
    }
}
