Import-Module "$PSScriptRoot/../src/Observation.psm1"
Import-Module "$PSScriptRoot/../src/CollectionRun.psm1"
Import-Module "$PSScriptRoot/../src/GCHDemo.psm1" -Force

function Select-Metric($Demo,$Source,$Name) {
    $Demo.Observations | Where-Object { $_.source -eq $Source -and $_.name -eq $Name }
}

Describe 'Synthetic infrastructure' {
    It 'places ten guests on four hosts in two clusters and two centres' {
        $e = New-GCHSyntheticEnvironment
        $e.DataCentres.Count | Should Be 2
        $e.Clusters.Count | Should Be 2
        $e.Hosts.Count | Should Be 4
        @($e.Machines | Where-Object OS -eq Windows).Count | Should Be 8
        @($e.Machines | Where-Object OS -eq Linux).Count | Should Be 2
        foreach ($cluster in $e.Clusters) { ($cluster.DataCentre -in $e.DataCentres) | Should Be $true }
        foreach ($esxi in $e.Hosts) { ($esxi.Cluster -in $e.Clusters.Name) | Should Be $true }
        foreach ($vm in $e.Machines) { ($vm.EsxiHost -in $e.Hosts.Name) | Should Be $true }
    }
    It 'uses explicit inputs and stable values' {
        $options = @{ AssetCount=13; Seed=27; ReferenceUtc='2024-02-29T23:59:59Z' }
        $a = Invoke-GCHPlatformDemo @options 6>$null
        $b = Invoke-GCHPlatformDemo @options 6>$null
        ($a.Runs.expectedCount -join ',') | Should Be '13,11,13'
        $a.Runs[0].completedAtUtc | Should Be '2024-03-01T00:00:00Z'
        ($a | ConvertTo-Json -Depth 6 -Compress) | Should Be ($b | ConvertTo-Json -Depth 6 -Compress)
        $options.Seed = 28
        $c = New-GCHSyntheticEnvironment @options
        ($c.Machines.Cpu -join ',') | Should Not Be ((Select-Metric $a vmware cpu.utilization).value -join ',')
    }
    It 'rejects impossible inputs' {
        foreach ($count in 0,101) {
            $failure = $null
            try { $null = New-GCHSyntheticEnvironment -AssetCount $count }
            catch { $failure = $_.Exception.Message }
            $failure | Should Match 'AssetCount'
        }
        { New-GCHSyntheticEnvironment -AssetCount 1 -Scenario DuplicateHostname } | Should Throw 'two assets'
        { New-GCHSyntheticEnvironment -ReferenceUtc '2026-02-29T00:00:00Z' } | Should Throw 'ReferenceUtc'
    }
    It 'restricts demo commands and method calls to local operations' {
        $tokens = $null
        $errors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile(
            (Resolve-Path "$PSScriptRoot/../src/GCHDemo.psm1").Path,[ref]$tokens,[ref]$errors)
        $errors.Count | Should Be 0
        $allowed = 'Import-Module','Export-ModuleMember','Where-Object','Assert-Observation',
            'Assert-CollectionRun','New-GCHSyntheticEnvironment','Invoke-GCHMockCollection',
            'Write-Host','Format-Table','Out-String'
        foreach ($cmd in $ast.FindAll({param($node) $node -is [Management.Automation.Language.CommandAst]},$true)) {
            ($cmd.GetCommandName() -in $allowed) | Should Be $true
        }
        foreach ($call in $ast.FindAll({param($node) $node -is [Management.Automation.Language.InvokeMemberExpressionAst]},$true)) {
            ($call.Member.Value -in 'TryParseExact','AddSeconds','ToString','ToLowerInvariant') | Should Be $true
        }
    }
    It 'limits both imported validators to local schema and value checks' {
        $commands = 'Get-Content','Get-Command','ConvertFrom-Json','Export-ModuleMember',
            'Assert-SupportedSchema','Assert-Observation','ForEach-Object'
        $methods = 'Create','GetBytes','Replace','ToString','ComputeHash','Dispose','ContainsKey',
            'GetType','IndexOf','Equals','TryParseExact','ParseExact','GetByteCount','IsInfinity','IsNaN'
        foreach ($module in 'Observation','CollectionRun') {
            $tokens = $null
            $errors = $null
            $ast = [Management.Automation.Language.Parser]::ParseFile(
                (Resolve-Path "$PSScriptRoot/../src/$module.psm1").Path,[ref]$tokens,[ref]$errors)
            $errors.Count | Should Be 0
            foreach ($cmd in $ast.FindAll({param($node) $node -is [Management.Automation.Language.CommandAst]},$true)) {
                ($cmd.GetCommandName() -in $commands) | Should Be $true
                if ($cmd.GetCommandName() -eq 'Get-Content') {
                    $cmd.CommandElements[1].Extent.Text | Should Match '^"\$PSScriptRoot/\.\./contracts/v1/(observation|collection-run)\.schema\.json"$'
                }
            }
            foreach ($call in $ast.FindAll({param($node) $node -is [Management.Automation.Language.InvokeMemberExpressionAst]},$true)) {
                ($call.Member.Value -in $methods) | Should Be $true
            }
        }
    }
}

Describe 'Mock collection' {
    foreach ($scenario in 'Healthy','HighCPU','PatchFailure','PendingReboot','EndpointUnavailable','DuplicateHostname') {
        It "validates every $scenario record and reconciles identities" {
            $demo = Invoke-GCHPlatformDemo -Scenario $scenario 6>$null
            @($demo).Count | Should Be 1
            $demo.Observations.Count | Should Be 102
            @($demo.Observations.observationId | Sort-Object -Unique).Count | Should Be 102
            @($demo.Runs.runId | Sort-Object -Unique).Count | Should Be 3
            foreach ($run in $demo.Runs) {
                Assert-CollectionRun $run
                $rows = @($demo.Observations | Where-Object runId -eq $run.runId)
                foreach ($row in $rows) {
                    Assert-Observation $row
                    if ($row.source -ne $run.source -or $row.sourceInstance -ne $run.sourceInstance) {
                        throw 'Wrong provenance'
                    }
                }
                @($rows.sourceAssetId | Sort-Object -Unique).Count | Should Be $run.observedCount
                $failed = @($rows | Where-Object status -ne ok | Select-Object -ExpandProperty sourceAssetId -Unique)
                $failed.Count | Should Be $run.failedCount
                if ($scenario -ne 'EndpointUnavailable') { $run.completeness | Should Be complete }
            }
        }
    }
    It 'reflects the same CPU and inventory across provider scopes' {
        $demo = Invoke-GCHPlatformDemo -Scenario HighCPU 6>$null
        $windows = @(Select-Metric $demo windows cpu.utilization)
        $vmware = @(Select-Metric $demo vmware cpu.utilization)
        $vmware[0].value | Should Be 98
        ($windows.value -join ',') | Should Be ($vmware[0,1,2,3,5,6,7,8].value -join ',')
        ((Select-Metric $demo vmware inventory.hostname).value -join ',') |
            Should Be ((Select-Metric $demo tanium inventory.hostname).value -join ',')
        @($demo.Observations.sourceAssetId | Sort-Object -Unique).Count | Should Be 28
    }
    It 'reports failed patches as successful reads' {
        $demo = Invoke-GCHPlatformDemo -Scenario PatchFailure 6>$null
        (Select-Metric $demo windows patch.lastFailed)[0].value | Should Be $true
        (Select-Metric $demo tanium patch.state)[0].value | Should Be failed
        ($demo.Runs.status -join ',') | Should Be 'ok,ok,ok'
    }
    It 'shares reboot readiness across providers' {
        $demo = Invoke-GCHPlatformDemo -Scenario PendingReboot 6>$null
        (Select-Metric $demo windows patch.pendingReboot)[0].value | Should Be $true
        (Select-Metric $demo tanium patch.state)[0].value | Should Be pendingReboot
    }
    It 'keeps duplicate hostnames separate' {
        $demo = Invoke-GCHPlatformDemo -Scenario DuplicateHostname 6>$null
        foreach ($run in $demo.Runs) {
            $names = @(Select-Metric $demo $run.source inventory.hostname)
            $names[0].value | Should Be $names[1].value
            $names[0].sourceAssetId | Should Not Be $names[1].sourceAssetId
        }
    }
    It 'counts one failed target per endpoint provider and preserves nulls' {
        $demo = Invoke-GCHPlatformDemo -Scenario EndpointUnavailable 6>$null
        ($demo.Runs.successfulCount -join ',') | Should Be '10,7,9'
        ($demo.Runs.status -join ',') | Should Be 'ok,partial,partial'
        $missing = @($demo.Observations | Where-Object status -eq unavailable)
        $missing.Count | Should Be 7
        foreach ($row in $missing) {
            $row.reason | Should Be timeout
            ($null -eq $row.value -and $null -eq $row.observedAtUtc) | Should Be $true
        }
        $single = Invoke-GCHPlatformDemo -AssetCount 1 -Scenario EndpointUnavailable 6>$null
        ($single.Runs.status -join ',') | Should Be 'ok,failed,failed'
    }
    It 'distinguishes absent outcomes from explicit failures' {
        $run = (Invoke-GCHPlatformDemo -AssetCount 2 6>$null).Runs[0]
        $run.expectedCount = 3
        { Assert-CollectionRun $run } | Should Throw 'completeness'
        $run.completeness = 'incomplete'
        $run.status = 'partial'
        $run.reason = 'noData'
        Assert-CollectionRun $run
        $run.failedCount | Should Be 0
        $run.successfulCount = 0
        $run.observedCount = 0
        $run.status = 'failed'
        Assert-CollectionRun $run
    }
    It 'rejects missing, extra and incorrectly typed run fields' {
        $run = (Invoke-GCHPlatformDemo -AssetCount 1 6>$null).Runs[0]
        $run.observedCount = '1'
        { Assert-CollectionRun $run } | Should Throw 'observedCount'
        $run.PSObject.Properties.Remove('observedCount')
        { Assert-CollectionRun $run } | Should Throw 'Missing run field'
        Add-Member -InputObject $run -NotePropertyName retired -NotePropertyValue $true
        { Assert-CollectionRun $run } | Should Throw 'Unexpected run field'
    }
    It 'rejects inconsistent run outcomes and accepts unknown populations' {
        $run = (Invoke-GCHPlatformDemo -AssetCount 1 6>$null).Runs[0]
        $run.expectedCount = $null
        $run.completeness = 'unknown'
        Assert-CollectionRun $run
        $bad = @{observedCount=2; durationSeconds=-1; reason='raw'; status='failed';
            expectedCount=0; completeness='complete'; schemaVersion='9'; completedAtUtc='bad'}
        foreach ($key in $bad.Keys) {
            $copy = $run.PSObject.Copy()
            $copy.$key = $bad[$key]
            { Assert-CollectionRun $copy } | Should Throw $key
        }
    }
}
