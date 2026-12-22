Import-Module "$PSScriptRoot/../src/Observation.psm1" -Force
$cases = @(& "$PSScriptRoot/Cases.ps1")
Describe 'Observation draft validation' {
    foreach ($case in $cases) {
        It "case $($cases.IndexOf($case)) $($case.Label.Trim())" {
            if ($case.Failure) {
                { ConvertFrom-ObservationJson $case.Json } | Should Throw $case.Failure
            } else {
                $record = ConvertFrom-ObservationJson $case.Json
                Test-Observation $record | Should Be $true
            }
        }
    }
    It 'preserves native types and date strings' {
        $root = "$PSScriptRoot/../fixtures/v1"
        $record = ConvertFrom-ObservationJson (Get-Content "$root/performance.json" -Raw)
        ($record.value -is [double] -or $record.value -is [decimal]) | Should Be $true
        $record.value | Should Be 42.5
        ($record.observedAtUtc -is [string]) | Should Be $true
        ($record.collectedAtUtc -is [string]) | Should Be $true
        $record = ConvertFrom-ObservationJson (Get-Content "$root/ad.json" -Raw)
        ($record.value -is [bool]) | Should Be $true
        ($null -eq $record.observedAtUtc) | Should Be $true
    }
    It 'rejects unsupported inputs and nonfinite numbers' {
        Test-Observation $null | Should Be $false
        Test-Observation @{} | Should Be $false
        { ConvertFrom-ObservationJson '[{}]' } | Should Throw 'single JSON object'
        $record = ConvertFrom-ObservationJson (Get-Content "$PSScriptRoot/../fixtures/v1/ad.json" -Raw)
        $record.value = [double]::NaN
        Test-Observation $record | Should Be $false
    }
    It 'rejects an unreviewed nested schema rule' {
        InModuleScope Observation {
            $changed = $schemaText.Replace('"minLength": 1', '"multipleOf": 2')
            { Assert-SupportedSchema $changed } | Should Throw 'Unsupported observation schema'
        }
    }
}
