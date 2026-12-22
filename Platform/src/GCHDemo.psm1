#requires -Version 5.1
Import-Module "$PSScriptRoot/Observation.psm1" -ErrorAction Stop
Import-Module "$PSScriptRoot/CollectionRun.psm1" -ErrorAction Stop

function New-GCHSyntheticEnvironment {
    [CmdletBinding()]
    param(
        [ValidateRange(1,100)][int]$AssetCount = 10,
        [ValidateRange(0,2147483646)][int]$Seed = 12345,
        [string]$ReferenceUtc = '2026-01-01T00:00:00Z',
        [ValidateSet('Healthy','HighCPU','PatchFailure','PendingReboot','EndpointUnavailable','DuplicateHostname')]
        [string]$Scenario = 'Healthy'
    )
    $ErrorActionPreference = 'Stop'
    if ($Scenario -eq 'DuplicateHostname' -and $AssetCount -lt 2) {
        throw 'DuplicateHostname requires at least two assets.'
    }
    $format = "yyyy-MM-dd'T'HH:mm:ss'Z'"
    $start = [datetime]::MinValue
    if (![datetime]::TryParseExact($ReferenceUtc,$format,[cultureinfo]::InvariantCulture,
        [Globalization.DateTimeStyles]::None,[ref]$start) -or
        $ReferenceUtc -eq '9999-12-31T23:59:59Z') {
        throw 'ReferenceUtc must be a valid UTC second with room for completion.'
    }
    $end = $start.AddSeconds(1).ToString($format,[cultureinfo]::InvariantCulture)
    $centres = @('lab-dc-a','lab-dc-b')
    $clusters = @(
        [pscustomobject]@{ Name='lab-cluster-a'; DataCentre=$centres[0] }
        [pscustomobject]@{ Name='lab-cluster-b'; DataCentre=$centres[1] }
    )
    $hosts = foreach ($i in 0..3) {
        [pscustomobject]@{ Name="lab-esxi-$i"; Cluster=$clusters[$i % 2].Name }
    }
    # Park-Miller sequence uses exact integer arithmetic on both hosts.
    $state = ([long]$Seed % 2147483646L) + 1
    $machines = foreach ($i in 1..$AssetCount) {
        $state = ($state * 48271L) % 2147483647L
        $cpu = 5 + [int]($state % 51)
        $name = "node-$i.example.invalid"
        if ($i -eq 2 -and $Scenario -eq 'DuplicateHostname') { $name = 'node-1.example.invalid' }
        if ($i -eq 1 -and $Scenario -eq 'HighCPU') { $cpu = 98 }
        $patch = 'current'
        if ($i -eq 1 -and $Scenario -eq 'PatchFailure') { $patch = 'failed' }
        if ($i -eq 1 -and $Scenario -eq 'PendingReboot') { $patch = 'pendingReboot' }
        [pscustomobject]@{
            Index=$i; Hostname=$name; EsxiHost=$hosts[($i-1) % 4].Name
            OS=if ($i % 5 -eq 0) { 'Linux' } else { 'Windows' }
            Cpu=$cpu; PatchState=$patch
            Online= !($i -eq 1 -and $Scenario -eq 'EndpointUnavailable')
        }
    }
    [pscustomobject]@{
        DataCentres=$centres; Clusters=$clusters; Hosts=$hosts; Machines=@($machines)
        Seed=$Seed; Scenario=$Scenario; ReferenceUtc=$ReferenceUtc; CompletedUtc=$end
    }
}

function Invoke-GCHMockCollection {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Environment,
        [Parameter(Mandatory)][ValidateSet('vmware','windows','tanium')][string]$Source
    )
    $ErrorActionPreference = 'Stop'
    $Source = $Source.ToLowerInvariant()
    $targets = @($Environment.Machines)
    $scope = 'allGuests'
    if ($Source -eq 'windows') {
        $targets = @($targets | Where-Object OS -eq 'Windows')
        $scope = 'windowsGuests'
    }
    $instance = "lab-$Source-01"
    $scenario = $Environment.Scenario.ToLowerInvariant()
    $runId = "$Source-$scenario-$($Environment.Seed)-$($Environment.Machines.Count)-$($Environment.ReferenceUtc)"
    $successful = 0
    $failed = 0
    $records = foreach ($vm in $targets) {
        $offline = $Source -ne 'vmware' -and !$vm.Online
        $metrics = [ordered]@{ 'inventory.hostname'=$vm.Hostname }
        switch ($Source) {
            vmware {
                $asset = "vm-$(1000 + $vm.Index)"
                $metrics['guest.os'] = $vm.OS
                $metrics['inventory.esxiHost'] = $vm.EsxiHost
                $metrics['cpu.utilization'] = $vm.Cpu
            }
            windows {
                $asset = "win-$(20000 + 7*$vm.Index)"
                $metrics['cpu.utilization'] = $vm.Cpu
                $metrics['patch.pendingReboot'] = $vm.PatchState -eq 'pendingReboot'
                $metrics['patch.lastFailed'] = $vm.PatchState -eq 'failed'
            }
            tanium {
                $asset = "endpoint-$(900000 - 11*$vm.Index)"
                $metrics['endpoint.os'] = $vm.OS
                $metrics['patch.state'] = $vm.PatchState
            }
        }
        foreach ($metric in $metrics.Keys) {
            $fields = [ordered]@{
                schemaVersion='1.0.0-draft.2'; observationId="$runId-$asset-$metric"
                runId=$runId; source=$Source; sourceInstance=$instance; sourceAssetId=$asset
                observedAtUtc=$Environment.ReferenceUtc; collectedAtUtc=$Environment.CompletedUtc
                name=$metric; value=$metrics[$metric]
                unit=if ($metric -eq 'cpu.utilization') { 'percent' } else { 'none' }
                status='ok'; quality='good'
            }
            if ($offline) {
                $fields.status = 'unavailable'
                $fields.value = $null
                $fields.quality = $null
                $fields.observedAtUtc = $null
                $fields['reason'] = 'timeout'
            }
            $record = [pscustomobject]$fields
            Assert-Observation $record
            $record
        }
        # Count each target once after all its measurements have validated.
        if ($offline) { $failed++ } else { $successful++ }
    }
    $complete = $successful -eq $targets.Count
    $run = [pscustomobject]@{
        schemaVersion='1.0.0-draft.1'; runId=$runId; source=$Source; sourceInstance=$instance
        collectorVersion='0.2.0'; scope=$scope; startedAtUtc=$Environment.ReferenceUtc
        completedAtUtc=$Environment.CompletedUtc; durationSeconds=1
        expectedCount=$targets.Count; observedCount=$successful + $failed
        successfulCount=$successful; failedCount=$failed
        status=if ($complete) { 'ok' } elseif ($successful) { 'partial' } else { 'failed' }
        completeness=if ($complete) { 'complete' } else { 'incomplete' }
        reason=if ($failed) { 'timeout' } elseif (!$complete) { 'noData' } else { $null }
    }
    Assert-CollectionRun $run
    [pscustomobject]@{ Run=$run; Observations=@($records) }
}

function Invoke-GCHPlatformDemo {
    [CmdletBinding()]
    param(
        [int]$AssetCount = 10, [int]$Seed = 12345,
        [string]$ReferenceUtc = '2026-01-01T00:00:00Z',
        [string]$Scenario = 'Healthy'
    )
    $ErrorActionPreference = 'Stop'
    Write-Host "Synthetic infrastructure | $Scenario | $AssetCount guests" -ForegroundColor Cyan
    $environment = New-GCHSyntheticEnvironment @PSBoundParameters
    $collections = foreach ($source in 'vmware','windows','tanium') {
        Invoke-GCHMockCollection -Environment $environment -Source $source
    }
    $runs = @($collections.Run)
    $observations = @($collections.Observations)
    Write-Host "Collection summary | $($observations.Count) validated observations" -ForegroundColor Cyan
    Write-Host ($runs | Format-Table source,expectedCount,observedCount,successfulCount,failedCount,status,completeness -AutoSize | Out-String -Width 130)
    [pscustomobject]@{
        Scenario=$Scenario; Seed=$Seed; ReferenceUtc=$ReferenceUtc; AssetCount=$AssetCount
        DataCentres=$environment.DataCentres; Clusters=$environment.Clusters; Hosts=$environment.Hosts
        Runs=$runs; Observations=$observations
    }
}
Export-ModuleMember -Function New-GCHSyntheticEnvironment, Invoke-GCHMockCollection, Invoke-GCHPlatformDemo
