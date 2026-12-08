[CmdletBinding()]
param(
    [AllowEmptyString()][string]$Title = '',
    [AllowEmptyString()][string]$Body = '',
    [string[]]$CommitMessages = @(),
    [ValidatePattern('^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$')]
    [string]$Upstream = 'microsoft/PowerToys'
)

$ErrorActionPreference = 'Stop'
$upstreamUrl = '(?i)\b(?:https?://)?(?:www\.)?github\.com/' +
    [regex]::Escape($Upstream) + '/(?:pull|issues)/\d+\b'
$patterns = @('#\d+\b', '(?i)\bGH-\d+\b', $upstreamUrl)
$fields = @(
    @{ name = 'Title'; text = $Title },
    @{ name = 'Body'; text = $Body }
)
for ($index = 0; $index -lt $CommitMessages.Count; $index++) {
    $fields += @{ name = "CommitMessages[$index]"; text = $CommitMessages[$index] }
}
foreach ($field in $fields) {
    foreach ($pattern in $patterns) {
        if ($field.text -match $pattern) {
            throw "$($field.name) contains a prohibited GitHub reference. Use plain text such as 'PR 12345' or 'Issue 12345'; auxiliary writes must not create upstream cross-references."
        }
    }
}
