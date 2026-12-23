Import-Module "$PSScriptRoot/../src/Storage.psm1"
Import-Module "$PSScriptRoot/../src/GCHDemo.psm1"
Import-Module "$PSScriptRoot/../src/Explorer.psm1"

function Add-ExplorerBatch($Store,$Demo) {
    $outcome = Publish-GCHCollection $Store $Demo
    $outcome.Outcome | Should Be Published
}

Describe 'Infrastructure Explorer' {
    It 'protects an isolated source template through absolute and equivalent relative paths even with Force' {
        $root = Join-Path $TestDrive 'isolated'
        $src = Join-Path $root 'src'
        $null = New-Item -ItemType Directory -Path $src -Force
        Copy-Item -LiteralPath "$PSScriptRoot/../contracts" -Destination $root -Recurse
        Copy-Item -Path "$PSScriptRoot/../src/*.psm1" -Destination $src
        $template = Join-Path $src 'Explorer.html'
        [IO.File]::WriteAllText($template,'isolated REPORT_PAYLOAD')
        $hash = (Get-FileHash -LiteralPath $template).Hash
        $module = Import-Module (Join-Path $src 'Explorer.psm1') -Prefix Isolated -PassThru
        Push-Location -LiteralPath $root
        try {
            $s = & $module { New-GCHDataStore }
            foreach ($target in $template,'./src/../src/EXPLORER.html') {
                foreach ($overwrite in $false,$true) {
                    { Export-IsolatedGCHInfrastructureHtmlReport -Store $s -Path $target -Force:$overwrite -Quiet } |
                        Should Throw 'source template'
                    (Get-FileHash -LiteralPath $template).Hash | Should Be $hash
                }
            }
        } finally {
            Pop-Location
            Remove-Module -ModuleInfo $module
        }
    }
    It 'preserves existing output bytes unless the exporter receives Force' {
        $s = New-GCHDataStore
        $path = Join-Path $TestDrive 'existing.html'
        [IO.File]::WriteAllBytes($path,[byte[]](0,255,13,10,42))
        $hash = (Get-FileHash -LiteralPath $path).Hash
        { Export-GCHInfrastructureHtmlReport $s $path -Quiet } | Should Throw '-Force'
        (Get-FileHash -LiteralPath $path).Hash | Should Be $hash
        $result = Export-GCHInfrastructureHtmlReport $s $path -Quiet -Force
        $result.Path | Should Be $path
        [IO.File]::ReadAllText($path).Contains('Infrastructure Explorer') | Should Be $true
    }
    It 'requires explicit demo overwrite and forwards Force' {
        $path = Join-Path $TestDrive 'repeat.html'
        $null = Invoke-GCHInfrastructureReportDemo -Path $path -Quiet -AssetCount 1
        $hash = (Get-FileHash -LiteralPath $path).Hash
        { Invoke-GCHInfrastructureReportDemo -Path $path -Quiet -AssetCount 2 } | Should Throw '-Force'
        (Get-FileHash -LiteralPath $path).Hash | Should Be $hash
        $result = Invoke-GCHInfrastructureReportDemo -Path $path -Quiet -AssetCount 2 -Force
        $result.Summary.Observations | Should Be 44
        (Get-FileHash -LiteralPath $path).Hash | Should Not Be $hash
    }
    It 'exports an empty snapshot without inventing dates or sources' {
        $s = New-GCHDataStore
        $d = Get-GCHInfrastructureReportData $s
        $d.Sources.Count | Should Be 0
        ($null -eq $d.Summary.FromUtc) | Should Be $true
        $result = Export-GCHInfrastructureHtmlReport $s "$TestDrive/empty.html" -Quiet
        (Test-Path $result.Path) | Should Be $true
        $result.Summary.Observations | Should Be 0
    }
    It 'prepares equivalent history across providers and keeps the unavailable latest CPU' {
        $memory = New-GCHDataStore
        $json = New-GCHDataStore Json "$TestDrive/history.gch.json"
        foreach ($batch in (Invoke-GCHPlatformDemo -Scenario HighCPU 6>$null),
            (Invoke-GCHPlatformDemo -Scenario EndpointUnavailable -ReferenceUtc '2026-01-02T00:00:00Z' 6>$null)) {
            Add-ExplorerBatch $memory $batch
            Add-ExplorerBatch $json $batch
        }
        $a = Get-GCHInfrastructureReportData $memory
        $b = Get-GCHInfrastructureReportData (New-GCHDataStore Json $json.Path)
        $left = ConvertTo-Json $a -Depth 8 -Compress
        $right = ConvertTo-Json $b -Depth 8 -Compress
        ($left -ceq $right) | Should Be $true
        $a.Summary.Successful | Should Be 4
        $a.Summary.Incomplete | Should Be 2
        $a.Summary.HighCPU | Should Be 2
        $a.Summary.SourceAssets | Should Be 28
        ($a.Sources.Assets -join ',') | Should Be '10,10,8'
        $cpu = @($a.Observations | Where-Object { $_.name -eq 'cpu.utilization' -and $_.sourceAssetId -eq 'win-20007' })
        $cpu[0].value | Should Be 98
        $cpu[0].Latest | Should Be $false
        $cpu[1].Latest | Should Be $true
        $cpu[1].status | Should Be unavailable
        ($null -eq $cpu[1].value) | Should Be $true
        $cpu[1].reason | Should Be timeout
        $before = [IO.File]::ReadAllText($json.Path)
        $null = Export-GCHInfrastructureHtmlReport $json "$TestDrive/history.html" -Quiet
        ($before -ceq [IO.File]::ReadAllText($json.Path)) | Should Be $true
        (Publish-GCHCollection $json $batch).Skipped | Should Be 105
    }
    It 'separates duplicate hostnames, sources and case-sensitive instances' {
        $s = New-GCHDataStore
        $d = Invoke-GCHPlatformDemo -AssetCount 2 -Scenario DuplicateHostname 6>$null
        foreach ($row in $d.Observations) {
            if ($row.sourceAssetId -eq 'win-20007') { $row.sourceAssetId = 'vm-1001' }
        }
        Add-ExplorerBatch $s $d
        foreach ($row in $d.Observations) {
            $row.sourceInstance = $row.sourceInstance.ToUpperInvariant()
            $row.runId += '-2'
            $row.observationId += '-2'
        }
        foreach ($run in $d.Runs) {
            $run.sourceInstance = $run.sourceInstance.ToUpperInvariant()
            $run.runId += '-2'
        }
        Add-ExplorerBatch $s $d
        $model = Get-GCHInfrastructureReportData $s
        $model.Assets.Count | Should Be 12
        @($model.Assets | Where-Object Id -eq vm-1001).Count | Should Be 4
        @($model.Observations | Where-Object value -eq 'node-1.example.invalid').Count | Should Be 12
    }
    It 'uses numeric percent, native booleans and explicit patch states' {
        $s = New-GCHDataStore
        $d = Invoke-GCHPlatformDemo -Scenario PatchFailure -AssetCount 1 6>$null
        $d.Observations[3].value = '99'
        $d.Observations[5].value = 93
        $d.Observations[6].value = 'true'
        Add-ExplorerBatch $s $d
        $model = Get-GCHInfrastructureReportData $s -CpuThreshold 93
        $model.Summary.HighCPU | Should Be 1
        $model.Summary.PatchFailure | Should Be 2
        $model.Summary.PendingReboot | Should Be 0
        (Get-GCHInfrastructureReportData $s -CpuThreshold 94).Summary.HighCPU | Should Be 0
        Add-ExplorerBatch $s (Invoke-GCHPlatformDemo -Scenario PendingReboot -AssetCount 1 6>$null)
        (Get-GCHInfrastructureReportData $s).Summary.PendingReboot | Should Be 2
    }
    It 'exposes both conflicting measurements without picking a winner' {
        $s = New-GCHDataStore
        $d = Invoke-GCHPlatformDemo -Scenario HighCPU -AssetCount 1 6>$null
        $extra = $d.Observations[3].PSObject.Copy()
        $extra.observationId += '-other'
        $extra.value = 5
        $d.Observations += $extra
        Add-ExplorerBatch $s $d
        $model = Get-GCHInfrastructureReportData $s
        $model.Summary.Ambiguous | Should Be 2
        $model.Summary.HighCPU | Should Be 1
        @($model.Observations | Where-Object Ambiguous).Count | Should Be 2
    }
    It 'encodes Unicode and script-like content as data only' {
        $s = New-GCHDataStore
        $d = Invoke-GCHPlatformDemo -AssetCount 1 6>$null
        $value = '</script><script>window.hazard=1</script>&"' + [char]0x96EA
        $d.Observations[0].value = $value
        Add-ExplorerBatch $s $d
        $out = Export-GCHInfrastructureHtmlReport $s "$TestDrive/safe.html" -Quiet
        $html = [IO.File]::ReadAllText($out.Path)
        $html.Contains('window.hazard') | Should Be $false
        $html.Contains('innerHTML') | Should Be $false
        $html.Contains('REPORT_PAYLOAD') | Should Be $false
        $encoded = [regex]::Match($html,'application/octet-stream">([^<]+)').Groups[1].Value
        $decoded = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($encoded)) | ConvertFrom-Json
        @($decoded.Observations | Where-Object value -ceq $value).Count | Should Be 1
    }
    foreach ($size in 10,100) {
        It "exports a standalone $size guest demo with one quiet result" {
            $options = @{Path="$TestDrive/$size.html";Quiet=$true}
            if ($size -ne 10) { $options.AssetCount = $size }
            $out = Invoke-GCHInfrastructureReportDemo @options 6>&1
            @($out).Count | Should Be 1
            $out.Summary.Observations | Should Be (204 * $size / 10)
            $out.Summary.Runs | Should Be 6
            $out.Summary.Unavailable | Should Be 7
            $out.Summary.HighCPU | Should Be 2
            $html = [IO.File]::ReadAllText($out.Path)
            ($html -match '<script[^>]*src=|<link |https?://') | Should Be $false
        }
    }
}
