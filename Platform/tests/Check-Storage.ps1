#requires -Version 5.1
param([string]$Path,[ValidateSet('Create','Extend','Verify')][string]$Step)
$ErrorActionPreference = 'Stop'
if (!$Step) {
    $file = Join-Path $PSScriptRoot "../data/$([guid]::NewGuid()).gch.json"
    try {
        foreach ($phase in 'Create','Extend','Verify') {
            $exe = if ($phase -eq 'Extend') { 'pwsh.exe' } else { 'powershell.exe' }
            & $exe -NoProfile -ExecutionPolicy RemoteSigned -File $PSCommandPath -Step $phase -Path $file
            if ($LASTEXITCODE) { throw "Storage check failed in $phase." }
        }
    } finally {
        if ([IO.File]::Exists($file)) { [IO.File]::Delete($file) }
    }
    return
}

Import-Module "$PSScriptRoot/../src/Storage.psm1"
Import-Module "$PSScriptRoot/../src/GCHDemo.psm1"
$store = New-GCHDataStore Json $Path
$first = Invoke-GCHPlatformDemo 6>$null
$second = Invoke-GCHPlatformDemo -ReferenceUtc '2026-01-02T00:00:00Z' -Scenario EndpointUnavailable 6>$null
if ($Step -eq 'Create') {
    if (@(Get-GCHObservation $store).Count -or @(Get-GCHCollectionRun $store).Count) { throw 'Expected empty store.' }
    if ((Publish-GCHCollection $store $first).Inserted -ne 105) { throw 'Initial publish failed.' }
}
if ((Publish-GCHCollection $store $first).Skipped -ne 105) { throw 'Replay failed.' }
if ($Step -eq 'Extend' -and (Publish-GCHCollection $store $second).Inserted -ne 105) { throw 'History write failed.' }
if ($Step -eq 'Verify' -and (Publish-GCHCollection $store $second).Skipped -ne 105) { throw 'History replay failed.' }
$count = @(Get-GCHObservation $store).Count
$runs = @(Get-GCHCollectionRun $store).Count
$sets = if ($Step -eq 'Create') { 1 } else { 2 }
if ($count -ne 102*$sets -or $runs -ne 3*$sets) { throw 'History count mismatch.' }
"$Step on PowerShell $($PSVersionTable.PSVersion) verified $count observations and $runs runs."
