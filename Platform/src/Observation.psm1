#requires -Version 5.1
# This adapter implements exactly one reviewed schema, including its status branches.
function Assert-SupportedSchema([string]$Text) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [Text.Encoding]::UTF8.GetBytes($Text.Replace("`r`n", "`n"))
        $hash = [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-', '')
        if ($hash -ne 'FCBB57BA9B9174FFC2E437E64A2B4F7E753E037A0D0A647A1CD70A893F2DDA18') {
            throw 'Unsupported observation schema. Review changed rules before updating the adapter.'
        }
    } finally { $sha.Dispose() }
}

$schemaText = Get-Content "$PSScriptRoot/../contracts/v1/observation.schema.json" -Encoding UTF8 -Raw -ErrorAction Stop
Assert-SupportedSchema $schemaText
$script:contract = ConvertFrom-Json -InputObject $schemaText -ErrorAction Stop
$script:parseOptions = @{ ErrorAction = 'Stop' }
if ((Get-Command ConvertFrom-Json).Parameters.ContainsKey('DateKind')) {
    $script:parseOptions.DateKind = 'String'
} elseif ($PSVersionTable.PSVersion.Major -ne 5) {
    throw 'Use Windows PowerShell 5.1 or PowerShell with ConvertFrom-Json -DateKind String.'
}

function Assert-Observation {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowNull()][object]$Observation)

    if ($null -eq $Observation -or $Observation.GetType() -ne [System.Management.Automation.PSCustomObject]) {
        throw 'Expected a single observation object.'
    }
    $rules = $script:contract.properties
    $fields = $Observation.PSObject.Properties
    $names = [string[]]@($fields | ForEach-Object { $_.Name })
    $declared = [string[]]@($rules.PSObject.Properties.Name)
    foreach ($key in $names) {
        if ([Array]::IndexOf($declared, $key) -lt 0) {
            throw "Unexpected field '$key'."
        }
    }
    foreach ($key in $script:contract.required) {
        if ($names -cnotcontains $key) { throw "Missing required field '$key'." }
    }
    foreach ($key in $names) {
        $item = $fields[$key].Value
        $rule = $rules.$key
        if ($key -eq 'value') { continue }
        if ($null -eq $item -and $key -in 'observedAtUtc','quality') { continue }
        if ($item -isnot [string]) { throw "$key must be a string." }
        if ($rule.const -and !$item.Equals($rule.const)) { throw "Unsupported $key." }
        if ($rule.enum -and [Array]::IndexOf($rule.enum, $item) -lt 0) { throw "Unsupported $key." }
        if ($rule.pattern -and $item -cnotmatch $rule.pattern) { throw "Invalid $key format." }
        if ($key -in 'observedAtUtc','collectedAtUtc') {
            $parsed = [datetime]::MinValue
            if (![datetime]::TryParseExact($item, "yyyy-MM-dd'T'HH:mm:ss'Z'",
                [cultureinfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$parsed)) {
                throw "Invalid calendar date in $key."
            }
        }
    }

    $value = $Observation.value
    if ($Observation.status -cne 'ok') {
        if ($null -ne $value) { throw 'Non-success requires null value.' }
        if ($null -ne $Observation.quality) { throw 'Non-success requires null quality.' }
        if ($names -cnotcontains 'reason') { throw 'Non-success requires reason.' }
        return
    }
    if ($names -ccontains 'reason') { throw 'Successful observations cannot include reason.' }
    if ($null -eq $Observation.quality) { throw 'Successful observations require quality.' }
    if ($null -eq $value) { throw 'Successful observations require a non-null value.' }
    if ($value -is [string]) {
        # Count Unicode scalar values, including supplementary characters.
        $length = [Text.Encoding]::UTF32.GetByteCount($value) / 4
        if ($length -lt $rules.value.minLength -or $length -gt $rules.value.maxLength -or
            $value -cnotmatch $rules.value.pattern) { throw 'Invalid value text.' }
    } elseif ($value -isnot [bool]) {
        if ($value.GetType() -notin [byte],[sbyte],[int16],[uint16],[int32],[uint32],[int64],[uint64],[decimal],[single],[double],[bigint] -or
            [double]::IsInfinity([double]$value) -or [double]::IsNaN([double]$value)) {
            throw 'Expected a finite numeric, Boolean or string value.'
        }
    }
}

function ConvertFrom-ObservationJson {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Json)
    if ($Json -notmatch '^\s*\{') { throw 'Expected a single JSON object.' }
    $options = $script:parseOptions
    $record = ConvertFrom-Json -InputObject $Json @options
    Assert-Observation $record
    return $record
}

function Test-Observation {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowNull()][object]$Observation)
    try { Assert-Observation $Observation }
    catch { return $false }
    return $true
}

Export-ModuleMember -Function Assert-Observation, Test-Observation, ConvertFrom-ObservationJson
