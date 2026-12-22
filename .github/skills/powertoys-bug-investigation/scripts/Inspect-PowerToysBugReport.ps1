[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Archive,
    [Parameter(Mandatory)][string]$OutputPath,
    [string[]]$Entries = @(),
    [ValidateRange(1, 200000)][int]$MaxEntries = 10000,
    [ValidateRange(1024, 10485760)][int]$MaxEntryBytes = 262144,
    [ValidateRange(1024, 33554432)][int]$MaxTotalBytes = 2097152
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem
$file = (Resolve-Path -LiteralPath $Archive).Path
if ((Get-Item -LiteralPath $file).Length -gt 52428800) { throw 'Archive exceeds 50 MiB inspection limit' }
$hash = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash.ToLowerInvariant()
$zip = [IO.Compression.ZipFile]::OpenRead($file)
$results = [Collections.Generic.List[object]]::new()
$total = 0
try {
    if ($zip.Entries.Count -gt $MaxEntries) { throw 'Archive entry limit exceeded' }
    $inventory = @($zip.Entries | ForEach-Object {
        @{ entry = $_.FullName; bytes = $_.Length; compressed_bytes = $_.CompressedLength }
    })
    foreach ($name in $Entries) {
        if ($name -match '(^[\\/]|(^|[\\/])\.\.([\\/]|$)|:)' -or
            $name -notmatch '\.(json|log|txt|xml|csv)$') { throw "Unsafe/unsupported entry: $name" }
        $matchingEntries = @($zip.Entries | Where-Object { $_.FullName -ceq $name })
        if ($matchingEntries.Count -ne 1) { throw "Missing or ambiguous entry: $name" }
        $entry = $matchingEntries[0]
        if ($entry.Length -gt $MaxEntryBytes -or $total + $entry.Length -gt $MaxTotalBytes) {
            $results.Add(@{ entry = $name; status = 'not_inspected'; reason = 'size_limit' })
            continue
        }
        $stream = $entry.Open()
        $memory = [IO.MemoryStream]::new()
        try {
            $buffer = [byte[]]::new(8192)
            while (($count = $stream.Read($buffer, 0, $buffer.Length)) -gt 0) {
                if ($memory.Length + $count -gt $MaxEntryBytes -or $total + $count -gt $MaxTotalBytes) {
                    throw "Decompression limit exceeded: $name"
                }
                $memory.Write($buffer, 0, $count)
                $total += $count
            }
            $text = [Text.Encoding]::UTF8.GetString($memory.ToArray())
            $lineNumber = 0
            $lines = @($text -split '\r?\n' | ForEach-Object {
                $lineNumber++
                @{ line = $lineNumber; text = $_ }
            })
            $results.Add(@{ entry = $name; status = 'inspected'; lines = $lines })
        } finally {
            $stream.Dispose()
            $memory.Dispose()
        }
    }
} finally { $zip.Dispose() }
$record = @{
    schema = 'powertoys-private-report-inspection-v1'
    sha256 = $hash
    inspected_at = [DateTime]::UtcNow.ToString('o')
    inventory = $inventory
    entries = @($results.ToArray())
    bytes_read = $total
    limitations = 'Private text evidence only. No code executed; no root cause inferred. Redact before public use.'
}
$record | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $OutputPath -Encoding utf8NoBOM
Write-Output "Inspected $($results.Count) selected entries; $total bytes. Private receipt: $OutputPath"
