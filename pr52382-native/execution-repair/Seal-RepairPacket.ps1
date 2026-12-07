$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$pr = Split-Path $here
$original = Join-Path $pr 'native-inputs-qualified-0144'
$failed = Join-Path $pr 'native-47783159836-artifacts\pr52382-8521c40d-original-headless\result'
function Seal([string]$Path) {
    $i = Get-Item -LiteralPath $Path
    [ordered]@{ path = $i.FullName; sha256 = (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant(); bytes = $i.Length }
}
function Save([string]$Name, $Value) {
    $Value | ConvertTo-Json -Depth 50 | Set-Content -LiteralPath (Join-Path $here $Name) -Encoding utf8
}
$prior = Get-Content -LiteralPath (Join-Path $original 'outcome.private.json') -Raw | ConvertFrom-Json
$oldManifest = Get-Content -LiteralPath (Join-Path $original 'manifest.private.json') -Raw | ConvertFrom-Json
$gate = Get-Content -LiteralPath (Join-Path $here 'gate-final.private.json') -Raw | ConvertFrom-Json
if ($gate.action -ne 'continue_review' -or $gate.live_head_sha -ne $prior.head_sha -or $gate.source_updated_at -ne $prior.source_updated_at) {
    throw 'Live upstream gate no longer supports this exact-head repair'
}
$retained = @{}
foreach ($file in @($oldManifest.files) + @($oldManifest.retained_external_files)) {
    $s = Seal $file.path
    if ($s.sha256 -ne $file.sha256 -or $s.bytes -ne $file.bytes) { throw "Original89 immutable seal changed: $($file.path)" }
    $retained[$s.path] = $s
}
$originalCount = $retained.Count
foreach ($path in @(
    (Join-Path $original 'manifest.private.json'),
    (Join-Path $pr 'actual-expanded-guard-failure.private.json')
) + @(Get-ChildItem -LiteralPath $failed -File -Recurse | Select-Object -ExpandProperty FullName)) {
    $s = Seal $path
    $retained[$s.path] = $s
}
$policy = Get-Content -LiteralPath (Join-Path $here 'execution-audit-policy.private.json') -Raw | ConvertFrom-Json
if ($policy.actual_expanded.sha256 -ne '6b8a7d7b007c926762b03aa92493008b374ef6bb641117a4ee0050e224cff904') {
    throw 'Policy no longer binds actual reported failed expanded source'
}
$projects = Get-Content -LiteralPath (Join-Path $original 'original-22-project-closure.private.json') -Raw | ConvertFrom-Json
$guestSource = 'D:\a\powertoys-pulse-actions\powertoys-pulse-actions\pr52382-owned\original'
$guestResult = 'D:\a\powertoys-pulse-actions\powertoys-pulse-actions\pr52382-owned\result'
$guestRepair = 'D:\a\powertoys-pulse-actions\powertoys-pulse-actions\pr52382-native\execution-repair'
$guestMsbuild = 'C:\Program Files\Microsoft Visual Studio\18\Enterprise\MSBuild\Current\Bin\amd64\MSBuild.exe'
$commands = @($projects | Where-Object relative_path -Like '*.vcxproj' | ForEach-Object {
    $path = [IO.Path]::Combine($guestSource, $_.relative_path)
    $name = [IO.Path]::GetFileNameWithoutExtension($path) + '-expanded'
    $arguments = @(
        "$guestRepair\Capture-LinkMetadata.proj", '/nologo', '/p:Platform=x64', '/p:Configuration=Debug',
        '/p:VisualStudioVersion=18.0', '/p:BuildTests=true', "/p:SolutionDir=$guestSource\",
        '/t:Capture', "/p:AuditProjectPath=$path", "/p:AuditSourceRoot=$guestSource",
        "/p:AuditReceiptPath=$guestResult\$name-evaluated-link.xml"
    )
    [ordered]@{
        executable = $guestMsbuild
        arguments = $arguments
        powershell_command = "& '$guestMsbuild' @(" + (($arguments | ForEach-Object { "'" + $_.Replace("'", "''") + "'" }) -join ', ') + ')'
        product_target_execution = $false
        expected_receipt = "$guestResult\$name-evaluated-link.xml"
    }
})
Save 'guest-commands.private.json' @{
    number = 52382
    boundary = 'Do not execute on shared host. These exact commands are run by the new condition-aware entrypoint only after original tool/source/provider/credential preflight inside coordinator-leased disposable guest.'
    native_projects = $commands
    original_product_build_command_preserved = "tools\build\build.cmd -Platform x64 -Configuration Debug, in original Wox.Test project directory"
    build_gate = 'All original condition-aware native proofs must pass; any missing/active opaque route fails before product Build. Six real metadata snapshots are collected first.'
    native_signature_sdk_restore_preflight = 'Unchanged original89-seal entrypoint checks and exact source/tool graph; not bypassed.'
}
Save 'outcome.private.json' @{
    number = 52382
    identity = 'MuyuanMS'
    upstream_repo = 'microsoft/PowerToys'
    fork_repo = 'MuyuanMS/PowerToys'
    fork_pr = 1300
    head_sha = $prior.head_sha
    tree_sha = $prior.tree_sha
    source_updated_at = $prior.source_updated_at
    suite_revision = '559a29d00e1b6768e1333080b864125231190729'
    operation = 'repair_actual_expanded_target_execution_audit'
    phase = 'needs_validation'
    outcome = 'condition_aware_exact_source_guest_audit_packet_ready'
    live_gate = $gate
    requests_used = 3
    requests_used_is_known_minimum = $true
    count_known = $false
    history = $prior.history
    new_cloud_requests = 0
    power_toys_feature_pushes = 0
    failed_run = 47783159836
    failed_source = 'fb35a37f17a4dc102d1f03f404d3cb9584f11342'
    original_seals_verified = $originalCount
    original_packet_mutated = $false
    failed_run_preserved = $true
    validator_defect = 'Raw expanded Exec declaration regex was conflated with conditional activation.'
    registration_observed = $false
    product_defect_inferred = $false
    exact_four_registration_paths_audited = $true
    condition_aware_negative_positive_xml_cases_passed = 12
    harness_binding_and_ast_verified = $true
    guest_metadata_helper_compiled_or_executed = $false
    original_evaluated_link_metadata_qualified = $false
    remaining_named_edge = 'Actual six-project Link item-definition/item/producers and legacy NuGet lock/ResolveNuGetPackages runtime metadata. New guest job captures all six before adjudication; active/unknown opaque routes still fail closed before product Build.'
    packet_path = $here
    entrypoint = Join-Path $here 'Invoke-PR52382ConditionAwareGuest.ps1'
    workflow = Join-Path $here 'validation-condition-aware.workflow.yml'
    assessment_path = Join-Path $here 'source-assessment.private.json'
    exact_guest_commands_path = Join-Path $here 'guest-commands.private.json'
    execution_inputs_path = Join-Path $here 'execution-inputs.private.json'
    manifest_path = Join-Path $here 'manifest.private.json'
    next_operation = 'Parent stages immutable original80 inputs plus this overlay at pr52382-native\execution-repair; use original full SDK identity rather than prior transport projection. After current53585 native slot, parent dispatches repaired launcher workflow. Retain all six actual evaluation snapshots/audit decisions, then original Build evidence only if every proof passes. No worker CI action.'
    publish_candidate = $false
    approval_recommended = $false
    required_validation_complete = $false
    runtime_trx_claimed = $false
    host_msbuild_evaluation_restore_compile_runtime = 0
    worker_ci_push_or_dispatch = $false
    upstream_dashboard_registry_writes = $false
    app_clipboard_ui_hooks = 0
    credential_values_read_or_copied = $false
    gh_token_cleared_finally = $true
    nested_agents = 0
    completed_at = [datetimeoffset]::UtcNow.ToString('o')
    released = $true
}
$portable = @(Get-ChildItem -LiteralPath $here -File -Recurse |
    Where-Object Name -NotIn 'manifest.private.json', 'execution-inputs.private.json', 'outcome.private.json' |
    ForEach-Object {
        $s = Seal $_.FullName
        $s.relative_path = [IO.Path]::GetRelativePath($here, $_.FullName)
        $s
    })
Save 'execution-inputs.private.json' @{
    number = 52382
    head_sha = $prior.head_sha
    files = $portable
    transport_root = 'pr52382-native\execution-repair'
    consumes_unchanged_original_input_root = 'pr52382-native'
    original_execution_inputs = Seal (Join-Path $original 'execution-inputs.private.json')
    self_hash_excluded = $true
}
$files = @(Get-ChildItem -LiteralPath $here -File -Recurse | Where-Object Name -NE 'manifest.private.json' | ForEach-Object { Seal $_.FullName })
Save 'manifest.private.json' @{
    number = 52382
    head_sha = $prior.head_sha
    purpose = 'Private condition-aware actual expanded target execution repair; executable guest audit, not evaluated/runtime/native Build success'
    files = $files
    retained_external_files = @($retained.Values | Sort-Object path)
    original89_seals_preserved = $true
    self_hash_excluded = $true
}
$manifest = Get-Content -LiteralPath (Join-Path $here 'manifest.private.json') -Raw | ConvertFrom-Json
foreach ($file in @($manifest.files) + @($manifest.retained_external_files)) {
    $s = Seal $file.path
    if ($s.sha256 -ne $file.sha256 -or $s.bytes -ne $file.bytes) { throw "Final repair seal failed: $($file.path)" }
}
@{
    outcome = Join-Path $here 'outcome.private.json'
    manifest = Seal (Join-Path $here 'manifest.private.json')
    local_files = $files.Count
    retained_external_files = $retained.Count
    original89_seals_verified = $originalCount
    portable_overlay_inputs = $portable.Count
    exact_guest_metadata_commands = $commands.Count
    product_executed = $false
} | ConvertTo-Json -Depth 10
