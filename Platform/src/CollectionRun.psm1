#requires -Version 5.1
$text = Get-Content "$PSScriptRoot/../contracts/v1/collection-run.schema.json" -Raw -Encoding UTF8 -ErrorAction Stop
$sha = [Security.Cryptography.SHA256]::Create()
try {
    $bytes = [Text.Encoding]::UTF8.GetBytes($text.Replace("`r`n", "`n"))
    $digest = [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-', '')
    if ($digest -ne 'DDA5636D9E6830177354DF4A46DC6CDC558633348D859A7D187CF86033C817D3') {
        throw 'Unsupported collection-run schema. Review the adapter and schema together.'
    }
} finally { $sha.Dispose() }
$script:rules = (ConvertFrom-Json $text -ErrorAction Stop).properties

function Assert-CollectionRun {
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Run)

    $ErrorActionPreference = 'Stop'
    if ($Run.GetType() -ne [System.Management.Automation.PSCustomObject]) { throw 'Expected a run object.' }
    $names = [string[]]@($Run.PSObject.Properties.Name)
    $declared = [string[]]@($script:rules.PSObject.Properties.Name)
    foreach ($key in $names) {
        if ([array]::IndexOf($declared, $key) -lt 0) { throw "Unexpected run field $key." }
    }
    foreach ($key in $declared) {
        if ([array]::IndexOf($names, $key) -lt 0) { throw "Missing run field $key." }
        $item = $Run.$key
        $rule = $script:rules.$key
        if ($null -eq $item -and $key -in 'expectedCount','reason') { continue }
        if ($rule.type -contains 'integer') {
            if (($item -isnot [int] -and $item -isnot [long]) -or $item -lt 0 -or $item -gt $rule.maximum) {
                throw "Invalid nonnegative integer $key."
            }
        } elseif ($item -isnot [string] -or ($rule.pattern -and $item -cnotmatch $rule.pattern) -or
            ($rule.enum -and [array]::IndexOf($rule.enum, $item) -lt 0)) {
            throw "Invalid run field $key."
        }
    }
    $format = "yyyy-MM-dd'T'HH:mm:ss'Z'"
    $start = [datetime]::ParseExact($Run.startedAtUtc,$format,[cultureinfo]::InvariantCulture)
    $end = [datetime]::ParseExact($Run.completedAtUtc,$format,[cultureinfo]::InvariantCulture)
    if (($end - $start).TotalSeconds -ne $Run.durationSeconds) { throw 'Inconsistent durationSeconds.' }
    if ($Run.observedCount -ne ($Run.successfulCount + $Run.failedCount)) { throw 'Inconsistent observedCount.' }
    $known = $null -ne $Run.expectedCount
    if ($known -and $Run.observedCount -gt $Run.expectedCount) { throw 'Exceeded expectedCount.' }
    $coverage = if (!$known) { 'unknown' } elseif ($Run.successfulCount -eq $Run.expectedCount) {
        'complete'
    } else { 'incomplete' }
    if ($Run.completeness -cne $coverage) { throw 'Inconsistent completeness.' }
    $status = if ($Run.failedCount -eq 0 -and $coverage -ne 'incomplete') {
        'ok'
    } elseif ($Run.successfulCount -gt 0) { 'partial' } else { 'failed' }
    if ($Run.status -cne $status) { throw 'Inconsistent status.' }
    if (($status -eq 'ok') -ne ($null -eq $Run.reason)) { throw 'Inconsistent reason.' }
}
Export-ModuleMember -Function Assert-CollectionRun
