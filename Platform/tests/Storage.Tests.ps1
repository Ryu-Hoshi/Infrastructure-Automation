Import-Module "$PSScriptRoot/../src/GCHDemo.psm1"
Import-Module "$PSScriptRoot/../src/Storage.psm1"

function New-TestStore($Provider) {
    if ($Provider -eq 'Memory') { return New-GCHDataStore Memory }
    New-GCHDataStore Json (Join-Path $TestDrive "$([guid]::NewGuid()).gch.json")
}

foreach ($provider in 'Memory','Json') {
    Describe "$provider storage conformance" {
        It 'isolates empty instances, input records and retrieved records' {
            $s = New-TestStore $provider
            $other = New-TestStore $provider
            $d = Invoke-GCHPlatformDemo 6>$null
            $result = Publish-GCHCollection $s $d
            $result.Inserted | Should Be 105
            @(Get-GCHObservation $other).Count | Should Be 0
            @(Get-GCHCollectionRun $other).Count | Should Be 0
            $d.Observations[0].value = 'changed'
            $d.Runs[0].status = 'failed'
            $filter = @{Store=$s;Source='vmware';SourceInstance='lab-vmware-01';SourceAssetId='vm-1001';Name='inventory.hostname'}
            $one = Get-GCHObservation @filter
            $one.value | Should Be 'node-1.example.invalid'
            $one.value = 'changed'
            (Get-GCHObservation @filter).value | Should Be 'node-1.example.invalid'
            $run = Get-GCHCollectionRun $s -RunId $one.runId
            $run.status | Should Be ok
            $run.status = 'partial'
            (Get-GCHCollectionRun $s -Source vmware).status | Should Be ok
            @(Get-GCHObservation $s -Source VMWARE).Count | Should Be 0
        }
        It 'retains history and applies half-open time ranges' {
            $s = New-TestStore $provider
            $a = Invoke-GCHPlatformDemo 6>$null
            $b = Invoke-GCHPlatformDemo -ReferenceUtc '2026-01-02T00:00:00Z' 6>$null
            (Publish-GCHCollection $s $a).Inserted | Should Be 105
            (Publish-GCHCollection $s $a).Skipped | Should Be 105
            (Publish-GCHCollection $s $b).Inserted | Should Be 105
            if ($provider -eq 'Json') { $s = New-GCHDataStore Json $s.Path }
            @(Get-GCHObservation $s).Count | Should Be 204
            @(Get-GCHCollectionRun $s).Count | Should Be 6
            @(Get-GCHObservation $s -RunId $a.Runs[0].runId).Count | Should Be 40
            @(Get-GCHObservation $s -ObservedFromUtc $a.ReferenceUtc -ObservedToUtc $b.ReferenceUtc).Count | Should Be 102
            @(Get-GCHObservation $s -CollectedFromUtc $b.Runs[0].completedAtUtc).Count | Should Be 102
            @(Get-GCHCollectionRun $s -StartedFromUtc $b.ReferenceUtc -Source windows).Count | Should Be 1
            @(Get-GCHCollectionRun $s -CompletedToUtc $b.Runs[0].completedAtUtc).Count | Should Be 3
            { Get-GCHObservation $s -ObservedToUtc bad } | Should Throw 'Invalid UTC boundary'
        }
        It 'keeps failed targets, unknown times and native values' {
            $s = New-TestStore $provider
            $d = Invoke-GCHPlatformDemo -Scenario EndpointUnavailable 6>$null
            (Publish-GCHCollection $s $d).Outcome | Should Be Published
            if ($provider -eq 'Json') { $s = New-GCHDataStore Json $s.Path }
            $missing = @(Get-GCHObservation $s -CollectionStatus partial -Status unavailable)
            $missing.Count | Should Be 7
            ($null -eq $missing[0].value) | Should Be $true
            @(Get-GCHObservation $s -ObservedFromUtc $d.ReferenceUtc).Count | Should Be 95
            @(Get-GCHObservation $s -CollectedToUtc $d.Runs[0].completedAtUtc).Count | Should Be 0
            @(Get-GCHCollectionRun $s -Status partial -Completeness incomplete).Count | Should Be 2
            $flags = @(Get-GCHObservation $s -Name patch.lastFailed -Status ok)
            ($flags[0].value -is [bool]) | Should Be $true
        }
        It 'compares reordered properties and numbers by value while separating strings and booleans' {
            $s = New-TestStore $provider
            $d = Invoke-GCHPlatformDemo -AssetCount 1 6>$null
            $d.Observations[0].value = [decimal]::MaxValue
            $d.Observations[1].value = [double]42.5
            $d.Observations[2].value = '001'
            $d.Observations[3].value = 1
            (Publish-GCHCollection $s $d).Inserted | Should Be 14
            if ($provider -eq 'Json') { $s = New-GCHDataStore Json $s.Path }
            $d.Observations[1].value = [decimal]42.5
            $d.Observations[3].value = [long]1
            $d.Runs[0].expectedCount = [long]1
            $row = $d.Observations[0]
            $row.PSObject.Properties.Remove('value')
            Add-Member -InputObject $row -NotePropertyName value -NotePropertyValue ([decimal]::MaxValue)
            (Publish-GCHCollection $s $d).Skipped | Should Be 14
            $d.Observations[2].value = 1
            $d.Observations[3].value = $true
            (Publish-GCHCollection $s $d).Conflicting | Should Be 2
            $d.Observations[0].value = [double]::Epsilon
            (Publish-GCHCollection $s $d).Invalid | Should Be 1
        }
        It 'rejects run and observation conflicts alongside new evidence atomically' {
            $s = New-TestStore $provider
            $a = Invoke-GCHPlatformDemo -AssetCount 1 6>$null
            $b = Invoke-GCHPlatformDemo -AssetCount 1 -Scenario HighCPU 6>$null
            $null = Publish-GCHCollection $s $a
            $a.Runs[0].collectorVersion = 'other'
            $a.Observations[0].value = 'OTHER'
            $b.Runs += $a.Runs
            $b.Observations += $a.Observations
            $r = Publish-GCHCollection $s $b
            $r.Conflicting | Should Be 2
            $r.Inserted | Should Be 0
            if ($provider -eq 'Json') { $s = New-GCHDataStore Json $s.Path }
            @(Get-GCHObservation $s).Count | Should Be 11
            @(Get-GCHCollectionRun $s).Count | Should Be 3
        }
        It 'rejects semantic failures, missing references and source mismatches' {
            $s = New-TestStore $provider
            foreach ($defect in 'calendar','duration','missing','source','instance','population') {
                $d = Invoke-GCHPlatformDemo -AssetCount 1 6>$null
                switch ($defect) {
                    calendar { $d.Observations[0].observedAtUtc = '2026-02-30T00:00:00Z' }
                    duration { $d.Runs[0].durationSeconds = 2 }
                    missing { $d.Observations[0].runId = 'missing' }
                    source { $d.Observations[0].source = 'VMWARE' }
                    instance { $d.Observations[0].sourceInstance = 'other' }
                    population { $d.Observations[0].sourceAssetId = 'new' }
                }
                $r = Publish-GCHCollection $s $d
                $r.Outcome | Should Be Rejected
                ($r.Invalid -gt 0) | Should Be $true
                @(Get-GCHCollectionRun $s).Count | Should Be 0
            }
        }
        It 'publishes 100 guests' {
            $s = New-TestStore $provider
            $d = Invoke-GCHPlatformDemo -AssetCount 100 6>$null
            (Publish-GCHCollection $s $d).Inserted | Should Be 1023
            @(Get-GCHObservation $s).Count | Should Be 1020
        }
    }
}

Describe 'JSON integrity' {
    It 'keeps the previous snapshot and handle when file replacement fails' {
        $s = New-TestStore Json
        $a = Invoke-GCHPlatformDemo -AssetCount 1 6>$null
        $b = Invoke-GCHPlatformDemo -AssetCount 1 -Scenario PendingReboot 6>$null
        $null = Publish-GCHCollection $s $a
        $lock = [IO.File]::Open($s.Path,'Open','Read','Read')
        $failed = $false
        try { $null = Publish-GCHCollection $s $b }
        catch { $failed = $true }
        finally { $lock.Dispose() }
        $failed | Should Be $true
        @(Get-GCHObservation $s).Count | Should Be 11
        @(Get-GCHObservation (New-GCHDataStore Json $s.Path)).Count | Should Be 11
        @(Get-ChildItem $TestDrive -Filter '*.gch-tmp').Count | Should Be 0
    }
    It 'refuses stale writes and preserves the winning snapshot' {
        $s = New-TestStore Json
        $other = New-GCHDataStore Json $s.Path
        $a = Invoke-GCHPlatformDemo -AssetCount 1 6>$null
        $null = Publish-GCHCollection $s $a
        { Publish-GCHCollection $other $a } | Should Throw 'Snapshot changed'
        @(Get-GCHObservation $other).Count | Should Be 0
        @(Get-GCHObservation (New-GCHDataStore Json $s.Path)).Count | Should Be 11
        @(Get-ChildItem $TestDrive -Filter '*.gch-tmp').Count | Should Be 0
    }
    It 'fails closed on malformed or edited data' {
        $s = New-TestStore Json
        $a = Invoke-GCHPlatformDemo -AssetCount 1 6>$null
        $null = Publish-GCHCollection $s $a
        $text = [IO.File]::ReadAllText($s.Path)
        foreach ($bad in '{',($text.Replace('vm-1001','vm-1002')),'{}') {
            [IO.File]::WriteAllText($s.Path,$bad)
            { New-GCHDataStore Json $s.Path } | Should Throw 'Cannot load snapshot'
            ([IO.File]::ReadAllText($s.Path) -ceq $bad) | Should Be $true
        }
    }
}
