# GCH-Performance.psm1
# Version: 0.2.1 - Tolerates individual invalid PDH samples; preserves service-to-PID mapping
# Targets: Windows PowerShell 5.1 and supported Windows Server editions
# Requires: Get-Counter and access to Windows performance counters; WinRM for remote execution
# This version deliberately does not assign health scores or assert root causes.

Set-StrictMode -Version Latest

# Private shared collector. One Get-Counter sampling window per server ensures
# that host counters and process measurements share Get-Counter timestamps.
function Invoke-GCHPerfCollection {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string[]] $ComputerName,
        [string[]] $Component = @('All'),
        [ValidateRange(1,60)]
        [int] $DurationMinutes = 5,
        [ValidateRange(1,300)]
        [int] $SampleIntervalSeconds = 5,
        [bool] $IncludeProcesses = $false,
        [string[]] $ProcessName = @('*'),
        [ValidateRange(0,1000)]
        [int] $TopProcesses = 0,
        [System.Management.Automation.PSCredential] $Credential
    )

    $componentNames = @(
        if ($Component -contains 'All') {
            'CPU'; 'Memory'; 'Disk'; 'Network'
        }
        else { $Component | Select-Object -Unique }
    )

    # If Components is empty, this collection is process-only.
    if ($componentNames.Count -eq 0 -and -not $IncludeProcesses) {
        throw 'At least one component or -IncludeProcesses is required.'
    }

    $samples = [math]::Max(2, [int][math]::Ceiling(($DurationMinutes * 60.0) / $SampleIntervalSeconds))
    $options = [pscustomobject]@{
        Components       = [string[]] $componentNames
        Interval         = [int] $SampleIntervalSeconds
        Samples          = [int] $samples
        IncludeProcesses = [bool] $IncludeProcesses
        ProcessName      = [string[]] $ProcessName
        TopProcesses     = [int] $TopProcesses
    }

    $collectScript = {
        param($Options)

        $counterMap = @{
            CPU = @(
                '\Processor(_Total)\% Processor Time',
                '\System\Processor Queue Length'
            )
            Memory = @(
                '\Memory\Available MBytes',
                '\Memory\% Committed Bytes In Use',
                '\Memory\Pages/sec'
            )
            Disk = @(
                '\LogicalDisk(*)\Avg. Disk sec/Read',
                '\LogicalDisk(*)\Avg. Disk sec/Write',
                '\LogicalDisk(*)\Disk Transfers/sec',
                '\LogicalDisk(*)\Current Disk Queue Length',
                '\LogicalDisk(*)\% Free Space'
            )
            Network = @(
                '\Network Interface(*)\Bytes Total/sec',
                '\Network Interface(*)\Bytes Received/sec',
                '\Network Interface(*)\Bytes Sent/sec',
                '\Network Interface(*)\Packets Received Errors',
                '\Network Interface(*)\Packets Outbound Errors'
            )
        }
        $processPaths = @(
            '\Process(*)\ID Process',
            '\Process(*)\% Processor Time',
            '\Process(*)\Working Set',
            '\Process(*)\Private Bytes',
            '\Process(*)\IO Read Bytes/sec',
            '\Process(*)\IO Write Bytes/sec'
        )
        $hostPaths = @(
            foreach ($component in $Options.Components) {
                if ($counterMap.ContainsKey($component)) { $counterMap[$component] }
            }
        )
        $includeProcess = [bool] $Options.IncludeProcesses
        $logicalProcessors = [Environment]::ProcessorCount
        $serviceMap = @{}
        $serviceSnapshotUtc = $null

        if ($includeProcess) {
            # Win32_Service.ProcessId maps one running PID to zero, one, or many services.
            # It is a start-of-capture snapshot, not a complete history of service changes.
            try {
                $serviceSnapshotUtc = (Get-Date).ToUniversalTime()
                $services = @(Get-CimInstance -ClassName Win32_Service -ErrorAction Stop |
                    Where-Object { $_.ProcessId -gt 0 -and $_.State -eq 'Running' })
                foreach ($service in $services) {
                    $pidKey = [int] $service.ProcessId
                    if (-not $serviceMap.ContainsKey($pidKey)) {
                        $serviceMap[$pidKey] = New-Object 'System.Collections.Generic.List[object]'
                    }
                    [void] $serviceMap[$pidKey].Add($service)
                }
            }
            catch {
                Write-Warning "Service mapping unavailable on ${env:COMPUTERNAME}: $($_.Exception.Message)"
            }
            try {
                $logicalProcessors = [int] (Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop).NumberOfLogicalProcessors
                if ($logicalProcessors -le 0) { $logicalProcessors = [Environment]::ProcessorCount }
            }
            catch {
                Write-Warning "Logical CPU count unavailable; using Environment.ProcessorCount on ${env:COMPUTERNAME}."
            }
            # Do NOT preflight rate counters with a single Get-Counter sample.
            # PDH can report invalid first readings for rates, and short-lived
            # Process(*) instances may disappear between samples.
            # The collector below keeps valid samples and records warnings.
        }
        $paths = @($hostPaths)
        if ($includeProcess) { $paths += $processPaths }
        if ($paths.Count -eq 0) { throw 'No counters available to collect.' }

        # A single invalid Process(*) instance can generate a non-terminating
        # Get-Counter error even while other samples are valid. Do not promote
        # those errors to terminating exceptions; retain usable sample sets.
        # Errors are counted and reported once at the end of the capture.
        $counterErrors = @()
        $receivedSampleSets = 0
        $validCounterSamples = 0
        try {
            Get-Counter -Counter $paths -SampleInterval $Options.Interval -MaxSamples $Options.Samples `
                -ErrorAction SilentlyContinue -ErrorVariable +counterErrors |
                ForEach-Object {
                $receivedSampleSets++
                $sampleSet = $_
                $timestampUtc = $sampleSet.Timestamp.ToUniversalTime()
                $processRows = @{}

                foreach ($entry in $sampleSet.CounterSamples) {
                    # 0=valid data; 1=new data. Other PDH status codes
                    # indicate missing/invalid data and must be discarded.
                    if ([int64]$entry.Status -notin @(0,1)) { continue }
                    $validCounterSamples++
                    $value = [double] $entry.CookedValue
                    if ([double]::IsNaN($value) -or [double]::IsInfinity($value)) { continue }
                    $parts = $entry.Path -split '\\'
                    if ($parts.Count -lt 2) { continue }
                    $categoryInstance = $parts[$parts.Count - 2]
                    $metric = $parts[$parts.Count - 1]
                    $instance = ''
                    if ($categoryInstance -match '\((.*)\)$') { $instance = $Matches[1] }
                    $category = $categoryInstance -replace '\(.*$', ''

                    if ($includeProcess -and $category -ieq 'Process') {
                        if ($instance -in @('_Total','Idle')) { continue }
                        if (-not $processRows.ContainsKey($instance)) {
                            $processRows[$instance] = @{}
                        }
                        $processRows[$instance][$metric.ToLowerInvariant()] = $value
                        continue
                    }

                    $componentName = switch -Regex ($category) {
                        '^processor$'          { 'CPU'; break }
                        '^system$'             { 'CPU'; break }
                        '^memory$'             { 'Memory'; break }
                        '^logicaldisk$'        { 'Disk'; break }
                        '^network interface$'  { 'Network'; break }
                        default                { 'Other' }
                    }
                    $unit = 'count'
                    if ($metric -match '^Avg\. Disk sec/') {
                        $value *= 1000
                        $unit = 'ms'
                    }
                    elseif ($metric -match '^Bytes (Total|Sent|Received)/sec$') {
                        $value /= 1MB
                        $unit = 'MiB/s'
                    }
                    elseif ($metric -like '*%*') { $unit = '%' }
                    elseif ($metric -eq 'Available MBytes') { $unit = 'MiB' }
                    elseif ($metric -like '*/sec') { $unit = '/sec' }

                    [pscustomobject]@{
                        PSTypeName   = 'GCH.Performance.Sample'
                        ComputerName = $env:COMPUTERNAME
                        TimestampUtc = $timestampUtc
                        Component    = $componentName
                        Instance     = $instance
                        Metric       = $metric
                        Value        = [math]::Round($value, 3)
                        Unit         = $unit
                        CounterPath  = $entry.Path
                        RawValue     = [double]$entry.CookedValue
                    }
                }

                if ($includeProcess) {
                    $resultRows = foreach ($instance in @($processRows.Keys)) {
                        $values = $processRows[$instance]
                        # Missing ID Process means a duplicate instance cannot be
                        # reliably joined to a real PID. Never guess its identity.
                        if (-not $values.ContainsKey('id process')) { continue }
                        $pidValue = [int]$values['id process']
                        if ($pidValue -le 0) { continue }
                        $baseName = $instance -replace '#\d+$', ''
                        $matched = $false
                        foreach ($filter in $Options.ProcessName) {
                            if ($baseName -like $filter -or $instance -like $filter) {
                                $matched = $true
                                break
                            }
                        }
                        if (-not $matched) { continue }

                        $servicesForPid = @()
                        if ($serviceMap.ContainsKey($pidValue)) {
                            $servicesForPid = @($serviceMap[$pidValue].ToArray())
                        }
                        $cpu = $null
                        $workingSet = $null
                        $privateBytes = $null
                        $readRate = $null
                        $writeRate = $null
                        if ($values.ContainsKey('% processor time')) {
                            $cpu = [math]::Round(([double]$values['% processor time'] / [math]::Max(1,$logicalProcessors)), 2)
                        }
                        if ($values.ContainsKey('working set')) {
                            $workingSet = [math]::Round(([double]$values['working set'] / 1MB), 2)
                        }
                        if ($values.ContainsKey('private bytes')) {
                            $privateBytes = [math]::Round(([double]$values['private bytes'] / 1MB), 2)
                        }
                        if ($values.ContainsKey('io read bytes/sec')) {
                            $readRate = [math]::Round(([double]$values['io read bytes/sec'] / 1MB), 3)
                        }
                        if ($values.ContainsKey('io write bytes/sec')) {
                            $writeRate = [math]::Round(([double]$values['io write bytes/sec'] / 1MB), 3)
                        }
                        [pscustomobject]@{
                            PSTypeName             = 'GCH.Performance.ProcessSample'
                            ComputerName           = $env:COMPUTERNAME
                            TimestampUtc           = $timestampUtc
                            Component              = 'Process'
                            ProcessName            = $baseName
                            Instance               = $instance
                            ProcessId              = $pidValue
                            CPUPercent             = $cpu
                            WorkingSetMiB          = $workingSet
                            PrivateBytesMiB        = $privateBytes
                            IOReadMiBPerSec        = $readRate
                            IOWriteMiBPerSec       = $writeRate
                            ServiceNames           = ($servicesForPid | ForEach-Object { $_.Name }) -join ', '
                            ServiceDisplayNames    = ($servicesForPid | ForEach-Object { $_.DisplayName }) -join ', '
                            ServiceCount           = $servicesForPid.Count
                            ServiceMapTimestampUtc = $serviceSnapshotUtc
                            LogicalProcessors      = $logicalProcessors
                        }
                    }
                    if ($Options.TopProcesses -gt 0) {
                        $resultRows = @($resultRows | Sort-Object -Property CPUPercent -Descending |
                            Select-Object -First $Options.TopProcesses)
                    }
                    $resultRows
                }
            }
        }
        catch {
            # Some failures are terminating (e.g., PDH query setup). Preserve
            # anything already emitted and mark the capture incomplete.
            Write-Warning "Get-Counter stopped early on ${env:COMPUTERNAME}: $($_.Exception.Message)"
        }
        if ($counterErrors.Count -gt 0) {
            $message = [string]$counterErrors[0].Exception.Message
            Write-Warning ("{0}: Get-Counter reported {1} counter error(s); valid readings were retained. First error: {2}" -f `
                $env:COMPUTERNAME, $counterErrors.Count, $message)
        }
        if ($receivedSampleSets -lt $Options.Samples) {
            Write-Warning ("{0}: Only {1} of {2} expected sample sets were received. Results may be incomplete." -f `
                $env:COMPUTERNAME, $receivedSampleSets, $Options.Samples)
        }
        if ($validCounterSamples -eq 0) {
            throw "No valid performance counter data received on ${env:COMPUTERNAME}; test individual counter categories to diagnose missing or damaged counters."
        }
    }

    foreach ($server in $ComputerName) {
        Write-Verbose "Collecting $($componentNames -join ', ') process=$IncludeProcesses on $server ($samples samples, $SampleIntervalSeconds-second interval)."
        $isLocal = ($server -in @('localhost','.', '127.0.0.1', $env:COMPUTERNAME))
        try {
            if ($isLocal) {
                & $collectScript $options
            }
            else {
                $invokeArgs = @{
                    ComputerName = $server
                    ScriptBlock = $collectScript
                    ArgumentList = @($options)
                    ErrorAction = 'Stop'
                }
                if ($PSBoundParameters.ContainsKey('Credential')) { $invokeArgs.Credential = $Credential }
                Invoke-Command @invokeArgs
            }
        }
        catch {
            Write-Error "Could not collect performance samples on '$server': $($_.Exception.Message)"
        }
    }
}

function Get-GCHServerPerformance {
    <#
    .SYNOPSIS
      Samples host CPU, memory, disk, network; optionally process activity.
    .DESCRIPTION
      With -IncludeProcesses, outputs both GCH.Performance.Sample records and
      GCH.Performance.ProcessSample records from the SAME Get-Counter timestamps.
      Filter by Component before displaying or summarising mixed types.
    .EXAMPLE
      $all = Get-GCHServerPerformance -ComputerName SERVER01 -Component All -DurationMinutes 5 -IncludeProcesses
      $all | Where-Object Component -ne 'Process' | Get-GCHPerfSummary | Out-GridView
      $all | Where-Object Component -eq 'Process' | Get-GCHPerfProcessSummary -Top 15 | Out-GridView
    #>
    [CmdletBinding()]
    param(
        [Parameter(Position=0)]
        [ValidateNotNullOrEmpty()]
        [string[]]$ComputerName = @('localhost'),
        [ValidateSet('CPU','Memory','Disk','Network','All')]
        [string[]]$Component = @('All'),
        [ValidateRange(1,60)]
        [int]$DurationMinutes = 2,
        [ValidateRange(1,300)]
        [int]$SampleIntervalSeconds = 5,
        [switch]$IncludeProcesses,
        [string[]]$ProcessName = @('*'),
        [ValidateRange(0,1000)]
        [int]$TopProcesses = 0,
        [System.Management.Automation.PSCredential]$Credential
    )
    $collectorParams = @{
        ComputerName         = $ComputerName
        Component            = $Component
        DurationMinutes      = $DurationMinutes
        SampleIntervalSeconds= $SampleIntervalSeconds
        IncludeProcesses     = [bool]$IncludeProcesses
        ProcessName          = $ProcessName
        TopProcesses         = $TopProcesses
    }
    if ($PSBoundParameters.ContainsKey('Credential')) { $collectorParams.Credential = $Credential }
    Invoke-GCHPerfCollection @collectorParams
}

function Get-GCHPerfProcesses {
    <#
    .SYNOPSIS
      Samples CPU, working set, private memory and process I/O rates by PID.
    .DESCRIPTION
      CPUPercent is normalized across logical CPUs (~Task Manager scale).
      Process I/O rates include file, network and device operations; they are
      NOT a per-process physical disk I/O measurement.
      -Top selects the highest CPU processes PER sample; default 0 keeps all.
    .EXAMPLE
      $p = Get-GCHPerfProcesses -ComputerName SERVER01 -DurationMinutes 5 -SampleIntervalSeconds 5
      $p | Get-GCHPerfProcessSummary -Top 15 | Out-GridView
    .EXAMPLE
      Get-GCHPerfProcesses -ComputerName SERVER01 -ProcessName 'sqlservr','Tanium*' -DurationMinutes 5
    #>
    [CmdletBinding()]
    param(
        [string[]]$ComputerName = @('localhost'),
        [ValidateRange(1,60)]
        [int]$DurationMinutes = 5,
        [ValidateRange(1,300)]
        [int]$SampleIntervalSeconds = 5,
        [string[]]$ProcessName = @('*'),
        [ValidateRange(0,1000)]
        [int]$Top = 0,
        [System.Management.Automation.PSCredential]$Credential
    )
    $collectorParams = @{
        ComputerName = $ComputerName
        Component = @()
        DurationMinutes = $DurationMinutes
        SampleIntervalSeconds = $SampleIntervalSeconds
        IncludeProcesses = $true
        ProcessName = $ProcessName
        TopProcesses = $Top
    }
    if ($PSBoundParameters.ContainsKey('Credential')) { $collectorParams.Credential = $Credential }
    Invoke-GCHPerfCollection @collectorParams
}

function Get-GCHPerfServiceMap {
    <#
    .SYNOPSIS
      Maps running Windows services to hosting process IDs at query time.
    .DESCRIPTION
      Read-only point-in-time mapping. Many services can share a svchost PID.
    .EXAMPLE
      Get-GCHPerfServiceMap -ComputerName SERVER01 | Out-GridView
    #>
    [CmdletBinding()]
    param(
        [string[]]$ComputerName = @('localhost'),
        [int[]]$ProcessId,
        [System.Management.Automation.PSCredential]$Credential
    )
    $scriptBlock = {
        param([int[]]$Ids)
        $stamp = (Get-Date).ToUniversalTime()
        Get-CimInstance -ClassName Win32_Service -ErrorAction Stop |
            Where-Object { $_.State -eq 'Running' -and $_.ProcessId -gt 0 -and
                (($null -eq $Ids) -or ($Ids.Count -eq 0) -or ($Ids -contains [int]$_.ProcessId)) } |
            ForEach-Object {
                [pscustomobject]@{
                    PSTypeName   = 'GCH.Performance.ServiceMap'
                    ComputerName = $env:COMPUTERNAME
                    TimestampUtc = $stamp
                    ProcessId    = [int]$_.ProcessId
                    ServiceName  = $_.Name
                    DisplayName  = $_.DisplayName
                    State        = $_.State
                    StartName    = $_.StartName
                }
            }
    }
    foreach ($server in $ComputerName) {
        $isLocal = ($server -in @('localhost','.', '127.0.0.1', $env:COMPUTERNAME))
        try {
            if ($isLocal) { & $scriptBlock $ProcessId }
            else {
                # Pass the PID array as one argument, rather than flattening it.
                $request = [pscustomobject]@{ Ids = [int[]]$ProcessId }
                $remoteBlock = {
                    param($Request)
                    $stamp = (Get-Date).ToUniversalTime()
                    $ids = @($Request.Ids | Where-Object { $null -ne $_ })
                    Get-CimInstance -ClassName Win32_Service -ErrorAction Stop |
                        Where-Object { $_.State -eq 'Running' -and $_.ProcessId -gt 0 -and
                            (($ids.Count -eq 0) -or ($ids -contains [int]$_.ProcessId)) } |
                        ForEach-Object {
                            [pscustomobject]@{
                                PSTypeName   = 'GCH.Performance.ServiceMap'
                                ComputerName = $env:COMPUTERNAME
                                TimestampUtc = $stamp
                                ProcessId    = [int]$_.ProcessId
                                ServiceName  = $_.Name
                                DisplayName  = $_.DisplayName
                                State        = $_.State
                                StartName    = $_.StartName
                            }
                        }
                }
                $invokeArgs = @{
                    ComputerName=$server; ScriptBlock=$remoteBlock
                    ArgumentList=@($request); ErrorAction='Stop'
                }
                if ($PSBoundParameters.ContainsKey('Credential')) { $invokeArgs.Credential = $Credential }
                Invoke-Command @invokeArgs
            }
        }
        catch { Write-Error "Could not map services on '$server': $($_.Exception.Message)" }
    }
}

function Get-GCHPerfProcessSummary {
    <#
    .SYNOPSIS
      Groups process samples by server, PID and name, then reports averages and peaks.
    .DESCRIPTION
      Top=N chooses the highest N processes per server, based on SortBy.
      Use raw samples for investigating exact spike timestamps.
    .EXAMPLE
      Get-GCHPerfProcesses -ComputerName SERVER01 -DurationMinutes 5 |
        Get-GCHPerfProcessSummary -Top 15 -SortBy PeakCPUPercent | Out-GridView
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true,ValueFromPipeline=$true)]
        [psobject]$InputObject,
        [ValidateRange(0,1000)]
        [int]$Top = 15,
        [ValidateSet('PeakCPUPercent','AverageCPUPercent','PeakWorkingSetMiB',
                     'PeakReadMiBPerSec','PeakWriteMiBPerSec')]
        [string]$SortBy = 'PeakCPUPercent'
    )
    begin { $items = New-Object 'System.Collections.Generic.List[object]' }
    process {
        if ($null -ne $InputObject -and $InputObject.PSObject.Properties['ProcessId'] -and
            $InputObject.PSObject.Properties['CPUPercent']) {
            [void] $items.Add($InputObject)
        }
    }
    end {
        $rows = foreach ($g in ($items | Group-Object ComputerName, ProcessId, ProcessName)) {
            $first = $g.Group[0]
            $avgCPU = $g.Group | Measure-Object CPUPercent -Average -Maximum
            $ws = $g.Group | Measure-Object WorkingSetMiB -Average -Maximum
            $pb = $g.Group | Measure-Object PrivateBytesMiB -Average -Maximum
            $reads = $g.Group | Measure-Object IOReadMiBPerSec -Average -Maximum
            $writes = $g.Group | Measure-Object IOWriteMiBPerSec -Average -Maximum
            $timestamps = @($g.Group | Sort-Object TimestampUtc)
            $last = $timestamps[-1]
            [pscustomobject]@{
                PSTypeName          = 'GCH.Performance.ProcessSummary'
                ComputerName        = $first.ComputerName
                ProcessName         = $first.ProcessName
                ProcessId           = $first.ProcessId
                Samples             = $g.Count
                FirstSampleUtc      = $timestamps[0].TimestampUtc
                LastSampleUtc       = $last.TimestampUtc
                AverageCPUPercent   = [math]::Round([double]$avgCPU.Average, 2)
                PeakCPUPercent      = [math]::Round([double]$avgCPU.Maximum, 2)
                AverageWorkingSetMiB= [math]::Round([double]$ws.Average, 2)
                PeakWorkingSetMiB   = [math]::Round([double]$ws.Maximum, 2)
                AveragePrivateMiB   = [math]::Round([double]$pb.Average, 2)
                PeakPrivateMiB      = [math]::Round([double]$pb.Maximum, 2)
                AverageReadMiBPerSec= [math]::Round([double]$reads.Average, 3)
                PeakReadMiBPerSec   = [math]::Round([double]$reads.Maximum, 3)
                AverageWriteMiBPerSec= [math]::Round([double]$writes.Average, 3)
                PeakWriteMiBPerSec  = [math]::Round([double]$writes.Maximum, 3)
                ServiceNames        = $last.ServiceNames
                ServiceDisplayNames = $last.ServiceDisplayNames
            }
        }
        foreach ($serverGroup in ($rows | Group-Object ComputerName)) {
            $sorted = @($serverGroup.Group | Sort-Object -Property $SortBy -Descending)
            if ($Top -gt 0) { $sorted = @($sorted | Select-Object -First $Top) }
            $sorted
        }
    }
}

function Get-GCHPerfSummary {
    <#
    .SYNOPSIS
      Summarizes collected samples with min, mean, max and 95th-percentile values.
    .EXAMPLE
      Get-GCHServerPerformance -ComputerName SERVER01 -Component Disk -DurationMinutes 2 |
          Get-GCHPerfSummary | Out-GridView
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true, ValueFromPipeline = $true)]
        [psobject] $InputObject
    )
    begin {
        $items = New-Object 'System.Collections.Generic.List[object]'
    }
    process {
        if ($null -ne $InputObject -and $InputObject.PSObject.Properties['Value']) {
            [void]$items.Add($InputObject)
        }
    }
    end {
        $groups = $items | Group-Object ComputerName, Component, Instance, Metric, Unit
        foreach ($group in $groups) {
            $first = $group.Group[0]
            $values = @($group.Group | ForEach-Object { [double]$_.Value } | Sort-Object)
            if ($values.Count -eq 0) { continue }
            $p95Index = [math]::Max(0,[int][math]::Ceiling($values.Count * 0.95) - 1)
            $avg = ($values | Measure-Object -Average).Average
            [pscustomobject]@{
                PSTypeName   = 'GCH.Performance.Summary'
                ComputerName = $first.ComputerName
                Component    = $first.Component
                Instance     = $first.Instance
                Metric       = $first.Metric
                Unit         = $first.Unit
                Samples      = $values.Count
                Average      = [math]::Round($avg, 3)
                Minimum      = [math]::Round($values[0], 3)
                Maximum      = [math]::Round($values[-1], 3)
                P95          = [math]::Round($values[$p95Index], 3)
            }
        }
    }
}

function Get-GCHPerfEvents {
    <#
    .SYNOPSIS
      Reads recent warnings, errors and critical events from selected Event Viewer logs.
    .DESCRIPTION
      Read-only, time-bounded Event Log queries. Events are not proof of cause.
      Omitted or inaccessible logs produce warnings rather than fabricated results.
    .EXAMPLE
      Get-GCHPerfEvents -ComputerName SERVER01 -LookbackHours 12 -LogName Application,System |
          Out-GridView
    .EXAMPLE
      Get-GCHPerfEvents -ComputerName SERVER01 -LogName 'Microsoft-Windows-SMBServer/Operational' -LookbackHours 24
    #>
    [CmdletBinding()]
    param(
        [string[]] $ComputerName = @('localhost'),
        [ValidateNotNullOrEmpty()]
        [string[]] $LogName = @('System','Application'),
        [ValidateRange(1,720)]
        [int] $LookbackHours = 24,
        [ValidateRange(1,1000)]
        [int] $MaxEventsPerLog = 200,
        [System.Management.Automation.PSCredential] $Credential
    )

    $readScript = {
        param([string[]]$Names,[int]$Hours,[int]$MaxEvents)
        $start = (Get-Date).AddHours(-$Hours)
        foreach ($log in $Names) {
            try {
                Get-WinEvent -FilterHashtable @{
                    LogName = $log
                    StartTime = $start
                    Level = @(1,2,3)
                } -MaxEvents $MaxEvents -ErrorAction Stop |
                    ForEach-Object {
                        [pscustomobject]@{
                            PSTypeName   = 'GCH.Performance.Event'
                            ComputerName = $env:COMPUTERNAME
                            TimestampUtc = $_.TimeCreated.ToUniversalTime()
                            LogName      = $_.LogName
                            Level        = $_.LevelDisplayName
                            ProviderName = $_.ProviderName
                            EventId      = $_.Id
                            Message      = $_.Message
                        }
                    }
            }
            catch {
                # Missing logs, no matching events, and permissions can all cause this.
                Write-Warning "Could not return events from '$log' on ${env:COMPUTERNAME}: $($_.Exception.Message)"
            }
        }
    }

    foreach ($server in $ComputerName) {
        $isLocal = ($server -in @('localhost','.', '127.0.0.1', $env:COMPUTERNAME))
        try {
            if ($isLocal) {
                & $readScript $LogName $LookbackHours $MaxEventsPerLog
            }
            else {
                $invokeArgs = @{
                    ComputerName = $server
                    ScriptBlock = $readScript
                    ArgumentList = @($LogName, $LookbackHours, $MaxEventsPerLog)
                    ErrorAction = 'Stop'
                }
                if ($PSBoundParameters.ContainsKey('Credential')) {
                    $invokeArgs.Credential = $Credential
                }
                Invoke-Command @invokeArgs
            }
        }
        catch {
            Write-Error "Could not read events on '$server': $($_.Exception.Message)"
        }
    }
}

function Get-GCHServerSpecification {
    <#
    .SYNOPSIS
        Collects server hardware and operating system specifications.

    .DESCRIPTION
        Returns a point-in-time inventory of CPU, memory, storage,
        graphics, operating system, network and firmware information.

        Supports local and remote Windows servers.
        Does not modify the target server.

    .EXAMPLE
        Get-GCHServerSpecification -ComputerName SERVER01

    .EXAMPLE
        Get-GCHServerSpecification -ComputerName SERVER01,SERVER02 |
            Out-GridView

    .EXAMPLE
        Get-GCHServerSpecification -ComputerName SERVER01 `
            -Credential (Get-Credential)
    #>

    [CmdletBinding()]
    param(
        [Parameter(Position = 0)]
        [ValidateNotNullOrEmpty()]
        [string[]]$ComputerName = @('localhost'),

        [System.Management.Automation.PSCredential]
        $Credential
    )

    $collectScript = {

        $collectionErrors = New-Object 'System.Collections.Generic.List[string]'

        # Safely collect individual CIM classes.
        function Get-SpecCim {
            param(
                [string]$ClassName,
                [string]$Namespace = 'root/cimv2'
            )

            try {
                Get-CimInstance -ClassName $ClassName `
                    -Namespace $Namespace -ErrorAction Stop
            }
            catch {
                [void]$collectionErrors.Add(
                    "${ClassName}: $($_.Exception.Message)"
                )
            }
        }

        # Safely read properties that may not exist.
        function Get-SpecValue {
            param($Object, [string]$Property)

            if ($null -ne $Object) {
                $p = $Object.PSObject.Properties[$Property]

                if ($null -ne $p) {
                    $p.Value
                }
            }
        }

        # Convert bytes to GiB, preserving unknown values.
        function ConvertTo-SpecGB {
            param($Bytes)

            if ($null -ne $Bytes) {
                [math]::Round(([double]$Bytes / 1GB), 2)
            }
        }

        # Collect inventory.
        $cs = Get-SpecCim -ClassName Win32_ComputerSystem |
            Select-Object -First 1

        $os = Get-SpecCim -ClassName Win32_OperatingSystem |
            Select-Object -First 1

        $bios = Get-SpecCim -ClassName Win32_BIOS |
            Select-Object -First 1

        $cpu = @(Get-SpecCim -ClassName Win32_Processor)
        $ram = @(Get-SpecCim -ClassName Win32_PhysicalMemory)
        $gpu = @(Get-SpecCim -ClassName Win32_VideoController)
        $disks = @(Get-SpecCim -ClassName Win32_DiskDrive)

        $volumes = @(
            Get-SpecCim -ClassName Win32_LogicalDisk |
                Where-Object DriveType -eq 3
        )

        $network = @(
            Get-SpecCim -ClassName Win32_NetworkAdapter |
                Where-Object NetEnabled -eq $true
        )

        $networkConfig = @(
            Get-SpecCim -ClassName Win32_NetworkAdapterConfiguration |
                Where-Object IPEnabled -eq $true
        )

        # Storage provider information.
        $physicalDisks = @(
            Get-SpecCim -ClassName MSFT_PhysicalDisk `
                -Namespace 'root/Microsoft/Windows/Storage'
        )

        # CPU totals.
        $cpuCores = $null
        $logicalProcessors = $null

        if ($cpu.Count -gt 0) {
            $cpuCores = ($cpu |
                Measure-Object NumberOfCores -Sum).Sum

            $logicalProcessors = ($cpu |
                Measure-Object NumberOfLogicalProcessors -Sum).Sum
        }

        # Memory totals.
        $installedMemory = $null
        $visibleMemory = $null
        $availableMemory = $null
        $memoryUsedPercent = $null

        if ($ram.Count -gt 0) {
            $installedMemory = ($ram |
                Measure-Object Capacity -Sum).Sum
        }

        if ($os) {
            if ($null -ne $os.TotalVisibleMemorySize) {
                $visibleMemory = [double]$os.TotalVisibleMemorySize * 1KB
            }

            if ($null -ne $os.FreePhysicalMemory) {
                $availableMemory = [double]$os.FreePhysicalMemory * 1KB
            }

            if ($visibleMemory -gt 0 -and
                $null -ne $availableMemory) {

                $memoryUsedPercent = [math]::Round(
                    (1 - ($availableMemory / $visibleMemory)) * 100, 2
                )
            }
        }

        # Platform detection (best-effort).
        $platform = 'Unknown'
        $manufacturer = Get-SpecValue $cs 'Manufacturer'
        $model = Get-SpecValue $cs 'Model'
        $systemIdentity = "$manufacturer $model"

        if ($systemIdentity -match 'VMware') {
            $platform = 'VMware Virtual Machine'
        }
        elseif ($systemIdentity -match 'Virtual Machine|Hyper-V') {
            $platform = 'Virtual Machine'
        }
        elseif ($systemIdentity -match 'KVM|QEMU|VirtualBox|Xen|HVM') {
            $platform = 'Virtual Machine'
        }
        elseif ($cs) {
            $platform = 'Physical or unidentified platform'
        }

        # Detailed CPU inventory.
        $cpuDetails = @(
            foreach ($processor in $cpu) {
                [pscustomobject]@{
                    Name              = ([string]$processor.Name).Trim()
                    Manufacturer      = $processor.Manufacturer
                    Socket            = $processor.SocketDesignation
                    Cores             = $processor.NumberOfCores
                    LogicalProcessors = $processor.NumberOfLogicalProcessors
                    MaxClockMHz       = $processor.MaxClockSpeed
                    CurrentClockMHz   = $processor.CurrentClockSpeed
                    AddressWidth      = $processor.AddressWidth
                    L2CacheKB         = $processor.L2CacheSize
                    L3CacheKB         = $processor.L3CacheSize
                }
            }
        )

        # Detailed memory inventory.
        $memoryDetails = @(
            foreach ($module in $ram) {
                [pscustomobject]@{
                    Bank          = $module.BankLabel
                    DeviceLocator = $module.DeviceLocator
                    Manufacturer  = $module.Manufacturer
                    PartNumber    = $module.PartNumber
                    CapacityGB    = ConvertTo-SpecGB $module.Capacity
                    SpeedMHz      = $module.Speed
                    ConfiguredMHz = $module.ConfiguredClockSpeed
                }
            }
        )

        # Windows-visible disk inventory.
        $diskDetails = @(
            foreach ($disk in $disks) {
                $capacityGBDecimal = $null
                if ($null -ne $disk.Size) {
                    $capacityGBDecimal = [math]::Round($disk.Size / 1000000000, 2)
                }

                [pscustomobject]@{
                    DiskNumber    = $disk.Index
                    Model         = $disk.Model
                    InterfaceType = $disk.InterfaceType
                    ReportedMedia = $disk.MediaType
                    CapacityGB    = ConvertTo-SpecGB $disk.Size
                    CapacityGBDecimal = $capacityGBDecimal
                    Partitions    = $disk.Partitions
                    Status        = $disk.Status
                    SerialNumber  = $disk.SerialNumber
                }
            }
        )

        # Storage-provider media type and health.
        $storageDetails = @(
            foreach ($disk in $physicalDisks) {

                $mediaType = switch ([int]$disk.MediaType) {
                    3       { 'HDD' }
                    4       { 'SSD' }
                    5       { 'SCM' }
                    default { 'Unspecified' }
                }

                $health = switch ($disk.HealthStatus) {
                    0       { 'Healthy' }
                    1       { 'Warning' }
                    2       { 'Unhealthy' }
                    default { 'Unknown' }
                }

                $busType = switch ([int]$disk.BusType) {
                    1       { 'SCSI' }
                    3       { 'ATA' }
                    6       { 'Fibre Channel' }
                    7       { 'USB' }
                    8       { 'RAID' }
                    9       { 'iSCSI' }
                    10      { 'SAS' }
                    11      { 'SATA' }
                    14      { 'Virtual' }
                    15      { 'File Backed Virtual' }
                    16      { 'Storage Spaces' }
                    17      { 'NVMe' }
                    default { 'Other or Unknown' }
                }

                [pscustomobject]@{
                    FriendlyName = $disk.FriendlyName
                    MediaType    = $mediaType
                    BusType      = $busType
                    CapacityGB   = ConvertTo-SpecGB $disk.Size
                    HealthStatus = $health
                    SerialNumber = $disk.SerialNumber
                }
            }
        )

        # Logical volume capacity.
        $volumeDetails = @(
            foreach ($volume in $volumes) {

                $usedPercent = $null

                if ($volume.Size -gt 0 -and
                    $null -ne $volume.FreeSpace) {

                    $usedPercent = [math]::Round(
                        (1 - ($volume.FreeSpace / $volume.Size)) * 100, 2
                    )
                }

                [pscustomobject]@{
                    DriveLetter = $volume.DeviceID
                    Label       = $volume.VolumeName
                    FileSystem  = $volume.FileSystem
                    CapacityGB  = ConvertTo-SpecGB $volume.Size
                    FreeGB      = ConvertTo-SpecGB $volume.FreeSpace
                    UsedPercent = $usedPercent
                }
            }
        )

        # Graphics inventory.
        $gpuDetails = @(
            foreach ($adapter in $gpu) {
                [pscustomobject]@{
                    Name          = $adapter.Name
                    Manufacturer  = $adapter.AdapterCompatibility
                    VideoProcessor = $adapter.VideoProcessor
                    ReportedVRAMGB = ConvertTo-SpecGB $adapter.AdapterRAM
                    DriverVersion = $adapter.DriverVersion
                    HorizontalResolution = $adapter.CurrentHorizontalResolution
                    VerticalResolution   = $adapter.CurrentVerticalResolution
                    Status        = $adapter.Status
                }
            }
        )

       # Network inventory.
        $networkDetails = @(
            foreach ($adapter in $network) {

                $config = $networkConfig |
                    Where-Object Index -eq $adapter.Index |
                    Select-Object -First 1

                # Calculate link speed.
                $linkSpeedMbps = $null

                if ($adapter.Speed -gt 0) {
                    $linkSpeedMbps = [math]::Round(
                        $adapter.Speed / 1000000, 2
                    )
                }

                # Collect network configuration.
                $ipAddresses = @(
                    Get-SpecValue $config 'IPAddress'
                ) -join ', '

                $defaultGateway = @(
                    Get-SpecValue $config 'DefaultIPGateway'
                ) -join ', '

                $dnsServers = @(
                    Get-SpecValue $config 'DNSServerSearchOrder'
                ) -join ', '

                # Construct network object.
                [pscustomobject]@{
                    Name           = $adapter.Name
                    Connection     = $adapter.NetConnectionID
                    MACAddress     = $adapter.MACAddress
                    LinkSpeedMbps  = $linkSpeedMbps
                    IPAddresses    = $ipAddresses
                    DefaultGateway = $defaultGateway
                    DNSServers     = $dnsServers
                }
            }
        )

        # System drive and uptime.
        $systemDrive = Get-SpecValue $os 'SystemDrive'

        $systemVolume = $volumeDetails |
            Where-Object DriveLetter -eq $systemDrive |
            Select-Object -First 1

        $lastBoot = Get-SpecValue $os 'LastBootUpTime'
        $uptimeDays = $null

        if ($lastBoot) {
            $uptimeDays = [math]::Round(
                ((Get-Date) - $lastBoot).TotalDays, 2
            )
        }

        # Aggregate disk capacity.
        $totalDiskBytes = $null

        if ($disks.Count -gt 0) {
            $totalDiskBytes = ($disks |
                Measure-Object Size -Sum).Sum
        }

        # Calculate summary values before constructing the object.
        $cpuSockets = $null
        $memoryModuleCount = $null
        $diskCount = $null
        $totalDiskCapacityGBDecimal = $null

        if ($cpu.Count -gt 0) { $cpuSockets = $cpu.Count }
        if ($ram.Count -gt 0) { $memoryModuleCount = $ram.Count }
        if ($disks.Count -gt 0) { $diskCount = $disks.Count }
        if ($null -ne $totalDiskBytes) {
            $totalDiskCapacityGBDecimal = [math]::Round($totalDiskBytes / 1000000000, 2)
        }

        $collectionStatus = 'Success'
        if (-not $cs -and -not $os) {
            $collectionStatus = 'Failed'
        }
        elseif ($collectionErrors.Count -gt 0) {
            $collectionStatus = 'Partial'
        }

        # Return a single structured object per server.
        [pscustomobject][ordered]@{

            PSTypeName = 'GCH.Performance.Specification'

            ComputerName = $env:COMPUTERNAME
            CollectionTimeUtc = (Get-Date).ToUniversalTime()

            # System
            Manufacturer = $manufacturer
            Model        = $model
            Platform     = $platform
            Domain       = Get-SpecValue $cs 'Domain'
            HypervisorPresent = Get-SpecValue $cs 'HypervisorPresent'

            # Operating system
            OperatingSystem = Get-SpecValue $os 'Caption'
            OSVersion       = Get-SpecValue $os 'Version'
            OSBuild         = Get-SpecValue $os 'BuildNumber'
            OSArchitecture  = Get-SpecValue $os 'OSArchitecture'
            OSInstallDate   = Get-SpecValue $os 'InstallDate'

            # CPU
            CPUModel = ($cpuDetails |
                Select-Object -ExpandProperty Name -Unique) -join '; '
            CPUSockets        = $cpuSockets
            CPUCores          = $cpuCores
            LogicalProcessors = $logicalProcessors
            CPUDetails        = $cpuDetails

            # Memory
            InstalledRAMGB = ConvertTo-SpecGB $installedMemory
            OSVisibleRAMGB = ConvertTo-SpecGB $visibleMemory
            AvailableRAMGB = ConvertTo-SpecGB $availableMemory
            MemoryUsedPercent = $memoryUsedPercent
            MemoryModuleCount = $memoryModuleCount
            MemoryDetails     = $memoryDetails

            # Storage
            DiskCount = $diskCount
            TotalDiskCapacityGB = ConvertTo-SpecGB $totalDiskBytes
            TotalDiskCapacityGBDecimal = $totalDiskCapacityGBDecimal
            StorageMediaTypes = ($storageDetails |
                Select-Object -ExpandProperty MediaType -Unique) -join ', '
            DiskDetails    = $diskDetails
            StorageDetails = $storageDetails

            # Volumes
            SystemDrive       = $systemDrive
            SystemDriveSizeGB = Get-SpecValue $systemVolume 'CapacityGB'
            SystemDriveFreeGB = Get-SpecValue $systemVolume 'FreeGB'
            VolumeDetails     = $volumeDetails

            # Graphics
            GraphicsAdapter = ($gpuDetails |
                Select-Object -ExpandProperty Name -Unique) -join '; '
            GraphicsDetails = $gpuDetails

            # Network
            IPAddresses = ($networkConfig |
                ForEach-Object { $_.IPAddress }) -join ', '
            NetworkDetails = $networkDetails

            # Firmware
            BIOSVersion  = Get-SpecValue $bios 'SMBIOSBIOSVersion'
            SerialNumber = Get-SpecValue $bios 'SerialNumber'

            # Availability
            LastBootTime = $lastBoot
            UptimeDays   = $uptimeDays

            # Collection
            CollectionStatus = $collectionStatus

            CollectionErrors = $collectionErrors.ToArray()
        }
    }

    foreach ($server in $ComputerName) {

        Write-Verbose "Collecting specifications from $server"

        $isLocal = $server -in @(
            'localhost',
            '.',
            '127.0.0.1',
            $env:COMPUTERNAME
        )

        try {
            if ($isLocal) {
                & $collectScript
            }
            else {
                $invokeArgs = @{
                    ComputerName = $server
                    ScriptBlock  = $collectScript
                    ErrorAction  = 'Stop'
                }

                if ($PSBoundParameters.ContainsKey('Credential')) {
                    $invokeArgs.Credential = $Credential
                }

                Invoke-Command @invokeArgs
            }
        }
        catch {
            Write-Warning "Unable to collect specifications from $server"

            [pscustomobject]@{
                PSTypeName = 'GCH.Performance.Specification'
                ComputerName = $server
                CollectionTimeUtc = (Get-Date).ToUniversalTime()
                CollectionStatus = 'Failed'
                CollectionErrors = @($_.Exception.Message)
            }
        }
    }
}



function Get-GCHProcessPerformance {
    <#
    .SYNOPSIS
        Collects Windows process performance statistics.

    .DESCRIPTION
        Samples process CPU and memory consumption and
        optionally correlates processes with Windows services.

        Supports local and remote Windows computers.

        Does not modify processes, services or server
        configuration.

    .EXAMPLE
        Get-GCHProcessPerformance -ComputerName SERVER01

    .EXAMPLE
        Get-GCHProcessPerformance -ComputerName SERVER01 `
            -SampleSeconds 30 -IncludeServices

    .EXAMPLE
        Get-GCHProcessPerformance -ComputerName SERVER01,SERVER02 `
            -SampleSeconds 10 -Top 20

    .EXAMPLE
        Get-GCHProcessPerformance -IncludeServices
    #>

    [CmdletBinding()]
    param (
        [string[]]$ComputerName = @(
            $env:COMPUTERNAME
        ),

        [ValidateRange(2,300)]
        [int]$SampleSeconds = 10,

        [ValidateRange(0,100000)]
        [int]$Top = 0,

        [ValidateSet('CPU','Memory','PrivateMemory')]
        [string]$SortBy = 'CPU',

        [PSCredential]$Credential,

        [switch]$IncludeServices
    )

    $Collector = {

        param (
            [int]$Duration,
            [bool]$CollectServices
        )

        $ErrorActionPreference = 'Stop'

        # -----------------------------------------
        # Discover Windows CPU configuration
        # -----------------------------------------

        $System = Get-CimInstance `
            -ClassName Win32_ComputerSystem

        $LogicalCPU = [int]$System.NumberOfLogicalProcessors

        if ($LogicalCPU -le 0) {
            throw 'Unable to determine logical processor count.'
        }

        # -----------------------------------------
        # Internal process snapshot function
        # -----------------------------------------

        function Get-ProcessSnapshot {

            param ($Clock)

            foreach ($Process in (Get-Process)) {

                if ($Process.Id -eq 0) {
                    continue
                }

                try {

                    $StartTime = $Process.StartTime

                    $CPUSeconds = $Process.CPU

                    if ($null -eq $CPUSeconds) {
                        continue
                    }

                    [pscustomobject]@{
                        Key = '{0}|{1}' -f `
                            $Process.Id,
                            $StartTime.Ticks

                        PID = $Process.Id

                        ProcessName = $Process.ProcessName

                        StartTime = $StartTime

                        SessionId = $Process.SessionId

                        CPUSeconds = [double]$CPUSeconds

                        WorkingSetBytes = $Process.WorkingSet64

                        PrivateMemoryBytes = (
                            $Process.PrivateMemorySize64
                        )

                        Handles = $Process.HandleCount

                        Threads = $Process.Threads.Count

                        SampleTick = (
                            $Clock.Elapsed.TotalSeconds
                        )
                    }
                }
                catch {

                    # Protected or terminated processes
                    # may not expose all properties.

                    Write-Verbose (
                        "Process unavailable: $($Process.Id)"
                    )
                }
            }
        }

        # -----------------------------------------
        # First process sample
        # -----------------------------------------

        $Clock = [System.Diagnostics.Stopwatch]::StartNew()

        $SampleStart = [datetime]::UtcNow

        $Before = @(
            Get-ProcessSnapshot -Clock $Clock
        )

        $BeforeMap = @{}

        foreach ($Process in $Before) {
            $BeforeMap[$Process.Key] = $Process
        }

        # -----------------------------------------
        # Sampling period
        # -----------------------------------------

        Start-Sleep -Seconds $Duration

        # -----------------------------------------
        # Second process sample
        # -----------------------------------------

        $After = @(
            Get-ProcessSnapshot -Clock $Clock
        )

        $SampleFinish = [datetime]::UtcNow

        $Clock.Stop()

        # -----------------------------------------
        # Optional Windows service correlation
        # -----------------------------------------

        $ServiceMap = @{}

        $ServiceMappingStatus = 'NotRequested'

        if ($CollectServices) {

            try {

                $Services = @(
                    Get-CimInstance `
                        -ClassName Win32_Service `
                        -Filter 'ProcessId > 0'
                )

                foreach ($Service in $Services) {

                    $ServicePID = [int]$Service.ProcessId

                    if (-not $ServiceMap.ContainsKey(
                        $ServicePID
                    )) {

                        $ServiceMap[$ServicePID] = @()
                    }

                    $ServiceMap[$ServicePID] += $Service
                }

                $ServiceMappingStatus = 'Success'
            }
            catch {

                $ServiceMappingStatus = 'Failed'

                Write-Warning (
                    'Windows service collection failed: ' +
                    $_.Exception.Message
                )
            }
        }

        # -----------------------------------------
        # Calculate process performance
        # -----------------------------------------

        $Matched = 0

        foreach ($Process in $After) {

            if (-not $BeforeMap.ContainsKey(
                $Process.Key
            )) {
                continue
            }

            $Previous = $BeforeMap[$Process.Key]

            $Elapsed = (
                $Process.SampleTick -
                $Previous.SampleTick
            )

            if ($Elapsed -le 0) {
                continue
            }

            $CPUDelta = (
                $Process.CPUSeconds -
                $Previous.CPUSeconds
            )

            if ($CPUDelta -lt 0) {
                continue
            }

            $CPUPercent = (
                $CPUDelta /
                ($Elapsed * $LogicalCPU)
            ) * 100

            $CoreEquivalent = $CPUDelta / $Elapsed

            $ServiceNames = $null
            $ServiceDisplayNames = $null
            $ServiceStates = $null
            $ServiceCount = $null

            if ($ServiceMappingStatus -eq 'Success') {

                $AssociatedServices = @(
                    $ServiceMap[$Process.PID] |
                        Where-Object { $null -ne $_ }
                )

                $ServiceCount = $AssociatedServices.Count

                $ServiceNames = (
                    $AssociatedServices.Name -join ', '
                )

                $ServiceDisplayNames = (
                    $AssociatedServices.DisplayName -join ', '
                )

                $ServiceStates = (
                    $AssociatedServices.State -join ', '
                )
            }

            $Matched++

            [pscustomobject]@{

                ComputerName = $env:COMPUTERNAME
                Domain = $System.Domain

                ProcessName = $Process.ProcessName
                PID = $Process.PID
                SessionId = $Process.SessionId
                ProcessStartTime = $Process.StartTime

                LogicalCPU = $LogicalCPU

                CPUPercent = [math]::Round(
                    $CPUPercent, 2
                )

                CPUSeconds = [math]::Round(
                    $CPUDelta, 3
                )

                CoreEquivalent = [math]::Round(
                    $CoreEquivalent, 2
                )

                WorkingSetMB = [math]::Round(
                    $Process.WorkingSetBytes / 1MB, 2
                )

                PrivateMemoryMB = [math]::Round(
                    $Process.PrivateMemoryBytes / 1MB, 2
                )

                PrivateMemoryChangeMB = [math]::Round(
                    (
                        $Process.PrivateMemoryBytes -
                        $Previous.PrivateMemoryBytes
                    ) / 1MB, 2
                )

                Threads = $Process.Threads
                Handles = $Process.Handles

                ServiceCount = $ServiceCount
                ServiceNames = $ServiceNames
                ServiceDisplayNames = $ServiceDisplayNames
                ServiceStates = $ServiceStates

                ServiceMappingStatus = $ServiceMappingStatus

                SampleSeconds = [math]::Round(
                    $Elapsed, 2
                )

                SampleStartUtc = $SampleStart
                SampleFinishUtc = $SampleFinish

                CollectionStatus = 'Success'
                CollectionError = $null
            }
        }

        Write-Verbose (
            "Matched processes: $Matched"
        )
    }

    # =============================================
    # Main collection workflow
    # =============================================

    Write-Host ''

    Write-Host `
        'GCH Infrastructure | Windows Process Performance' `
        -ForegroundColor Cyan

    Write-Host ('-' * 78) -ForegroundColor DarkGray

    Write-Host (
        '{0,-32} {1}' -f
        'Computers', $ComputerName.Count
    )

    Write-Host (
        '{0,-32} {1} seconds' -f
        'Sample duration', $SampleSeconds
    )

    Write-Host (
        '{0,-32} {1}' -f
        'Service correlation', $IncludeServices.IsPresent
    )

    $TotalTimer = [System.Diagnostics.Stopwatch]::StartNew()

    $Index = 0

    try {

        foreach ($Server in $ComputerName) {

            $Index++

            Write-Progress `
                -Id 72 `
                -Activity 'GCH Windows Process Performance' `
                -Status "Sampling $Server" `
                -PercentComplete (
                    (($Index - 1) / $ComputerName.Count) * 100
                )

            Write-Host ''

            Write-Host (
                '[{0}/{1}] {2}' -f
                $Index, $ComputerName.Count, $Server
            ) -ForegroundColor Cyan

            $Timer = [System.Diagnostics.Stopwatch]::StartNew()

            try {

                Write-Host (
                    "        Sampling processes for $SampleSeconds seconds..."
                ) -ForegroundColor Gray

                if ($Server -in @(
                    '.',
                    'localhost',
                    $env:COMPUTERNAME
                )) {

                    $Results = @(
                        & $Collector `
                            $SampleSeconds `
                            $IncludeServices.IsPresent
                    )
                }
                else {

                    $RemoteParams = @{
                        ComputerName = $Server
                        ScriptBlock = $Collector
                        ArgumentList = @(
                            $SampleSeconds
                            $IncludeServices.IsPresent
                        )
                        ErrorAction = 'Stop'
                    }

                    if ($Credential) {
                        $RemoteParams.Credential = $Credential
                    }

                    $Results = @(
                        Invoke-Command @RemoteParams
                    )
                }

                if ($Results.Count -eq 0) {
                    throw 'No comparable process samples returned.'
                }

                $SortProperty = switch ($SortBy) {
                    'CPU'           { 'CPUPercent' }
                    'Memory'        { 'WorkingSetMB' }
                    'PrivateMemory' { 'PrivateMemoryMB' }
                }

                $Results = @(
                    $Results |
                        Sort-Object `
                            -Property $SortProperty `
                            -Descending
                )

                Write-Host (
                    '        Processes sampled: {0}' -f
                    $Results.Count
                ) -ForegroundColor Gray

                $Timer.Stop()

                Write-Host (
                    '        Completed in {0:N2} seconds' -f
                    $Timer.Elapsed.TotalSeconds
                ) -ForegroundColor Green

                if ($Top -gt 0) {

                    $Results |
                        Select-Object -First $Top
                }
                else {

                    $Results
                }
            }
            catch {

                $Timer.Stop()

                Write-Warning (
                    "Collection failed for ${Server}: " +
                    $_.Exception.Message
                )

                [pscustomobject]@{
                    ComputerName = $Server
                    ProcessName = $null
                    PID = $null
                    CPUPercent = $null
                    WorkingSetMB = $null
                    PrivateMemoryMB = $null
                    ServiceNames = $null
                    CollectionStatus = 'Failed'
                    CollectionError = $_.Exception.Message
                }
            }
        }
    }
    finally {

        $TotalTimer.Stop()

        Write-Progress `
            -Id 72 `
            -Activity 'GCH Windows Process Performance' `
            -Completed

        Write-Host ''
        Write-Host ('-' * 78) -ForegroundColor DarkGray

        Write-Host (
            'Collection finished in {0:N2} seconds' -f
            $TotalTimer.Elapsed.TotalSeconds
        ) -ForegroundColor Cyan

        Write-Host ''
    }
}




function Get-GCHPerfCollectionAssessment {
    <#
    .SYNOPSIS
        Assesses Windows performance collection quality.

    .DESCRIPTION
        Analyses existing system and process performance data.

        Validates expected samples, required counters,
        metric completeness, process property availability,
        timestamp alignment and sampling gaps.

        Does not query remote computers or modify servers.

    .EXAMPLE
        $WindowsPerformance |
            Get-GCHPerfCollectionAssessment `
                -DurationMinutes 1 `
                -SampleIntervalSeconds 5 `
                -IncludeProcesses

    .EXAMPLE
        $WindowsPerformance |
            Get-GCHPerfCollectionAssessment `
                -ComputerName SERVER01,SERVER02 `
                -ExpectedSamples 12 `
                -IncludeProcesses
    #>

    [CmdletBinding()]
    param (
        [Parameter(ValueFromPipeline = $true)]
        [AllowNull()]
        [object[]]$InputObject,

        [string[]]$ComputerName,

        [ValidateSet('All','CPU','Memory','Disk','Network')]
        [string[]]$Component = @('All'),

        [ValidateRange(1,60)]
        [int]$DurationMinutes = 2,

        [ValidateRange(1,300)]
        [int]$SampleIntervalSeconds = 5,

        [ValidateRange(2,100000)]
        [int]$ExpectedSamples,

        [ValidateRange(1,100)]
        [double]$MinimumCoveragePercent = 80,

        [ValidateRange(1.1,10)]
        [double]$GapTolerance = 1.5,

        [switch]$IncludeProcesses,

        [string[]]$CollectionWarnings = @()
    )

    begin {

        $Records = New-Object `
            'System.Collections.Generic.List[object]'

        if (-not $PSBoundParameters.ContainsKey(
            'ExpectedSamples'
        )) {

            $ExpectedSamples = [math]::Max(
                2,
                [int][math]::Ceiling(
                    ($DurationMinutes * 60.0) /
                    $SampleIntervalSeconds
                )
            )
        }

        $RequiredComponents = @(
            if ($Component -contains 'All') {
                'CPU'
                'Memory'
                'Disk'
                'Network'
            }
            else {
                $Component | Select-Object -Unique
            }

            if ($IncludeProcesses) {
                'Process'
            }
        )

        # Match the existing shared collector's metrics.

        $RequiredMetrics = @{

            CPU = @(
                '% processor time'
                'processor queue length'
            )

            Memory = @(
                'available mbytes'
                '% committed bytes in use'
                'pages/sec'
            )

            Disk = @(
                'avg. disk sec/read'
                'avg. disk sec/write'
                'disk transfers/sec'
                'current disk queue length'
                '% free space'
            )

            Network = @(
                'bytes total/sec'
                'bytes received/sec'
                'bytes sent/sec'
                'packets received errors'
                'packets outbound errors'
            )
        }

        $ProcessProperties = @(
            'CPUPercent'
            'WorkingSetMiB'
            'PrivateBytesMiB'
            'IOReadMiBPerSec'
            'IOWriteMiBPerSec'
        )

        # Safely retrieve properties under StrictMode.

        function Get-AssessmentProperty {

            param (
                $Record,
                [string]$Name
            )

            if ($null -eq $Record) {
                return $null
            }

            $Property = $Record.PSObject.Properties[$Name]

            if ($null -ne $Property) {
                return $Property.Value
            }

            return $null
        }

        function Test-AssessmentValue {

            param ($Value)

            if ($null -eq $Value) {
                return $false
            }

            if ($Value -is [string] -and
                [string]::IsNullOrWhiteSpace($Value)) {

                return $false
            }

            try {

                $Number = [double]$Value

                return (
                    -not [double]::IsNaN($Number) -and
                    -not [double]::IsInfinity($Number)
                )
            }
            catch {
                return $false
            }
        }

        function Get-AssessmentPercent {

            param (
                [int]$Actual,
                [int]$Expected
            )

            if ($Expected -le 0) {
                return $null
            }

            return [math]::Round(
                ($Actual / [double]$Expected) * 100,
                2
            )
        }

        function Get-AssessmentStatus {

            param (
                [int]$Actual,
                [int]$Expected
            )

            if ($Actual -eq 0) {
                return 'NoData'
            }

            $Coverage = Get-AssessmentPercent `
                -Actual $Actual `
                -Expected $Expected

            if ($Coverage -lt $MinimumCoveragePercent) {
                return 'InsufficientData'
            }

            if ($Actual -lt $Expected) {
                return 'PartialCoverage'
            }

            return 'Complete'
        }

        function Get-AssessmentComputerKey {

            param ([string]$Name)

            # Match short names and FQDNs.
            # Intended for one Windows domain per capture.

            return ($Name.Trim() -split '\.')[0].ToUpperInvariant()
        }
    }

    process {

        foreach ($Record in $InputObject) {

            if ($null -eq $Record) {
                continue
            }

            $Name = Get-AssessmentProperty `
                -Record $Record `
                -Name 'ComputerName'

            $Timestamp = Get-AssessmentProperty `
                -Record $Record `
                -Name 'TimestampUtc'

            $RecordComponent = Get-AssessmentProperty `
                -Record $Record `
                -Name 'Component'

            if ($Name -and
                $Timestamp -is [datetime] -and
                $RecordComponent) {

                [void]$Records.Add($Record)
            }
        }
    }

    end {

        Write-Host ''

        Write-Host `
            'GCH Infrastructure | Performance Collection Assessment' `
            -ForegroundColor Cyan

        Write-Host ('-' * 78) `
            -ForegroundColor DarkGray

        Write-Host (
            '{0,-32} {1}' -f
            'Expected samples', $ExpectedSamples
        )

        Write-Host (
            '{0,-32} {1} seconds' -f
            'Sampling interval', $SampleIntervalSeconds
        )

        Write-Host (
            '{0,-32} {1}%' -f
            'Minimum required coverage',
            $MinimumCoveragePercent
        )

        Write-Host (
            '{0,-32} {1:N0}' -f
            'Input records', $Records.Count
        )

        $ServerNames = @(
            if ($ComputerName) {
                $ComputerName
            }
            else {
                $Records |
                    ForEach-Object { $_.ComputerName } |
                    Sort-Object -Unique
            }
        )

        if ($ServerNames.Count -eq 0) {

            Write-Warning (
                'No server data available. Supply ComputerName ' +
                'to assess servers that returned no records.'
            )

            return
        }

        $ProcessedServers = @{}

        foreach ($Server in $ServerNames) {

            $ServerKey = Get-AssessmentComputerKey $Server

            if ($ProcessedServers.ContainsKey($ServerKey)) {
                continue
            }

            $ProcessedServers[$ServerKey] = $true

            $ServerRecords = @(
                $Records |
                    Where-Object {
                        (Get-AssessmentComputerKey `
                            $_.ComputerName) -eq $ServerKey
                    }
            )

            $ServerRecords = @(
                $ServerRecords |
                    Where-Object {
                        $_.Component -in $RequiredComponents
                    }
            )

            $ComponentResults = @()
            $MetricResults = @()
            $ProcessResults = @()
            $GapResults = @()

            # =========================================
            # 1. Component and system metric coverage
            # =========================================

            foreach ($ComponentName in $RequiredComponents) {

                $Rows = @(
                    $ServerRecords |
                        Where-Object Component -eq $ComponentName
                )

                $Times = @(
                    $Rows |
                        ForEach-Object { $_.TimestampUtc } |
                        Sort-Object -Unique
                )

                $ComponentResults += [pscustomobject]@{
                    ComputerName = $Server
                    Component = $ComponentName
                    Records = $Rows.Count
                    ExpectedSamples = $ExpectedSamples
                    ActualSamples = $Times.Count

                    CoveragePercent = Get-AssessmentPercent `
                        $Times.Count $ExpectedSamples

                    Status = Get-AssessmentStatus `
                        $Times.Count $ExpectedSamples
                }

                # Detect gaps between consecutive samples.

                for ($i = 1; $i -lt $Times.Count; $i++) {

                    $GapSeconds = (
                        $Times[$i] - $Times[$i - 1]
                    ).TotalSeconds

                    if ($GapSeconds -gt (
                        $SampleIntervalSeconds * $GapTolerance
                    )) {

                        $GapResults += [pscustomobject]@{
                            ComputerName = $Server
                            Component = $ComponentName

                            PreviousSampleUtc = $Times[$i - 1]
                            NextSampleUtc = $Times[$i]

                            GapSeconds = [math]::Round(
                                $GapSeconds, 2
                            )
                        }
                    }
                }

                if ($ComponentName -eq 'Process') {
                    continue
                }

                # Include required metrics even when missing.

                foreach ($MetricName in $RequiredMetrics[
                    $ComponentName
                ]) {

                    $MetricRows = @(
                        $Rows |
                            Where-Object Metric -eq $MetricName
                    )

                    $Instances = @(
                        $MetricRows |
                            ForEach-Object { $_.Instance } |
                            Sort-Object -Unique
                    )

                    if ($Instances.Count -eq 0) {
                        $Instances = @('')
                    }

                    foreach ($InstanceName in $Instances) {

                        $InstanceRows = @(
                            $MetricRows |
                                Where-Object {
                                    $_.Instance -eq $InstanceName
                                }
                        )

                        $ValidRows = @(
                            $InstanceRows |
                                Where-Object {
                                    Test-AssessmentValue (
                                        Get-AssessmentProperty `
                                            $_ 'Value'
                                    )
                                }
                        )

                        $ValidTimes = @(
                            $ValidRows |
                                ForEach-Object {
                                    $_.TimestampUtc
                                } |
                                Sort-Object -Unique
                        )

                        $AllTimes = @(
                            $InstanceRows |
                                ForEach-Object {
                                    $_.TimestampUtc
                                } |
                                Sort-Object -Unique
                        )

                        $MetricResults += [pscustomobject]@{
                            ComputerName = $Server
                            Component = $ComponentName
                            Metric = $MetricName
                            Instance = $InstanceName

                            ExpectedSamples = $ExpectedSamples
                            ActualSamples = $ValidTimes.Count

                            ValidRecords = $ValidRows.Count

                            InvalidRecords = (
                                $InstanceRows.Count -
                                $ValidRows.Count
                            )

                            DuplicateRecords = (
                                $InstanceRows.Count -
                                $AllTimes.Count
                            )

                            MissingSamples = [math]::Max(
                                0,
                                $ExpectedSamples -
                                $ValidTimes.Count
                            )

                            CoveragePercent = Get-AssessmentPercent `
                                $ValidTimes.Count `
                                $ExpectedSamples

                            Status = Get-AssessmentStatus `
                                $ValidTimes.Count `
                                $ExpectedSamples
                        }
                    }
                }
            }

            # =========================================
            # 2. Process property completeness
            # =========================================

            $ProcessRows = @(
                $ServerRecords |
                    Where-Object Component -eq 'Process'
            )

            if ($IncludeProcesses) {

                foreach ($PropertyName in $ProcessProperties) {

                    $ValidCount = 0

                    foreach ($ProcessRow in $ProcessRows) {

                        $Value = Get-AssessmentProperty `
                            $ProcessRow $PropertyName

                        if (Test-AssessmentValue $Value) {
                            $ValidCount++
                        }
                    }

                    $ProcessResults += [pscustomobject]@{
                        ComputerName = $Server
                        Property = $PropertyName

                        ProcessRecords = $ProcessRows.Count
                        ValidRecords = $ValidCount

                        MissingRecords = (
                            $ProcessRows.Count -
                            $ValidCount
                        )

                        CoveragePercent = Get-AssessmentPercent `
                            $ValidCount `
                            $ProcessRows.Count

                        Status = Get-AssessmentStatus `
                            $ValidCount `
                            $ProcessRows.Count
                    }
                }
            }

            # =========================================
            # 3. Timestamp alignment
            # =========================================

            $SystemRows = @(
                $ServerRecords |
                    Where-Object Component -ne 'Process'
            )

            $SystemTimes = @(
                $SystemRows |
                    ForEach-Object { $_.TimestampUtc } |
                    Sort-Object -Unique
            )

            $ProcessTimes = @(
                $ProcessRows |
                    ForEach-Object { $_.TimestampUtc } |
                    Sort-Object -Unique
            )

            $CommonTimes = @(
                $ProcessTimes |
                    Where-Object { $_ -in $SystemTimes }
            )

            $AlignmentPercent = $null
            $AlignmentStatus = 'NotRequested'

            if ($IncludeProcesses) {

                $AlignmentPercent = Get-AssessmentPercent `
                    $CommonTimes.Count `
                    $ExpectedSamples

                $AlignmentStatus = Get-AssessmentStatus `
                    $CommonTimes.Count `
                    $ExpectedSamples

                if ($AlignmentStatus -eq 'Complete' -and
                    ($SystemTimes.Count -ne $CommonTimes.Count -or
                     $ProcessTimes.Count -ne $CommonTimes.Count)) {

                    $AlignmentStatus = 'PartialCoverage'
                }
            }

            # =========================================
            # 4. Overall collection assessment
            # =========================================

            $AllChecks = @(
                $ComponentResults
                $MetricResults
                $ProcessResults
            )

            $FailedChecks = @(
                $AllChecks |
                    Where-Object {
                        $_.Status -in @(
                            'NoData'
                            'InsufficientData'
                        )
                    }
            )

            $PartialChecks = @(
                $AllChecks |
                    Where-Object Status -eq 'PartialCoverage'
            )

            $DuplicateCount = [int](
                $MetricResults |
                    Measure-Object DuplicateRecords -Sum
            ).Sum

            $InvalidCount = [int](
                $MetricResults |
                    Measure-Object InvalidRecords -Sum
            ).Sum

            $ExcessSamples = @(
                $ComponentResults |
                    Where-Object {
                        $_.ActualSamples -gt $ExpectedSamples
                    }
            )

            $Reasons = @()

            $UsableSystemRows = @(
                $SystemRows |
                    Where-Object {
                        Test-AssessmentValue (
                            Get-AssessmentProperty $_ 'Value'
                        )
                    }
            )

            $UsableProcessRows = @(
                $ProcessRows |
                    Where-Object {

                        $Row = $_

                        @(
                            $ProcessProperties |
                                Where-Object {
                                    Test-AssessmentValue (
                                        Get-AssessmentProperty `
                                            $Row $_
                                    )
                                }
                        ).Count -gt 0
                    }
            )

            $OverallStatus = 'Complete'

            if (($UsableSystemRows.Count +
                 $UsableProcessRows.Count) -eq 0) {

                $OverallStatus = 'Failed'
                $Reasons += 'No usable performance data.'
            }
            elseif ($FailedChecks.Count -gt 0 -or
                $AlignmentStatus -in @(
                    'NoData','InsufficientData'
                )) {

                $OverallStatus = 'InsufficientData'

                $Reasons += (
                    'Required measurements are missing or ' +
                    'below minimum coverage.'
                )
            }
            elseif ($PartialChecks.Count -gt 0 -or
                $GapResults.Count -gt 0 -or
                $AlignmentStatus -eq 'PartialCoverage') {

                $OverallStatus = 'PartialCoverage'

                $Reasons += (
                    'Missing measurements, timestamps or ' +
                    'sampling gaps detected.'
                )
            }
            elseif ($CollectionWarnings.Count -gt 0 -or
                $DuplicateCount -gt 0 -or
                $InvalidCount -gt 0 -or
                $ExcessSamples.Count -gt 0) {

                $OverallStatus = 'CompleteWithWarnings'
            }

            if ($DuplicateCount -gt 0) {
                $Reasons += "Duplicate system records: $DuplicateCount"
            }

            if ($InvalidCount -gt 0) {
                $Reasons += "Invalid system records: $InvalidCount"
            }

            if ($ExcessSamples.Count -gt 0) {
                $Reasons += 'More samples than expected; check capture scope.'
            }

            if ($CollectionWarnings.Count -gt 0) {
                $Reasons += 'Capture-level warnings supplied.'
            }

            if ($OverallStatus -eq 'Complete') {
                $Reasons += 'All assessed coverage checks passed.'
            }

            $Colour = switch ($OverallStatus) {
                'Complete'             { 'Green' }
                'CompleteWithWarnings' { 'Yellow' }
                'Failed'               { 'Red' }
                default                { 'Yellow' }
            }

            Write-Host ''

            Write-Host (
                '{0,-32} {1}' -f
                $Server,
                $OverallStatus
            ) -ForegroundColor $Colour

            foreach ($Result in $ComponentResults) {

                Write-Host (
                    '  {0,-30} {1}/{2} samples ({3}%)' -f
                    $Result.Component,
                    $Result.ActualSamples,
                    $Result.ExpectedSamples,
                    $Result.CoveragePercent
                )
            }

            # =========================================
            # 5. Return structured assessment
            # =========================================

            [pscustomobject]@{

                PSTypeName = 'GCH.Performance.CollectionAssessment'

                ComputerName = $Server
                AssessmentStatus = $OverallStatus
                AssessedUtc = [datetime]::UtcNow

                ExpectedSamples = $ExpectedSamples
                SampleIntervalSeconds = $SampleIntervalSeconds

                MinimumCoveragePercent = (
                    $MinimumCoveragePercent
                )

                TotalRecords = $ServerRecords.Count
                SystemRecords = $SystemRows.Count
                ProcessRecords = $ProcessRows.Count

                ComponentCount = $ComponentResults.Count
                MetricCount = $MetricResults.Count

                FailedChecks = $FailedChecks.Count
                PartialChecks = $PartialChecks.Count

                DuplicateRecords = $DuplicateCount
                InvalidRecords = $InvalidCount
                SamplingGaps = $GapResults.Count

                SystemTimestamps = $SystemTimes.Count
                ProcessTimestamps = $ProcessTimes.Count
                MatchingTimestamps = $CommonTimes.Count

                TimestampAlignmentPercent = $AlignmentPercent
                TimestampAlignmentStatus = $AlignmentStatus

                WarningCount = $CollectionWarnings.Count

                AssessmentReasons = @($Reasons)

                Components = @($ComponentResults)
                Metrics = @($MetricResults)
                ProcessCompleteness = @($ProcessResults)
                GapDetails = @($GapResults)

                Warnings = @($CollectionWarnings)
            }
        }

        Write-Host ''
        Write-Host ('-' * 78) `
            -ForegroundColor DarkGray

        Write-Host ''
    }
}









function Find-GCHWindowsPerformanceThreshold {
    <#
    .SYNOPSIS
        Identifies sustained Windows performance threshold breaches.

    .DESCRIPTION
        Analyses previously collected Windows performance data.

        Supports CPU, memory, disk and process threshold rules,
        configurable severity, sustained durations and sampling
        gap detection.

        Returns findings as PowerShell objects.

    .EXAMPLE
        $WindowsPerformance |
            Find-GCHWindowsPerformanceThreshold

    .EXAMPLE
        $WindowsPerformance |
            Find-GCHWindowsPerformanceThreshold `
                -SustainedSeconds 30 `
                -SampleIntervalSeconds 5

    .EXAMPLE
        $WindowsPerformance |
            Find-GCHWindowsPerformanceThreshold `
                -ServerSpecification $Spec `
                -IncludeProcesses

    .EXAMPLE
        $WindowsPerformance |
            Find-GCHWindowsPerformanceThreshold `
                -CPUWarningPercent 70 `
                -CPUCriticalPercent 90
    #>

    [CmdletBinding()]
    param (
        [Parameter(ValueFromPipeline = $true)]
        [object[]]$InputObject,

        [object[]]$ServerSpecification,

        [ValidateRange(1,86400)]
        [int]$SustainedSeconds = 30,

        [ValidateRange(1,300)]
        [int]$SampleIntervalSeconds = 5,

        [ValidateRange(1.1,10)]
        [double]$GapTolerance = 1.5,

        [ValidateRange(0,100)]
        [double]$CPUWarningPercent = 80,

        [ValidateRange(0,100)]
        [double]$CPUCriticalPercent = 95,

        [ValidateRange(0,1000)]
        [double]$QueueWarningPerCPU = 1,

        [ValidateRange(0,1000)]
        [double]$QueueCriticalPerCPU = 2,

        [ValidateRange(0,100)]
        [double]$MemoryWarningPercent = 10,

        [ValidateRange(0,100)]
        [double]$MemoryCriticalPercent = 5,

        [double]$MemoryWarningMiB = 500,

        [double]$MemoryCriticalMiB = 200,

        [ValidateRange(0,100)]
        [double]$CommitWarningPercent = 90,

        [ValidateRange(0,100)]
        [double]$CommitCriticalPercent = 97,

        [double]$DiskWarningLatencyMs = 20,

        [double]$DiskCriticalLatencyMs = 50,

        [ValidateRange(0,100)]
        [double]$DiskFreeWarningPercent = 10,

        [ValidateRange(0,100)]
        [double]$DiskFreeCriticalPercent = 5,

        [ValidateRange(0,100)]
        [double]$ProcessCPUWarningPercent = 25,

        [ValidateRange(0,100)]
        [double]$ProcessCPUCriticalPercent = 50,

        [switch]$IncludeProcesses
    )

    begin {

        $Records = New-Object `
            'System.Collections.Generic.List[object]'

        $MaxGapSeconds = (
            $SampleIntervalSeconds * $GapTolerance
        )

        # -----------------------------------------
        # Validate threshold relationships
        # -----------------------------------------

        if (
            $CPUCriticalPercent -lt $CPUWarningPercent -or
            $QueueCriticalPerCPU -lt $QueueWarningPerCPU -or
            $CommitCriticalPercent -lt $CommitWarningPercent -or
            $DiskCriticalLatencyMs -lt $DiskWarningLatencyMs -or
            $ProcessCPUCriticalPercent -lt $ProcessCPUWarningPercent
        ) {
            throw 'High critical thresholds must be >= warning thresholds.'
        }

        if (
            $MemoryCriticalPercent -gt $MemoryWarningPercent -or
            $MemoryCriticalMiB -gt $MemoryWarningMiB -or
            $DiskFreeCriticalPercent -gt $DiskFreeWarningPercent
        ) {
            throw 'Low critical thresholds must be <= warning thresholds.'
        }

        if (
            $MemoryWarningMiB -lt 0 -or
            $MemoryCriticalMiB -lt 0 -or
            $DiskWarningLatencyMs -lt 0 -or
            $DiskCriticalLatencyMs -lt 0
        ) {
            throw 'Memory and latency thresholds cannot be negative.'
        }

        # -----------------------------------------
        # Internal helper functions
        # -----------------------------------------

        function Get-ThresholdComputerKey {

            param ([string]$Name)

            ($Name.Trim() -split '\.')[0].ToUpperInvariant()
        }

        function Get-ThresholdNumber {

            param ($Value)

            if ($null -eq $Value) {
                return $null
            }

            if ($Value -is [string] -and
                [string]::IsNullOrWhiteSpace($Value)) {

                return $null
            }

            try {

                $Number = [double]$Value

                if ([double]::IsNaN($Number) -or
                    [double]::IsInfinity($Number)) {

                    return $null
                }

                return $Number
            }
            catch {
                return $null
            }
        }

        function New-ThresholdFinding {

            param (
                [object[]]$Samples,
                $Rule,
                [string]$Computer,
                [string]$Instance,
                [datetime]$CaptureEnd,
                [string]$EndReason,
                [string]$ProcessName,
                $ProcessId,
                [string]$ServiceNames
            )

            if ($Samples.Count -lt 2) {
                return
            }

            $First = $Samples[0]
            $Last = $Samples[-1]

            # Use observed time between samples.
            # Do not assume additional unobserved coverage.

            $Duration = (
                $Last.TimestampUtc -
                $First.TimestampUtc
            ).TotalSeconds

            if ($Duration -lt $SustainedSeconds) {
                return
            }

            $Statistics = $Samples |
                Measure-Object Value `
                    -Minimum -Maximum -Average

            if ($Rule.Direction -eq 'High') {

                $Peak = $Statistics.Maximum

                $CriticalSamples = @(
                    $Samples |
                        Where-Object {
                            $_.Value -ge $Rule.Critical
                        }
                )
            }
            else {

                $Peak = $Statistics.Minimum

                $CriticalSamples = @(
                    $Samples |
                        Where-Object {
                            $_.Value -le $Rule.Critical
                        }
                )
            }

            $Severity = 'Warning'

            # Critical severity requires a sustained
            # critical breach, not just one critical spike.

            $CriticalStart = $null
            $CriticalPrevious = $null

            foreach ($Point in $Samples) {

                $IsCritical = if (
                    $Rule.Direction -eq 'High'
                ) {
                    $Point.Value -ge $Rule.Critical
                }
                else {
                    $Point.Value -le $Rule.Critical
                }

                if (-not $IsCritical) {

                    $CriticalStart = $null
                    $CriticalPrevious = $null
                    continue
                }

                if ($null -eq $CriticalStart) {

                    $CriticalStart = $Point.TimestampUtc
                }
                elseif ((
                    $Point.TimestampUtc -
                    $CriticalPrevious
                ).TotalSeconds -gt $MaxGapSeconds) {

                    $CriticalStart = $Point.TimestampUtc
                }

                $CriticalPrevious = $Point.TimestampUtc

                if ((
                    $Point.TimestampUtc -
                    $CriticalStart
                ).TotalSeconds -ge $SustainedSeconds) {

                    $Severity = 'Critical'
                    break
                }
            }

            $FindingStatus = 'UnknownAfterBreach'

            if ($EndReason -eq 'Recovered') {

                $FindingStatus = 'Recovered'
            }
            elseif (
                $EndReason -eq 'EndOfSeries' -and
                ($CaptureEnd -
                 $Last.TimestampUtc).TotalSeconds -le
                    $MaxGapSeconds
            ) {

                $FindingStatus = 'ActiveAtCaptureEnd'
            }

            [pscustomobject]@{

                PSTypeName = 'GCH.Performance.ThresholdFinding'

                ComputerName = $Computer
                Component = $Rule.Component
                Metric = $Rule.Metric
                CounterMetric = $Rule.CounterMetric
                Instance = $Instance

                ProcessName = $ProcessName
                ProcessId = $ProcessId
                ServiceNames = $ServiceNames

                Direction = $Rule.Direction
                Unit = $Rule.Unit

                WarningThreshold = $Rule.Warning
                CriticalThreshold = $Rule.Critical

                AverageValue = [math]::Round(
                    $Statistics.Average, 3
                )

                MinimumValue = [math]::Round(
                    $Statistics.Minimum, 3
                )

                MaximumValue = [math]::Round(
                    $Statistics.Maximum, 3
                )

                PeakValue = [math]::Round($Peak, 3)

                DurationSeconds = [math]::Round(
                    $Duration, 2
                )

                DurationMinutes = [math]::Round(
                    $Duration / 60, 2
                )

                RequiredDurationSeconds = $SustainedSeconds

                SampleCount = $Samples.Count
                CriticalSampleCount = $CriticalSamples.Count

                FirstSampleUtc = $First.TimestampUtc
                LastSampleUtc = $Last.TimestampUtc

                CaptureEndUtc = $CaptureEnd

                Severity = $Severity
                Status = $FindingStatus
                EndReason = $EndReason

                ThresholdBasis = $Rule.Basis
                Description = $Rule.Description
            }
        }

        function Find-ThresholdSeries {

            param (
                [object[]]$Series,
                $Rule,
                [string]$Computer,
                [string]$Instance,
                [datetime]$CaptureEnd,
                [string]$ProcessName,
                $ProcessId,
                [string]$ServiceNames
            )

            $Run = New-Object `
                'System.Collections.Generic.List[object]'

            $PreviousTime = $null

            # Group by timestamp to prevent duplicates
            # artificially increasing the breach duration.

            $TimeGroups = @(
                $Series |
                    Group-Object TimestampUtc |
                    Sort-Object {
                        $_.Group[0].TimestampUtc
                    }
            )

            foreach ($Group in $TimeGroups) {

                $Point = $Group.Group[0]

                $Time = [datetime]$Point.TimestampUtc

                $Value = Get-ThresholdNumber $Point.Value

                # Conflicting duplicate readings are ambiguous.

                if ($Group.Count -gt 1) {

                    $Values = @(
                        $Group.Group |
                            ForEach-Object {
                                Get-ThresholdNumber $_.Value
                            } |
                            Sort-Object -Unique
                    )

                    if ($Values.Count -ne 1 -or
                        @(
                            $Group.Group |
                                Where-Object {
                                    $null -eq (
                                        Get-ThresholdNumber $_.Value
                                    )
                                }
                        ).Count -gt 0) {

                        $Value = $null
                    }
                }

                # Missing time interval breaks continuity.

                if (
                    $null -ne $PreviousTime -and
                    ($Time - $PreviousTime).TotalSeconds -gt
                        $MaxGapSeconds
                ) {

                    if ($Run.Count -gt 0) {

                        New-ThresholdFinding `
                            -Samples ($Run.ToArray()) `
                            -Rule $Rule `
                            -Computer $Computer `
                            -Instance $Instance `
                            -CaptureEnd $CaptureEnd `
                            -EndReason 'SamplingGap' `
                            -ProcessName $ProcessName `
                            -ProcessId $ProcessId `
                            -ServiceNames $ServiceNames

                        $Run.Clear()
                    }
                }

                $PreviousTime = $Time

                # Invalid measurements break continuity.

                if ($null -eq $Value) {

                    if ($Run.Count -gt 0) {

                        New-ThresholdFinding `
                            -Samples ($Run.ToArray()) `
                            -Rule $Rule `
                            -Computer $Computer `
                            -Instance $Instance `
                            -CaptureEnd $CaptureEnd `
                            -EndReason 'InvalidSample' `
                            -ProcessName $ProcessName `
                            -ProcessId $ProcessId `
                            -ServiceNames $ServiceNames

                        $Run.Clear()
                    }

                    continue
                }

                $IsBreach = if (
                    $Rule.Direction -eq 'High'
                ) {
                    $Value -ge $Rule.Warning
                }
                else {
                    $Value -le $Rule.Warning
                }

                if ($IsBreach) {

                    [void]$Run.Add(
                        [pscustomobject]@{
                            TimestampUtc = $Time
                            Value = $Value
                        }
                    )
                }
                elseif ($Run.Count -gt 0) {

                    New-ThresholdFinding `
                        -Samples ($Run.ToArray()) `
                        -Rule $Rule `
                        -Computer $Computer `
                        -Instance $Instance `
                        -CaptureEnd $CaptureEnd `
                        -EndReason 'Recovered' `
                        -ProcessName $ProcessName `
                        -ProcessId $ProcessId `
                        -ServiceNames $ServiceNames

                    $Run.Clear()
                }
            }

            # Evaluate an outstanding breach at capture end.

            if ($Run.Count -gt 0) {

                New-ThresholdFinding `
                    -Samples ($Run.ToArray()) `
                    -Rule $Rule `
                    -Computer $Computer `
                    -Instance $Instance `
                    -CaptureEnd $CaptureEnd `
                    -EndReason 'EndOfSeries' `
                    -ProcessName $ProcessName `
                    -ProcessId $ProcessId `
                    -ServiceNames $ServiceNames
            }
        }
    }

    process {

        foreach ($Record in $InputObject) {

            if ($null -ne $Record -and
                $Record.ComputerName -and
                $Record.TimestampUtc -is [datetime] -and
                $Record.Component) {

                [void]$Records.Add($Record)
            }
        }
    }

    end {

        Write-Host ''

        Write-Host `
            'GCH Infrastructure | Windows Performance Thresholds' `
            -ForegroundColor Cyan

        Write-Host ('-' * 78) `
            -ForegroundColor DarkGray

        Write-Host (
            '{0,-32} {1:N0}' -f
            'Input records', $Records.Count
        )

        Write-Host (
            '{0,-32} {1} seconds' -f
            'Sustained duration', $SustainedSeconds
        )

        Write-Host (
            '{0,-32} {1} seconds' -f
            'Sampling interval', $SampleIntervalSeconds
        )

        Write-Host (
            '{0,-32} {1}' -f
            'Process thresholds', $IncludeProcesses.IsPresent
        )

        if ($Records.Count -eq 0) {

            Write-Warning 'No performance records supplied.'
            return
        }

        # -----------------------------------------
        # Build server specification lookup
        # -----------------------------------------

        $SpecMap = @{}

        foreach ($Specification in $ServerSpecification) {

            if ($Specification.ComputerName) {

                $Key = Get-ThresholdComputerKey `
                    $Specification.ComputerName

                $SpecMap[$Key] = $Specification
            }
        }

        $AllFindings = New-Object `
            'System.Collections.Generic.List[object]'

        $ServerGroups = @(
            $Records | Group-Object ComputerName
        )

        foreach ($ServerGroup in $ServerGroups) {

            $Computer = $ServerGroup.Name

            $ServerRows = @($ServerGroup.Group)

            $ServerKey = Get-ThresholdComputerKey $Computer

            $Specification = $SpecMap[$ServerKey]

            $CaptureEnd = (
                $ServerRows |
                    Sort-Object TimestampUtc |
                    Select-Object -Last 1
            ).TimestampUtc

            $LogicalCPU = 0
            $TotalMemoryMiB = 0

            # -----------------------------------------
            # Discover available system capacity
            # -----------------------------------------

            if ($Specification) {

                $LogicalCPU = [int](
                    $Specification.LogicalProcessors
                )

                if ($Specification.OSVisibleRAMGB -gt 0) {

                    $TotalMemoryMiB = (
                        $Specification.OSVisibleRAMGB * 1024
                    )
                }
            }

            if ($LogicalCPU -le 0) {

                $CPUInformation = @(
                    $ServerRows |
                        Where-Object {
                            $_.Component -eq 'Process' -and
                            $_.LogicalProcessors -gt 0
                        } |
                        Select-Object -ExpandProperty `
                            LogicalProcessors -Unique
                )

                if ($CPUInformation.Count -eq 1) {

                    $LogicalCPU = [int]$CPUInformation[0]
                }
            }

            Write-Host ''

            Write-Host $Computer -ForegroundColor Cyan

            if ($LogicalCPU -gt 0) {

                Write-Host (
                    '  Logical processors: {0}' -f
                    $LogicalCPU
                )
            }
            else {

                Write-Verbose (
                    "$Computer`: processor count unavailable."
                )
            }

            # -----------------------------------------
            # Build applicable threshold rules
            # -----------------------------------------

            $Rules = @(

                [pscustomobject]@{
                    Component = 'CPU'
                    Metric = 'CPUUsagePercent'
                    CounterMetric = '% processor time'
                    Direction = 'High'
                    Unit = '%'
                    Warning = $CPUWarningPercent
                    Critical = $CPUCriticalPercent
                    Basis = 'Total CPU utilisation'
                    Description = 'Sustained high CPU utilisation.'
                }

                [pscustomobject]@{
                    Component = 'Memory'
                    Metric = 'CommittedMemoryPercent'
                    CounterMetric = '% committed bytes in use'
                    Direction = 'High'
                    Unit = '%'
                    Warning = $CommitWarningPercent
                    Critical = $CommitCriticalPercent
                    Basis = 'System commit limit'
                    Description = 'Elevated committed memory utilisation.'
                }

                [pscustomobject]@{
                    Component = 'Disk'
                    Metric = 'DiskReadLatencyMs'
                    CounterMetric = 'avg. disk sec/read'
                    Direction = 'High'
                    Unit = 'ms'
                    Warning = $DiskWarningLatencyMs
                    Critical = $DiskCriticalLatencyMs
                    Basis = 'Logical disk read latency'
                    Description = 'Sustained elevated disk read latency.'
                }

                [pscustomobject]@{
                    Component = 'Disk'
                    Metric = 'DiskWriteLatencyMs'
                    CounterMetric = 'avg. disk sec/write'
                    Direction = 'High'
                    Unit = 'ms'
                    Warning = $DiskWarningLatencyMs
                    Critical = $DiskCriticalLatencyMs
                    Basis = 'Logical disk write latency'
                    Description = 'Sustained elevated disk write latency.'
                }

                [pscustomobject]@{
                    Component = 'Disk'
                    Metric = 'DiskFreePercent'
                    CounterMetric = '% free space'
                    Direction = 'Low'
                    Unit = '%'
                    Warning = $DiskFreeWarningPercent
                    Critical = $DiskFreeCriticalPercent
                    Basis = 'Individual volume capacity'
                    Description = 'Low available volume capacity.'
                }
            )

            # Processor queue threshold scales with CPU count.

            if ($LogicalCPU -gt 0) {

                $Rules += [pscustomobject]@{
                    Component = 'CPU'
                    Metric = 'ProcessorQueueLength'
                    CounterMetric = 'processor queue length'
                    Direction = 'High'
                    Unit = 'count'

                    Warning = (
                        $LogicalCPU * $QueueWarningPerCPU
                    )

                    Critical = (
                        $LogicalCPU * $QueueCriticalPerCPU
                    )

                    Basis = "$LogicalCPU logical processors"

                    Description = (
                        'Elevated processor scheduling queue.'
                    )
                }
            }
            else {

                Write-Warning (
                    "$Computer`: CPU queue rule skipped; " +
                    'logical processor count unavailable.'
                )
            }

            # Prefer percentage-based available memory rules
            # when server specifications are available.

            $AvailableWarning = $MemoryWarningMiB
            $AvailableCritical = $MemoryCriticalMiB

            $MemoryBasis = 'Absolute memory fallback'

            if ($TotalMemoryMiB -gt 0) {

                $AvailableWarning = [math]::Round(
                    $TotalMemoryMiB *
                    ($MemoryWarningPercent / 100), 2
                )

                $AvailableCritical = [math]::Round(
                    $TotalMemoryMiB *
                    ($MemoryCriticalPercent / 100), 2
                )

                $MemoryBasis = (
                    '{0}% warning / {1}% critical of OS-visible RAM' -f
                    $MemoryWarningPercent,
                    $MemoryCriticalPercent
                )
            }

            $Rules += [pscustomobject]@{
                Component = 'Memory'
                Metric = 'AvailableMemoryMiB'
                CounterMetric = 'available mbytes'
                Direction = 'Low'
                Unit = 'MiB'
                Warning = $AvailableWarning
                Critical = $AvailableCritical
                Basis = $MemoryBasis
                Description = 'Low available physical memory.'
            }

            $BeforeCount = $AllFindings.Count

            $EvaluatedSeries = 0
            $UnavailableRules = 0

            # -----------------------------------------
            # Evaluate system performance rules
            # -----------------------------------------

            foreach ($Rule in $Rules) {

                $RuleRows = @(
                    $ServerRows |
                        Where-Object {
                            $_.Component -eq $Rule.Component -and
                            $_.Metric -eq $Rule.CounterMetric
                        }
                )

                # Only use aggregate CPU utilisation.

                if ($Rule.Metric -eq 'CPUUsagePercent') {

                    $RuleRows = @(
                        $RuleRows |
                            Where-Object Instance -eq '_total'
                    )
                }

                # Avoid duplicate aggregate disk findings.
                # Evaluate individual volumes instead.

                if ($Rule.Component -eq 'Disk') {

                    $RuleRows = @(
                        $RuleRows |
                            Where-Object {
                                $_.Instance -ne '_total'
                            }
                    )
                }

                if ($RuleRows.Count -eq 0) {

                    $UnavailableRules++

                    Write-Verbose (
                        "$Computer`: no data for " +
                        $Rule.Metric
                    )

                    continue
                }

                $InstanceGroups = @(
                    $RuleRows |
                        Group-Object Instance
                )

                foreach ($InstanceGroup in $InstanceGroups) {

                    $EvaluatedSeries++

                    $Series = @(
                        $InstanceGroup.Group |
                            Select-Object TimestampUtc, Value
                    )

                    $Findings = @(
                        Find-ThresholdSeries `
                            -Series $Series `
                            -Rule $Rule `
                            -Computer $Computer `
                            -Instance $InstanceGroup.Name `
                            -CaptureEnd $CaptureEnd
                    )

                    foreach ($Finding in $Findings) {

                        [void]$AllFindings.Add($Finding)
                    }
                }
            }

            # -----------------------------------------
            # Optional process CPU threshold detection
            # -----------------------------------------

            if ($IncludeProcesses) {

                $ProcessRule = [pscustomobject]@{
                    Component = 'Process'
                    Metric = 'ProcessCPUPercent'
                    CounterMetric = 'CPUPercent'
                    Direction = 'High'
                    Unit = '%'
                    Warning = $ProcessCPUWarningPercent
                    Critical = $ProcessCPUCriticalPercent
                    Basis = 'Total Windows logical CPU capacity'
                    Description = 'Sustained high process CPU consumption.'
                }

                $ProcessRows = @(
                    $ServerRows |
                        Where-Object {
                            $_.Component -eq 'Process' -and
                            $_.ProcessId -gt 0
                        }
                )

                if ($ProcessRows.Count -eq 0) {

                    $UnavailableRules++
                }

                $ProcessGroups = @(
                    $ProcessRows |
                        Group-Object ProcessName, ProcessId
                )

                foreach ($ProcessGroup in $ProcessGroups) {

                    $EvaluatedSeries++

                    $LastProcess = $ProcessGroup.Group |
                        Sort-Object TimestampUtc |
                        Select-Object -Last 1

                    $Series = @(
                        $ProcessGroup.Group |
                            ForEach-Object {

                                [pscustomobject]@{
                                    TimestampUtc = $_.TimestampUtc
                                    Value = $_.CPUPercent
                                }
                            }
                    )

                    $Findings = @(
                        Find-ThresholdSeries `
                            -Series $Series `
                            -Rule $ProcessRule `
                            -Computer $Computer `
                            -Instance $LastProcess.Instance `
                            -CaptureEnd $CaptureEnd `
                            -ProcessName $LastProcess.ProcessName `
                            -ProcessId $LastProcess.ProcessId `
                            -ServiceNames $LastProcess.ServiceNames
                    )

                    foreach ($Finding in $Findings) {

                        [void]$AllFindings.Add($Finding)
                    }
                }
            }

            $ServerFindingCount = (
                $AllFindings.Count - $BeforeCount
            )

            Write-Host (
                '  Performance series evaluated: {0}' -f
                $EvaluatedSeries
            )

            Write-Host (
                '  Unavailable rules:             {0}' -f
                $UnavailableRules
            )

            $Colour = 'Green'

            if ($ServerFindingCount -gt 0 -or
                $UnavailableRules -gt 0) {

                $Colour = 'Yellow'
            }

            Write-Host (
                '  Sustained threshold findings:  {0}' -f
                $ServerFindingCount
            ) -ForegroundColor $Colour
        }

        Write-Host ''
        Write-Host ('-' * 78) -ForegroundColor DarkGray

        Write-Host (
            'Total sustained findings: {0}' -f
            $AllFindings.Count
        ) -ForegroundColor Cyan

        if ($AllFindings.Count -eq 0) {

            Write-Host (
                'No sustained threshold breaches detected ' +
                'in the assessed measurements.'
            ) -ForegroundColor Gray
        }

        Write-Host ''

        $AllFindings.ToArray() |
            Sort-Object `
                @{Expression={
                    if ($_.Severity -eq 'Critical') {
                        0
                    }
                    else {
                        1
                    }
                }},
                @{Expression='DurationSeconds';Descending=$true}
    }
}





function Get-GCHWindowsPerformanceDiagnosis {
    <#
    .SYNOPSIS
        Correlates Windows performance findings with supporting
        system, process, service and event log evidence.

    .DESCRIPTION
        Analyses previously collected Windows performance data
        and returns diagnostic hypotheses, supporting evidence,
        contributing processes and recommended investigations.

        Does not connect to servers or modify infrastructure.

    .EXAMPLE
        Get-GCHWindowsPerformanceDiagnosis `
            -Performance $WindowsPerformance `
            -Findings $Findings `
            -CollectionAssessment $Assessment

    .EXAMPLE
        Get-GCHWindowsPerformanceDiagnosis `
            -Performance $WindowsPerformance `
            -Findings $Findings `
            -CollectionAssessment $Assessment `
            -ServerSpecification $Spec `
            -Events $Events
    #>

    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [object[]]$Performance,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [object[]]$Findings,

        [object[]]$CollectionAssessment = @(),

        [object[]]$ServerSpecification = @(),

        [object[]]$Events = @(),

        [string[]]$ComputerName,

        [ValidateRange(1,100)]
        [int]$TopProcesses = 5,

        [ValidateRange(1,100)]
        [double]$MinimumCorrelationPercent = 80,

        [ValidateRange(0,100)]
        [double]$CPUContributorPercent = 10,

        [ValidateRange(0,100000)]
        [double]$PagingThreshold = 20,

        [ValidateRange(0,100000)]
        [double]$DiskQueueThreshold = 2,

        [ValidateRange(0,1000000)]
        [double]$LowIOPSThreshold = 100,

        [ValidateRange(0,60)]
        [int]$EventWindowMinutes = 2
    )

    # =============================================
    # Internal helper functions
    # =============================================

    function Get-DiagnosisProperty {

        param (
            $Record,
            [string]$Name
        )

        if ($null -eq $Record) {
            return $null
        }

        $Property = $Record.PSObject.Properties[$Name]

        if ($null -ne $Property) {
            return $Property.Value
        }

        return $null
    }

    function Get-DiagnosisComputerKey {

        param ([string]$Name)

        ($Name.Trim() -split '\.')[0].ToUpperInvariant()
    }

    function Get-DiagnosisNumber {

        param ($Value)

        if ($null -eq $Value) {
            return $null
        }

        if ($Value -is [string] -and
            [string]::IsNullOrWhiteSpace($Value)) {

            return $null
        }

        try {

            $Number = [double]$Value

            if ([double]::IsNaN($Number) -or
                [double]::IsInfinity($Number)) {

                return $null
            }

            return $Number
        }
        catch {
            return $null
        }
    }

    function Get-DiagnosisStatistics {

        param (
            [object[]]$Rows,
            [string]$Property = 'Value'
        )

        $Values = @(
            foreach ($Row in $Rows) {

                $Value = Get-DiagnosisNumber (
                    Get-DiagnosisProperty $Row $Property
                )

                if ($null -ne $Value) {
                    $Value
                }
            }
        )

        if ($Values.Count -eq 0) {

            return [pscustomobject]@{
                Samples = 0
                Average = $null
                Minimum = $null
                Maximum = $null
            }
        }

        $Stats = $Values |
            Measure-Object -Average -Minimum -Maximum

        [pscustomobject]@{
            Samples = $Values.Count
            Average = [math]::Round($Stats.Average, 3)
            Minimum = [math]::Round($Stats.Minimum, 3)
            Maximum = [math]::Round($Stats.Maximum, 3)
        }
    }

    function Get-DiagnosisMetric {

        param (
            [object[]]$Rows,
            [string]$Component,
            [string]$Metric,
            [string]$Instance
        )

        $Selected = @(
            $Rows |
                Where-Object {
                    $_.Component -eq $Component -and
                    $_.Metric -eq $Metric
                }
        )

        if ($PSBoundParameters.ContainsKey('Instance')) {

            $Selected = @(
                $Selected |
                    Where-Object Instance -eq $Instance
            )
        }

        $Selected
    }

    function Get-DiagnosisSeriesEvidence {

        param (
            [object[]]$Rows,
            [datetime[]]$ReferenceTimes,
            [string]$Property = 'Value'
        )

        $ValidRows = @(
            $Rows |
                Where-Object {

                    $null -ne (
                        Get-DiagnosisNumber (
                            Get-DiagnosisProperty $_ $Property
                        )
                    )
                }
        )

        $ValuesByTime = @(
            foreach ($Group in (
                $ValidRows | Group-Object TimestampUtc
            )) {

                $Values = @(
                    $Group.Group |
                        ForEach-Object {

                            Get-DiagnosisNumber (
                                Get-DiagnosisProperty $_ $Property
                            )
                        } |
                        Sort-Object -Unique
                )

                # Conflicting duplicate values are ambiguous.

                if ($Values.Count -eq 1) {

                    [pscustomobject]@{
                        TimestampUtc = $Group.Group[0].TimestampUtc
                        Value = $Values[0]
                    }
                }
            }
        )

        $MatchedRows = @(
            $ValuesByTime |
                Where-Object {
                    $_.TimestampUtc -in $ReferenceTimes
                }
        )

        $Coverage = 0

        if ($ReferenceTimes.Count -gt 0) {

            $Coverage = [math]::Round(
                ($MatchedRows.Count /
                 [double]$ReferenceTimes.Count) * 100, 2
            )
        }

        $Stats = Get-DiagnosisStatistics $MatchedRows

        [pscustomobject]@{
            Samples = $Stats.Samples
            Average = $Stats.Average
            Minimum = $Stats.Minimum
            Maximum = $Stats.Maximum
            CoveragePercent = $Coverage

            Usable = (
                $ReferenceTimes.Count -gt 0 -and
                $Stats.Samples -gt 0 -and
                $Coverage -ge $MinimumCorrelationPercent
            )
        }
    }

    function Get-DiagnosisProcessCandidates {

        param (
            [object[]]$Rows,
            [datetime[]]$ReferenceTimes,
            [string]$RankBy
        )

        $ProcessGroups = @(
            $Rows |
                Where-Object {
                    $_.Component -eq 'Process' -and
                    $_.ProcessId -gt 0 -and
                    $_.TimestampUtc -in $ReferenceTimes
                } |
                Group-Object ProcessName, ProcessId
        )

        $Candidates = @(
            foreach ($Group in $ProcessGroups) {

                $Last = $Group.Group |
                    Sort-Object TimestampUtc |
                    Select-Object -Last 1

                $CPU = Get-DiagnosisSeriesEvidence `
                    -Rows $Group.Group `
                    -ReferenceTimes $ReferenceTimes `
                    -Property CPUPercent

                $Private = Get-DiagnosisSeriesEvidence `
                    -Rows $Group.Group `
                    -ReferenceTimes $ReferenceTimes `
                    -Property PrivateBytesMiB

                $Working = Get-DiagnosisSeriesEvidence `
                    -Rows $Group.Group `
                    -ReferenceTimes $ReferenceTimes `
                    -Property WorkingSetMiB

                $Read = Get-DiagnosisSeriesEvidence `
                    -Rows $Group.Group `
                    -ReferenceTimes $ReferenceTimes `
                    -Property IOReadMiBPerSec

                $Write = Get-DiagnosisSeriesEvidence `
                    -Rows $Group.Group `
                    -ReferenceTimes $ReferenceTimes `
                    -Property IOWriteMiBPerSec

                $TotalIORows = @(
                    foreach ($Row in $Group.Group) {

                        $R = Get-DiagnosisNumber `
                            $Row.IOReadMiBPerSec

                        $W = Get-DiagnosisNumber `
                            $Row.IOWriteMiBPerSec

                        if ($null -ne $R -and
                            $null -ne $W) {

                            [pscustomobject]@{
                                TimestampUtc = $Row.TimestampUtc
                                Value = $R + $W
                            }
                        }
                    }
                )

                $IO = Get-DiagnosisSeriesEvidence `
                    -Rows $TotalIORows `
                    -ReferenceTimes $ReferenceTimes

                $Rank = switch ($RankBy) {

                    'CPU' {
                        $CPU.Average
                    }

                    'Memory' {
                        $Private.Maximum
                    }

                    'Read' {
                        $Read.Average
                    }

                    'Write' {
                        $Write.Average
                    }

                    'IO' {
                        $IO.Average
                    }
                }

                $RankCoverage = switch ($RankBy) {

                    'CPU'    { $CPU.CoveragePercent }
                    'Memory' { $Private.CoveragePercent }
                    'Read'   { $Read.CoveragePercent }
                    'Write'  { $Write.CoveragePercent }
                    'IO'     { $IO.CoveragePercent }
                }

                if ($null -eq $Rank) {
                    continue
                }

                [pscustomobject]@{

                    ComputerName = $Last.ComputerName
                    ProcessName = $Last.ProcessName
                    ProcessId = $Last.ProcessId

                    ServiceNames = $Last.ServiceNames

                    ServiceMapTimestampUtc = (
                        Get-DiagnosisProperty `
                            $Last 'ServiceMapTimestampUtc'
                    )

                    AverageCPUPercent = $CPU.Average
                    PeakCPUPercent = $CPU.Maximum

                    AveragePrivateMiB = $Private.Average
                    PeakPrivateMiB = $Private.Maximum

                    PeakWorkingSetMiB = $Working.Maximum

                    AverageReadMiBPerSec = $Read.Average
                    PeakReadMiBPerSec = $Read.Maximum

                    AverageWriteMiBPerSec = $Write.Average
                    PeakWriteMiBPerSec = $Write.Maximum

                    AverageIOMiBPerSec = $IO.Average

                    CPUCoveragePercent = $CPU.CoveragePercent
                    MemoryCoveragePercent = $Private.CoveragePercent
                    ReadCoveragePercent = $Read.CoveragePercent
                    WriteCoveragePercent = $Write.CoveragePercent

                    RankingCoveragePercent = $RankCoverage

                    SufficientCoverage = (
                        $RankCoverage -ge
                        $MinimumCorrelationPercent
                    )

                    RankValue = $Rank
                    RankBy = $RankBy
                }
            }
        )

        $Candidates |
            Sort-Object `
                @{Expression='SufficientCoverage';Descending=$true},
                @{Expression='RankValue';Descending=$true} |
            Select-Object -First $TopProcesses
    }

    # =============================================
    # Main diagnostic workflow
    # =============================================

    Write-Host ''

    Write-Host `
        'GCH Infrastructure | Windows Performance Diagnosis' `
        -ForegroundColor Cyan

    Write-Host ('-' * 78) -ForegroundColor DarkGray

    Write-Host (
        '{0,-32} {1:N0}' -f
        'Performance records', $Performance.Count
    )

    Write-Host (
        '{0,-32} {1}' -f
        'Threshold findings', $Findings.Count
    )

    Write-Host (
        '{0,-32} {1}%' -f
        'Minimum correlation coverage',
        $MinimumCorrelationPercent
    )

    $Timer = [System.Diagnostics.Stopwatch]::StartNew()

    $ServerNames = @(
        if ($ComputerName) {
            $ComputerName
        }
        else {

            $Performance |
                ForEach-Object { $_.ComputerName }

            $Findings |
                ForEach-Object { $_.ComputerName }

            $CollectionAssessment |
                ForEach-Object { $_.ComputerName }
        }
    )

    $ServerNames = @(
        $ServerNames |
            Where-Object { $_ } |
            Sort-Object -Unique
    )

    $ProcessedServers = @{}

    $Results = New-Object `
        'System.Collections.Generic.List[object]'

    foreach ($Server in $ServerNames) {

        $ServerKey = Get-DiagnosisComputerKey $Server

        if ($ProcessedServers.ContainsKey($ServerKey)) {
            continue
        }

        $ProcessedServers[$ServerKey] = $true

        $ServerRows = @(
            $Performance |
                Where-Object {
                    (Get-DiagnosisComputerKey `
                        $_.ComputerName) -eq $ServerKey
                }
        )

        $ServerFindings = @(
            $Findings |
                Where-Object {
                    (Get-DiagnosisComputerKey `
                        $_.ComputerName) -eq $ServerKey
                }
        )

        $Quality = $CollectionAssessment |
            Where-Object {
                (Get-DiagnosisComputerKey `
                    $_.ComputerName) -eq $ServerKey
            } |
            Select-Object -First 1

        $Spec = $ServerSpecification |
            Where-Object {
                (Get-DiagnosisComputerKey `
                    $_.ComputerName) -eq $ServerKey
            } |
            Select-Object -First 1

        $ServerEvents = @(
            $Events |
                Where-Object {
                    (Get-DiagnosisComputerKey `
                        $_.ComputerName) -eq $ServerKey
                }
        )

        $QualityStatus = 'NotAssessed'

        if ($Quality) {
            $QualityStatus = $Quality.AssessmentStatus
        }

        $LogicalCPU = Get-DiagnosisNumber (
            Get-DiagnosisProperty $Spec 'LogicalProcessors'
        )

        if ($null -eq $LogicalCPU -or $LogicalCPU -le 0) {

            $CPUCounts = @(
                $ServerRows |
                    Where-Object Component -eq 'Process' |
                    ForEach-Object {
                        Get-DiagnosisProperty `
                            $_ 'LogicalProcessors'
                    } |
                    Where-Object { $_ -gt 0 } |
                    Sort-Object -Unique
            )

            if ($CPUCounts.Count -eq 1) {
                $LogicalCPU = $CPUCounts[0]
            }
        }

        Write-Host ''
        Write-Host $Server -ForegroundColor Cyan

        Write-Host (
            '  Collection quality: {0}' -f $QualityStatus
        )

        Write-Host (
            '  Threshold findings: {0}' -f
            $ServerFindings.Count
        )

        # =========================================
        # Servers without threshold findings
        # =========================================

        if ($ServerFindings.Count -eq 0) {

            $Diagnosis = 'NoSustainedFindings'
            $Severity = 'Information'

            $Recommendation = (
                'No sustained breaches were supplied. ' +
                'Review short spikes and application symptoms.'
            )

            if ($QualityStatus -notin @(
                'Complete','CompleteWithWarnings'
            )) {

                $Diagnosis = 'InsufficientEvidence'
                $Severity = 'Unknown'

                $Recommendation = (
                    'Validate collection coverage before ' +
                    'drawing conclusions about performance.'
                )
            }

            [void]$Results.Add(
                [pscustomobject]@{

                    PSTypeName = 'GCH.Performance.Diagnosis'

                    ComputerName = $Server
                    Diagnosis = $Diagnosis
                    Component = 'Overall'
                    Metric = $null
                    Instance = $null
                    Severity = $Severity
                    FindingStatus = 'NoFindings'
                    CollectionStatus = $QualityStatus
                    EvidenceStrength = 'NotApplicable'

                    Summary = $Recommendation
                    FirstSampleUtc = $null
                    LastSampleUtc = $null
                    DurationSeconds = $null

                    SupportingEvidence = @()
                    ContributingProcesses = @()
                    RelatedFindings = @()
                    RelatedEvents = @()

                    Recommendations = @($Recommendation)

                    Limitations = @(
                        'No findings does not establish server health.'
                    )
                }
            )

            continue
        }

        # =========================================
        # Diagnose individual threshold findings
        # =========================================

        foreach ($Finding in $ServerFindings) {

            $Start = [datetime]$Finding.FirstSampleUtc
            $Finish = [datetime]$Finding.LastSampleUtc

            $Window = @(
                $ServerRows |
                    Where-Object {
                        $_.TimestampUtc -ge $Start -and
                        $_.TimestampUtc -le $Finish
                    }
            )

            $PrimaryRows = @(
                if ($Finding.Component -eq 'Process') {

                    $Window |
                        Where-Object {
                            $_.Component -eq 'Process' -and
                            $_.ProcessId -eq $Finding.ProcessId -and
                            $_.ProcessName -eq $Finding.ProcessName
                        }
                }
                else {

                    $Window |
                        Where-Object {
                            $_.Component -eq $Finding.Component -and
                            $_.Metric -eq $Finding.CounterMetric -and
                            $_.Instance -eq $Finding.Instance
                        }
                }
            )

            $ReferenceTimes = @(
                $PrimaryRows.TimestampUtc |
                    Where-Object { $_ } |
                    Sort-Object -Unique
            )

            $Evidence = @()
            $Recommendations = @()
            $Limitations = @()
            $Candidates = @()

            $Diagnosis = 'ThresholdBreach'
            $Summary = $Finding.Description
            $EvidenceStrength = 'Limited'

            $PrimaryProperty = 'Value'

            if ($Finding.Component -eq 'Process') {
                $PrimaryProperty = 'CPUPercent'
            }

            $Primary = Get-DiagnosisSeriesEvidence `
                -Rows $PrimaryRows `
                -ReferenceTimes $ReferenceTimes `
                -Property $PrimaryProperty

            $Expected = Get-DiagnosisNumber `
                $Finding.SampleCount

            $PrimaryCoverage = 0

            if ($Expected -gt 0) {

                $PrimaryCoverage = [math]::Round(
                    [math]::Min(
                        100,
                        ($Primary.Samples / $Expected) * 100
                    ), 2
                )
            }

            $Evidence += [pscustomobject]@{
                Metric = $Finding.Metric
                Average = $Primary.Average
                Peak = $Finding.PeakValue
                Unit = $Finding.Unit
                CoveragePercent = $PrimaryCoverage
            }

            $PrimaryVerified = (
                $Primary.Samples -gt 0 -and
                $PrimaryCoverage -ge
                    $MinimumCorrelationPercent
            )

            if ($PrimaryVerified) {
                $EvidenceStrength = 'Moderate'
            }
            else {

                $Limitations += (
                    'Original finding could not be fully ' +
                    'verified against supplied raw measurements.'
                )
            }

            # Find overlapping threshold findings.

            $Related = @(
                $ServerFindings |
                    Where-Object {
                        -not [object]::ReferenceEquals(
                            $_, $Finding
                        ) -and

                        $_.FirstSampleUtc -le $Finish -and
                        $_.LastSampleUtc -ge $Start
                    }
            )

            # =====================================
            # CPU diagnosis
            # =====================================

            if ($Finding.Metric -in @(
                'CPUUsagePercent',
                'ProcessorQueueLength'
            )) {

                $CPURows = @(
                    Get-DiagnosisMetric `
                        -Rows $Window `
                        -Component CPU `
                        -Metric '% processor time' `
                        -Instance '_total'
                )

                $QueueRows = @(
                    Get-DiagnosisMetric `
                        -Rows $Window `
                        -Component CPU `
                        -Metric 'processor queue length'
                )

                $CPU = Get-DiagnosisSeriesEvidence `
                    $CPURows $ReferenceTimes

                $Queue = Get-DiagnosisSeriesEvidence `
                    $QueueRows $ReferenceTimes

                $Candidates = @(
                    Get-DiagnosisProcessCandidates `
                        -Rows $Window `
                        -ReferenceTimes $ReferenceTimes `
                        -RankBy CPU
                )

                $Evidence += [pscustomobject]@{
                    Metric = 'SystemCPUPercent'
                    Average = $CPU.Average
                    Peak = $CPU.Maximum
                    Unit = '%'
                    CoveragePercent = $CPU.CoveragePercent
                }

                $Evidence += [pscustomobject]@{
                    Metric = 'ProcessorQueueLength'
                    Average = $Queue.Average
                    Peak = $Queue.Maximum
                    Unit = 'count'
                    CoveragePercent = $Queue.CoveragePercent
                }

                $Diagnosis = 'ElevatedCPUActivity'

                $Summary = (
                    'Elevated CPU activity or processor ' +
                    'queue pressure was detected.'
                )

                $Dominant = $Candidates |
                    Where-Object {
                        $_.SufficientCoverage -and
                        $_.AverageCPUPercent -ge
                            $CPUContributorPercent
                    } |
                    Select-Object -First 1

                $CPUOverlap = @(
                    $Related |
                        Where-Object {
                            $_.Metric -eq 'CPUUsagePercent'
                        }
                )

                $QueueOverlap = @(
                    $Related |
                        Where-Object {
                            $_.Metric -eq 'ProcessorQueueLength'
                        }
                )

                if ($Finding.Metric -eq 'CPUUsagePercent' -and
                    $QueueOverlap.Count -gt 0 -and
                    $Queue.Usable -and
                    $LogicalCPU -gt 0 -and
                    $Queue.Average -ge $LogicalCPU) {

                    $Diagnosis = 'PossibleCPUSaturation'

                    $Summary = (
                        'Sustained high CPU utilisation ' +
                        'overlaps elevated processor queue pressure.'
                    )

                    if ($PrimaryVerified) {
                        $EvidenceStrength = 'Strong'
                    }
                }
                elseif (
                    $Finding.Metric -eq 'ProcessorQueueLength' -and
                    $CPUOverlap.Count -gt 0 -and
                    $CPU.Usable -and
                    $CPU.Average -ge 80
                ) {

                    $Diagnosis = 'PossibleCPUSaturation'

                    $Summary = (
                        'Processor queue pressure overlaps ' +
                        'sustained high CPU utilisation.'
                    )

                    if ($PrimaryVerified) {
                        $EvidenceStrength = 'Strong'
                    }
                }

                if ($Dominant) {

                    $Summary += (
                        ' {0} (PID {1}) averaged {2}% CPU ' +
                        'during the finding window.' -f
                        $Dominant.ProcessName,
                        $Dominant.ProcessId,
                        $Dominant.AverageCPUPercent
                    )

                    $Recommendations += (
                        "Investigate process $($Dominant.ProcessName) " +
                        "PID $($Dominant.ProcessId) and associated services."
                    )
                }
                elseif ($Candidates.Count -gt 0) {

                    $Recommendations += (
                        'Review distributed CPU consumption ' +
                        'across the ranked processes.'
                    )
                }
                else {

                    $Limitations += (
                        'No usable process CPU candidates ' +
                        'were available during this finding.'
                    )
                }

                $Recommendations += (
                    'Review application workload, processor ' +
                    'queues and available CPU capacity.'
                )

                $Recommendations += (
                    'For virtual servers, compare VMware CPU ' +
                    'Ready and host utilisation in the same window.'
                )
            }

            # =====================================
            # Memory diagnosis
            # =====================================

            elseif ($Finding.Metric -in @(
                'AvailableMemoryMiB',
                'CommittedMemoryPercent'
            )) {

                $PagingRows = @(
                    Get-DiagnosisMetric `
                        -Rows $Window `
                        -Component Memory `
                        -Metric 'pages/sec'
                )

                $Paging = Get-DiagnosisSeriesEvidence `
                    $PagingRows $ReferenceTimes

                $Candidates = @(
                    Get-DiagnosisProcessCandidates `
                        -Rows $Window `
                        -ReferenceTimes $ReferenceTimes `
                        -RankBy Memory
                )

                $Evidence += [pscustomobject]@{
                    Metric = 'PagesPerSecond'
                    Average = $Paging.Average
                    Peak = $Paging.Maximum
                    Unit = '/sec'
                    CoveragePercent = $Paging.CoveragePercent
                }

                $Diagnosis = 'MemoryCapacityPressure'

                $Summary = (
                    'Available memory or committed memory ' +
                    'exceeded its configured investigation threshold.'
                )

                if ($Finding.Metric -eq 'AvailableMemoryMiB' -and
                    $Paging.Usable -and
                    $Paging.Average -ge $PagingThreshold) {

                    $Diagnosis = 'PossiblePhysicalMemoryPressure'

                    $Summary = (
                        'Low available physical memory overlaps ' +
                        'elevated paging activity.'
                    )

                    if ($PrimaryVerified) {
                        $EvidenceStrength = 'Strong'
                    }
                }
                elseif ($Finding.Metric -eq 'CommittedMemoryPercent') {

                    $Diagnosis = 'ElevatedCommitUtilisation'
                }

                if ($Candidates.Count -gt 0) {

                    $Largest = $Candidates[0]

                    $Summary += (
                        ' Largest ranked private-memory consumer: ' +
                        '{0} ({1} MiB peak).' -f
                        $Largest.ProcessName,
                        $Largest.PeakPrivateMiB
                    )
                }

                $Recommendations += (
                    'Review available physical memory, commit ' +
                    'limit, paging and application memory settings.'
                )

                $Recommendations += (
                    'Track private memory, handle counts and ' +
                    'process growth across a longer capture.'
                )

                $Limitations += (
                    'High private memory consumption alone does ' +
                    'not establish a memory leak.'
                )
            }

            # =====================================
            # Storage latency diagnosis
            # =====================================

            elseif ($Finding.Metric -in @(
                'DiskReadLatencyMs',
                'DiskWriteLatencyMs'
            )) {

                $QueueRows = @(
                    Get-DiagnosisMetric `
                        -Rows $Window `
                        -Component Disk `
                        -Metric 'current disk queue length' `
                        -Instance $Finding.Instance
                )

                $IOPSRows = @(
                    Get-DiagnosisMetric `
                        -Rows $Window `
                        -Component Disk `
                        -Metric 'disk transfers/sec' `
                        -Instance $Finding.Instance
                )

                $Queue = Get-DiagnosisSeriesEvidence `
                    $QueueRows $ReferenceTimes

                $IOPS = Get-DiagnosisSeriesEvidence `
                    $IOPSRows $ReferenceTimes

                $RankBy = 'Read'

                if ($Finding.Metric -eq 'DiskWriteLatencyMs') {
                    $RankBy = 'Write'
                }

                $Candidates = @(
                    Get-DiagnosisProcessCandidates `
                        -Rows $Window `
                        -ReferenceTimes $ReferenceTimes `
                        -RankBy $RankBy
                )

                $Evidence += [pscustomobject]@{
                    Metric = 'DiskQueueLength'
                    Average = $Queue.Average
                    Peak = $Queue.Maximum
                    Unit = 'count'
                    CoveragePercent = $Queue.CoveragePercent
                }

                $Evidence += [pscustomobject]@{
                    Metric = 'DiskIOPS'
                    Average = $IOPS.Average
                    Peak = $IOPS.Maximum
                    Unit = 'IOPS'
                    CoveragePercent = $IOPS.CoveragePercent
                }

                $Diagnosis = 'ElevatedStorageLatency'

                $Summary = (
                    'Sustained storage latency detected on ' +
                    "volume $($Finding.Instance)."
                )

                if ($Queue.Usable -and
                    $Queue.Average -ge $DiskQueueThreshold) {

                    $Diagnosis = 'PossibleStorageContention'

                    $Summary += (
                        ' Elevated disk queue length ' +
                        'was also observed.'
                    )

                    if ($PrimaryVerified) {
                        $EvidenceStrength = 'Strong'
                    }
                }
                elseif ($IOPS.Usable -and
                    $IOPS.Average -le $LowIOPSThreshold) {

                    $Diagnosis = 'LatencyAtLowIOPS'

                    $Summary += (
                        ' Latency occurred despite relatively ' +
                        'low observed IOPS.'
                    )
                }

                $Recommendations += (
                    'Compare affected volume latency, queue ' +
                    'length, throughput and storage capacity.'
                )

                $Recommendations += (
                    'Review ranked process I/O and application ' +
                    'activity during the affected window.'
                )

                $Recommendations += (
                    'Check storage backend, datastore or vSAN ' +
                    'performance and other affected workloads.'
                )

                $Limitations += (
                    'Process I/O includes file, network and ' +
                    'device activity. It is not mapped to ' +
                    'the affected disk volume.'
                )
            }

            # =====================================
            # Storage capacity diagnosis
            # =====================================

            elseif ($Finding.Metric -eq 'DiskFreePercent') {

                $Diagnosis = 'VolumeCapacityRisk'

                $Summary = (
                    'Volume {0} averaged {1}% free space ' +
                    'during the finding window.' -f
                    $Finding.Instance,
                    $Finding.AverageValue
                )

                $Recommendations += (
                    'Review volume capacity, application logs, ' +
                    'database growth and retention requirements.'
                )

                $Recommendations += (
                    'Measure capacity growth over time before ' +
                    'estimating exhaustion dates.'
                )
            }

            # =====================================
            # Individual process CPU diagnosis
            # =====================================

            elseif ($Finding.Metric -eq 'ProcessCPUPercent') {

                $CPURows = @(
                    Get-DiagnosisMetric `
                        -Rows $Window `
                        -Component CPU `
                        -Metric '% processor time' `
                        -Instance '_total'
                )

                $CPU = Get-DiagnosisSeriesEvidence `
                    $CPURows $ReferenceTimes

                $Candidates = @(
                    Get-DiagnosisProcessCandidates `
                        -Rows $PrimaryRows `
                        -ReferenceTimes $ReferenceTimes `
                        -RankBy CPU
                )

                $Evidence += [pscustomobject]@{
                    Metric = 'SystemCPUPercent'
                    Average = $CPU.Average
                    Peak = $CPU.Maximum
                    Unit = '%'
                    CoveragePercent = $CPU.CoveragePercent
                }

                $Diagnosis = 'ElevatedProcessCPU'

                $Summary = (
                    '{0} (PID {1}) exceeded the configured ' +
                    'process CPU threshold.' -f
                    $Finding.ProcessName,
                    $Finding.ProcessId
                )

                if ($CPU.Usable -and
                    $CPU.Maximum -lt 80) {

                    $Diagnosis = 'BusyProcessWithoutCPUSaturation'

                    $Summary += (
                        ' System CPU remained below the ' +
                        'diagnostic reference of 80%.'
                    )
                }

                $Recommendations += (
                    'Review process workload and associated ' +
                    'services before treating consumption as a fault.'
                )
            }

            # =====================================
            # Correlate nearby Windows events
            # =====================================

            $RelatedEvents = @(
                $ServerEvents |
                    Where-Object {
                        $_.TimestampUtc -ge
                            $Start.AddMinutes(-$EventWindowMinutes) -and

                        $_.TimestampUtc -le
                            $Finish.AddMinutes($EventWindowMinutes)
                    } |
                    Sort-Object TimestampUtc
            )

            if ($RelatedEvents.Count -gt 0) {

                $Recommendations += (
                    'Review Windows events occurring around ' +
                    'the performance finding.'
                )
            }

            # =====================================
            # Evidence quality safeguards
            # =====================================

            if ($QualityStatus -notin @(
                'Complete','CompleteWithWarnings'
            )) {

                $Limitations += (
                    "Collection quality: $QualityStatus. " +
                    'Interpret the available evidence cautiously.'
                )

                $EvidenceStrength = 'Limited'
            }

            if (-not $PrimaryVerified) {
                $EvidenceStrength = 'Limited'
            }

            $Limitations += (
                'Temporal association does not establish causation.'
            )

            if ($Candidates.Count -gt 0) {

                $Limitations += (
                    'Process identity uses name and PID. ' +
                    'Service mappings represent a collection snapshot.'
                )
            }

            # =====================================
            # Return diagnostic result
            # =====================================

            $Result = [pscustomobject]@{

                PSTypeName = 'GCH.Performance.Diagnosis'

                ComputerName = $Server

                Diagnosis = $Diagnosis

                Component = $Finding.Component
                Metric = $Finding.Metric
                Instance = $Finding.Instance

                Severity = $Finding.Severity
                FindingStatus = $Finding.Status

                CollectionStatus = $QualityStatus
                EvidenceStrength = $EvidenceStrength

                PrimaryCoveragePercent = $PrimaryCoverage

                Summary = $Summary

                FirstSampleUtc = $Start
                LastSampleUtc = $Finish

                DurationSeconds = $Finding.DurationSeconds

                AverageValue = $Finding.AverageValue
                PeakValue = $Finding.PeakValue
                Unit = $Finding.Unit

                LogicalProcessors = $LogicalCPU

                SupportingEvidence = @($Evidence)

                ContributingProcessCount = $Candidates.Count

                ContributingProcesses = @($Candidates)

                RelatedFindingCount = $Related.Count
                RelatedFindings = @($Related)

                RelatedEventCount = $RelatedEvents.Count
                RelatedEvents = @($RelatedEvents)

                Recommendations = @(
                    $Recommendations | Select-Object -Unique
                )

                Limitations = @(
                    $Limitations | Select-Object -Unique
                )
            }

            [void]$Results.Add($Result)

            Write-Host (
                '  [{0}] {1}' -f
                $Result.Severity,
                $Result.Diagnosis
            ) -ForegroundColor Yellow
        }
    }

    $Timer.Stop()

    Write-Host ''
    Write-Host ('-' * 78) -ForegroundColor DarkGray

    Write-Host (
        '{0,-32} {1}' -f
        'Diagnostic results', $Results.Count
    )

    Write-Host (
        '{0,-32} {1:N2} seconds' -f
        'Execution time',
        $Timer.Elapsed.TotalSeconds
    )

    Write-Host ''

    $Results.ToArray()
}




function Invoke-GCHWindowsPerformanceMonitor {
    <#
    .SYNOPSIS
        Executes a complete Windows performance investigation.

    .DESCRIPTION
        Orchestrates server specification collection, Windows
        performance sampling, collection quality assessment,
        statistical summaries, sustained threshold detection,
        event collection and diagnostic correlation.

        Supports physical and virtual Windows computers.

        Does not require VMware PowerCLI or external modules.

        Returns a structured investigation result. Use -Open or
        -ReportPath to generate an HTML report from the same collection.
        Use -PassThru to retain the complete investigation in the output.

    .PARAMETER Open
        Generates the report and attempts to open it in the browser.

    .PARAMETER ReportPath
        Generates a report at the specified HTML file path.

    .PARAMETER Force
        Allows an existing report to be overwritten. Requires reporting.

    .PARAMETER PassThru
        Returns the complete investigation, including raw measurements.
        Without this switch, returns the original summary object.
        When reporting is requested, adds ReportStatus, ReportPath and
        ReportError to the returned object. ReportStatus describes file
        generation, not whether the browser opened successfully.

    .EXAMPLE
        Invoke-GCHWindowsPerformanceMonitor `
            -ComputerName SERVER01

    .EXAMPLE
        Invoke-GCHWindowsPerformanceMonitor `
            -ComputerName SERVER01,SERVER02 `
            -DurationMinutes 5 `
            -IncludeEvents `
            -PassThru

    .EXAMPLE
        Invoke-GCHWindowsPerformanceMonitor `
            -ComputerName SERVER01 `
            -Component CPU,Memory `
            -PassThru

    .EXAMPLE
        Invoke-GCHWindowsPerformanceMonitor -ComputerName SERVER01 -Open

    .EXAMPLE
        Invoke-GCHWindowsPerformanceMonitor `
            -ComputerName SERVER01 -DurationMinutes 5 -IncludeEvents -Open

    .EXAMPLE
        Invoke-GCHWindowsPerformanceMonitor `
            -ComputerName SERVER01 -ReportPath 'C:\Temp\Performance.html' `
            -PassThru
    #>

    [CmdletBinding()]
    param (
        [ValidateNotNullOrEmpty()]
        [string[]]$ComputerName = @('localhost'),

        [ValidateSet('All','CPU','Memory','Disk','Network')]
        [string[]]$Component = @('All'),

        [ValidateRange(1,60)]
        [int]$DurationMinutes = 2,

        [ValidateRange(1,300)]
        [int]$SampleIntervalSeconds = 5,

        [ValidateRange(1,86400)]
        [int]$SustainedSeconds = 30,

        [ValidateRange(1,100)]
        [double]$MinimumCoveragePercent = 80,

        [ValidateRange(1.1,10)]
        [double]$GapTolerance = 1.5,

        [ValidateRange(1,100)]
        [int]$TopDiagnosticProcesses = 5,

        [switch]$IncludeProcesses,

        [switch]$ExcludeProcesses,

        [switch]$IncludeEvents,

        [ValidateRange(1,720)]
        [int]$EventLookbackHours = 24,

        [string[]]$EventLogName = @(
            'System'
            'Application'
        ),

        [ValidateRange(1,1000)]
        [int]$MaxEventsPerLog = 200,

        [ValidateRange(0,60)]
        [int]$EventWindowMinutes = 2,

        [hashtable]$ThresholdParameters = @{},

        [PSCredential]$Credential,

        [switch]$PassThru,

        [switch]$Open,

        [ValidateNotNullOrEmpty()]
        [string]$ReportPath,

        [switch]$Force
    )

    # =============================================
    # Initialise investigation
    # =============================================

    $ErrorActionPreference = 'Stop'

    $GenerateReport = $Open.IsPresent -or
        $PSBoundParameters.ContainsKey('ReportPath')

    if ($Force -and -not $GenerateReport) {
        throw 'Specify -Open or -ReportPath when using -Force.'
    }

    if ($PSBoundParameters.ContainsKey('ReportPath')) {
        if ([string]::IsNullOrWhiteSpace($ReportPath)) {
            throw 'ReportPath must not be blank.'
        }

        $ReportPath = $ExecutionContext.SessionState.Path.
            GetUnresolvedProviderPathFromPSPath($ReportPath)

        if ([System.IO.Path]::GetExtension($ReportPath) -ne '.html') {
            throw 'Report path must end with .html'
        }

        if (Test-Path -LiteralPath $ReportPath -PathType Container) {
            throw "Report path is a directory: $ReportPath"
        }

        if ((Test-Path -LiteralPath $ReportPath) -and -not $Force) {
            throw "Report already exists: $ReportPath. Specify -Force to overwrite."
        }
    }

    if ($IncludeProcesses -and $ExcludeProcesses) {

        throw (
            'Specify IncludeProcesses or ExcludeProcesses, ' +
            'not both.'
        )
    }

    # Include process collection by default.

    $CollectProcesses = -not $ExcludeProcesses.IsPresent

    $ComputerName = @(
        $ComputerName | Sort-Object -Unique
    )

    $ExpectedSamples = [math]::Max(
        2,
        [int][math]::Ceiling(
            ($DurationMinutes * 60.0) /
            $SampleIntervalSeconds
        )
    )

    if (
        $SustainedSeconds -gt
        (($ExpectedSamples - 1) * $SampleIntervalSeconds)
    ) {

        Write-Warning (
            'The sustained threshold duration exceeds the ' +
            'planned observed sampling window. Findings may ' +
            'not be detectable with these settings.'
        )
    }

    $TotalTimer = [System.Diagnostics.Stopwatch]::StartNew()

    $ProgressId = 73
    $TotalStages = 9

    $InvestigationId = [guid]::NewGuid().ToString()

    $InvestigationStartUtc = [datetime]::UtcNow

    $CollectionIssues = New-Object `
        'System.Collections.Generic.List[object]'

    $StageTimings = New-Object `
        'System.Collections.Generic.List[object]'

    $RequiredFunctions = @(
        'Get-GCHServerSpecification'
        'Get-GCHServerPerformance'
        'Get-GCHPerfCollectionAssessment'
        'Get-GCHPerfSummary'
        'Get-GCHPerfProcessSummary'
        'Find-GCHWindowsPerformanceThreshold'
        'Get-GCHWindowsPerformanceDiagnosis'
    )

    if ($IncludeEvents) {

        $RequiredFunctions += 'Get-GCHPerfEvents'
    }

    if ($GenerateReport) {
        $RequiredFunctions += 'Export-GCHWindowsPerformanceReport'
    }

    foreach ($FunctionName in $RequiredFunctions) {

        if (-not (
            Get-Command $FunctionName `
                -ErrorAction SilentlyContinue
        )) {

            throw "Required function missing: $FunctionName"
        }
    }

    # Restrict threshold overrides to supported parameters.

    $ThresholdCommand = Get-Command `
        Find-GCHWindowsPerformanceThreshold

    $AllowedOverrides = @(
        'CPUWarningPercent'
        'CPUCriticalPercent'
        'QueueWarningPerCPU'
        'QueueCriticalPerCPU'
        'MemoryWarningPercent'
        'MemoryCriticalPercent'
        'MemoryWarningMiB'
        'MemoryCriticalMiB'
        'CommitWarningPercent'
        'CommitCriticalPercent'
        'DiskWarningLatencyMs'
        'DiskCriticalLatencyMs'
        'DiskFreeWarningPercent'
        'DiskFreeCriticalPercent'
        'ProcessCPUWarningPercent'
        'ProcessCPUCriticalPercent'
    )

    foreach ($Key in $ThresholdParameters.Keys) {

        if (
            $Key -notin $AllowedOverrides -or
            -not $ThresholdCommand.Parameters.ContainsKey($Key)
        ) {

            throw "Unsupported threshold override: $Key"
        }
    }

    # =============================================
    # Internal helper functions
    # =============================================

    function Invoke-WindowsMonitorStage {

        param (
            [int]$Number,
            [string]$Description,
            [scriptblock]$Action
        )

        Write-Progress `
            -Id $ProgressId `
            -Activity 'GCH Windows Performance Monitor' `
            -Status "$Number of $TotalStages - $Description" `
            -PercentComplete (
                (($Number - 1) / $TotalStages) * 100
            )

        Write-Host ''

        Write-Host (
            '[{0:D2}/{1:D2}] {2}' -f
            $Number,
            $TotalStages,
            $Description
        ) -ForegroundColor Cyan

        $StageTimer = [System.Diagnostics.Stopwatch]::StartNew()

        $StageStatus = 'Success'

        try {

            & $Action
        }
        catch {

            $StageStatus = 'Failed'

            throw
        }
        finally {

            $StageTimer.Stop()

            $Colour = 'Green'

            if ($StageStatus -eq 'Failed') {
                $Colour = 'Red'
            }

            Write-Host (
                '        {0} in {1:N2} seconds' -f
                $StageStatus,
                $StageTimer.Elapsed.TotalSeconds
            ) -ForegroundColor $Colour

            [void]$StageTimings.Add(
                [pscustomobject]@{
                    Stage = $Number
                    Description = $Description
                    Status = $StageStatus

                    ExecutionSeconds = [math]::Round(
                        $StageTimer.Elapsed.TotalSeconds, 2
                    )
                }
            )
        }
    }

    function Add-WindowsMonitorIssue {

        param (
            [string]$Computer,
            [string]$Stage,
            [string]$Message,
            [string]$Type = 'Warning'
        )

        [void]$CollectionIssues.Add(
            [pscustomobject]@{
                ComputerName = $Computer
                Stage = $Stage
                Type = $Type
                Message = $Message
                TimestampUtc = [datetime]::UtcNow
            }
        )
    }

    function Get-WindowsMonitorComputerKey {

        param ([string]$Name)

        if ($Name -in @('.','localhost')) {
            $Name = $env:COMPUTERNAME
        }

        ($Name.Trim() -split '\.')[0].ToUpperInvariant()
    }

    # Reject ambiguous duplicate short names.

    $SeenNames = @{}

    foreach ($Server in $ComputerName) {

        $Key = Get-WindowsMonitorComputerKey $Server

        if ($SeenNames.ContainsKey($Key)) {

            throw (
                "Ambiguous computer names: $Server and " +
                "$($SeenNames[$Key]). Use one name per server."
            )
        }

        $SeenNames[$Key] = $Server
    }

    # =============================================
    # Console heading
    # =============================================

    Write-Host ''

    Write-Host `
        'GCH Infrastructure | Windows Performance Monitor' `
        -ForegroundColor Cyan

    Write-Host ('-' * 78) `
        -ForegroundColor DarkGray

    $ConsoleSettings = [ordered]@{
        'Computers' = $ComputerName.Count
        'Components' = ($Component -join ', ')
        'Monitoring duration' = "$DurationMinutes minutes"
        'Sampling interval' = "$SampleIntervalSeconds seconds"
        'Expected samples' = $ExpectedSamples
        'Sustained duration' = "$SustainedSeconds seconds"
        'Process collection' = $CollectProcesses
        'Event collection' = $IncludeEvents.IsPresent
        'Minimum coverage' = "$MinimumCoveragePercent%"
    }

    foreach ($Entry in $ConsoleSettings.GetEnumerator()) {

        Write-Host (
            '{0,-32} {1}' -f
            $Entry.Key,
            $Entry.Value
        )
    }

    try {

        # =============================================
        # STAGE 1 - Server specifications
        # =============================================

        $Specifications = @(
            Invoke-WindowsMonitorStage `
                -Number 1 `
                -Description 'Collect server specifications' `
                -Action {

                foreach ($Server in $ComputerName) {

                    Write-Host (
                        "        Discovering: $Server"
                    ) -ForegroundColor Gray

                    $SpecWarnings = @()

                    $Params = @{
                        ComputerName = $Server
                        WarningVariable = 'SpecWarnings'
                        ErrorAction = 'Stop'
                    }

                    if ($Credential) {

                        $Params.Credential = $Credential
                    }

                    try {

                        $Rows = @(
                            Get-GCHServerSpecification @Params
                        )

                        if ($Rows.Count -eq 0) {

                            Add-WindowsMonitorIssue `
                                -Computer $Server `
                                -Stage 'Specifications' `
                                -Message 'No specification data returned.'
                        }

                        foreach ($Row in $Rows) {

                            $Property = (
                                $Row.PSObject.Properties[
                                    'CollectionStatus'
                                ]
                            )

                            if ($Property -and
                                $Property.Value -ne 'Success') {

                                Add-WindowsMonitorIssue `
                                    -Computer $Server `
                                    -Stage 'Specifications' `
                                    -Message (
                                        'Specification status: ' +
                                        $Property.Value
                                    )
                            }

                            $Row
                        }
                    }
                    catch {

                        Add-WindowsMonitorIssue `
                            -Computer $Server `
                            -Stage 'Specifications' `
                            -Message $_.Exception.Message `
                            -Type Error

                        Write-Warning (
                            "Specification collection failed for ${Server}: " +
                            $_.Exception.Message
                        )
                    }

                    foreach ($Warning in $SpecWarnings) {

                        Add-WindowsMonitorIssue `
                            -Computer $Server `
                            -Stage 'Specifications' `
                            -Message ([string]$Warning)
                    }
                }
            }
        )

        Write-Host (
            '        Specification records: {0}' -f
            $Specifications.Count
        )

        # =============================================
        # STAGE 2 - Live performance collection
        # =============================================

        $Performance = @(
            Invoke-WindowsMonitorStage `
                -Number 2 `
                -Description 'Collect Windows performance' `
                -Action {

                $ServerIndex = 0

                foreach ($Server in $ComputerName) {

                    $ServerIndex++

                    Write-Host (
                        '        [{0}/{1}] Sampling {2}' -f
                        $ServerIndex,
                        $ComputerName.Count,
                        $Server
                    ) -ForegroundColor Gray

                    $PerfWarnings = @()

                    $Params = @{
                        ComputerName = $Server
                        Component = $Component

                        DurationMinutes = $DurationMinutes

                        SampleIntervalSeconds = (
                            $SampleIntervalSeconds
                        )

                        IncludeProcesses = $CollectProcesses
                        TopProcesses = 0

                        WarningVariable = 'PerfWarnings'
                        ErrorAction = 'Stop'
                    }

                    if ($Credential) {

                        $Params.Credential = $Credential
                    }

                    try {

                        $Rows = @(
                            Get-GCHServerPerformance @Params
                        )

                        Write-Host (
                            '        Records returned: {0:N0}' -f
                            $Rows.Count
                        ) -ForegroundColor Gray

                        if ($Rows.Count -eq 0) {

                            Add-WindowsMonitorIssue `
                                -Computer $Server `
                                -Stage 'Performance' `
                                -Message 'No performance data returned.' `
                                -Type Error
                        }

                        $Rows
                    }
                    catch {

                        Add-WindowsMonitorIssue `
                            -Computer $Server `
                            -Stage 'Performance' `
                            -Message $_.Exception.Message `
                            -Type Error

                        Write-Warning (
                            "Performance collection failed for ${Server}: " +
                            $_.Exception.Message
                        )
                    }

                    foreach ($Warning in $PerfWarnings) {

                        Add-WindowsMonitorIssue `
                            -Computer $Server `
                            -Stage 'Performance' `
                            -Message ([string]$Warning)
                    }
                }
            }
        )

        $SystemPerformance = @(
            $Performance |
                Where-Object Component -ne 'Process'
        )

        $ProcessPerformance = @(
            $Performance |
                Where-Object Component -eq 'Process'
        )

        Write-Host (
            '        System records:  {0:N0}' -f
            $SystemPerformance.Count
        )

        Write-Host (
            '        Process records: {0:N0}' -f
            $ProcessPerformance.Count
        )

        # =============================================
        # STAGE 3 - Collection assessment
        # =============================================

        $Assessment = @(
            Invoke-WindowsMonitorStage `
                -Number 3 `
                -Description 'Assess collection quality' `
                -Action {

                foreach ($Server in $ComputerName) {

                    $ServerKey = Get-WindowsMonitorComputerKey `
                        $Server

                    $Rows = @(
                        $Performance |
                            Where-Object {
                                (Get-WindowsMonitorComputerKey `
                                    $_.ComputerName) -eq $ServerKey
                            }
                    )

                    $Warnings = @(
                        $CollectionIssues |
                            Where-Object {
                                $_.ComputerName -eq $Server -and
                                $_.Stage -eq 'Performance'
                            } |
                            ForEach-Object { $_.Message }
                    )

                    $AssessmentParams = @{
                        ComputerName = $ServerKey
                        Component = $Component

                        ExpectedSamples = $ExpectedSamples

                        SampleIntervalSeconds = (
                            $SampleIntervalSeconds
                        )

                        MinimumCoveragePercent = (
                            $MinimumCoveragePercent
                        )

                        GapTolerance = $GapTolerance

                        IncludeProcesses = $CollectProcesses

                        CollectionWarnings = $Warnings
                    }

                    if ($Rows.Count -gt 0) {

                        $Rows |
                            Get-GCHPerfCollectionAssessment `
                                @AssessmentParams
                    }
                    else {

                        Get-GCHPerfCollectionAssessment `
                            @AssessmentParams
                    }
                }
            }
        )

        # =============================================
        # STAGE 4 - System summaries
        # =============================================

        $SystemSummary = @(
            Invoke-WindowsMonitorStage `
                -Number 4 `
                -Description 'Calculate system performance summaries' `
                -Action {

                if ($SystemPerformance.Count -gt 0) {

                    $SystemPerformance |
                        Where-Object {

                            $null -ne $_.Value -and
                            -not [double]::IsNaN(
                                [double]$_.Value
                            ) -and
                            -not [double]::IsInfinity(
                                [double]$_.Value
                            )
                        } |
                        Get-GCHPerfSummary
                }
            }
        )

        Write-Host (
            '        Summary records: {0}' -f
            $SystemSummary.Count
        )

        # =============================================
        # STAGE 5 - Process summaries
        # =============================================

        $ProcessSummary = @(
            Invoke-WindowsMonitorStage `
                -Number 5 `
                -Description 'Calculate process performance summaries' `
                -Action {

                if ($ProcessPerformance.Count -gt 0) {

                    $ProcessPerformance |
                        Get-GCHPerfProcessSummary -Top 0
                }
                else {

                    Write-Host `
                        '        No process data to summarise.' `
                        -ForegroundColor Gray
                }
            }
        )

        Write-Host (
            '        Process summaries: {0}' -f
            $ProcessSummary.Count
        )

        # =============================================
        # STAGE 6 - Sustained thresholds
        # =============================================

        $Findings = @(
            Invoke-WindowsMonitorStage `
                -Number 6 `
                -Description 'Detect sustained performance thresholds' `
                -Action {

                if ($Performance.Count -eq 0) {

                    Write-Host `
                        '        No performance data to assess.' `
                        -ForegroundColor Yellow

                    return
                }

                $ThresholdParams = @{
                    ServerSpecification = $Specifications
                    SustainedSeconds = $SustainedSeconds

                    SampleIntervalSeconds = (
                        $SampleIntervalSeconds
                    )

                    GapTolerance = $GapTolerance
                    IncludeProcesses = $CollectProcesses
                }

                foreach ($Key in $ThresholdParameters.Keys) {

                    $ThresholdParams[$Key] = (
                        $ThresholdParameters[$Key]
                    )
                }

                $ThresholdWarnings = @()

                $Performance |
                    Find-GCHWindowsPerformanceThreshold `
                        @ThresholdParams `
                        -WarningVariable ThresholdWarnings

                foreach ($Warning in $ThresholdWarnings) {

                    Add-WindowsMonitorIssue `
                        -Computer 'Capture' `
                        -Stage 'Thresholds' `
                        -Message ([string]$Warning)
                }
            }
        )

        Write-Host (
            '        Threshold findings: {0}' -f
            $Findings.Count
        )

        # =============================================
        # STAGE 7 - Windows events
        # =============================================

        $Events = @(
            Invoke-WindowsMonitorStage `
                -Number 7 `
                -Description 'Collect Windows events' `
                -Action {

                if (-not $IncludeEvents) {

                    Write-Host `
                        '        Event collection not requested.' `
                        -ForegroundColor Gray

                    return
                }

                foreach ($Server in $ComputerName) {

                    $ServerKey = Get-WindowsMonitorComputerKey `
                        $Server

                    $ServerRows = @(
                        $Performance |
                            Where-Object {
                                (Get-WindowsMonitorComputerKey `
                                    $_.ComputerName) -eq $ServerKey
                            }
                    )

                    if ($ServerRows.Count -eq 0) {

                        Write-Host (
                            "        Skipping ${Server}: no performance data."
                        ) -ForegroundColor Gray

                        continue
                    }

                    Write-Host (
                        "        Reading events: $Server"
                    ) -ForegroundColor Gray

                    $EventWarnings = @()

                    $Params = @{
                        ComputerName = $Server
                        LogName = $EventLogName
                        LookbackHours = $EventLookbackHours
                        MaxEventsPerLog = $MaxEventsPerLog

                        WarningVariable = 'EventWarnings'

                        ErrorAction = 'Stop'
                    }

                    if ($Credential) {

                        $Params.Credential = $Credential
                    }

                    try {

                        $EventRows = @(
                            Get-GCHPerfEvents @Params
                        )

                        $EventRows
                    }
                    catch {

                        Add-WindowsMonitorIssue `
                            -Computer $Server `
                            -Stage 'Events' `
                            -Message $_.Exception.Message `
                            -Type Error

                        Write-Warning (
                            "Event collection failed for ${Server}: " +
                            $_.Exception.Message
                        )
                    }

                    foreach ($Warning in $EventWarnings) {

                        Add-WindowsMonitorIssue `
                            -Computer $Server `
                            -Stage 'Events' `
                            -Message ([string]$Warning)
                    }
                }
            }
        )

        Write-Host (
            '        Event records: {0}' -f
            $Events.Count
        )

        # =============================================
        # STAGE 8 - Diagnostic assessment
        # =============================================

        $Diagnosis = @(
            Invoke-WindowsMonitorStage `
                -Number 8 `
                -Description 'Generate diagnostic assessments' `
                -Action {

                $DiagnosisNames = @(
                    foreach ($Server in $ComputerName) {

                        Get-WindowsMonitorComputerKey $Server
                    }
                )

                Get-GCHWindowsPerformanceDiagnosis `
                    -ComputerName $DiagnosisNames `
                    -Performance $Performance `
                    -Findings $Findings `
                    -CollectionAssessment $Assessment `
                    -ServerSpecification $Specifications `
                    -Events $Events `
                    -TopProcesses $TopDiagnosticProcesses `
                    -MinimumCorrelationPercent $MinimumCoveragePercent `
                    -EventWindowMinutes $EventWindowMinutes
            }
        )

        # =============================================
        # STAGE 9 - Consolidate investigation results
        # =============================================

        $ServerSummary = @(
            Invoke-WindowsMonitorStage `
                -Number 9 `
                -Description 'Consolidate investigation results' `
                -Action {

                foreach ($Server in $ComputerName) {

                    $ServerKey = Get-WindowsMonitorComputerKey `
                        $Server

                    $Quality = $Assessment |
                        Where-Object {
                            (Get-WindowsMonitorComputerKey `
                                $_.ComputerName) -eq $ServerKey
                        } |
                        Select-Object -First 1

                    $ServerFindings = @(
                        $Findings |
                            Where-Object {
                                (Get-WindowsMonitorComputerKey `
                                    $_.ComputerName) -eq $ServerKey
                            }
                    )

                    $ServerDiagnosis = @(
                        $Diagnosis |
                            Where-Object {
                                (Get-WindowsMonitorComputerKey `
                                    $_.ComputerName) -eq $ServerKey
                            }
                    )

                    $Critical = @(
                        $ServerFindings |
                            Where-Object Severity -eq 'Critical'
                    )

                    $Warnings = @(
                        $ServerFindings |
                            Where-Object Severity -eq 'Warning'
                    )

                    $Active = @(
                        $ServerFindings |
                            Where-Object Status -eq `
                                'ActiveAtCaptureEnd'
                    )

                    $Recovered = @(
                        $ServerFindings |
                            Where-Object Status -eq 'Recovered'
                    )

                    $Unknown = @(
                        $ServerFindings |
                            Where-Object Status -eq `
                                'UnknownAfterBreach'
                    )

                    $QualityStatus = 'NotAssessed'

                    if ($Quality) {

                        $QualityStatus = $Quality.AssessmentStatus
                    }

                    $ReviewStatus = 'NoSustainedFindings'

                    if ($Critical.Count -gt 0) {

                        $ReviewStatus = 'CriticalFindings'
                    }
                    elseif ($Warnings.Count -gt 0) {

                        $ReviewStatus = 'WarningFindings'
                    }
                    elseif ($QualityStatus -notin @(
                        'Complete',
                        'CompleteWithWarnings'
                    )) {

                        $ReviewStatus = 'InsufficientEvidence'
                    }

                    [pscustomobject]@{
                        ComputerName = $Server

                        CollectionStatus = $QualityStatus
                        ReviewStatus = $ReviewStatus

                        ThresholdFindings = $ServerFindings.Count

                        CriticalFindings = $Critical.Count
                        WarningFindings = $Warnings.Count

                        ActiveFindings = $Active.Count
                        RecoveredFindings = $Recovered.Count
                        UnknownFindings = $Unknown.Count

                        DiagnosticResults = $ServerDiagnosis.Count
                    }
                }
            }
        )

        # =============================================
        # Final investigation status
        # =============================================

        $TotalTimer.Stop()

        $FailedServers = @(
            $Assessment |
                Where-Object AssessmentStatus -eq 'Failed'
        )

        $IncompleteServers = @(
            $Assessment |
                Where-Object {
                    $_.AssessmentStatus -in @(
                        'PartialCoverage'
                        'InsufficientData'
                        'Failed'
                    )
                }
        )

        $CollectedServers = @(
            $Assessment |
                Where-Object {
                    $_.TotalRecords -gt 0
                }
        )

        $CriticalFindings = @(
            $Findings |
                Where-Object Severity -eq 'Critical'
        )

        $WarningFindings = @(
            $Findings |
                Where-Object Severity -eq 'Warning'
        )

        $ServersWithFindings = @(
            $ServerSummary |
                Where-Object ThresholdFindings -gt 0
        )

        $Status = 'Success'
        $StatusColour = 'Green'

        if (
            $FailedServers.Count -eq $ComputerName.Count -or
            $Performance.Count -eq 0
        ) {

            $Status = 'Failed'
            $StatusColour = 'Red'
        }
        elseif ($IncompleteServers.Count -gt 0) {

            $Status = 'PartialCoverage'
            $StatusColour = 'Yellow'
        }
        elseif (
            $CollectionIssues.Count -gt 0 -or
            @(
                $Assessment |
                    Where-Object AssessmentStatus -eq `
                        'CompleteWithWarnings'
            ).Count -gt 0
        ) {

            $Status = 'SuccessWithWarnings'
            $StatusColour = 'Yellow'
        }

        # =============================================
        # Console summary
        # =============================================

        Write-Host ''
        Write-Host ('-' * 78) -ForegroundColor DarkGray

        Write-Host (
            "Performance investigation completed: $Status"
        ) -ForegroundColor $StatusColour

        Write-Host ''

        $ConsoleSummary = [ordered]@{
            'Computers requested' = $ComputerName.Count
            'Computers collected' = $CollectedServers.Count
            'Computers failed' = $FailedServers.Count

            'Performance records' = $Performance.Count
            'System records' = $SystemPerformance.Count
            'Process records' = $ProcessPerformance.Count

            'System summaries' = $SystemSummary.Count
            'Process summaries' = $ProcessSummary.Count

            'Servers requiring review' = $ServersWithFindings.Count

            'Threshold findings' = $Findings.Count
            'Critical findings' = $CriticalFindings.Count
            'Warning findings' = $WarningFindings.Count

            'Incomplete collections' = $IncompleteServers.Count

            'Event records' = $Events.Count
            'Diagnostic results' = $Diagnosis.Count
            'Collection issues' = $CollectionIssues.Count

            'Total execution time' = (
                '{0:N2} seconds' -f
                $TotalTimer.Elapsed.TotalSeconds
            )
        }

        foreach ($Entry in $ConsoleSummary.GetEnumerator()) {

            Write-Host (
                '{0,-32} {1}' -f
                $Entry.Key,
                $Entry.Value
            )
        }

        Write-Host ''
        Write-Host 'Server assessment' -ForegroundColor Cyan
        Write-Host ('-' * 78) -ForegroundColor DarkGray

        foreach ($ServerResult in $ServerSummary) {

            $Colour = 'Green'

            if (
                $ServerResult.ReviewStatus -eq 'CriticalFindings' -or
                $ServerResult.CollectionStatus -eq 'Failed'
            ) {

                $Colour = 'Red'
            }
            elseif (
                $ServerResult.ReviewStatus -ne 'NoSustainedFindings' -or
                $ServerResult.CollectionStatus -ne 'Complete'
            ) {

                $Colour = 'Yellow'
            }

            Write-Host (
                '{0,-24} {1,-24} {2}' -f
                $ServerResult.ComputerName,
                $ServerResult.CollectionStatus,
                $ServerResult.ReviewStatus
            ) -ForegroundColor $Colour
        }

        Write-Host ''

        # =============================================
        # Return investigation object
        # =============================================

        $Result = [ordered]@{

            PSTypeName = 'GCH.Performance.Investigation'

            InvestigationId = $InvestigationId

            Status = $Status

            StartedUtc = $InvestigationStartUtc
            FinishedUtc = [datetime]::UtcNow

            ComputerName = @($ComputerName)

            RequestedComputers = $ComputerName.Count
            CollectedComputers = $CollectedServers.Count
            FailedComputers = $FailedServers.Count

            DurationMinutes = $DurationMinutes

            SampleIntervalSeconds = $SampleIntervalSeconds
            ExpectedSamples = $ExpectedSamples
            SustainedSeconds = $SustainedSeconds

            MinimumCoveragePercent = $MinimumCoveragePercent
            GapTolerance = $GapTolerance

            Components = @($Component)
            IncludeProcesses = $CollectProcesses
            IncludeEvents = $IncludeEvents.IsPresent

            ThresholdOverrides = $ThresholdParameters.Clone()

            PerformanceRecords = $Performance.Count
            SystemRecords = $SystemPerformance.Count
            ProcessRecords = $ProcessPerformance.Count

            SystemSummaryRecords = $SystemSummary.Count
            ProcessSummaryRecords = $ProcessSummary.Count

            ServersWithFindings = $ServersWithFindings.Count

            ThresholdFindings = $Findings.Count
            CriticalFindings = $CriticalFindings.Count
            WarningFindings = $WarningFindings.Count

            IncompleteCollections = $IncompleteServers.Count

            EventRecords = $Events.Count
            DiagnosticResults = $Diagnosis.Count

            CollectionIssueCount = $CollectionIssues.Count

            ExecutionSeconds = [math]::Round(
                $TotalTimer.Elapsed.TotalSeconds, 2
            )

            ServerSummary = @($ServerSummary)

            CollectionIssues = $CollectionIssues.ToArray()

            StageTimings = $StageTimings.ToArray()
        }

        if ($PassThru -or $GenerateReport) {

            $Result['Specifications'] = $Specifications

            $Result['Performance'] = $Performance
            $Result['SystemPerformance'] = $SystemPerformance
            $Result['ProcessPerformance'] = $ProcessPerformance

            $Result['CollectionAssessment'] = $Assessment

            $Result['SystemSummary'] = $SystemSummary
            $Result['ProcessSummary'] = $ProcessSummary

            $Result['Findings'] = $Findings
            $Result['Events'] = $Events
            $Result['Diagnosis'] = $Diagnosis
        }

        if ($GenerateReport) {
            $ReportArguments = @{
                InputObject = [pscustomobject]$Result
                Open        = $Open.IsPresent
                Force       = $Force.IsPresent
                ErrorAction = 'Stop'
            }

            if ($PSBoundParameters.ContainsKey('ReportPath')) {
                $ReportArguments['Path'] = $ReportPath
            }

            $Result['ReportStatus'] = 'Failed'
            $Result['ReportPath'] = $null
            $Result['ReportError'] = $null

            try {
                $ReportFile = Export-GCHWindowsPerformanceReport @ReportArguments
                $Result['ReportPath'] = $ReportFile.FullName
                $Result['ReportStatus'] = 'Generated'
            }
            catch {
                $Result['ReportError'] = $_.Exception.Message
                Write-Warning (
                    'Investigation completed, but report generation failed: ' +
                    $Result['ReportError']
                ) -WarningAction Continue
            }

            # Retain the original summary output contract unless requested.
            if (-not $PassThru) {
                foreach ($DetailProperty in @(
                    'Specifications', 'Performance', 'SystemPerformance',
                    'ProcessPerformance', 'CollectionAssessment',
                    'SystemSummary', 'ProcessSummary', 'Findings',
                    'Events', 'Diagnosis'
                )) {
                    $Result.Remove($DetailProperty)
                }
            }
        }

        [pscustomobject]$Result
    }
    finally {

        $TotalTimer.Stop()

        Write-Progress `
            -Id $ProgressId `
            -Activity 'GCH Windows Performance Monitor' `
            -Completed
    }
}




function Export-GCHWindowsPerformanceReport {
    <#
    .SYNOPSIS
        Exports an interactive Windows performance HTML report.

    .DESCRIPTION
        Generates a standalone HTML investigation dashboard from
        Invoke-GCHWindowsPerformanceMonitor -PassThru results.

        Does not query servers or require internet access.

    .EXAMPLE
        $Investigation |
            Export-GCHWindowsPerformanceReport -Open

    .EXAMPLE
        Export-GCHWindowsPerformanceReport `
            -InputObject $Investigation `
            -Path 'C:\Temp\WindowsPerformance.html' `
            -Open
    #>

    [CmdletBinding()]
    param (
        [Parameter(Mandatory, ValueFromPipeline)]
        [ValidateNotNull()]
        [object]$InputObject,

        [string]$Path,

        [switch]$Open,

        [switch]$Force
    )

    process {

        $ErrorActionPreference = 'Stop'

        $Timer = [System.Diagnostics.Stopwatch]::StartNew()

        # =============================================
        # Validate investigation data
        # =============================================

        $RequiredProperties = @(
            'ServerSummary'
            'Specifications'
            'SystemPerformance'
            'ProcessPerformance'
            'CollectionAssessment'
            'SystemSummary'
            'ProcessSummary'
            'Findings'
            'Diagnosis'
            'Events'
            'CollectionIssues'
            'StageTimings'
        )

        foreach ($Property in $RequiredProperties) {

            if (-not $InputObject.PSObject.Properties[$Property]) {

                throw (
                    "Investigation property missing: $Property. " +
                    'Run Invoke-GCHWindowsPerformanceMonitor ' +
                    'with the -PassThru parameter.'
                )
            }
        }

        # =============================================
        # Prepare report destination
        # =============================================

        $ReportPath = $Path

        if ([string]::IsNullOrWhiteSpace($ReportPath)) {

            $ReportDirectory = Join-Path `
                ([System.IO.Path]::GetTempPath()) `
                'GCH Performance Reports'

            if (-not (Test-Path -LiteralPath $ReportDirectory)) {

                [void](New-Item `
                    -Path $ReportDirectory `
                    -ItemType Directory `
                    -Force)
            }

            $FileName = 'GCH-WindowsPerformance-{0}.html' -f (
                Get-Date -Format 'yyyyMMdd-HHmmss-fff'
            )

            $ReportPath = Join-Path `
                $ReportDirectory `
                $FileName
        }

        $ReportPath = $ExecutionContext.SessionState.Path.
            GetUnresolvedProviderPathFromPSPath($ReportPath)

        if ([System.IO.Path]::GetExtension($ReportPath) -ne '.html') {

            throw 'Report path must end with .html'
        }

        $ParentDirectory = Split-Path `
            -Path $ReportPath `
            -Parent

        if (-not (Test-Path -LiteralPath $ParentDirectory)) {

            [void](New-Item `
                -Path $ParentDirectory `
                -ItemType Directory `
                -Force)
        }

        if ((Test-Path -LiteralPath $ReportPath) -and -not $Force) {

            throw (
                "Report already exists: $ReportPath. " +
                'Specify -Force to overwrite.'
            )
        }

        Write-Host ''

        Write-Host `
            'GCH Infrastructure | Windows Performance Report' `
            -ForegroundColor Cyan

        Write-Host ('-' * 78) -ForegroundColor DarkGray

        Write-Host (
            '{0,-32} {1}' -f
            'Computers', $InputObject.RequestedComputers
        )

        Write-Host (
            '{0,-32} {1:N0}' -f
            'Performance records', $InputObject.PerformanceRecords
        )

        Write-Host (
            '{0,-32} {1}' -f
            'Threshold findings', $InputObject.ThresholdFindings
        )

        # =============================================
        # Prepare report dataset
        # =============================================

        # Only retain fields needed by the graphing engine.
        # Avoid serialising duplicate raw performance datasets.

        $SystemData = @(
            $InputObject.SystemPerformance |
                Select-Object ComputerName,
                              TimestampUtc,
                              Component,
                              Metric,
                              Instance,
                              Value,
                              Unit
        )

        $ProcessData = @(
            $InputObject.ProcessPerformance |
                Select-Object ComputerName,
                              TimestampUtc,
                              ProcessName,
                              ProcessId,
                              Instance,
                              CPUPercent,
                              WorkingSetMiB,
                              PrivateBytesMiB,
                              IOReadMiBPerSec,
                              IOWriteMiBPerSec,
                              ServiceNames
        )

        $ReportData = [ordered]@{

            ReportVersion = '1.0'

            GeneratedUtc = [datetime]::UtcNow

            Metadata = [ordered]@{
                InvestigationId = $InputObject.InvestigationId
                Status = $InputObject.Status

                StartedUtc = $InputObject.StartedUtc
                FinishedUtc = $InputObject.FinishedUtc

                DurationMinutes = $InputObject.DurationMinutes

                SampleIntervalSeconds = (
                    $InputObject.SampleIntervalSeconds
                )

                SustainedSeconds = $InputObject.SustainedSeconds

                ExpectedSamples = $InputObject.ExpectedSamples

                MinimumCoveragePercent = (
                    $InputObject.MinimumCoveragePercent
                )

                GapTolerance = $InputObject.GapTolerance

                ExecutionSeconds = $InputObject.ExecutionSeconds

                Components = @($InputObject.Components)

                IncludeProcesses = $InputObject.IncludeProcesses
                IncludeEvents = $InputObject.IncludeEvents

                ThresholdOverrides = $InputObject.ThresholdOverrides
            }

            Servers = @($InputObject.ServerSummary)

            Specifications = @($InputObject.Specifications)

            System = $SystemData
            Processes = $ProcessData

            Assessment = @($InputObject.CollectionAssessment)

            SystemSummary = @($InputObject.SystemSummary)
            ProcessSummary = @($InputObject.ProcessSummary)

            Findings = @($InputObject.Findings)
            Diagnosis = @($InputObject.Diagnosis)

            Events = @($InputObject.Events)

            Issues = @($InputObject.CollectionIssues)

            Timings = @($InputObject.StageTimings)
        }

        Write-Host 'Preparing embedded report data...'

        $Json = ConvertTo-Json `
            -InputObject $ReportData `
            -Depth 20 `
            -Compress

        # Prevent collected strings from terminating the
        # JSON script element or injecting HTML.

        $Json = $Json.Replace('<', '\u003c')
        $Json = $Json.Replace('>', '\u003e')
        $Json = $Json.Replace('&', '\u0026')

        # =============================================
        # HTML styling
        # =============================================

        $Css = @'
:root {
    --bg: #f1f5f9;
    --panel: #ffffff;
    --text: #172033;
    --muted: #64748b;
    --border: #dce3eb;
    --navy: #10273f;
    --blue: #2563eb;
    --green: #15803d;
    --amber: #b45309;
    --red: #b91c1c;
}

* { box-sizing: border-box; }

body {
    margin: 0;
    background: var(--bg);
    color: var(--text);
    font-family: "Segoe UI", Arial, sans-serif;
    font-size: 14px;
}

header {
    background: var(--navy);
    color: white;
    padding: 26px 32px;
}

header h1 {
    font-size: 25px;
    margin: 0 0 6px;
}

header p {
    margin: 4px 0;
    color: #b8cadd;
}

main {
    max-width: 1750px;
    padding: 22px;
    margin: auto;
}

h2 { font-size: 19px; margin: 0 0 16px; }
h3 { font-size: 15px; margin: 18px 0 10px; }

.toolbar {
    display: flex;
    gap: 12px;
    align-items: center;
    flex-wrap: wrap;
    margin-bottom: 20px;
}

select, input, button {
    font: inherit;
    padding: 9px 12px;
    border: 1px solid var(--border);
    border-radius: 6px;
    background: white;
    color: var(--text);
}

button { cursor: pointer; }

button:hover {
    border-color: var(--blue);
    background: #eff6ff;
}

button:focus-visible,
select:focus-visible,
input:focus-visible {
    outline: 2px solid var(--blue);
    outline-offset: 2px;
}

.cards {
    display: grid;
    grid-template-columns: repeat(auto-fit, minmax(170px,1fr));
    gap: 14px;
    margin-bottom: 20px;
}

.card {
    background: white;
    border: 1px solid var(--border);
    border-radius: 9px;
    text-align: left;
    padding: 18px;
    box-shadow: 0 2px 5px #00000008;
}

.card .number {
    display: block;
    font-weight: 650;
    font-size: 30px;
    margin: 8px 0;
}

.card .label {
    color: var(--muted);
    font-size: 13px;
}

.tabs {
    display: flex;
    gap: 6px;
    flex-wrap: wrap;
    margin-bottom: 18px;
}

.tabs button.active {
    color: white;
    background: var(--navy);
    border-color: var(--navy);
}

.panel {
    background: white;
    border: 1px solid var(--border);
    border-radius: 9px;
    padding: 20px;
    margin-bottom: 16px;
    box-shadow: 0 2px 5px #00000006;
}

.muted { color: var(--muted); }
.good { color: var(--green); }
.warn { color: var(--amber); }
.bad { color: var(--red); }

.status {
    font-weight: 600;
}

.table-tools {
    display: flex;
    gap: 12px;
    align-items: center;
    margin: 8px 0 12px;
    flex-wrap: wrap;
}

.table-wrap {
    overflow: auto;
    max-height: 530px;
    border: 1px solid var(--border);
    border-radius: 6px;
}

table {
    width: 100%;
    border-collapse: collapse;
    font-size: 13px;
}

th, td {
    padding: 10px 12px;
    border-bottom: 1px solid #e7edf3;
    text-align: left;
    vertical-align: top;
}

th {
    background: #eef2f7;
    position: sticky;
    top: 0;
    z-index: 1;
    white-space: nowrap;
    cursor: pointer;
}

tbody tr:hover { background: #f8fafc; }

td { overflow-wrap: anywhere; }

td button {
    padding: 3px 6px;
    border: 0;
    color: var(--blue);
    text-align: left;
    background: transparent;
}

details {
    border: 1px solid var(--border);
    border-radius: 6px;
    padding: 12px;
    margin-bottom: 10px;
}

summary {
    cursor: pointer;
    font-weight: 600;
}

.chart {
    position: relative;
    width: 100%;
    min-height: 280px;
}

.chart svg {
    display: block;
    width: 100%;
    height: auto;
    overflow: visible;
}

.legend {
    display: flex;
    gap: 18px;
    flex-wrap: wrap;
    font-size: 12px;
    margin: 10px 0;
}

.legend span {
    display: inline-flex;
    align-items: center;
    gap: 6px;
}

.swatch {
    width: 11px;
    height: 11px;
    border-radius: 3px;
    display: inline-block;
}

.tooltip {
    white-space: pre-line;
    background: var(--navy);
    color: white;
    padding: 10px 12px;
    border-radius: 6px;
    font-size: 12px;
    position: absolute;
    pointer-events: none;
    display: none;
    z-index: 5;
    max-width: 290px;
}

.timeline-scroll {
    max-height: 620px;
    overflow: auto;
}

.timeline-scroll svg {
    display: block;
    width: 100%;
    min-width: 760px;
}

pre {
    white-space: pre-wrap;
    overflow-wrap: anywhere;
    font-size: 12px;
    background: #f8fafc;
    padding: 12px;
    border-radius: 6px;
}

ul { padding-left: 22px; }
li { margin: 5px 0; }

footer {
    color: var(--muted);
    font-size: 12px;
    padding: 20px;
    text-align: center;
}

@media (max-width: 700px) {
    main { padding: 10px; }
    header { padding: 20px; }
    .panel { padding: 12px; }
}

@media print {
    body { background: white; }
    .toolbar, .tabs, .table-tools { display: none; }
    .table-wrap { max-height: none; overflow: visible; }
    .panel { break-inside: avoid; box-shadow: none; }
}
'@

        # =============================================
        # Embedded dashboard JavaScript
        # =============================================

        $JavaScript = @'
"use strict";

const D = JSON.parse(
    document.getElementById("report-data").textContent
);

const $ = id => document.getElementById(id);

const arr = value =>
    Array.isArray(value)
        ? value.filter(v => v != null)
        : value == null ? [] : [value];

const number = value => {
    if (value === null || value === undefined ||
        value === "" || typeof value === "boolean") {
        return null;
    }

    const n = Number(value);
    return Number.isFinite(n) ? n : null;
};

const fmt = value => {
    if (value == null) return "Unavailable";

    if (typeof value === "string" &&
        /^\/Date\((-?\d+)(?:[+-]\d{4})?\)\/$/.test(value)) {
        return dateText(value);
    }

    if (typeof value === "number") {
        return value.toLocaleString(undefined, {
            maximumFractionDigits: 3
        });
    }

    if (typeof value === "boolean") {
        return value ? "Yes" : "No";
    }

    if (Array.isArray(value)) {
        return value.map(fmt).join(", ");
    }

    if (typeof value === "object") {
        return JSON.stringify(value);
    }

    return String(value);
};

function time(value) {
    if (value == null) return NaN;

    const match = String(value).match(
        /^\/Date\((-?\d+)(?:[+-]\d{4})?\)\/$/
    );

    if (match) return Number(match[1]);

    return Date.parse(value);
}

function dateText(value) {
    const t = time(value);

    if (!Number.isFinite(t)) return "Unavailable";

    return new Date(t).toLocaleString();
}

function clock(t) {
    return new Date(t).toLocaleTimeString();
}

function key(value) {
    return String(value || "")
        .split(".")[0]
        .trim()
        .toUpperCase();
}

function node(tag, text, className) {
    const el = document.createElement(tag);

    if (text != null) el.textContent = String(text);
    if (className) el.className = className;

    return el;
}

function add(parent, tag, text, className) {
    const el = node(tag, text, className);
    parent.appendChild(el);
    return el;
}

function svgNode(tag, attrs = {}, text = null) {
    const el = document.createElementNS(
        "http://www.w3.org/2000/svg", tag
    );

    Object.entries(attrs).forEach(
        ([name, value]) => el.setAttribute(name, value)
    );

    if (text !== null) el.textContent = String(text);

    return el;
}

function statusClass(value) {
    const s = String(value || "");

    if (/^(Critical|Failed|CriticalFindings)$/.test(s)) {
        return "bad";
    }

    if (/Warning|Partial|Insufficient|Unknown|Limited/.test(s)) {
        return "warn";
    }

    if (/^(Complete|Success|Recovered|Strong|NoSustainedFindings)$/.test(s)) {
        return "good";
    }

    return "";
}

const state = {
    server: "",
    tab: "Overview",
    filter: "",
    graphMetric: "",
    graphProcess: "",
    processMetric: "CPUPercent",
    focusedFinding: null
};

const palette = [
    "#2563eb", "#0f766e", "#b45309", "#7c3aed",
    "#dc2626", "#475569", "#0891b2", "#be185d"
];

function scoped(rows) {
    return arr(rows).filter(row =>
        !state.server ||
        key(row.ComputerName) === state.server
    );
}

function panel(parent, title, description) {
    const p = add(parent, "section", null, "panel");

    add(p, "h2", title);

    if (description) {
        add(p, "p", description, "muted");
    }

    return p;
}

function empty(parent, message = "No records available.") {
    add(parent, "p", message, "muted");
}

function cols(names) {
    return names.map(n => ({
        key: n,
        label: n.replace(/([a-z])([A-Z])/g, "$1 $2")
    }));
}

/* ==========================================
   Searchable and sortable tables
   ========================================== */

function makeTable(parent, input, columns, options = {}) {
    const rows = arr(input);

    if (!rows.length) {
        empty(parent);
        return;
    }

    const tools = add(parent, "div", null, "table-tools");

    const search = add(tools, "input");

    search.type = "search";
    search.placeholder = "Search table...";
    search.setAttribute("aria-label", "Search table");

    const count = add(tools, "span", "", "muted");

    const more = add(tools, "button", "Show more");

    const wrapper = add(
        parent, "div", null, "table-wrap"
    );

    const table = add(wrapper, "table");
    const head = add(table, "thead");
    const hr = add(head, "tr");
    const body = add(table, "tbody");

    let sortKey = options.sortKey || "";
    let direction = options.descending ? -1 : 1;
    let limit = 250;

    const headers = [];

    function value(row, col) {
        return col.value
            ? col.value(row)
            : row[col.key];
    }

    function display(row, col) {
        const v = value(row, col);

        return col.date || /Utc$/.test(col.key)
            ? dateText(v)
            : fmt(v);
    }

    function draw() {
        const q = search.value.toLowerCase();

        let visible = rows.filter(row =>
            !q || columns.some(col =>
                display(row, col).toLowerCase().includes(q)
            )
        );

        if (sortKey) {

            const col = columns.find(c => c.key === sortKey);

            if (col) {
                visible.sort((a,b) => {
                    const x = value(a,col);
                    const y = value(b,col);

                    if (x == null) return y == null ? 0 : 1;
                    if (y == null) return -1;

                    if (col.date || /Utc$/.test(col.key)) {
                        return (time(x)-time(y))*direction;
                    }

                    if (typeof x === "number" &&
                        typeof y === "number") {
                        return (x-y)*direction;
                    }

                    return String(x).localeCompare(
                        String(y), undefined, {numeric:true}
                    )*direction;
                });
            }
        }

        body.replaceChildren();

        visible.slice(0,limit).forEach(row => {
            const tr = add(body,"tr");

            columns.forEach(col => {
                const td = add(tr,"td");
                const text = display(row,col);

                if (col.click) {

                    const btn = add(td,"button",text);
                    btn.addEventListener("click",() =>
                        col.click(row)
                    );

                } else {

                    td.textContent = text;

                    if (/Status|Severity|Strength/.test(col.key)) {
                        td.className = "status " +
                            statusClass(value(row,col));
                    }
                }
            });
        });

        count.textContent =
            "Showing " + Math.min(limit,visible.length) +
            " of " + visible.length + " records";

        more.hidden = visible.length <= limit;

        headers.forEach(([th,col]) => {
            th.textContent = col.label +
                (sortKey === col.key
                    ? direction === 1 ? " ↑" : " ↓"
                    : "");
        });
    }

    columns.forEach(col => {

        const th = add(hr,"th",col.label);

        th.tabIndex = 0;
        th.setAttribute("scope","col");

        const sort = () => {
            direction = sortKey === col.key
                ? -direction : 1;

            sortKey = col.key;
            draw();
        };

        th.addEventListener("click",sort);

        th.addEventListener("keydown",e => {
            if (e.key === "Enter" || e.key === " ") {
                e.preventDefault();
                sort();
            }
        });

        headers.push([th,col]);
    });

    search.addEventListener("input",() => {
        limit = 250;
        draw();
    });

    more.addEventListener("click",() => {
        limit += 250;
        draw();
    });

    draw();
}

/* ==========================================
   Time-series graphing engine
   ========================================== */

function graph(parent, series, unit, settings = {}) {

    const usable = series.map((s,i) => ({
        name: s.name,
        color: s.color || palette[i % palette.length],
        points: s.points
            .filter(p => Number.isFinite(p.t))
            .sort((a,b) => a.t-b.t)
    })).filter(s => s.points.some(p => p.v !== null));

    if (!usable.length) {
        empty(parent,"No valid graph measurements available.");
        return;
    }

    let xMin = Infinity, xMax = -Infinity;
    let yMin = 0, yMax = 0;

    usable.forEach(s => s.points.forEach(p => {

        xMin = Math.min(xMin,p.t);
        xMax = Math.max(xMax,p.t);

        if (p.v !== null) {
            yMin = Math.min(yMin,p.v);
            yMax = Math.max(yMax,p.v);
        }
    }));

    const thresholds = arr(settings.thresholds);

    thresholds.forEach(t => {
        yMin = Math.min(yMin,t.value);
        yMax = Math.max(yMax,t.value);
    });

    if (settings.maximum) {
        yMax = Math.max(yMax,settings.maximum);
    }

    if (xMax === xMin) xMax += 1000;
    if (yMax === yMin) yMax += 1;

    const W = 1100, H = 340;

    const L = 70, R = 25, T = 20, B = 55;

    const plotW = W-L-R;
    const plotH = H-T-B;

    const X = t => L+(t-xMin)/(xMax-xMin)*plotW;

    const Y = v =>
        T+plotH-(v-yMin)/(yMax-yMin)*plotH;

    const container = add(parent,"div",null,"chart");

    const svg = svgNode("svg",{
        viewBox:`0 0 ${W} ${H}`,
        role:"img",
        "aria-label":"Performance time-series graph"
    });

    container.appendChild(svg);

    const tooltip = add(
        container,"div",null,"tooltip"
    );

    for (let i=0;i<=5;i++) {

        const v = yMin+(yMax-yMin)*i/5;
        const y = Y(v);

        svg.appendChild(svgNode("line",{
            x1:L,x2:W-R,y1:y,y2:y,stroke:"#e2e8f0"
        }));

        svg.appendChild(svgNode("text",{
            x:L-9,y:y+4,"text-anchor":"end",
            "font-size":11,fill:"#64748b"
        },fmt(v)));
    }

    for (let i=0;i<=5;i++) {

        const t = xMin+(xMax-xMin)*i/5;

        svg.appendChild(svgNode("text",{
            x:X(t),y:H-24,"text-anchor":"middle",
            "font-size":11,fill:"#64748b"
        },clock(t)));
    }

    svg.appendChild(svgNode("text",{
        x:8,y:12,"font-size":11,fill:"#64748b"
    },unit || "Value"));

    thresholds.forEach(t => {

        const y = Y(t.value);

        svg.appendChild(svgNode("line",{
            x1:L,x2:W-R,y1:y,y2:y,
            stroke:t.color || "#b45309",
            "stroke-dasharray":"6 4",
            "stroke-width":1.5
        }));

        svg.appendChild(svgNode("text",{
            x:W-R-5,y:y-6,
            "text-anchor":"end",
            "font-size":11,
            fill:t.color || "#b45309"
        },t.label));
    });

    const maxGap =
        (number(D.Metadata.SampleIntervalSeconds) || 5) *
        (number(D.Metadata.GapTolerance) || 1.5) * 1000;

    usable.forEach(s => {

        let path = "";
        let prev = null;

        s.points.forEach(p => {

            if (p.v === null) {
                prev = null;
                return;
            }

            const continuous =
                prev !== null && p.t-prev <= maxGap;

            path += (continuous ? "L" : "M") +
                X(p.t).toFixed(2) + "," +
                Y(p.v).toFixed(2) + " ";

            prev = p.t;
        });

        svg.appendChild(svgNode("path",{
            d:path,fill:"none",stroke:s.color,
            "stroke-width":2.2,
            "stroke-linejoin":"round"
        }));

        if (s.points.length <= 120) {

            s.points.filter(p => p.v !== null).forEach(p => {

                svg.appendChild(svgNode("circle",{
                    cx:X(p.t),cy:Y(p.v),r:2.5,
                    fill:s.color
                }));
            });
        }
    });

    const cursor = svgNode("line",{
        y1:T,y2:H-B,stroke:"#94a3b8",
        "stroke-dasharray":"3 3",visibility:"hidden"
    });

    svg.appendChild(cursor);

    function nearest(points,target) {
        let lo=0,hi=points.length-1;

        while(lo<hi) {
            const mid=Math.floor((lo+hi)/2);

            if(points[mid].t<target) lo=mid+1;
            else hi=mid;
        }

        const a=points[lo];
        const b=points[Math.max(0,lo-1)];

        return Math.abs(a.t-target)<Math.abs(b.t-target)
            ? a:b;
    }

    const overlay = svgNode("rect",{
        x:L,y:T,width:plotW,height:plotH,
        fill:"transparent"
    });

    svg.appendChild(overlay);

    overlay.addEventListener("mousemove",e => {

        const bounds = svg.getBoundingClientRect();

        const localX =
            (e.clientX-bounds.left)/bounds.width*W;

        const t = xMin+
            Math.max(0,Math.min(1,(localX-L)/plotW))*
            (xMax-xMin);

        cursor.setAttribute("x1",X(t));
        cursor.setAttribute("x2",X(t));
        cursor.setAttribute("visibility","visible");

        const lines = [clock(t)];

        usable.forEach(s => {

            const p=nearest(s.points,t);

            if (Math.abs(p.t-t)<=maxGap/2 &&
                p.v !== null) {

                lines.push(
                    s.name + ": " + fmt(p.v) +
                    " " + (unit || "")
                );

            } else {

                lines.push(s.name + ": No nearby sample");
            }
        });

        tooltip.textContent=lines.join("\n");
        tooltip.style.display="block";

        const box=container.getBoundingClientRect();

        tooltip.style.left=Math.max(
            0,Math.min(
                e.clientX-box.left+12,
                box.width-tooltip.offsetWidth
            )
        )+"px";

        tooltip.style.top=Math.max(
            0,e.clientY-box.top-35
        )+"px";
    });

    overlay.addEventListener("mouseleave",() => {
        tooltip.style.display="none";
        cursor.setAttribute("visibility","hidden");
    });

    const legend=add(parent,"div",null,"legend");

    usable.forEach(s => {

        const item=add(legend,"span");
        const swatch=add(item,"i",null,"swatch");

        swatch.style.background=s.color;

        add(item,"span",s.name);
    });

    add(parent,"p",
        "Times are displayed in browser-local time. " +
        "Missing measurements and excessive sampling gaps " +
        "break graph lines.",
        "muted"
    );
}

/* ==========================================
   Sustained findings timeline
   ========================================== */

function timeline(parent, input) {

    const findings=arr(input).filter(f =>
        Number.isFinite(time(f.FirstSampleUtc)) &&
        Number.isFinite(time(f.LastSampleUtc))
    );

    if (!findings.length) {
        empty(parent,"No sustained findings to display.");
        return;
    }

    findings.sort((a,b) =>
        time(a.FirstSampleUtc)-time(b.FirstSampleUtc)
    );

    const measurements=scoped(D.System)
        .concat(scoped(D.Processes));

    let start=Infinity,end=-Infinity;

    measurements.forEach(r => {
        const t=time(r.TimestampUtc);

        if(Number.isFinite(t)) {
            start=Math.min(start,t);
            end=Math.max(end,t);
        }
    });

    findings.forEach(f => {
        start=Math.min(start,time(f.FirstSampleUtc));
        end=Math.max(end,time(f.LastSampleUtc));
    });

    if (start===end) end+=1000;

    const W=1100,L=330,R=30,Top=40,Row=36;

    const H=Top+findings.length*Row+35;

    const X=t=>L+(t-start)/(end-start)*(W-L-R);

    const wrapper=add(
        parent,"div",null,"timeline-scroll"
    );

    const svg=svgNode("svg",{
        viewBox:`0 0 ${W} ${H}`
    });

    wrapper.appendChild(svg);

    for(let i=0;i<=5;i++) {

        const t=start+(end-start)*i/5;
        const x=X(t);

        svg.appendChild(svgNode("line",{
            x1:x,x2:x,y1:Top-10,y2:H-25,
            stroke:"#e2e8f0"
        }));

        svg.appendChild(svgNode("text",{
            x:x,y:18,"font-size":11,
            "text-anchor":"middle",fill:"#64748b"
        },clock(t)));
    }

    findings.forEach((f,i)=>{

        const y=Top+i*Row;

        const label=[
            f.ComputerName,
            f.ProcessName || f.Metric,
            f.Instance
        ].filter(Boolean).join(" | ");

        const short=label.length>46
            ? label.slice(0,43)+"..."
            : label;

        const text=svgNode("text",{
            x:5,y:y+17,
            "font-size":11,
            fill:"#172033"
        },short);

        text.appendChild(svgNode("title",{},label));
        svg.appendChild(text);

        const x=X(time(f.FirstSampleUtc));

        const width=Math.max(
            3,X(time(f.LastSampleUtc))-x
        );

        const rect=svgNode("rect",{
            x:x,y:y,width:width,height:23,rx:4,
            fill:f.Severity==="Critical"
                ? "#b91c1c":"#b45309",
            cursor:"pointer",
            tabindex:0,
            role:"button"
        });

        rect.appendChild(svgNode("title",{},
            label+"\n"+
            fmt(f.DurationSeconds)+" seconds\n"+
            fmt(f.Status)+"\n"+
            dateText(f.FirstSampleUtc)+" – "+
            dateText(f.LastSampleUtc)
        ));

        const open=()=>{
            state.focusedFinding=f;
            switchTab("Diagnosis");
        };

        rect.addEventListener("click",open);

        rect.addEventListener("keydown",e=>{
            if(e.key==="Enter"||e.key===" ") {
                e.preventDefault();
                open();
            }
        });

        svg.appendChild(rect);

        if(width>65) {

            svg.appendChild(svgNode("text",{
                x:x+width/2,y:y+16,
                "text-anchor":"middle",
                "font-size":11,
                fill:"white",
                "pointer-events":"none"
            },fmt(f.DurationSeconds)+"s"));
        }
    });

    add(parent,"p",
        "Select a timeline bar to investigate its diagnosis. " +
        "Red = critical; amber = warning.",
        "muted"
    );
}

/* ==========================================
   Navigation and dashboard summary
   ========================================== */

const tabs=[
    "Overview","CPU","Memory","Disk","Network",
    "Processes","Diagnosis","Events",
    "Collection Quality","Specifications","Execution"
];

function switchTab(tab,filter="") {

    state.tab=tab;
    state.filter=filter;

    if(tab!=="Diagnosis") state.focusedFinding=null;

    state.graphMetric="";

    render();
}

tabs.forEach(tab=>{

    const button=add($("tabs"),"button",tab);

    button.addEventListener("click",()=>{
        state.focusedFinding=null;
        switchTab(tab);
    });
});

function renderCards() {

    const root=$("cards");
    root.replaceChildren();

    const servers=scoped(D.Servers);
    const findings=scoped(D.Findings);

    const incomplete=servers.filter(s=>
        !["Complete","CompleteWithWarnings"]
            .includes(s.CollectionStatus)
    );

    const metrics=[
        {
            label:"Servers investigated",
            value:servers.length,
            tab:"Overview"
        },
        {
            label:"Servers with findings",
            value:servers.filter(
                s=>Number(s.ThresholdFindings)>0
            ).length,
            tab:"Overview",
            filter:"findings",
            color:"warn"
        },
        {
            label:"Critical findings",
            value:findings.filter(
                f=>f.Severity==="Critical"
            ).length,
            tab:"Diagnosis",
            filter:"Critical",
            color:"bad"
        },
        {
            label:"Active at capture end",
            value:findings.filter(
                f=>f.Status==="ActiveAtCaptureEnd"
            ).length,
            tab:"Diagnosis",
            filter:"ActiveAtCaptureEnd",
            color:"warn"
        },
        {
            label:"Incomplete collections",
            value:incomplete.length,
            tab:"Collection Quality",
            color:"warn"
        },
        {
            label:"Process sample records",
            value:scoped(D.Processes).length,
            tab:"Processes"
        }
    ];

    metrics.forEach(m=>{

        const c=add(root,"button",null,"card");

        add(c,"span",m.label,"label");

        add(c,"span",fmt(m.value),
            "number "+(m.value>0?m.color||"":"")
        );

        c.addEventListener("click",()=>{
            state.focusedFinding=null;
            switchTab(m.tab,m.filter||"");
        });
    });
}

function overview(root) {

    const p=panel(root,"Server investigation overview");

    let servers=scoped(D.Servers);

    if(state.filter==="findings") {
        servers=servers.filter(
            s=>Number(s.ThresholdFindings)>0
        );
    }

    const columns=cols([
        "ComputerName","CollectionStatus",
        "ReviewStatus","ThresholdFindings",
        "CriticalFindings","ActiveFindings",
        "RecoveredFindings","UnknownFindings"
    ]);

    columns[0].click=row=>{
        state.server=key(row.ComputerName);
        $("server").value=state.server;
        state.filter="";
        render();
    };

    makeTable(p,servers,columns);

    const t=panel(root,"Performance findings timeline");

    timeline(t,scoped(D.Findings));

    const d=panel(root,"Diagnostic overview");

    makeTable(d,scoped(D.Diagnosis),cols([
        "ComputerName","Diagnosis","Severity",
        "EvidenceStrength","FindingStatus","Summary"
    ]));
}

/* ==========================================
   System component graphs
   ========================================== */

function componentView(root,component) {

    const rows=scoped(D.System)
        .filter(r=>r.Component===component);

    const p=panel(root,component+" performance");

    if(!rows.length) {
        empty(p,"This component has no collected measurements.");
        return;
    }

    const metrics=[...new Set(rows.map(r=>r.Metric))];

    const controls=add(
        p,"div",null,"toolbar"
    );

    add(controls,"label","Counter");

    const select=add(controls,"select");

    metrics.forEach(m=>{
        const opt=add(select,"option",m);
        opt.value=m;
    });

    if(!metrics.includes(state.graphMetric)) {

        state.graphMetric=
            component==="CPU" &&
            metrics.includes("% processor time")
                ? "% processor time":metrics[0];
    }

    select.value=state.graphMetric;

    select.addEventListener("change",()=>{
        state.graphMetric=select.value;
        render();
    });

    const chosen=rows.filter(
        r=>r.Metric===state.graphMetric
    );

    const groups=new Map();

    chosen.forEach(r=>{

        const name=r.ComputerName+
            (r.Instance?" | "+r.Instance:"");

        if(!groups.has(name)) groups.set(name,[]);

        groups.get(name).push({
            t:time(r.TimestampUtc),
            v:number(r.Value)
        });
    });

    const series=Array.from(
        groups,([name,points])=>({name,points})
    );

    const unit=chosen[0]?chosen[0].Unit:"";

    const thresholds=[];

    if(state.server) {

        const matched=scoped(D.Findings).filter(f=>
            f.CounterMetric===state.graphMetric
        );

        const values=[...new Set(
            matched.map(f=>f.WarningThreshold)
        )];

        if(values.length===1 &&
            number(values[0])!==null) {

            thresholds.push({
                value:Number(values[0]),
                label:"Warning "+fmt(values[0]),
                color:"#b45309"
            });
        }
    }

    graph(p,series,unit,{
        maximum:unit==="%"?100:null,
        thresholds:thresholds
    });

    const summary=panel(
        root,component+" statistical summary"
    );

    const summaryRows=scoped(D.SystemSummary)
        .filter(r=>r.Component===component);

    dynamicTable(summary,summaryRows,[
        "ComputerName","Component","Metric",
        "Instance","Unit"
    ]);

    const f=panel(root,component+" threshold findings");

    makeTable(f,scoped(D.Findings)
        .filter(r=>r.Component===component),
        findingColumns());
}

/* ==========================================
   Process investigation
   ========================================== */

function processIdentity(r) {
    return JSON.stringify([
        key(r.ComputerName),
        r.ProcessName,
        r.ProcessId
    ]);
}

function selectProcess(row) {
    state.graphProcess=processIdentity(row);
    state.tab="Processes";
    render();

    const graphPanel=$("process-graph");

    if(graphPanel) {
        graphPanel.scrollIntoView({
            behavior:"smooth"
        });
    }
}

function processView(root) {

    const rows=scoped(D.Processes);

    const p=panel(root,"Process and service rankings",
        "Select a process name to investigate its time series.");

    const pc=cols([
        "ComputerName","ProcessName","ProcessId",
        "AverageCPUPercent","PeakCPUPercent",
        "PeakWorkingSetMiB","PeakPrivateMiB",
        "PeakReadMiBPerSec","PeakWriteMiBPerSec",
        "ServiceNames"
    ]);

    pc[1].click=selectProcess;

    makeTable(p,scoped(D.ProcessSummary),pc,{
        sortKey:"PeakCPUPercent",descending:true
    });

    const g=panel(root,"Individual process investigation");

    g.id="process-graph";

    if(!rows.length) {
        empty(g,"Process collection was unavailable or not requested.");
        return;
    }

    const groups=new Map();

    rows.forEach(r=>{

        const k=processIdentity(r);

        if(!groups.has(k)) groups.set(k,[]);

        groups.get(k).push(r);
    });

    const toolbar=add(g,"div",null,"toolbar");

    add(toolbar,"label","Process");

    const select=add(toolbar,"select");

    const sorted=Array.from(groups.entries())
        .sort((a,b)=>
            String(a[1][0].ProcessName).localeCompare(
                String(b[1][0].ProcessName)
            )
        );

    sorted.forEach(([k,v])=>{

        const r=v[0];

        const opt=add(select,"option",
            r.ComputerName+" | "+r.ProcessName+
            " | PID "+r.ProcessId
        );

        opt.value=k;
    });

    if(!groups.has(state.graphProcess)) {

        const ranked=scoped(D.ProcessSummary)
            .filter(r=>groups.has(processIdentity(r)))
            .sort((a,b)=>
                (number(b.PeakCPUPercent)||0)-
                (number(a.PeakCPUPercent)||0)
            );

        state.graphProcess=ranked.length
            ? processIdentity(ranked[0])
            : sorted[0][0];
    }

    select.value=state.graphProcess;

    select.addEventListener("change",()=>{
        state.graphProcess=select.value;
        render();
    });

    add(toolbar,"label","Metric");

    const metric=add(toolbar,"select");

    const options=[
        ["CPUPercent","CPU utilisation (%)"],
        ["WorkingSetMiB","Working set (MiB)"],
        ["PrivateBytesMiB","Private memory (MiB)"],
        ["IOReadMiBPerSec","Read throughput (MiB/s)"],
        ["IOWriteMiBPerSec","Write throughput (MiB/s)"]
    ];

    options.forEach(([k,label])=>{
        const opt=add(metric,"option",label);
        opt.value=k;
    });

    metric.value=state.processMetric;

    metric.addEventListener("change",()=>{
        state.processMetric=metric.value;
        render();
    });

    const selected=groups.get(state.graphProcess);

    const first=selected[0];

    const unit=state.processMetric==="CPUPercent"
        ? "%"
        : /PerSec$/.test(state.processMetric)
            ? "MiB/s":"MiB";

    const series=[{
        name:first.ProcessName,
        color:"#2563eb",
        points:selected.map(r=>({
            t:time(r.TimestampUtc),
            v:number(r[state.processMetric])
        }))
    }];

    if(state.processMetric==="CPUPercent") {

        const cpu=scoped(D.System).filter(r=>
            key(r.ComputerName)===key(first.ComputerName)&&
            r.Component==="CPU" &&
            String(r.Metric).toLowerCase()==="% processor time" &&
            String(r.Instance).toLowerCase()==="_total"
        );

        series.unshift({
            name:"Total system CPU",
            color:"#475569",
            points:cpu.map(r=>({
                t:time(r.TimestampUtc),
                v:number(r.Value)
            }))
        });
    }

    add(g,"p",
        "Associated services: "+
        fmt(first.ServiceNames||"None recorded")
    );

    graph(g,series,unit,{
        maximum:unit==="%"?100:null
    });

    add(g,"p",
        "Process I/O includes file, network and device activity. "+
        "It does not directly identify physical disk I/O. "+
        "PID-based identity and service mappings have collection limitations.",
        "muted"
    );
}

/* ==========================================
   Findings and diagnostic detail
   ========================================== */

function findingColumns() {
    return cols([
        "ComputerName","Metric","Instance",
        "AverageValue","PeakValue","Unit",
        "DurationSeconds","Severity","Status",
        "FirstSampleUtc","LastSampleUtc"
    ]);
}

function sameFinding(d,f) {
    return key(d.ComputerName)===key(f.ComputerName) &&
        d.Metric===f.Metric &&
        String(d.Instance||"")===String(f.Instance||"") &&
        time(d.FirstSampleUtc)===time(f.FirstSampleUtc) &&
        time(d.LastSampleUtc)===time(f.LastSampleUtc);
}

function textList(parent,title,items) {

    add(parent,"h3",title);

    if(!arr(items).length) {
        empty(parent,"None recorded.");
        return;
    }

    const ul=add(parent,"ul");

    arr(items).forEach(v=>add(ul,"li",fmt(v)));
}

function diagnosisView(root) {

    const p=panel(root,"Windows performance diagnoses");

    let diagnoses=scoped(D.Diagnosis);

    if(state.filter==="Critical") {

        diagnoses=diagnoses.filter(
            d=>d.Severity==="Critical"
        );

    } else if(state.filter==="ActiveAtCaptureEnd") {

        diagnoses=diagnoses.filter(
            d=>d.FindingStatus==="ActiveAtCaptureEnd"
        );
    }

    if(state.focusedFinding) {

        const matching=diagnoses.filter(
            d=>sameFinding(d,state.focusedFinding)
        );

        const btn=add(p,"button","Show all diagnoses");

        btn.addEventListener("click",()=>{
            state.focusedFinding=null;
            state.filter="";
            render();
        });

        diagnoses=matching;
    }

    if(!diagnoses.length) {

        empty(p,"No matching diagnostic results.");

        if(state.focusedFinding) {
            makeTable(p,[state.focusedFinding],
                findingColumns());
        }

        return;
    }

    diagnoses.forEach(d=>{

        const detail=add(p,"details");

        detail.open=Boolean(state.focusedFinding) ||
            diagnoses.length<=3;

        add(detail,"summary",
            "["+fmt(d.Severity)+"] "+
            d.ComputerName+" | "+d.Diagnosis+
            (d.Instance?" | "+d.Instance:""),
            statusClass(d.Severity)
        );

        add(detail,"p",d.Summary);

        add(detail,"p",
            "Evidence: "+fmt(d.EvidenceStrength)+
            " | Collection: "+fmt(d.CollectionStatus)+
            " | Finding status: "+fmt(d.FindingStatus),
            "muted"
        );

        if(d.FirstSampleUtc) {

            add(detail,"p",
                dateText(d.FirstSampleUtc)+" – "+
                dateText(d.LastSampleUtc)+" | "+
                fmt(d.DurationSeconds)+" seconds"
            );
        }

        add(detail,"h3","Supporting evidence");

        makeTable(detail,d.SupportingEvidence,cols([
            "Metric","Average","Peak",
            "Unit","CoveragePercent"
        ]));

        add(detail,"h3","Potential contributing processes");

        const processCols=cols([
            "ProcessName","ProcessId",
            "AverageCPUPercent","PeakPrivateMiB",
            "AverageReadMiBPerSec",
            "AverageWriteMiBPerSec",
            "ServiceNames","RankingCoveragePercent",
            "SufficientCoverage"
        ]);

        processCols[0].click=selectProcess;

        makeTable(detail,
            d.ContributingProcesses,processCols);

        textList(detail,"Recommended investigations",
            d.Recommendations);

        textList(detail,"Evidence limitations",
            d.Limitations);

        add(detail,"h3","Related findings");

        makeTable(detail,d.RelatedFindings,
            findingColumns());

        add(detail,"h3","Nearby Windows events");

        dynamicTable(detail,d.RelatedEvents,[
            "TimestampUtc","LogName","EventId",
            "Level","ProviderName","Message"
        ]);
    });
}

/* ==========================================
   Collection, events and inventory
   ========================================== */

function dynamicTable(parent,input,preferred=[]) {

    const rows=arr(input);

    if(!rows.length) {
        empty(parent);
        return;
    }

    const all=[...new Set(
        rows.flatMap(r=>Object.keys(r))
    )];

    const keys=preferred.filter(k=>all.includes(k));

    all.forEach(k=>{

        if(!keys.includes(k) &&
            rows.some(r=>
                r[k]!==null &&
                typeof r[k]!=="object"
            )) {

            keys.push(k);
        }
    });

    makeTable(parent,rows,cols(keys));
}

function qualityView(root) {

    const p=panel(root,"Collection quality",
        "Collection completeness is separate from server health.");

    scoped(D.Assessment).forEach(a=>{

        const d=add(p,"details");
        d.open=true;

        add(d,"summary",
            a.ComputerName+" | "+a.AssessmentStatus,
            statusClass(a.AssessmentStatus)
        );

        textList(d,"Assessment reasons",
            a.AssessmentReasons);

        add(d,"h3","Component coverage");

        makeTable(d,a.Components,cols([
            "Component","Records","ExpectedSamples",
            "ActualSamples","CoveragePercent","Status"
        ]));

        add(d,"h3","Required metrics and instances");

        makeTable(d,a.Metrics,cols([
            "Component","Metric","Instance",
            "ExpectedSamples","ActualSamples",
            "InvalidRecords","DuplicateRecords",
            "CoveragePercent","Status"
        ]));

        add(d,"h3","Process measurement completeness");

        makeTable(d,a.ProcessCompleteness,cols([
            "Property","ProcessRecords",
            "ValidRecords","MissingRecords",
            "CoveragePercent","Status"
        ]));

        add(d,"h3","Sampling gaps");

        dynamicTable(d,a.GapDetails,[
            "Component","PreviousSampleUtc",
            "NextSampleUtc","GapSeconds"
        ]);

        textList(d,"Collection warnings",a.Warnings);
    });

    if(!scoped(D.Assessment).length) {
        empty(p,"No collection assessments available.");
    }

    const issues=panel(root,"Collection issues");

    const rows=arr(D.Issues).filter(r=>
        !state.server ||
        key(r.ComputerName)===state.server ||
        r.ComputerName==="Capture"
    );

    dynamicTable(issues,rows,[
        "ComputerName","Stage","Type",
        "Message","TimestampUtc"
    ]);
}

function specificationView(root) {

    const p=panel(root,"Hardware and operating system");

    const specs=scoped(D.Specifications);

    if(!specs.length) {
        empty(p,"Server specification data was unavailable.");
        return;
    }

    specs.forEach(s=>{

        const d=add(p,"details");
        d.open=specs.length===1;

        add(d,"summary",s.ComputerName);

        const fields=Object.entries(s)
            .filter(([k,v])=>
                v===null || typeof v!=="object"
            )
            .map(([k,v])=>({
                Property:k,
                Value:v
            }));

        makeTable(d,fields,cols(["Property","Value"]));

        Object.entries(s).forEach(([k,v])=>{

            if(v===null || typeof v!=="object") return;

            const sub=add(d,"details");

            add(sub,"summary",k);

            if(Array.isArray(v) &&
                v.length &&
                typeof v[0]==="object") {

                dynamicTable(sub,v);

            } else {

                add(sub,"pre",
                    JSON.stringify(v,null,2));
            }
        });
    });
}

function eventsView(root) {

    const p=panel(root,"Windows event log records");

    if(!D.Metadata.IncludeEvents) {

        empty(p,"Event collection was not requested.");
        return;
    }

    dynamicTable(p,scoped(D.Events),[
        "ComputerName","TimestampUtc","LogName",
        "Level","ProviderName","EventId","Message"
    ]);

    add(p,"p",
        "Nearby events are temporal observations, "+
        "not confirmed causes of performance issues.",
        "muted"
    );
}

function executionView(root) {

    const p=panel(root,"Investigation settings");

    const rows=Object.entries(D.Metadata).map(([k,v])=>({
        Property:k,
        Value:/Utc$/.test(k)?dateText(v):fmt(v)
    }));

    makeTable(p,rows,cols(["Property","Value"]));

    const timing=panel(root,"Stage execution timings",
        "Timings describe the complete investigation, "+
        "including sequential server collection.");

    dynamicTable(timing,D.Timings,[
        "Stage","Description","Status","ExecutionSeconds"
    ]);

    graphTimings(timing);
}

function graphTimings(parent) {

    const rows=arr(D.Timings).filter(
        r=>number(r.ExecutionSeconds)!==null
    );

    if(!rows.length) return;

    const max=Math.max(
        0.001,...rows.map(r=>Number(r.ExecutionSeconds))
    );

    rows.forEach(r=>{

        const label=add(parent,"p",
            r.Description+" — "+
            fmt(r.ExecutionSeconds)+" seconds"
        );

        label.style.marginBottom="5px";

        const track=add(parent,"div");

        track.style.cssText=
            "height:10px;background:#e2e8f0;"+
            "border-radius:4px;overflow:hidden";

        const bar=add(track,"div");

        bar.style.cssText=
            "height:100%;background:#2563eb";

        bar.style.width=
            Number(r.ExecutionSeconds)/max*100+"%";
    });
}

/* ==========================================
   Main rendering
   ========================================== */

function render() {

    renderCards();

    Array.from($("tabs").children).forEach(b=>{

        b.classList.toggle(
            "active",b.textContent===state.tab
        );
    });

    const root=$("content");
    root.replaceChildren();

    switch(state.tab) {

        case "Overview":
            overview(root); break;

        case "CPU":
        case "Memory":
        case "Disk":
        case "Network":
            componentView(root,state.tab); break;

        case "Processes":
            processView(root); break;

        case "Diagnosis":
            diagnosisView(root); break;

        case "Events":
            eventsView(root); break;

        case "Collection Quality":
            qualityView(root); break;

        case "Specifications":
            specificationView(root); break;

        case "Execution":
            executionView(root); break;
    }
}

const names=new Map();

arr(D.Servers).forEach(s=>{
    names.set(key(s.ComputerName),s.ComputerName);
});

names.forEach((name,k)=>{

    const opt=add($("server"),"option",name);
    opt.value=k;
});

$("server").addEventListener("change",()=>{

    state.server=$("server").value;
    state.filter="";
    state.focusedFinding=null;
    state.graphProcess="";

    render();
});

$("reset").addEventListener("click",()=>{

    state.server="";
    state.tab="Overview";
    state.filter="";
    state.focusedFinding=null;
    state.graphMetric="";
    state.graphProcess="";

    $("server").value="";

    render();
});

$("print").addEventListener("click",()=>{
    window.print();
});

$("subtitle").textContent=
    "Investigation: "+fmt(D.Metadata.Status)+
    " | Capture started: "+dateText(D.Metadata.StartedUtc)+
    " | Finished: "+dateText(D.Metadata.FinishedUtc);

$("settings").textContent=
    fmt(D.Metadata.DurationMinutes)+" minute(s) per server"+
    " | "+fmt(D.Metadata.SampleIntervalSeconds)+" second sampling"+
    " | "+fmt(D.Metadata.SustainedSeconds)+" second sustained threshold";

$("generated").textContent=
    "GCH Windows Performance Report v"+D.ReportVersion+
    " | Generated "+dateText(D.GeneratedUtc)+
    " | Internal infrastructure investigation data";

render();
'@

        # =============================================
        # Assemble standalone HTML
        # =============================================

        $Html = @"
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>GCH Windows Performance Investigation</title>
<style>
$Css
</style>
</head>
<body>

<header>
    <h1>GCH Infrastructure | Windows Performance</h1>
    <p id="subtitle"></p>
    <p id="settings"></p>
</header>

<main>

    <div class="toolbar">
        <label for="server"><strong>Server:</strong></label>

        <select id="server">
            <option value="">All servers</option>
        </select>

        <button id="reset">Reset filters</button>
        <button id="print">Print current view</button>
    </div>

    <div id="cards" class="cards"></div>

    <nav id="tabs" class="tabs"></nav>

    <div id="content"></div>

</main>

<footer id="generated"></footer>

<script id="report-data" type="application/json">
$Json
</script>

<script>
$JavaScript
</script>

</body>
</html>
"@

        # =============================================
        # Save report
        # =============================================

        $Encoding = New-Object `
            System.Text.UTF8Encoding($false)

        [System.IO.File]::WriteAllText(
            $ReportPath,
            $Html,
            $Encoding
        )

        $File = Get-Item -LiteralPath $ReportPath

        $Timer.Stop()

        Write-Host ''

        Write-Host (
            '{0,-32} {1:N2} MB' -f
            'Report size',
            ($File.Length / 1MB)
        )

        Write-Host (
            '{0,-32} {1:N2} seconds' -f
            'Report generation time',
            $Timer.Elapsed.TotalSeconds
        )

        Write-Host (
            '{0,-32} {1}' -f
            'Report path', $File.FullName
        )

        Write-Host ''

        Write-Host `
            'Report generated successfully.' `
            -ForegroundColor Green

        Write-Host ('-' * 78) `
            -ForegroundColor DarkGray

        if ($Open) {

            try {

                Invoke-Item `
                    -LiteralPath $File.FullName `
                    -ErrorAction Stop
            }
            catch {

                Write-Warning (
                    'Report saved but could not open browser: ' +
                    $_.Exception.Message
                )
            }
        }

        $File
    }
}





function Save-GCHPerformanceInvestigation {
    <#
    .SYNOPSIS
        Archives a complete Windows performance investigation.
    .DESCRIPTION
        Saves an investigation collected with -PassThru as CLIXML, with a
        versioned JSON manifest and SHA256 integrity hash. No remote collection
        is performed. Existing archives are never overwritten. The default
        archive root is Investigations alongside this module. HTML reports are
        not copied by this function. Archive contents may contain sensitive data.
    .PARAMETER InputObject
        Complete investigation object returned by Invoke-GCHWindowsPerformanceMonitor -PassThru.
    .PARAMETER Path
        Optional archive root directory, not an individual filename.
    .EXAMPLE
        $Investigation | Save-GCHPerformanceInvestigation
    .EXAMPLE
        $Investigation | Save-GCHPerformanceInvestigation -Path 'D:\Archives'
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, ValueFromPipeline)]
        [ValidateNotNull()]
        [psobject]$InputObject,

        [ValidateNotNullOrEmpty()]
        [string]$Path = (Join-Path $PSScriptRoot 'Investigations')
    )

    process {
        $RequiredProperties = @(
            'InvestigationId', 'StartedUtc', 'FinishedUtc', 'Status',
            'ComputerName', 'ServerSummary', 'Specifications', 'Performance',
            'SystemPerformance', 'ProcessPerformance', 'CollectionAssessment',
            'SystemSummary', 'ProcessSummary', 'Findings', 'Diagnosis',
            'Events', 'CollectionIssues', 'StageTimings'
        )
        $Missing = @($RequiredProperties | Where-Object {
            $null -eq $InputObject.PSObject.Properties[$_]
        })
        if ($Missing.Count -gt 0) {
            throw ('Complete investigation required (collect with -PassThru). Missing: ' + ($Missing -join ', '))
        }
        $Id = [guid]::Empty
        if (-not [guid]::TryParse([string]$InputObject.InvestigationId, [ref]$Id) -or $Id -eq [guid]::Empty) {
            throw 'InvestigationId must be a non-empty GUID.'
        }
        if ($InputObject.StartedUtc -isnot [datetime] -or $InputObject.FinishedUtc -isnot [datetime]) {
            throw 'Investigation timestamps must be DateTime objects.'
        }
        # Existing orchestrator emits UTC DateTime values. Treat an unspecified
        # kind as UTC because these fields explicitly describe UTC timestamps.
        $Started = [datetime]$InputObject.StartedUtc
        $Finished = [datetime]$InputObject.FinishedUtc
        if ($Started.Kind -eq [DateTimeKind]::Unspecified) {
            $Started = [datetime]::SpecifyKind($Started, [DateTimeKind]::Utc)
        }
        if ($Finished.Kind -eq [DateTimeKind]::Unspecified) {
            $Finished = [datetime]::SpecifyKind($Finished, [DateTimeKind]::Utc)
        }
        $Started = $Started.ToUniversalTime()
        $Finished = $Finished.ToUniversalTime()
        if ($Finished -lt $Started) { throw 'Investigation finish precedes start.' }

        $Provider = $null
        $Drive = $null
        $Root = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path, [ref]$Provider, [ref]$Drive)
        if ($Provider.Name -ne 'FileSystem') { throw 'Archive path must use the FileSystem provider.' }
        $Parent = Join-Path (Join-Path $Root ($Started.ToString('yyyy'))) ($Started.ToString('MM'))
        $FinalDirectory = Join-Path $Parent $Id.ToString('D')
        $null = [System.IO.Directory]::CreateDirectory($Parent)
        if (Test-Path -LiteralPath $FinalDirectory -ErrorAction Stop) {
            throw "Investigation archive already exists: $FinalDirectory"
        }
        $Staging = Join-Path $Parent ('.staging-' + [guid]::NewGuid().ToString('N'))
        try {
            $null = [System.IO.Directory]::CreateDirectory($Staging)
            $XmlPath = Join-Path $Staging 'Investigation.xml'
            $ManifestPath = Join-Path $Staging 'Manifest.json'
            Export-Clixml -InputObject $InputObject -LiteralPath $XmlPath -Depth 20 -ErrorAction Stop
            $Hash = (Get-FileHash -LiteralPath $XmlPath -Algorithm SHA256 -ErrorAction Stop).Hash
            $Length = (Get-Item -LiteralPath $XmlPath -ErrorAction Stop).Length
            $Manifest = [ordered]@{
                SchemaVersion = '1.0'
                ArchiveFormat = 'GCH.WindowsPerformance.CLIXML'
                InvestigationId = $Id.ToString('D')
                SavedUtc = [datetime]::UtcNow.ToString('o')
                StartedUtc = $Started.ToString('o')
                FinishedUtc = $Finished.ToString('o')
                ComputerName = @($InputObject.ComputerName)
                InvestigationStatus = [string]$InputObject.Status
                EvidenceFile = 'Investigation.xml'
                EvidenceBytes = $Length
                HashAlgorithm = 'SHA256'
                SHA256 = $Hash
            }
            $Manifest | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $ManifestPath -Encoding UTF8 -ErrorAction Stop
            if ((Get-FileHash -LiteralPath $XmlPath -Algorithm SHA256 -ErrorAction Stop).Hash -ne $Hash) {
                throw 'Evidence hash changed during archive creation.'
            }
            # Same-parent rename: publish only after both files exist. Directory.Move
            # rejects an existing destination, including a concurrent save of this ID.
            [System.IO.Directory]::Move($Staging, $FinalDirectory)
            [pscustomobject]@{
                PSTypeName = 'GCH.Performance.Archive'
                ArchiveStatus = 'Saved'
                SchemaVersion = $Manifest.SchemaVersion
                InvestigationId = $Manifest.InvestigationId
                SavedUtc = $Manifest.SavedUtc
                ArchivePath = $FinalDirectory
                EvidencePath = Join-Path $FinalDirectory 'Investigation.xml'
                ManifestPath = Join-Path $FinalDirectory 'Manifest.json'
                EvidenceBytes = $Length
                SHA256 = $Hash
            }
        }
        finally {
            if ([System.IO.Directory]::Exists($Staging)) {
                try { [System.IO.Directory]::Delete($Staging, $true) }
                catch { Write-Warning "Could not remove incomplete staging directory: $Staging" }
            }
        }
    }
}


function Get-GCHPerformanceMenu {
    <#
    .SYNOPSIS
        Displays available Windows performance toolkit commands.
    .EXAMPLE
        Get-GCHPerformanceMenu
    #>

    [CmdletBinding()]
    param()

    Write-Host ''

    Write-Host 'GCH Infrastructure | Windows Performance Tools' `
        -ForegroundColor Cyan

    Write-Host ('-' * 78) -ForegroundColor DarkGray

    Write-Host ('{0,-32} {1}' -f
        'Get-GCHServerSpecification',
        'Collect server hardware and OS specifications')

    Write-Host ('{0,-32} {1}' -f
        'Get-GCHServerPerformance',
        'Collect CPU, memory, disk and network performance')

    Write-Host ('{0,-32} {1}' -f
        'Get-GCHProcessPerformance',
        'Quick process CPU, memory and service investigation')

    Write-Host ('{0,-32} {1}' -f
        'Get-GCHPerfProcesses',
        'Collect detailed process performance and I/O')

    Write-Host ('{0,-32} {1}' -f
        'Get-GCHPerfServiceMap',
        'Map Windows services to running processes')

    Write-Host ('{0,-32} {1}' -f
        'Get-GCHPerfSummary',
        'Summarise system performance statistics')

    Write-Host ('{0,-32} {1}' -f
        'Get-GCHPerfProcessSummary',
        'Summarise and rank process resource consumption')

    Write-Host ('{0,-32} {1}' -f
        'Get-GCHPerfEvents',
        'Collect Windows event log warnings and errors')

    Write-Host ('{0,-32} {1}' -f
        'Get-GCHPerfCollectionAssessment',
        'Validate performance data collection quality')

    Write-Host ('{0,-32} {1}' -f
        'Find-GCHWindowsPerformanceThreshold',
        'Detect sustained Windows performance thresholds')

    Write-Host ('{0,-32} {1}' -f
        'Get-GCHWindowsPerformanceDiagnosis',
        'Correlate performance findings and possible causes')

    Write-Host ('{0,-32} {1}' -f
        'Invoke-GCHWindowsPerformanceMonitor',
        'Investigate Windows performance; optionally generate a report')

    Write-Host ('{0,-32} {1}' -f
        'Export-GCHWindowsPerformanceReport',
        'Generate interactive Windows performance dashboard')

    Write-Host ('{0,-32} {1}' -f
        'Save-GCHPerformanceInvestigation',
        'Archive complete investigation evidence and integrity manifest')

    Write-Host ''
    Write-Host 'Quick examples' -ForegroundColor Cyan
    Write-Host ('-' * 78) -ForegroundColor DarkGray
    Write-Host 'Invoke-GCHWindowsPerformanceMonitor -ComputerName SERVER01 -Open'
    Write-Host 'Invoke-GCHWindowsPerformanceMonitor -ComputerName SERVER01 -DurationMinutes 5 -IncludeEvents -Open'
    Write-Host 'Invoke-GCHWindowsPerformanceMonitor -ComputerName SERVER01,SERVER02 -Open'
    Write-Host 'Invoke-GCHWindowsPerformanceMonitor -ComputerName SERVER01 -ReportPath C:\Temp\Performance.html -PassThru'
    Write-Host '$Investigation | Export-GCHWindowsPerformanceReport -Open'
    Write-Host '$Investigation | Save-GCHPerformanceInvestigation'
    Write-Host 'Use -PassThru when collecting an investigation for archiving.'
    Write-Host 'Use -Force only to authorise an existing report overwrite.'
    Write-Host ''
}



Export-ModuleMember -Function @(
    'Get-GCHPerformanceMenu'
    'Get-GCHServerSpecification'
    'Get-GCHServerPerformance'
    'Get-GCHProcessPerformance'
    'Get-GCHPerfProcesses'
    'Get-GCHPerfServiceMap'
    'Get-GCHPerfSummary'
    'Get-GCHPerfProcessSummary'
    'Get-GCHPerfEvents'
    'Get-GCHPerfCollectionAssessment'
    'Find-GCHWindowsPerformanceThreshold'
    'Get-GCHWindowsPerformanceDiagnosis'
    'Invoke-GCHWindowsPerformanceMonitor'
    'Export-GCHWindowsPerformanceReport'
    'Save-GCHPerformanceInvestigation'
)
