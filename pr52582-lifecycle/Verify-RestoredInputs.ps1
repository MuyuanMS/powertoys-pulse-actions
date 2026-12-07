[CmdletBinding()]
param([Parameter(Mandatory)][string]$WriterRoot)

. (Join-Path $PSScriptRoot 'Hosted.Common.ps1')
Assert-IsolatedLease $env:PR52582_HEADLESS_ISOLATED_LEASE_ID
$locks = Read-Json (Join-Path $PSScriptRoot 'nuget-catalog-lock.private.json')
$verified = @(
    foreach ($package in $locks) {
        $id = $package.id.ToLowerInvariant()
        $name = "$id.$($package.version).nupkg"
        $found = @(
            foreach ($cache in @((Join-Path $WriterRoot 'packages'), $env:NUGET_PACKAGES)) {
                $path = Join-Path $cache "$id\$($package.version)\$name"
                if (Test-Path -LiteralPath $path -PathType Leaf) { $path }
            }
        ) | Select-Object -Unique
        if (!$found) { throw "The original restored package is absent: $id $($package.version)" }
        $expected = [Convert]::ToHexString([Convert]::FromBase64String($package.sha512_base64))
        foreach ($path in $found) {
            if ((Get-FileHash -LiteralPath $path -Algorithm SHA512).Hash -cne $expected) {
                throw "Original NuGet content differs from its frozen official package hash: $id"
            }
        }
        @{ id = $id; version = $package.version; official_sha512_base64 = $package.sha512_base64; verified_paths = @($found) }
    }
)
Write-Json -Value @{ original_package_bytes_verified = $true; packages = $verified } `
    -Path (Join-Path $WriterRoot 'verified-original-nuget.private.json')
