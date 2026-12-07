[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$SourceRoot,
    [Parameter(Mandatory)][string]$InputRoot,
    [Parameter(Mandatory)][string]$ReceiptRoot,
    [Parameter(Mandatory)][string]$DotNetRoot
)
$ErrorActionPreference = 'Stop'
if ($env:PR52382_OWNED_GUEST -ne 'github-windows-2025-vs2026-20261129.326.1' -or $SourceRoot -notmatch '^D:\\a\\') {
    throw 'Only the coordinator-leased disposable hosted guest may run this entrypoint.'
}
$conditionAuditRoot = $PSScriptRoot
. (Join-Path $conditionAuditRoot 'Test-ExpandedExecution.ps1')
. (Join-Path $conditionAuditRoot 'Assert-QualifiedXmlReference.ps1')
$originalPath = Join-Path $InputRoot 'Invoke-PR52382Guest.ps1'
$policy = Get-Content -LiteralPath (Join-Path $conditionAuditRoot 'execution-audit-policy.private.json') -Raw | ConvertFrom-Json
if ((Get-FileHash -LiteralPath $originalPath -Algorithm SHA256).Hash.ToLowerInvariant() -ne $policy.original_entrypoint_sha256) {
    throw 'Immutable original entrypoint differs from the original89-seal packet.'
}
$script = (Get-Content -LiteralPath $originalPath -Raw).Replace("`r`n", "`n")
$oldGuard = @'
    if ($text -match '(?i)<Exec\b[^>]*Command="[^"]*(?:SendInput|SetClipboard|PowerToys\.exe\s|Register-ScheduledTask|regsvr32|rundll32)') {
        throw "Unexpected app/UI/registration activation in original expanded source: $ExpandedFile"
    }
'@
$oldGuard = $oldGuard.Replace("`r`n", "`n")
if (([regex]::Matches($script, [regex]::Escape($oldGuard))).Count -ne 1 -or
    ([regex]::Matches($script, [regex]::Escape('AuditImports $expanded'))).Count -ne 1) {
    throw 'Exact original declaration-only guard/call binding changed; do not patch unknown code.'
}
$newGuard = @'
    $evaluation = $null
    if ($ProjectPath.EndsWith('.vcxproj')) {
        $engine = "$VS\MSBuild\Current\Bin\amd64\Microsoft.Build.dll"
        $ActualInputs.Add((Seal $engine))
        if ((Get-AuthenticodeSignature -LiteralPath $engine).Status -ne 'Valid') { throw "Original evaluation engine signature failed: $engine" }
        $runtimeReceipt = Join-Path $ReceiptRoot 'qualified-full-runtime.txt'
        if (-not (Test-Path -LiteralPath $runtimeReceipt)) {
            Run $MSBuild @((Join-Path $conditionAuditRoot 'Measure-MSBuildRuntime.proj'), '/nologo', '/nr:false', '/t:Measure',
                "/p:MeasurementReceipt=$runtimeReceipt") 'qualified-full-runtime-assertion' | Out-Null
        }
        Assert-QualifiedXmlReference -ProofPath (Join-Path $conditionAuditRoot 'qualified-xml-reference.private.json') `
            -RuntimeReceipt $runtimeReceipt -OutputReceipt (Join-Path $ReceiptRoot 'actual-qualified-xml-reference.private.json')
        # Capture the entire six-project native graph before adjudicating the
        # first declaration, so an unknown route still returns all actual metadata.
        foreach ($nativeProject in @($projects | Where-Object relative_path -Like '*.vcxproj')) {
            $nativePath = Join-Path $SourceRoot $nativeProject.relative_path
            $nativeName = [IO.Path]::GetFileNameWithoutExtension($nativePath) + '-expanded'
            $nativeEvaluation = Join-Path $ReceiptRoot ($nativeName + '-evaluated-link.xml')
            if (-not (Test-Path -LiteralPath $nativeEvaluation)) {
                Run $MSBuild (@((Join-Path $conditionAuditRoot 'Capture-LinkMetadata.proj')) + $common + @(
                    '/t:Capture', "/p:AuditProjectPath=$nativePath", "/p:AuditSourceRoot=$SourceRoot",
                    "/p:AuditReceiptPath=$nativeEvaluation")) ($nativeName + '-metadata-evaluation') | Out-Null
            }
        }
        $evaluation = Join-Path $ReceiptRoot (([IO.Path]::GetFileNameWithoutExtension($ExpandedFile)) + '-evaluated-link.xml')
        $ActualInputs.Add((Seal $evaluation))
    }
    Test-ExpandedExecution -ExpandedFile $ExpandedFile -PolicyFile (Join-Path $conditionAuditRoot 'execution-audit-policy.private.json') `
        -EvaluationFile $evaluation -ExpectedProjectPath $ProjectPath `
        -ReceiptFile (Join-Path $ReceiptRoot (([IO.Path]::GetFileNameWithoutExtension($ExpandedFile)) + '-execution-audit.private.json'))
'@
$script = $script.Replace($oldGuard, $newGuard.Replace("`r`n", "`n")).
    Replace('function AuditImports([string]$ExpandedFile)', 'function AuditImports([string]$ExpandedFile, [string]$ProjectPath)').
    Replace('AuditImports $expanded', 'AuditImports $expanded $path')
if ($script.Contains($oldGuard)) { throw 'Declaration-only guard was not fully replaced.' }
New-Item -ItemType Directory -Path $ReceiptRoot -Force | Out-Null
$script | Set-Content -LiteralPath (Join-Path $ReceiptRoot 'actual-audited-harness.private.ps1') -Encoding utf8
# Only the external validation harness changes; no original source, target or import is rewritten.
& ([scriptblock]::Create($script)) @PSBoundParameters
