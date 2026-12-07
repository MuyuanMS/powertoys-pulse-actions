$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
. (Join-Path $here 'Test-ExpandedExecution.ps1')
$failed = Join-Path (Split-Path $here) 'native-47783159836-artifacts\pr52382-8521c40d-original-headless\result'
$actual = Join-Path $failed 'PowerToys.Interop-expanded.xml'
$policy = Join-Path $here 'execution-audit-policy.private.json'
$cases = Join-Path $here 'synthetic-xml-test-cases'
New-Item -ItemType Directory -Path $cases -Force | Out-Null
$results = [Collections.Generic.List[object]]::new()
function Check([string]$Name, [string]$Expanded, [string]$Evaluation, [bool]$PassExpected, [string]$ExpectedProjectPath = '') {
    $receipt = Join-Path $cases "$Name-result.json"
    $passed = $false
    $errorText = $null
    try { Test-ExpandedExecution -ExpandedFile $Expanded -PolicyFile $policy -EvaluationFile $Evaluation -ExpectedProjectPath $ExpectedProjectPath -ReceiptFile $receipt; $passed = $true }
    catch { $errorText = $_.Exception.Message }
    if ($passed -ne $PassExpected) { throw "XML audit regression $Name : $errorText" }
    $results.Add(@{ name = $Name; expected_accept = $PassExpected; accepted = $passed; diagnostic = $errorText })
}
try {
    $evaluation = Join-Path $cases 'synthetic-false.xml'
    @'
<OriginalEvaluation Project="SYNTHETIC-NOT-A-PRODUCT-EVALUATION" OriginalProjectTargetsExecuted="false">
  <Property Name="ResolveNuGetPackages" Value="false" />
  <LinkDefinition><Metadata Name="RegisterOutput" Value="false" /></LinkDefinition>
</OriginalEvaluation>
'@ | Set-Content -LiteralPath $evaluation -Encoding utf8
    Check 'actual-declaration-without-runtime-metadata-fails' $actual '' $false
    Check 'four-registration-declarations-proven-false-synthetic' $actual $evaluation $true
    Check 'another-project-metadata-cannot-pass' $actual $evaluation $false 'ANOTHER-ORIGINAL-PROJECT'
    [xml]$changed = Get-Content -LiteralPath $evaluation -Raw
    $changed.SelectSingleNode("//Metadata[@Name='RegisterOutput']").SetAttribute('Value', 'true')
    $badEval = Join-Path $cases 'synthetic-true.xml'
    $changed.Save($badEval)
    Check 'true-registration-cannot-pass' $actual $badEval $false
    [xml]$changed = Get-Content -LiteralPath $evaluation -Raw
    $changed.SelectSingleNode("//Property[@Name='ResolveNuGetPackages']").SetAttribute('Value', 'true')
    $changed.Save($badEval)
    Check 'opaque-nuget-runtime-route-cannot-pass' $actual $badEval $false
    [xml]$changed = Get-Content -LiteralPath $evaluation -Raw
    $node = $changed.CreateElement('Item')
    $node.SetAttribute('Type','CustomBuild')
    $node.SetAttribute('Include','synthetic.obj')
    foreach ($key in @('RegisterOutput','OutputItemType')) {
        $metadata = $changed.CreateElement('Metadata')
        $metadata.SetAttribute('Name',$key)
        $metadata.SetAttribute('Value','')
        [void]$node.AppendChild($metadata)
    }
    [void]$changed.DocumentElement.AppendChild($node)
    $changed.Save($badEval)
    Check 'opaque-custombuild-producer-cannot-pass' $actual $badEval $false
    [xml]$changed = Get-Content -LiteralPath $evaluation -Raw
    $node = $changed.CreateElement('Item')
    $node.SetAttribute('Type','CustomBuildStep')
    $node.SetAttribute('Include','SyntheticDefaultProject')
    foreach ($key in @('RegisterOutput','OutputItemType','Command','Outputs')) {
        $metadata = $changed.CreateElement('Metadata')
        $metadata.SetAttribute('Name',$key)
        $metadata.SetAttribute('Value','')
        [void]$node.AppendChild($metadata)
    }
    [void]$changed.DocumentElement.AppendChild($node)
    $changed.Save($badEval)
    Check 'original-empty-customstep-synthetic-can-pass' $actual $badEval $true
    $node.SelectSingleNode("Metadata[@Name='Command']").SetAttribute('Value','unqualified.exe')
    $changed.Save($badEval)
    Check 'active-customstep-synthetic-cannot-pass' $actual $badEval $false
    $changedXml = Join-Path $cases 'mutated-expanded.xml'
    [xml]$changed = Get-Content -LiteralPath $actual -Raw
    $changed.SelectSingleNode("//*[local-name()='Target' and @Name='RegisterOutput']/*[local-name()='Exec']").SetAttribute('Condition', "'true'=='true'")
    $changed.Save($changedXml)
    Check 'registration-condition-weakened-cannot-pass' $changedXml $evaluation $false
    [xml]$changed = Get-Content -LiteralPath $actual -Raw
    $changed.SelectSingleNode("//*[local-name()='RegisterOutput']").InnerText = 'true'
    $changed.Save($changedXml)
    Check 'false-default-mutated-cannot-pass' $changedXml $evaluation $false
    [xml]$changed = Get-Content -LiteralPath $actual -Raw
    $exec = $changed.CreateElement('Exec', $changed.DocumentElement.NamespaceURI)
    $exec.SetAttribute('Command', 'rundll32 unqualified.dll,Entry')
    [void]$changed.SelectSingleNode("//*[local-name()='Target' and @Name='PrepareForBuild']").AppendChild($exec)
    $changed.Save($changedXml)
    Check 'other-sdk-or-app-declaration-cannot-pass' $changedXml $evaluation $false
    [xml]$changed = Get-Content -LiteralPath $actual -Raw
    $changed.SelectSingleNode("//*[local-name()='Link' and @Include='__Tempfile__']").SetAttribute('Include','@(UnqualifiedProducer)')
    $changed.Save($changedXml)
    Check 'unknown-link-producer-cannot-pass' $changedXml $evaluation $false
    @{
        mode = 'Local XML-only synthetic regression tests; no MSBuild assembly/evaluation/restore/compiler/product/runtime invoked'
        actual_source = $actual
        cases = $results
        product_metadata_qualified = $false
    } | ConvertTo-Json -Depth 15 | Set-Content -LiteralPath (Join-Path $here 'audit-regression-results.private.json') -Encoding utf8
    "PASS $($results.Count) focused XML-only regression cases; no product execution."
} finally {
    Remove-Item -LiteralPath $cases -Recurse -Force
}
