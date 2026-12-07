$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$original = Join-Path (Split-Path $here) 'native-inputs-qualified-0144\Invoke-PR52382Guest.ps1'
$entrypoint = Join-Path $here 'Invoke-PR52382ConditionAwareGuest.ps1'
$tokens = $null
$errors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($entrypoint, [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw 'New wrapper AST is invalid' }
$strings = @{}
foreach ($name in @('oldGuard', 'newGuard')) {
    $nodes = @($ast.FindAll({
        param($node)
        $node -is [Management.Automation.Language.AssignmentStatementAst] -and
        $node.Left -is [Management.Automation.Language.VariableExpressionAst] -and
        $node.Left.VariablePath.UserPath -eq $name -and $node.Right.Extent.Text.StartsWith("@'")
    }, $true))
    if ($nodes.Count -ne 1) { throw "Exact literal guard AST assignment missing: $name" }
    $strings[$name] = $nodes[0].Right.Expression.Value.Replace("`r`n", "`n")
}
$text = (Get-Content -LiteralPath $original -Raw).Replace("`r`n", "`n")
foreach ($needle in @($strings.oldGuard, 'function AuditImports([string]$ExpandedFile)', 'AuditImports $expanded')) {
    if ([regex]::Matches($text, [regex]::Escape($needle)).Count -ne 1) { throw 'Original harness replacement anchor is not unique/exact' }
}
$effective = $text.Replace($strings.oldGuard, $strings.newGuard).
    Replace('function AuditImports([string]$ExpandedFile)', 'function AuditImports([string]$ExpandedFile, [string]$ProjectPath)').
    Replace('AuditImports $expanded', 'AuditImports $expanded $path')
$tokens = $null
$errors = $null
[void][System.Management.Automation.Language.Parser]::ParseInput($effective, [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw 'Effective repaired external harness AST invalid' }
$hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($effective))).ToLowerInvariant()
@{
    original_path = $original
    original_sha256 = (Get-FileHash -LiteralPath $original -Algorithm SHA256).Hash.ToLowerInvariant()
    effective_normalized_harness_sha256 = $hash
    exact_unique_guard_function_call_replacements = $true
    effective_harness_ast_valid = $true
    original_script_or_product_modified = $false
    effective_harness_executed = $false
    validation_mode = 'Read-only AST/string/hash inspection; neither original nor new guest entrypoint invoked'
} | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $here 'harness-binding.private.json') -Encoding utf8
'PASS exact unique guard/function/call binding and effective harness AST; not executed.'
