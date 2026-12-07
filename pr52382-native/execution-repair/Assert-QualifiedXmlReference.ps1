function Assert-QualifiedXmlReference {
    param(
        [Parameter(Mandatory)][string]$ProofPath,
        [Parameter(Mandatory)][string]$RuntimeReceipt,
        [Parameter(Mandatory)][string]$OutputReceipt
    )
    $ErrorActionPreference = 'Stop'
    $proof = Get-Content -LiteralPath $ProofPath -Raw | ConvertFrom-Json
    $runtime = @{}
    foreach ($line in Get-Content -LiteralPath $RuntimeReceipt) {
        $pair = $line.Split('=', 2)
        if ($pair.Count -eq 2) { $runtime[$pair[0]] = $pair[1] }
    }
    foreach ($key in @('MSBuildRuntimeType','MSBuildRuntimeVersion','MSBuildFileVersion','MSBuildToolsPath',
        'MSBuildBinPath','InstalledFrameworkLatestPath','InstalledFramework40Path','InstalledFramework48Path')) {
        if ($runtime[$key] -ne $proof.runtime.$key) { throw "Qualified actual runtime drift: $key; do not fall back to another provider" }
    }
    $actual = [Collections.Generic.List[object]]::new()
    foreach ($reference in $proof.files) {
        $file = Get-Item -LiteralPath $reference.path
        $hash = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($file.Length -ne $reference.bytes -or $hash -ne $reference.sha256) {
            throw "Measured original runtime/reference bytes changed: $($reference.path)"
        }
        $record = [ordered]@{ path = $file.FullName; sha256 = $hash; bytes = $file.Length }
        if ($reference.assembly_identity) {
            if ((Get-AuthenticodeSignature -LiteralPath $file.FullName).Status -ne 'Valid') {
                throw "Qualified runtime/reference signature changed: $($reference.path)"
            }
            $identity = [Reflection.AssemblyName]::GetAssemblyName($file.FullName).FullName
            if ($identity -ne $reference.assembly_identity) {
                throw "Qualified runtime/reference manifest changed: $($reference.path)"
            }
            $record.assembly_identity = $identity
        }
        $actual.Add($record)
    }
    @{
        source_run = 47803555469
        source_sha = '9a6c141b04c6400a32c645296b7cc528bf599774'
        actual_runtime = $runtime
        qualified_xml_reference = $proof.xml_reference
        exact_reference_files = $actual
        no_framework_core_or_powershell_provider_fallback = $true
        inline_compilation_pass_claimed = $false
    } | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $OutputReceipt -Encoding utf8
}
