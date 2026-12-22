#requires -Version 7.6
# Run from the repository root. Reparse both outputs on one host to normalize JSON values.
$ErrorActionPreference = 'Stop'
$command = {
    $ErrorActionPreference = 'Stop'
    Import-Module ./Platform/src/GCHDemo.psm1
    foreach ($scenario in 'Healthy','HighCPU','PatchFailure','PendingReboot','EndpointUnavailable','DuplicateHostname') {
        $result = Invoke-GCHPlatformDemo -Scenario $scenario -Seed 12345 -ReferenceUtc '2026-01-01T00:00:00Z' 6>$null
        ConvertTo-Json $result -Depth 6 -Compress
    }
}
function Get-NormalizedDemo($Executable) {
    $lines = & $Executable -NoProfile -ExecutionPolicy RemoteSigned -Command $command.ToString()
    if ($LASTEXITCODE -ne 0 -or $lines.Count -ne 6) { throw "Demo failed on $Executable" }
    foreach ($line in $lines) {
        ConvertFrom-Json -InputObject $line -DateKind String
    }
}
$legacy = @(Get-NormalizedDemo powershell.exe)
$current = @(Get-NormalizedDemo pwsh.exe)
$schemas = "$PSScriptRoot/../contracts/v1"
foreach ($i in 0..5) {
    $demo = $current[$i]
    if (($legacy[$i] | ConvertTo-Json -Compress -Depth 6) -cne ($demo | ConvertTo-Json -Compress -Depth 6)) {
        throw "Different demo values for $($demo.Scenario)"
    }
    foreach ($run in $demo.Runs) {
        if (!(Test-Json -Json (ConvertTo-Json $run) -SchemaFile "$schemas/collection-run.schema.json")) {
            throw "Invalid run $($run.runId)"
        }
    }
    foreach ($row in $demo.Observations) {
        if (!(Test-Json -Json (ConvertTo-Json $row) -SchemaFile "$schemas/observation.schema.json")) {
            throw "Invalid observation $($row.observationId)"
        }
    }
    "Matched $($demo.Scenario), validated $($demo.Runs.Count) runs and $($demo.Observations.Count) observations."
}
