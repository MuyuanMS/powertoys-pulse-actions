[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$GuestComputerName,
    [Parameter(Mandatory)][string]$LeaseId,
    [Parameter(Mandatory)][string]$OwnedRoot,
    [Parameter(Mandatory)][string]$OutputRoot,
    [Parameter(Mandatory)][string]$NativeEnvironmentCmd
)
$ErrorActionPreference = 'Stop'
$packet = $PSScriptRoot
$plan = Get-Content -LiteralPath "$packet\probe-inputs.private.json" -Raw | ConvertFrom-Json
if ($NativeEnvironmentCmd -match '["&|<>%]' -or
    !$NativeEnvironmentCmd.StartsWith($plan.original_vs_root + '\', [StringComparison]::OrdinalIgnoreCase) -or
    ![IO.Path]::IsPathRooted($NativeEnvironmentCmd) -or
    ![IO.File]::Exists($NativeEnvironmentCmd) -or
    [IO.Path]::GetExtension($NativeEnvironmentCmd) -ne '.bat') {
    throw 'Require the coordinator-selected original image VS18 environment batch, not a replacement provider.'
}
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or
    $env:COMPUTERNAME -ne $GuestComputerName -or !$GuestComputerName -or
    $GuestComputerName -eq $plan.disallowed_shared_host -or
    $env:ImageVersion -ne $plan.image_version -or [guid]$LeaseId -eq [guid]::Empty -or
    $env:NATIVE_LEASE_ID -ne $LeaseId -or $env:NATIVE_GUEST_OWNED -ne 'PR52587_PROVIDER_METADATA') {
    throw 'Require the exact image and the fresh explicitly leased owned hosted guest.'
}
$workspace = [IO.Path]::GetFullPath($env:GITHUB_WORKSPACE).TrimEnd('\') + '\'
foreach ($path in @($OwnedRoot, $OutputRoot)) {
    if (![IO.Path]::GetFullPath($path).StartsWith($workspace, [StringComparison]::OrdinalIgnoreCase) -or
        (Test-Path -LiteralPath $path)) {
        throw 'Require new owned directories under this hosted workspace.'
    }
}
New-Item -ItemType Directory -Path $OwnedRoot, $OutputRoot | Out-Null
$commands = [Collections.Generic.List[object]]::new()
$result = [ordered]@{
    number=52587; head_sha=$plan.head_sha; run_id=$env:GITHUB_RUN_ID
    workflow_source=$env:GITHUB_SHA; image_version=$env:ImageVersion
    guest=$GuestComputerName; lease_id=$LeaseId; scope='exact-two-provider-metadata-only'
    build_restore_compiler_product_test_executed=$false
    complete=$false; commands=$commands
}
function Assert-File($Path, $Expected) {
    $item = Get-Item -LiteralPath $Path
    if ($item.Length -ne $Expected.bytes -or
        (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash -ine $Expected.sha256) {
        throw "Authenticated input differs: $Path"
    }
}
function Read-AssemblyMetadata($Path) {
    $item = Get-Item -LiteralPath $Path
    $signature = Get-AuthenticodeSignature -LiteralPath $Path
    $name = [Reflection.AssemblyName]::GetAssemblyName($Path)
    $token = $name.GetPublicKeyToken()
    $stream = [IO.File]::OpenRead($Path)
    $pe = [Reflection.PortableExecutable.PEReader]::new($stream)
    try {
        $reader = [Reflection.Metadata.PEReaderExtensions]::GetMetadataReader($pe)
        $framework = $null
        foreach ($handle in $reader.GetAssemblyDefinition().GetCustomAttributes()) {
            $attribute = $reader.GetCustomAttribute($handle)
            if ($attribute.Constructor.Kind -ne 'MemberReference') { continue }
            $constructor = $reader.GetMemberReference([Reflection.Metadata.MemberReferenceHandle]$attribute.Constructor)
            if ($constructor.Parent.Kind -ne 'TypeReference') { continue }
            $type = $reader.GetTypeReference([Reflection.Metadata.TypeReferenceHandle]$constructor.Parent)
            if ($reader.GetString($type.Namespace) -eq 'System.Runtime.Versioning' -and
                $reader.GetString($type.Name) -eq 'TargetFrameworkAttribute') {
                $blob = $reader.GetBlobReader($attribute.Value)
                if ($blob.ReadUInt16() -ne 1) { throw 'Malformed TargetFrameworkAttribute.' }
                $framework = $blob.ReadSerializedString()
            }
        }
        $references = @(
            foreach ($handle in $reader.AssemblyReferences) {
                $reference = $reader.GetAssemblyReference($handle)
                [ordered]@{
                    name=$reader.GetString($reference.Name); version=$reference.Version.ToString()
                    public_key_or_token=[Convert]::ToHexString($reader.GetBlobBytes($reference.PublicKeyOrToken)).ToLowerInvariant()
                    flags=[string]$reference.Flags
                }
            }
        )
        [ordered]@{
            path=$Path; bytes=$item.Length
            sha256=(Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
            file_version=$item.VersionInfo.FileVersion; product_version=$item.VersionInfo.ProductVersion
            target_framework=$framework; assembly_identity=$name.FullName
            strong_name_token=if ($token) { [Convert]::ToHexString($token).ToLowerInvariant() } else { '' }
            strong_name_present=[bool]$token
            strong_name_signature_verification='Not executed; metadata token and CLR flags recorded only'
            clr_flags=[string]$pe.PEHeaders.CorHeader.Flags
            authenticode_status=[string]$signature.Status; authenticode_message=$signature.StatusMessage
            signer=if ($signature.SignerCertificate) {
                [ordered]@{
                    subject=$signature.SignerCertificate.Subject; issuer=$signature.SignerCertificate.Issuer
                    thumbprint=$signature.SignerCertificate.Thumbprint; serial=$signature.SignerCertificate.SerialNumber
                    not_before=$signature.SignerCertificate.NotBefore.ToUniversalTime().ToString('o')
                    not_after=$signature.SignerCertificate.NotAfter.ToUniversalTime().ToString('o')
                }
            } else { $null }
            assembly_references=$references
            inspected_without_loading_or_executing_assembly=$true
        }
    } finally { $pe.Dispose(); $stream.Dispose() }
}
function Read-PackageSignature($Path) {
    $zip = [IO.Compression.ZipFile]::OpenRead($Path)
    try {
        $entry = $zip.GetEntry('.signature.p7s')
        if (!$entry) { return @{ status='NotSigned'; signers=@() } }
        $memory = [IO.MemoryStream]::new()
        $stream = $entry.Open()
        try { $stream.CopyTo($memory); $bytes=$memory.ToArray() }
        finally { $stream.Dispose(); $memory.Dispose() }
        $cms = [Security.Cryptography.Pkcs.SignedCms]::new()
        $cms.Decode($bytes)
        $cryptographic = 'Valid'
        try { $cms.CheckSignature($true) } catch { $cryptographic=$_.Exception.Message }
        @{
            status='Signed'; cryptographic_signature_only=$cryptographic
            signers=@($cms.SignerInfos | ForEach-Object {
                @{
                    subject=$_.Certificate.Subject; issuer=$_.Certificate.Issuer
                    thumbprint=$_.Certificate.Thumbprint; serial=$_.Certificate.SerialNumber
                    counter_signers=@($_.CounterSignerInfos | ForEach-Object {
                        @{subject=$_.Certificate.Subject; issuer=$_.Certificate.Issuer; thumbprint=$_.Certificate.Thumbprint}
                    })
                }
            })
        }
    } finally { $zip.Dispose() }
}
function Invoke-MetadataMsBuild($Dotnet, $Project, $Argument, $LogName) {
    if ($Argument -notmatch '^(-getProperty:|-pp:)') { throw 'Only property evaluation or preprocessing is permitted.' }
    $log = Join-Path $OutputRoot $LogName
    $cmd = 'call "{0}" >nul && cd /d "{1}" && "{2}" msbuild "{3}" /nologo /p:Configuration=Release /p:Platform=x64 /p:BuildTests=true /p:VisualStudioVersion=18.0 /p:SolutionDir="{1}\\" {4}' -f `
        $NativeEnvironmentCmd, $source.TrimEnd('\'), $Dotnet, $Project, $Argument
    & $env:ComSpec /d /s /c $cmd *> $log
    $exit = $LASTEXITCODE
    $commands.Add(@{command=$cmd; exit_code=$exit; log=$LogName; targets_executed=@()})
    if ($exit) { throw "Original source metadata evaluation failed ($exit): $LogName. No import/provider fallback is permitted." }
    return $log
}
try {
    $sdkRoot = Join-Path $OwnedRoot 'sdk'
    New-Item -ItemType Directory -Path $sdkRoot | Out-Null
    $archive = Join-Path $OwnedRoot 'original-sdk.tar.gz'
    Invoke-WebRequest -Uri $plan.sdk.original_url -OutFile $archive -MaximumRedirection 0
    if ((Get-Item -LiteralPath $archive).Length -ne $plan.sdk.bytes -or
        (Get-FileHash -LiteralPath $archive -Algorithm SHA512).Hash -ine $plan.sdk.official_sha512) {
        throw 'Original authenticated SDK archive differs.'
    }
    & tar.exe -xzf $archive -C $sdkRoot
    if ($LASTEXITCODE) { throw 'Original SDK extraction failed.' }
    $dotnet = Join-Path $sdkRoot 'dotnet.exe'
    $sdkMetadata = @(
        foreach ($expected in $plan.sdk_actual_files) {
            $path = Join-Path $sdkRoot $expected.path.Replace('/', '\')
            Assert-File $path $expected
            $sig = Get-AuthenticodeSignature -LiteralPath $path
            if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Thumbprint -ine $expected.signer_thumbprint -or
                (Get-Item -LiteralPath $path).VersionInfo.FileVersion -ne $expected.file_version -or
                (Get-Item -LiteralPath $path).VersionInfo.ProductVersion -ne $expected.product_version -or
                ($expected.assembly_identity -and
                    [Reflection.AssemblyName]::GetAssemblyName($path).FullName -ne $expected.assembly_identity)) {
                throw "Original signed SDK host/engine differs: $path"
            }
            @{
                path=$path; sha256=$expected.sha256; bytes=$expected.bytes
                file_version=$expected.file_version; product_version=$expected.product_version
                assembly_identity=$expected.assembly_identity; authenticode_status=[string]$sig.Status
                signer_subject=$sig.SignerCertificate.Subject; signer_issuer=$sig.SignerCertificate.Issuer
                signer_thumbprint=$sig.SignerCertificate.Thumbprint
            }
        }
    )
    $source = Join-Path $OwnedRoot 'original'
    & git -c core.autocrlf=false -c core.eol=lf init --quiet $source
    if ($LASTEXITCODE) { throw 'Original source initialization failed.' }
    & git -C $source -c core.autocrlf=false -c core.eol=lf fetch --quiet --depth=1 $plan.source_url $plan.head_sha
    if ($LASTEXITCODE) { throw 'Original source fetch failed.' }
    & git -C $source -c core.autocrlf=false -c core.eol=lf checkout --quiet --detach FETCH_HEAD
    if ($LASTEXITCODE -or (& git -C $source rev-parse HEAD).Trim() -ne $plan.head_sha -or
        (& git -C $source rev-parse 'HEAD^{tree}').Trim() -ne $plan.tree_sha) { throw 'Original source pin differs.' }
    foreach ($file in $plan.original_source_inputs) { Assert-File (Join-Path $source $file.path.Replace('/', '\')) $file }
    $result.native_environment=@{
        path=$NativeEnvironmentCmd
        sha256=(Get-FileHash -LiteralPath $NativeEnvironmentCmd).Hash.ToLowerInvariant()
        bytes=(Get-Item -LiteralPath $NativeEnvironmentCmd).Length
        vctargetspath_override=$false
    }
    $env:DOTNET_ROOT = $sdkRoot
    $env:DOTNET_MULTILEVEL_LOOKUP = '0'
    $env:DOTNET_NOLOGO = '1'
    $env:DOTNET_SKIP_FIRST_TIME_EXPERIENCE = '1'
    $env:DOTNET_CLI_HOME = Join-Path $OwnedRoot 'dotnet-home'
    $env:NUGET_PACKAGES = Join-Path $OwnedRoot 'nuget-packages'
    $env:NUGET_HTTP_CACHE_PATH = Join-Path $OwnedRoot 'nuget-http-cache'
    $env:NUGET_PLUGINS_CACHE_PATH = Join-Path $OwnedRoot 'nuget-plugin-cache'
    Set-Location $source
    $packageReceipts = @(
        foreach ($package in $plan.packages) {
            $nupkg = Join-Path $packet $package.relative_path
            Assert-File $nupkg $package
            if ((Get-FileHash -LiteralPath $nupkg -Algorithm SHA512).Hash -ine $package.sha512) {
                throw 'Original-feed package SHA512 differs.'
            }
            $destination = if ($package.role -eq 'sdk-import') {
                Join-Path $env:NUGET_PACKAGES ($package.id.ToLowerInvariant() + '\' + $package.version)
            } else { Join-Path $source ('packages\' + $package.id + '.' + $package.version) }
            [IO.Compression.ZipFile]::ExtractToDirectory($nupkg, $destination)
            foreach ($member in $package.members) { Assert-File (Join-Path $destination $member.path.Replace('/', '\')) $member }
            Copy-Item -LiteralPath $nupkg -Destination (Join-Path $destination ($package.id.ToLowerInvariant()+'.'+$package.version+'.nupkg'))
            if ($package.role -eq 'sdk-import') {
                [IO.File]::WriteAllText((Join-Path $destination ($package.id.ToLowerInvariant()+'.'+$package.version+'.nupkg.sha512')), $package.sha512_base64)
                @{version=2; contentHash=$package.sha512_base64; source=$plan.original_feed} |
                    ConvertTo-Json | Set-Content -LiteralPath (Join-Path $destination '.nupkg.metadata')
            }
            $verifyLog = Join-Path $OutputRoot ($package.id + '.signature.log')
            & $dotnet nuget verify $nupkg --all *> $verifyLog
            $verifyExit = $LASTEXITCODE
            $commands.Add(@{executable=$dotnet; arguments=@('nuget','verify',$nupkg,'--all'); exit_code=$verifyExit; log=(Split-Path $verifyLog -Leaf)})
            if ($verifyExit) { throw "Original package trust verification failed: $($package.id); retain actual log, do not bypass." }
            @{
                id=$package.id; version=$package.version; original_feed=$plan.original_feed
                original_url=$package.original_url; sha256=$package.sha256; sha512=$package.sha512
                bytes=$package.bytes; license=$package.license; declared_dependencies=$package.declared_dependencies
                package_signature=Read-PackageSignature $nupkg
                original_members=$package.members
                managed_members=@(Get-ChildItem -LiteralPath $destination -File -Recurse -Filter '*.dll' |
                    ForEach-Object {
                        try { Read-AssemblyMetadata $_.FullName }
                        catch [BadImageFormatException] { @{path=$_.TargetObject; managed=$false} }
                    })
                extracted_without_restore_or_build=$true
            }
        }
    )
    $result.sdk=$sdkMetadata
    $result.packages=$packageReceipts
    $project = Join-Path $source $plan.project.Replace('/', '\')
    $propertyNames = @(
        'MSBuildRuntimeType','MSBuildToolsPath','MSBuildVersion','VCTargetsPath','CurrentVCTargetsPath',
        'PlatformToolset','WindowsTargetPlatformVersion','DisableCopyOnWrite','RepoRoot',
        'VcpkgRoot','VisualStudioVersion','VsInstallRoot','MSBuildSDKsPath','BuildProjectReferences'
    )
    $propertyLog = Invoke-MetadataMsBuild $dotnet $project ('-getProperty:' + ($propertyNames -join ',')) 'original-properties.log'
    $properties = (Get-Content -LiteralPath $propertyLog -Raw | ConvertFrom-Json).Properties
    $result.selector_properties=$properties
    if ($properties.MSBuildRuntimeType -ne 'Core' -or $properties.MSBuildVersion -notmatch '^18\.12\.2' -or
        [IO.Path]::GetFullPath($properties.MSBuildToolsPath).TrimEnd('\') -ine
            [IO.Path]::GetFullPath((Join-Path $sdkRoot 'sdk\11.0.100')).TrimEnd('\') -or
        $properties.PlatformToolset -ne 'v145' -or $properties.WindowsTargetPlatformVersion -ne '10.0.26100.0' -or
        !$properties.CurrentVCTargetsPath -or $properties.DisableCopyOnWrite -in @('true','1')) {
        throw 'Actual original source selected a different runtime/provider, or did not enable the original Copy task.'
    }
    $expandedPath = Join-Path $OutputRoot 'original-expanded.xml'
    $null = Invoke-MetadataMsBuild $dotnet $project ('-pp:"' + $expandedPath + '"') 'original-preprocess.log'
    [xml]$expanded = Get-Content -LiteralPath $expandedPath -Raw
    $tasks = @($expanded.SelectNodes('//*[local-name()="UsingTask"]'))
    $cppTasks = @($tasks | Where-Object {
        $_.AssemblyFile -match '(?i)Microsoft\.Build\.CPPTasks\.Common\.dll$' -and
        $_.TaskName -in @('CLCommandLine','CallVcpkg') -and ![string]$_.Condition
    })
    if (!$cppTasks.Count) { throw 'No unconditionally source-selected CPPTasks UsingTask was found; do not guess a path.' }
    $selectedPaths = @(
        foreach ($task in $cppTasks) {
            $path = [string]$task.AssemblyFile
            foreach ($name in $propertyNames) { $path=$path.Replace('$('+$name+')', [string]$properties.$name) }
            if ($path.Contains('$(') -or ![IO.Path]::IsPathRooted($path)) { throw 'Unresolved original CPPTasks selector.' }
            [IO.Path]::GetFullPath($path)
        }
    ) | Sort-Object -Unique
    if (@($selectedPaths).Count -ne 1) { throw 'Original CPPTasks selectors are ambiguous; retain all actual selectors.' }
    $cppPath = @($selectedPaths)[0]
    $result.cpp_using_tasks=@($cppTasks | ForEach-Object {
        @{task_name=$_.TaskName; assembly_expression=$_.AssemblyFile; condition=$_.Condition; selected_path=$cppPath}
    })
    $result.cpp_provider=Read-AssemblyMetadata $cppPath
    $copySdk = Join-Path $env:NUGET_PACKAGES 'microsoft.build.copyonwrite\1.0.282\Sdk\Sdk.targets'
    $copyTask = @($tasks | Where-Object { $_.TaskName -eq 'Copy' -and $_.AssemblyFile -match 'Microsoft\.Build\.CopyOnWrite\.dll$' })
    [xml]$copySource = Get-Content -LiteralPath $copySdk -Raw
    $originalCopyTask = $copySource.SelectSingleNode('//*[local-name()="UsingTask"]')
    if ($copyTask.Count -ne 1 -or !(Get-Content -LiteralPath $expandedPath -Raw).Contains($copySdk, [StringComparison]::OrdinalIgnoreCase)) {
        throw 'Original source did not import the authenticated CopyOnWrite1.0.282 UsingTask.'
    }
    if ($copyTask[0].AssemblyFile -ne $originalCopyTask.AssemblyFile -or
        $copyTask[0].Condition -ne $originalCopyTask.Condition) {
        throw 'Evaluated Copy UsingTask differs from the authenticated original SDK task declaration.'
    }
    $copyPath = [IO.Path]::GetFullPath((Join-Path (Split-Path $copySdk) '..\build\netstandard2.0\Microsoft.Build.CopyOnWrite.dll'))
    $result.copy_using_task=@{
        task_name='Copy'; imported_sdk_targets=$copySdk; original_expression=$copyTask[0].AssemblyFile
        condition=$copyTask[0].Condition; actual_disable_copy_on_write=$properties.DisableCopyOnWrite
        selected_path=$copyPath; evaluated_enabled=$true; task_executed=$false
    }
    $result.copy_provider=Read-AssemblyMetadata $copyPath
    $result.copy_dependency_catalog=@(
        foreach ($reference in $result.copy_provider.assembly_references) {
            $candidates=@(
                (Join-Path (Split-Path $copyPath) ($reference.name+'.dll')),
                (Join-Path $sdkRoot ('sdk\11.0.100\'+$reference.name+'.dll'))
            ) | Where-Object { Test-Path -LiteralPath $_ } | Sort-Object -Unique
            @{reference=$reference; original_package_or_original_sdk_candidates=@(
                $candidates | ForEach-Object { Read-AssemblyMetadata $_ }
            ); runtime_binding_or_execution_not_claimed=$true}
        }
    )
    $result.cpp_dependency_catalog=@(
        foreach ($reference in $result.cpp_provider.assembly_references) {
            $candidates=@(
                (Join-Path (Split-Path $cppPath) ($reference.name+'.dll')),
                (Join-Path $sdkRoot ('sdk\11.0.100\'+$reference.name+'.dll'))
            ) | Where-Object { Test-Path -LiteralPath $_ } | Sort-Object -Unique
            @{reference=$reference; original_provider_or_original_sdk_candidates=@(
                $candidates | ForEach-Object { Read-AssemblyMetadata $_ }
            ); runtime_binding_or_execution_not_claimed=$true}
        }
    )
    $result.source_tree=$plan.tree_sha
    $result.original_source_hashes=$plan.original_source_inputs
    $result.complete=$true
    $result.complete_product_validation=$false
} catch {
    $result.error=$_.Exception.ToString()
    throw
} finally {
    $result | ConvertTo-Json -Depth 24 | Set-Content -LiteralPath (Join-Path $OutputRoot 'exact-providers.actual.private.json')
}
