$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$pr = Split-Path $here
$original = Join-Path $pr 'native-inputs-qualified-0144'
$failed = Join-Path $pr 'native-47783159836-artifacts\pr52382-8521c40d-original-headless\result'
. (Join-Path $here 'Test-ExpandedExecution.ps1')
function Seal([string]$Path) {
    $i = Get-Item -LiteralPath $Path
    [ordered]@{ path = $i.FullName; sha256 = (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant(); bytes = $i.Length }
}
$oldManifest = Get-Content -LiteralPath (Join-Path $original 'manifest.private.json') -Raw | ConvertFrom-Json
foreach ($file in @($oldManifest.files) + @($oldManifest.retained_external_files)) {
    $s = Seal $file.path
    if ($s.sha256 -ne $file.sha256 -or $s.bytes -ne $file.bytes) { throw "Original89 immutable seal changed: $($file.path)" }
}
[xml]$xml = Get-Content -LiteralPath (Join-Path $failed 'PowerToys.Interop-expanded.xml') -Raw
$target = $xml.SelectSingleNode("//*[local-name()='Target' and @Name='RegisterOutput']")
$policy = [ordered]@{
    number = 52382
    head_sha = '8521c40d6ac95cea2e28a5e3fc012bd4ebe78474'
    failed_run = 47783159836
    failed_source = 'fb35a37f17a4dc102d1f03f404d3cb9584f11342'
    original_entrypoint_sha256 = (Seal (Join-Path $original 'Invoke-PR52382Guest.ps1')).sha256
    actual_expanded = Seal (Join-Path $failed 'PowerToys.Interop-expanded.xml')
    register_target_sha256 = Get-AuditNodeDigest $target
    register_target_xml = $target.OuterXml
    registration_exec_sha256 = @($target.SelectNodes("*[local-name()='Exec']") | ForEach-Object { Get-AuditNodeDigest $_ })
    false_default_sha256 = Get-AuditNodeDigest ($xml.SelectSingleNode("//*[local-name()='RegisterOutput']"))
    empty_custom_step_sha256 = Get-AuditNodeDigest ($xml.SelectNodes("//*[local-name()='CustomBuildStep' and @Include]") |
        Where-Object { $_.GetAttribute('Include') -eq '$(ProjectName)' })
    build_macro_node_sha256 = @($xml.SelectNodes("//*[local-name()='BuildMacro']") | ForEach-Object { Get-AuditNodeDigest $_ })
    dynamic_property_output_sha256 = @($xml.SelectNodes('//*[@PropertyName]') | Where-Object {
        $_.GetAttribute('PropertyName') -match '\$|%|@'
    } | ForEach-Object { Get-AuditNodeDigest $_ })
    link_item_operation_sha256 = @($xml.SelectNodes("//*[local-name()='Link' and parent::*[local-name()='ItemGroup']]") |
        ForEach-Object { Get-AuditNodeDigest $_ } | Sort-Object -Unique)
    dynamic_item_output_sha256 = @($xml.SelectNodes('//*[@ItemName or @ItemType]') | Where-Object {
        ($_.GetAttribute('ItemName') + $_.GetAttribute('ItemType')) -match '\$|%|@|^Link$'
    } | ForEach-Object { Get-AuditNodeDigest $_ } | Sort-Object -Unique)
    opaque_feeder_targets = @($xml.SelectNodes("//*[local-name()='Target']") | Where-Object {
        $_.SelectNodes(".//*[@ItemName or @ItemType]") | Where-Object {
            ($_.GetAttribute('ItemName') + $_.GetAttribute('ItemType')) -match '\$|%|@|^(Link|CustomBuild|CustomBuildStep|CustomBuildOutputs|_NuGetContentItems)$'
        }
    } | ForEach-Object {
        [ordered]@{ name = $_.GetAttribute('Name'); sha256 = Get-AuditNodeDigest $_ }
    })
    native_product_sources_modified = $false
    register_output_disabled_or_overridden = $false
}
$policy | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath (Join-Path $here 'execution-audit-policy.private.json') -Encoding utf8
@{
    original_seals_verified = 89
    original_manifest = Seal (Join-Path $original 'manifest.private.json')
    registration_exec_declarations = $policy.registration_exec_sha256.Count
    original_registration_target_can_be_reached = $true
    reason = 'RegisterOutput occurs in native SDK Build dependency list; host/x64 and DLL conditions can be true. Never infer whole target is unreachable. The four Exec bodies are unreachable only after evaluated false metadata plus qualified producer invariance.'
    observed_activation = $false
    actual_failure = Get-Content -LiteralPath (Join-Path $failed 'native-failure.private.json') -Raw | ConvertFrom-Json
} | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath (Join-Path $here 'original-failure-binding.private.json') -Encoding utf8
$workflow = (Get-Content -LiteralPath (Join-Path $original 'validation-original-headless.workflow.yml') -Raw).Replace("`r`n", "`n")
$workflow = $workflow.Replace('name: PR52382 exact original headless qualification', 'name: PR52382 condition-aware original headless qualification')
$anchor = '          & tar.exe -xzf $archive -C $sdk'
$verifyOverlay = @'
          $repair = Join-Path $inputRoot 'execution-repair'
          $repairInputs = Get-Content -LiteralPath "$repair\execution-inputs.private.json" -Raw | ConvertFrom-Json
          foreach ($file in $repairInputs.files) {
            $path = Join-Path $repair $file.relative_path
            $item = Get-Item -LiteralPath $path
            if ($item.Length -ne $file.bytes -or (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant() -ne $file.sha256) {
              throw "Condition-aware repair input changed: $($file.relative_path)"
            }
          }
'@
if (-not $workflow.Contains($anchor)) { throw 'Original workflow extraction anchor changed' }
$workflow = $workflow.Replace($anchor, $verifyOverlay.Replace("`r`n", "`n") + "`n" + $anchor)
$start = $workflow.IndexOf('          $psi.Arguments = ')
$end = $workflow.IndexOf('          $process = ', $start)
if ($start -lt 0 -or $end -lt 0) { throw 'Original CI launcher anchor changed' }
$launcher = @'
          $launch = Join-Path $result 'original-guest-launch.cmd'
          $pwsh = (Get-Command pwsh.exe).Source
          $lines = @(
            '@echo off',
            'call "C:\Program Files\Microsoft Visual Studio\18\Enterprise\Common7\Tools\VsDevCmd.bat" -no_logo -arch=x64 -host_arch=x64',
            'if errorlevel 1 exit /b %errorlevel%',
            ('"{0}" -NoLogo -NoProfile -File "{1}" -SourceRoot "{2}" -InputRoot "{3}" -ReceiptRoot "{4}" -DotNetRoot "{5}"' -f $pwsh, "$repair\Invoke-PR52382ConditionAwareGuest.ps1", $source, $inputRoot, $result, $sdk),
            'exit /b %errorlevel%'
          )
          $lines -join "`r`n" | Set-Content -LiteralPath $launch -Encoding ascii
          $psi.ArgumentList.Add('/d')
          $psi.ArgumentList.Add('/c')
          $psi.ArgumentList.Add($launch)
'@
$workflow = $workflow.Substring(0, $start) + $launcher.Replace("`r`n", "`n") + "`n" + $workflow.Substring($end)
$workflow | Set-Content -LiteralPath (Join-Path $here 'validation-condition-aware.workflow.yml') -Encoding utf8
