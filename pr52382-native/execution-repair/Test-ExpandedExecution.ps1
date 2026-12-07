function Get-AuditNodeDigest([System.Xml.XmlNode]$Node) {
    $bytes = [Text.Encoding]::UTF8.GetBytes($Node.OuterXml)
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
}

function Test-ExpandedExecution {
    param(
        [Parameter(Mandatory)][string]$ExpandedFile,
        [Parameter(Mandatory)][string]$PolicyFile,
        [string]$EvaluationFile,
        [string]$ExpectedProjectPath,
        [Parameter(Mandatory)][string]$ReceiptFile
    )
    $ErrorActionPreference = 'Stop'
    $policy = Get-Content -LiteralPath $PolicyFile -Raw | ConvertFrom-Json
    $text = Get-Content -LiteralPath $ExpandedFile -Raw
    [xml]$xml = $text
    $result = [ordered]@{
        expanded_path = $ExpandedFile
        expanded_sha256 = (Get-FileHash -LiteralPath $ExpandedFile -Algorithm SHA256).Hash.ToLowerInvariant()
        declaration_is_activation = $false
        evaluation_path = $EvaluationFile
        status = 'unqualified'
        permitted_inactive_declarations = @()
        proof = @()
    }
    try {
        $dangerPattern = '(?i)SendInput|SetClipboard|PowerToys\.exe|PowerLauncher\.exe|Register-ScheduledTask|regsvr32|rundll32|/RegServer(?:PerUser)?'
        $danger = @($xml.SelectNodes("//*[local-name()='Exec']") | Where-Object { $_.GetAttribute('Command') -match $dangerPattern })
        if (-not $danger.Count) {
            $result.status = 'no_named_dangerous_exec_declarations'
            return
        }
        $targets = @($xml.SelectNodes("//*[local-name()='Target' and @Name='RegisterOutput']"))
        if ($targets.Count -ne 1 -or (Get-AuditNodeDigest $targets[0]) -ne $policy.register_target_sha256) {
            throw 'Named RegisterOutput target differs from actual47783159836 audited source; no SDK/path whitelist'
        }
        foreach ($node in $danger) {
            if ($node.ParentNode -ne $targets[0] -or (Get-AuditNodeDigest $node) -notin $policy.registration_exec_sha256) {
                throw "Unqualified app/UI/registration declaration: $($node.OuterXml)"
            }
        }
        $defaults = @($xml.SelectNodes("//*[local-name()='RegisterOutput']"))
        if ($defaults.Count -ne 1 -or (Get-AuditNodeDigest $defaults[0]) -ne $policy.false_default_sha256) {
            throw 'Link.RegisterOutput assignment changed or target-time mutation introduced; false default proof invalid'
        }
        $linkNodes = @($xml.SelectNodes("//*[local-name()='Link' and parent::*[local-name()='ItemGroup']]"))
        foreach ($link in $linkNodes) {
            if ((Get-AuditNodeDigest $link) -notin $policy.link_item_operation_sha256) {
                throw "Unqualified Link producer or metadata update: $($link.OuterXml)"
            }
        }
        $dynamic = @($xml.SelectNodes('//*[@ItemName or @ItemType]') | Where-Object {
            ($_.GetAttribute('ItemName') + $_.GetAttribute('ItemType')) -match '\$|%|@|^Link$'
        })
        foreach ($node in $dynamic) {
            if ((Get-AuditNodeDigest $node) -notin $policy.dynamic_item_output_sha256) {
                throw "Unqualified dynamic Link route: $($node.OuterXml)"
            }
        }
        foreach ($target in $xml.SelectNodes("//*[local-name()='Target']")) {
            $sinks = @($target.SelectNodes(".//*[@ItemName or @ItemType]") | Where-Object {
                ($_.GetAttribute('ItemName') + $_.GetAttribute('ItemType')) -match '\$|%|@|^(Link|CustomBuild|CustomBuildStep|CustomBuildOutputs|_NuGetContentItems)$'
            })
            if ($sinks.Count -and -not @($policy.opaque_feeder_targets | Where-Object {
                $_.name -eq $target.GetAttribute('Name') -and $_.sha256 -eq (Get-AuditNodeDigest $target)
            }).Count) {
                throw "Opaque Link feeder target differs from reviewed source: $($target.GetAttribute('Name'))"
            }
        }
        foreach ($source in $xml.SelectNodes("//*[parent::*[local-name()='ItemGroup'] and (local-name()='CustomBuild' or local-name()='CustomBuildStep')]")) {
            if ($source.HasAttribute('Include') -and (Get-AuditNodeDigest $source) -ne $policy.empty_custom_step_sha256) {
                throw "New target/evaluation CustomBuild source defeats empty producer proof: $($source.OuterXml)"
            }
        }
        if (@($xml.SelectNodes("//*[local-name()='Target']//*[local-name()='CustomBuildStep']/*[local-name()='Command' or local-name()='Outputs']")).Count) {
            throw 'Target-time CustomBuildStep command/output mutation defeats empty producer proof'
        }
        if (@($xml.SelectNodes("//*[local-name()='Target']//*[local-name()='ResolveNuGetPackages']")).Count) {
            throw 'Target-time ResolveNuGetPackages mutation defeats evaluated inactive NuGet route proof'
        }
        foreach ($macro in $xml.SelectNodes("//*[local-name()='BuildMacro']")) {
            if ((Get-AuditNodeDigest $macro) -notin $policy.build_macro_node_sha256) {
                throw "Unqualified dynamic property macro could change original route conditions: $($macro.OuterXml)"
            }
        }
        foreach ($output in $xml.SelectNodes('//*[@PropertyName]')) {
            $name = $output.GetAttribute('PropertyName')
            if ($name -eq 'ResolveNuGetPackages' -or
                ($name -match '\$|%|@' -and (Get-AuditNodeDigest $output) -notin $policy.dynamic_property_output_sha256)) {
                throw "Unqualified original condition-property writer: $($output.OuterXml)"
            }
        }
        if (-not $EvaluationFile -or -not (Test-Path -LiteralPath $EvaluationFile -PathType Leaf)) {
            throw 'Original evaluated ItemDefinition/Link/item-producer metadata is required in owned guest; XML default is not an execution receipt'
        }
        [xml]$evaluation = Get-Content -LiteralPath $EvaluationFile -Raw
        if ($evaluation.DocumentElement.GetAttribute('OriginalProjectTargetsExecuted') -ne 'false') { throw 'Unexpected metadata evaluation receipt mode' }
        if ($ExpectedProjectPath -and $evaluation.DocumentElement.GetAttribute('Project') -ne $ExpectedProjectPath) {
            throw 'Evaluated Link metadata is not bound to the exact original project being audited'
        }
        $definition = @($evaluation.SelectNodes("/OriginalEvaluation/LinkDefinition/Metadata[@Name='RegisterOutput']"))
        if ($definition.Count -ne 1 -or $definition[0].GetAttribute('Value') -ne 'false') {
            throw 'Evaluated original Link item definition does not prove RegisterOutput=false'
        }
        $items = @($evaluation.SelectNodes('/OriginalEvaluation/Item'))
        foreach ($item in $items) {
            $registration = $item.SelectSingleNode("Metadata[@Name='RegisterOutput']").GetAttribute('Value')
            if ($registration -and $registration -ne 'false') {
                throw "Unqualified evaluated registration metadata on $($item.Type):$($item.Include):$registration"
            }
            if ($item.Type -eq 'Link' -and $registration -ne 'false') {
                throw "Original evaluated Link item lacks explicit inherited false metadata: $($item.Include)"
            }
            if ($item.Type -eq 'CustomBuildStep') {
                $command = $item.SelectSingleNode("Metadata[@Name='Command']")
                $outputs = $item.SelectSingleNode("Metadata[@Name='Outputs']")
                if (-not $command -or -not $outputs -or $command.GetAttribute('Value') -or $outputs.GetAttribute('Value')) {
                    throw "Original default CustomBuildStep has unqualified command/outputs: $($item.Include)"
                }
            }
            if ($item.Type -in @('CustomBuild', 'CustomBuildOutputs', '_NuGetContentItems')) {
                throw "Opaque target-time Link producer requires separate source/metadata qualification: $($item.Type):$($item.Include)"
            }
            if ($item.Type -eq 'BuildMacro' -and $item.GetAttribute('Include') -notin @('Esp_Extensions', 'Esp_AnnotationBuildLevel')) {
                throw "Unqualified evaluated dynamic condition-property macro: $($item.Include)"
            }
            if ($item.Type -in @('ProjectReference', '_MSBuildProjectReferenceExistent')) {
                $outputType = $item.SelectSingleNode("Metadata[@Name='OutputItemType']").GetAttribute('Value')
                if ($outputType -notin @('', '_ResolvedNativeProjectReferencePaths')) {
                    throw "Unqualified native project-reference output route: $outputType"
                }
            }
        }
        $props = @{}
        foreach ($property in $evaluation.SelectNodes('/OriginalEvaluation/Property')) { $props[$property.GetAttribute('Name')] = $property.GetAttribute('Value') }
        if (-not $props.ContainsKey('ResolveNuGetPackages')) { throw 'Original evaluated NuGet route condition is missing, not proven inactive' }
        # The imported legacy NuGet task can synthesize arbitrary item types.
        # Accept it only when its original target condition is demonstrably false.
        if ($props.ResolveNuGetPackages -eq 'true') {
            throw "Original ResolveNuGetPackageAssets dynamic item route unresolved: ResolveNuGetPackages=true, ProjectLockFile=$($props.ProjectLockFile)"
        }
        $result.proof = @(
            'Exact audited RegisterOutput target has four Exec paths; every path requires Link.RegisterOutput=true',
            'Original evaluated Link item definition and every existing Link item have RegisterOutput=false',
            'Only explicit RegisterOutput assignment is the audited false SDK ItemDefinition default',
            'All explicit Link producers/updates match reviewed literal/clear-metadata SDK operations',
            'No evaluated CustomBuild/CustomBuildStep/CustomBuildOutputs/NuGet content source can feed opaque Link metadata',
            'Native project-reference output routes cannot produce Link directly; original legacy NuGet dynamic target is disabled by evaluated condition',
            'Target and per-user/host/ConfigurationType conditions are retained; they are not assumed false or disabled'
        )
        $result.permitted_inactive_declarations = @($danger | ForEach-Object OuterXml)
        $result.status = 'demonstrably_unreachable_by_false_link_registration_metadata'
    } catch {
        $result.error = $_.Exception.Message
        throw
    } finally {
        $result | ConvertTo-Json -Depth 15 | Set-Content -LiteralPath $ReceiptFile -Encoding utf8
    }
}
