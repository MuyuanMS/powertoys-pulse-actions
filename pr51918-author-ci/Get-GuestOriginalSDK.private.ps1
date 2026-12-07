[CmdletBinding()]
param([Parameter(Mandatory)][string]$InputPacket)
$ErrorActionPreference='Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_OS -ne 'Windows' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted') {
    throw 'Coordinator-owned disposable Windows hosted guest only; not the shared host.'
}
$inputRoot=[IO.Path]::GetFullPath($InputPacket)
if ($inputRoot.StartsWith('\\') -or $inputRoot -notmatch '^[A-Za-z]:\\') { throw 'Use a local owned-guest packet directory.' }
$directory=Join-Path $inputRoot 'inputs'
$null=New-Item -ItemType Directory -Path $directory -Force
$archive=Join-Path $directory 'dotnet-sdk-10.0.403-win-x64.zip'
$url='https://builds.dotnet.microsoft.com/dotnet/Sdk/10.0.403/dotnet-sdk-10.0.403-win-x64.zip'
$sha256='f398979a9cac2dba760771c4e01f16e431dcd6bcfb2213e3e8f5b3d354095cc0'
$sha512='7a114c318fa7f1d9822991b534b2814d0e78386ceda816b371f5141acefe741d87ccb606ede06cadac8f9ac5070e32b708a67bbd1619ff5e5a7858a27874ef48'
$bytes=300745255
$downloaded=$false
if (-not(Test-Path -LiteralPath $archive)) {
    $handler=[Net.Http.HttpClientHandler]::new()
    $handler.AllowAutoRedirect=$false
    $handler.UseDefaultCredentials=$false
    $handler.UseCookies=$false
    $client=[Net.Http.HttpClient]::new($handler)
    $client.Timeout=[TimeSpan]::FromMinutes(15)
    $response=$null
    $stream=$null
    $output=$null
    $bodyDeadline=[Threading.CancellationTokenSource]::new([TimeSpan]::FromMinutes(15))
    try {
        $response=$client.GetAsync($url,[Net.Http.HttpCompletionOption]::ResponseHeadersRead).GetAwaiter().GetResult()
        if ([int]$response.StatusCode -ne 200) { throw "Exact original SDK producer returned HTTP $([int]$response.StatusCode); stop without alternate URLs or transport changes." }
        $stream=$response.Content.ReadAsStreamAsync().GetAwaiter().GetResult()
        $output=[IO.File]::Open($archive,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
        $stream.CopyToAsync($output,81920,$bodyDeadline.Token).GetAwaiter().GetResult()
        $downloaded=$true
    } finally {
        if ($output) { $output.Dispose() }
        if ($stream) { $stream.Dispose() }
        if ($response) { $response.Dispose() }
        $bodyDeadline.Dispose()
        $client.Dispose()
    }
}
if ((Get-Item -LiteralPath $archive).Length -ne $bytes -or
    (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash.ToLowerInvariant() -ne $sha256 -or
    (Get-FileHash -LiteralPath $archive -Algorithm SHA512).Hash.ToLowerInvariant() -ne $sha512) {
    throw 'Original SDK producer archive identity mismatch; no extraction, substitution or native execution.'
}
@{
    number=51918; head_sha='d6fd359a5a30806e5d742174c1beb3037895d5b9'
    exact_sdk='10.0.403'; uri=$url; archive=$archive; bytes=$bytes; sha256=$sha256; official_sha512=$sha512
    downloaded_in_owned_guest=$downloaded; shared_host_installed_trees_transported=$false
    scope='SDK archive only; the other original provider roots remain unqualified for transport.'
    native_programs_executed=0; completed_at=[datetimeoffset]::UtcNow.ToString('o')
} | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $inputRoot 'sdk-producer-download.private.json')
