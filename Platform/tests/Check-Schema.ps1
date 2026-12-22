#requires -Version 7.6
$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/../src/Observation.psm1" -Force
$schema = "$PSScriptRoot/../contracts/v1/observation.schema.json"
$cases = @(& "$PSScriptRoot/Cases.ps1")
if (!$cases.Count) { throw 'No cases found.' }
$semantic = 0
foreach ($case in $cases) {
    $record = ConvertFrom-Json $case.Json -DateKind String
    $structure = Test-Json -Json $case.Json -SchemaFile $schema -ErrorAction SilentlyContinue
    $full = Test-Observation $record
    if ($structure -ne $case.SchemaValid -or $full -ne (!$case.Failure)) {
        throw "Unexpected result for $($case.Label) (schema=$structure, full=$full)"
    }
    if ($structure -ne $full) { $semantic++ }
}
"Passed $($cases.Count) shared cases, including $semantic semantic-only rejections."
