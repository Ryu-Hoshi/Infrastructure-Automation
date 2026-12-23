#requires -Version 5.1
Import-Module "$PSScriptRoot/Storage.psm1" -ErrorAction Stop
Import-Module "$PSScriptRoot/GCHDemo.psm1" -ErrorAction Stop

function Get-GCHInfrastructureReportData {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Store,[ValidateRange(0,100)][int]$CpuThreshold=90)
    $ErrorActionPreference = 'Stop'
    $runs = @(Get-GCHCollectionRun -Store $Store | Sort-Object completedAtUtc,runId -CaseSensitive)
    $rows = @(Get-GCHObservation -Store $Store | Sort-Object collectedAtUtc,observationId -CaseSensitive)
    $latest = [hashtable]::new([StringComparer]::Ordinal)
    $byId = [hashtable]::new([StringComparer]::Ordinal)
    $assets = [hashtable]::new([StringComparer]::Ordinal)
    $groups = [hashtable]::new([StringComparer]::Ordinal)
    # Contract identifiers cannot contain the separator.
    foreach ($run in $runs) {
        $latest["$($run.source)|$($run.sourceInstance)"] = $run.completedAtUtc
        $byId[$run.runId] = $run
    }
    foreach ($run in $runs) {
        $current = $latest["$($run.source)|$($run.sourceInstance)"] -ceq $run.completedAtUtc
        $run | Add-Member -NotePropertyName Latest -NotePropertyValue $current
    }
    foreach ($row in $rows) {
        $key = "$($row.source)|$($row.sourceInstance)|$($row.sourceAssetId)"
        $group = "$key|$($row.runId)|$($row.name)"
        if (!$assets.ContainsKey($key)) {
            $assets[$key] = [pscustomobject]@{
                Key=$key; Source=$row.source; Instance=$row.sourceInstance; Id=$row.sourceAssetId; Latest=$false
            }
        }
        $current = $byId[$row.runId].Latest
        if ($current) { $assets[$key].Latest = $true }
        if (!$groups.ContainsKey($group)) { $groups[$group] = [Collections.Generic.List[object]]::new() }
        $groups[$group].Add($row)
        $row | Add-Member -NotePropertyMembers ([ordered]@{
            AssetKey=$key; Latest=$current; Ambiguous=$false; Signal=''
            Display=if ($null -eq $row.value) { $row.status } elseif ($row.value -is [decimal]) {
                $row.value.ToString('G29',[cultureinfo]::InvariantCulture)
            } else { [string]$row.value }
        })
    }
    foreach ($set in $groups.Values) {
        $first = $set[0]
        $ambiguous = $false
        foreach ($row in $set) {
            if (![object]::Equals($first.value,$row.value) -or $first.status -cne $row.status -or $first.unit -cne $row.unit) {
                $ambiguous = $true
            }
        }
        foreach ($row in $set) {
            $row.Ambiguous = $ambiguous
            if ($ambiguous -or $row.status -cne 'ok') { continue }
            if ($row.name -ceq 'cpu.utilization' -and $row.unit -ceq 'percent' -and
                $row.value -is [decimal] -and $row.value -ge $CpuThreshold) { $row.Signal = 'HighCPU' }
            if (($row.name -ceq 'patch.lastFailed' -and $row.value -is [bool] -and $row.value) -or
                ($row.name -ceq 'patch.state' -and $row.value -is [string] -and $row.value -ceq 'failed')) {
                $row.Signal = 'PatchFailure'
            }
            if (($row.name -ceq 'patch.pendingReboot' -and $row.value -is [bool] -and $row.value) -or
                ($row.name -ceq 'patch.state' -and $row.value -is [string] -and $row.value -ceq 'pendingReboot')) {
                $row.Signal = 'PendingReboot'
            }
        }
    }
    $inventory = @($assets.Values | Sort-Object Key -CaseSensitive)
    $sources = foreach ($source in @($runs.source | Sort-Object -Unique -CaseSensitive)) {
        $scope = @($runs | Where-Object source -CEQ $source)
        $items = @($inventory | Where-Object Source -CEQ $source)
        [pscustomobject]@{
            Source=$source; Assets=$items.Count; LatestAssets=@($items | Where-Object Latest).Count
            Runs=$scope.Count; LatestRuns=@($scope | Where-Object Latest)
        }
    }
    $summary = [pscustomobject]@{
        Observations=$rows.Count; Runs=$runs.Count; SourceAssets=$inventory.Count
        Successful=@($runs | Where-Object status -eq ok).Count
        Incomplete=@($runs | Where-Object completeness -eq incomplete).Count
        Unavailable=@($rows | Where-Object status -eq unavailable).Count
        HighCPU=@($rows | Where-Object Signal -eq HighCPU).Count
        PatchFailure=@($rows | Where-Object Signal -eq PatchFailure).Count
        PendingReboot=@($rows | Where-Object Signal -eq PendingReboot).Count
        Ambiguous=@($rows | Where-Object Ambiguous).Count
        FromUtc=($runs.startedAtUtc | Sort-Object | Select-Object -First 1)
        ToUtc=($runs.completedAtUtc | Select-Object -Last 1)
    }
    [pscustomobject]@{
        Summary=$summary; CpuThreshold=$CpuThreshold; Sources=@($sources)
        Assets=$inventory; Runs=$runs; Observations=$rows
    }
}

function Export-GCHInfrastructureHtmlReport {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Store,[Parameter(Mandatory)][string]$Path,
        [ValidateRange(0,100)][int]$CpuThreshold=90,[switch]$Quiet,[switch]$Force
    )
    $ErrorActionPreference = 'Stop'
    $file = [IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path))
    $templatePath = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot 'Explorer.html'))
    if ([string]::Equals($file,$templatePath,[StringComparison]::OrdinalIgnoreCase)) {
        throw 'The Explorer.html source template cannot be used as a report destination.'
    }
    if ([IO.Path]::GetExtension($file) -ine '.html' -or $file -eq $Store.Path) { throw 'Choose a separate .html report path.' }
    if (!$Force -and [IO.File]::Exists($file)) { throw 'Report already exists. Choose a new path or specify -Force.' }
    if (!$Quiet) { Write-Host 'Infrastructure Explorer | Preparing evidence' -ForegroundColor Cyan }
    $data = Get-GCHInfrastructureReportData -Store $Store -CpuThreshold $CpuThreshold
    $json = ConvertTo-Json -InputObject $data -Depth 8 -Compress
    $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($json))
    # Keep Windows write sharing disabled on the template even through file aliases.
    $reader = [IO.File]::OpenText($templatePath)
    try {
        $html = $reader.ReadToEnd().Replace('REPORT_PAYLOAD',$encoded)
        $bytes = [Text.Encoding]::UTF8.GetBytes($html)
        $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($file))
        # CreateNew also protects a file created after the initial existence check.
        $mode = if ($Force) { [IO.FileMode]::Create } else { [IO.FileMode]::CreateNew }
        $output = [IO.File]::Open($file,$mode,[IO.FileAccess]::Write,[IO.FileShare]::None)
        try { $output.Write($bytes,0,$bytes.Length) }
        finally { $output.Dispose() }
    } finally { $reader.Dispose() }
    if (!$Quiet) { Write-Host "Infrastructure Explorer | $file" -ForegroundColor Cyan }
    [pscustomobject]@{ Path=$file; Summary=$data.Summary; Sources=$data.Sources; CpuThreshold=$CpuThreshold }
}

function Invoke-GCHInfrastructureReportDemo {
    [CmdletBinding()]
    param(
        [string]$Path="$PSScriptRoot/../reports/InfrastructureExplorer.html",
        [ValidateRange(1,100)][int]$AssetCount=10,[int]$Seed=12345,
        [ValidateRange(0,100)][int]$CpuThreshold=90,[switch]$Quiet,[switch]$Force
    )
    $ErrorActionPreference = 'Stop'
    $store = New-GCHDataStore -Provider Memory
    $times = [ordered]@{HighCPU='2026-01-01T00:00:00Z';EndpointUnavailable='2026-01-02T00:00:00Z'}
    foreach ($scenario in $times.Keys) {
        if (!$Quiet) { Write-Host "Synthetic collection | $scenario" -ForegroundColor Cyan }
        $batch = Invoke-GCHPlatformDemo -AssetCount $AssetCount -Seed $Seed -Scenario $scenario -ReferenceUtc $times[$scenario] 6>$null
        $result = Publish-GCHCollection -Store $store -Collection $batch
        if ($result.Outcome -ne 'Published') { throw "Failed to publish $scenario." }
    }
    Export-GCHInfrastructureHtmlReport -Store $store -Path $Path -CpuThreshold $CpuThreshold -Quiet:$Quiet -Force:$Force
}
Export-ModuleMember -Function Get-GCHInfrastructureReportData,Export-GCHInfrastructureHtmlReport,Invoke-GCHInfrastructureReportDemo
