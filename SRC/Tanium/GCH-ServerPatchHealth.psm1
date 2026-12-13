function Invoke-GCHPatchAlivePrecheck {
<#
.SYNOPSIS
    Checks whether computers exist in AD/DNS and whether they appear reachable.
.DESCRIPTION
    Combines AD computer metadata, forward/reverse DNS, ICMP, optional TCP probes,
    and optional remote CIM / logged-on-user checks. Returns one object per computer.
    'Offline' means no configured network probe succeeded; it is not proof that
    the machine is powered off or retired. AD last logon is approximate.
.PARAMETER ComputerName
    One or more computer names; accepts pipeline input.
.PARAMETER TcpPorts
    TCP ports to probe to detect systems that block ICMP. Defaults to 5985,445.
.PARAMETER SkipRemoteDetails
    Skip CIM and user-session queries, which may require administrative access.
.PARAMETER IncludeLoggedOnUsers
    Try 'quser /server:' to query interactive/RDP sessions. Requires access.
.PARAMETER TimeoutMilliseconds
    TCP connection timeout per port in milliseconds (default 900).
.EXAMPLE
    Invoke-GCHPatchAlivePrecheck -ComputerName 'SERVER01'
.EXAMPLE
    $serverlist = Get-Content C:\servers.txt
    Invoke-GCHPatchAlivePrecheck -ComputerName $serverlist | Out-GridView
.EXAMPLE
    Get-Content C:\servers.txt | Invoke-GCHPatchAlivePrecheck -SkipRemoteDetails |
        Where-Object Status -eq 'Offline' | Out-GridView
.EXAMPLE
    Invoke-GCHPatchAlivePrecheck -ComputerName $serverlist -IncludeLoggedOnUsers |
        Export-Csv C:\Temp\ComputerAlive.csv -NoTypeInformation
.NOTES
    Requires Windows PowerShell 5.1+ for best compatibility.
    ActiveDirectory RSAT module is optional; AD columns remain empty if absent.
    Run from a domain-connected Windows management machine. Read-only checks.
#>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, ValueFromPipeline, ValueFromPipelineByPropertyName)]
        [Alias('Name','CN')]
        [string[]]$ComputerName,
        [ValidateRange(1,65535)]
        [int[]]$TcpPorts = @(5985,445),
        [switch]$SkipRemoteDetails,
        [switch]$IncludeLoggedOnUsers,
        [ValidateRange(100,10000)]
        [int]$TimeoutMilliseconds = 900
    )
    begin {
        $adReady = [bool](Get-Module -ListAvailable -Name ActiveDirectory)
        if ($adReady) {
            try { Import-Module ActiveDirectory -ErrorAction Stop } catch { $adReady = $false }
        }
        $cimReady = [bool](Get-Command Get-CimInstance -ErrorAction SilentlyContinue)
    }
    process {
        foreach ($rawName in $ComputerName) {
            $name = $rawName.Trim()
            if (-not $name -or $name.StartsWith('#')) { continue }
            $started = Get-Date
            $errors = New-Object 'System.Collections.Generic.List[string]'
            $adFound = $false; $adEnabled = $null; $adDescription = $null
            $adDNSHostName = $null; $adOS = $null; $adLastLogon = $null
            $adPwdLastSet = $null; $adWhenChanged = $null; $adWhenCreated = $null
            $adDistinguishedName = $null
            if ($adReady) {
                try {
                    # Search by sAMAccountName (exact), falling back to dNSHostName.
                    $short = ($name -split '\.')[0]
                    $safeShort = $short.Replace("'", "''")
                    $ad = Get-ADComputer -Filter "Name -eq '$safeShort'" -Properties Description,Enabled,DNSHostName,OperatingSystem,LastLogonDate,PasswordLastSet,whenChanged,whenCreated,DistinguishedName -ErrorAction Stop |
                        Select-Object -First 1
                    if ($ad) {
                        $adFound = $true; $adEnabled = $ad.Enabled
                        $adDescription = $ad.Description; $adDNSHostName = $ad.DNSHostName
                        $adOS = $ad.OperatingSystem; $adLastLogon = $ad.LastLogonDate
                        $adPwdLastSet = $ad.PasswordLastSet; $adWhenChanged = $ad.whenChanged
                        $adWhenCreated = $ad.whenCreated; $adDistinguishedName = $ad.DistinguishedName
                    }
                } catch { $errors.Add("AD: $($_.Exception.Message)") }
            }
            $lookupName = if ($name.Contains('.')) { $name } elseif ($adDNSHostName) { $adDNSHostName } else { $name }
            $addresses = @(); $ptrNames = @()
            try {
                $addresses = @(Resolve-DnsName -Name $lookupName -Type A -DnsOnly -ErrorAction Stop |
                    Where-Object { $_.Type -eq 'A' } | Select-Object -ExpandProperty IPAddress -Unique)
            } catch { $errors.Add("DNS A: $($_.Exception.Message)") }
            foreach ($ip in $addresses) {
                try {
                    $ptrNames += @(Resolve-DnsName -Name $ip -Type PTR -DnsOnly -ErrorAction Stop |
                        Where-Object { $_.Type -eq 'PTR' } | Select-Object -ExpandProperty NameHost)
                } catch { }  # Missing PTR is common; not a failure by itself.
            }
            $ping = $false
            try {
                # One ping; avoid DNS retry where a forward lookup is available.
                $pingTarget = if ($addresses.Count) { $addresses[0] } else { $lookupName }
                $ping = [bool](Test-Connection -ComputerName $pingTarget -Count 1 -Quiet -ErrorAction Stop)
            } catch { $errors.Add("Ping: $($_.Exception.Message)") }
            $openPorts = @()
            if ($addresses.Count -gt 0) {
                foreach ($port in $TcpPorts) {
                    $client = $null
                    try {
                        $client = New-Object System.Net.Sockets.TcpClient
                        $attempt = $client.BeginConnect($addresses[0], $port, $null, $null)
                        if ($attempt.AsyncWaitHandle.WaitOne($TimeoutMilliseconds, $false)) {
                            try { $client.EndConnect($attempt); $openPorts += $port } catch { }
                        }
                        $attempt.AsyncWaitHandle.Close()
                    } catch { } finally { if ($client) { $client.Close() } }
                }
            }
            $online = $ping -or ($openPorts.Count -gt 0)
            $model = $null; $manufacturer = $null; $machineType = $null
            $remoteOS = $null; $lastBoot = $null; $remoteUser = $null
            if ($online -and -not $SkipRemoteDetails -and $cimReady) {
                try {
                    # DCOM is supported in Windows PowerShell 5.1 and avoids requiring WinRM.
                    $sessionOption = New-CimSessionOption -Protocol Dcom
                    $session = New-CimSession -ComputerName $lookupName -SessionOption $sessionOption -ErrorAction Stop
                    try {
                        $system = Get-CimInstance -CimSession $session -ClassName Win32_ComputerSystem -ErrorAction Stop
                        $os = Get-CimInstance -CimSession $session -ClassName Win32_OperatingSystem -ErrorAction Stop
                        $model = $system.Model; $manufacturer = $system.Manufacturer
                        $remoteOS = $os.Caption; $lastBoot = $os.LastBootUpTime; $remoteUser = $system.UserName
                        $machineType = if ($model -match 'VMware|Virtual Machine|VirtualBox|KVM|HVM|Bochs|OpenStack|Xen|QEMU|BHYVE|Parallels') { 'Virtual' } else { 'Physical/Unknown' }
                    } finally { if ($session) { Remove-CimSession $session -ErrorAction SilentlyContinue } }
                } catch { $errors.Add("CIM: $($_.Exception.Message)") }
            }
            $interactiveUsers = @()
            if ($online -and $IncludeLoggedOnUsers) {
                try {
                    $quserOutput = & quser.exe "/server:$lookupName" 2>&1
                    if ($LASTEXITCODE -eq 0) {
                        # Keep raw session lines: quser column spacing is not reliable.
                        $interactiveUsers = @($quserOutput | Select-Object -Skip 1 | ForEach-Object { $_.ToString().Trim() } | Where-Object { $_ })
                    } else { $errors.Add('QUSER: Could not enumerate sessions (access or RPC issue).') }
                } catch { $errors.Add("QUSER: $($_.Exception.Message)") }
            }
            $status = if ($online) { 'Online' } else { 'Offline' }
            $note = if (-not $addresses.Count) { 'No DNS A record resolved; verify name/DNS before concluding server is retired.' }
                elseif (-not $online) { 'No ICMP/TCP response; may be powered off, filtered, or unreachable.' }
                elseif (-not $ping) { 'Responds on TCP but ICMP is blocked or unanswered.' }
                else { 'At least one network probe succeeded.' }
            [pscustomobject]@{
                ComputerName         = $name
                Status               = $status
                DNSResolved          = ($addresses.Count -gt 0)
                IPAddresses          = ($addresses -join ', ')
                DNSLookupName        = $lookupName
                ReverseDNS           = (($ptrNames | Select-Object -Unique) -join ', ')
                Ping                 = $ping
                OpenTCPPorts         = ($openPorts -join ', ')
                ADLookupAvailable    = $adReady
                ADObjectFound        = if ($adReady) { $adFound } else { $null }
                ADEnabled            = $adEnabled
                ADDescription        = $adDescription
                ADDNSHostName        = $adDNSHostName
                ADOperatingSystem    = $adOS
                ADLastLogonApprox    = $adLastLogon
                ADPasswordLastSet    = $adPwdLastSet
                ADWhenChanged        = $adWhenChanged
                ADWhenCreated        = $adWhenCreated
                ADDistinguishedName  = $adDistinguishedName
                Manufacturer         = $manufacturer
                Model                = $model
                MachineType          = $machineType
                RemoteOS             = $remoteOS
                LastBootTime         = $lastBoot
                ConsoleUser          = $remoteUser
                InteractiveSessions  = ($interactiveUsers -join ' | ')
                Notes                = $note
                Errors               = ($errors -join ' | ')
                CheckedAt            = $started
            }
        }
    }
}

function Get-GCHServerPatchHealth {
<#
.SYNOPSIS
    Collects read-only post-patching health information from Windows servers.
.DESCRIPTION
    Queries Windows servers through PowerShell remoting and returns one structured
    object per server. Checks boot time, pending reboot indicators, automatic
    services, IPv4 networking, latest installed hotfix, CPU, memory, fixed disks,
    and optionally recent System event log errors.

    Requires PowerShell remoting (WinRM), permissions to query remote systems,
    and Windows PowerShell 5.1 or PowerShell 7 on the initiating computer.
    Pending reboot indicators are advisory, not a Tanium deployment result.
.PARAMETER ComputerName
    One or more computer names. Accepts pipeline input and objects with a
    ComputerName or Name property.
.PARAMETER Credential
    Optional credential for PowerShell remoting.
.PARAMETER DiskWarningPercent
    Warn when any fixed disk has less than this percentage free. Default 15.
.PARAMETER MemoryWarningPercent
    Warn when available physical memory is below this percentage. Default 10.
.PARAMETER CpuWarningPercent
    Warn when sampled CPU utilisation exceeds this percentage. Default 90.
.PARAMETER IncludeEvents
    Include counts of System critical/error events over the specified hours.
.PARAMETER EventLookbackHours
    Hours of System event history to inspect. Default 24.
.EXAMPLE
    Get-GCHServerPatchHealth -ComputerName 'SERVER01' | Format-List *
.EXAMPLE
    $serverlist = 'SERVER01','SERVER02'
    Get-GCHServerPatchHealth -ComputerName $serverlist | Out-GridView
.EXAMPLE
    $gc = Get-Content 'C:\servers.txt'
    $gc | Get-GCHServerPatchHealth -IncludeEvents | Out-GridView
.EXAMPLE
    Get-GCHServerPatchHealth -ComputerName (Get-Content 'C:\servers.txt') -Credential (Get-Credential) |
        Export-Csv '.\PostPatchHealth.csv' -NoTypeInformation
.PARAMETER NoProgress
    Suppress terminal progress (useful for scheduled or scripted runs).
.NOTES
    Read-only. Uses Invoke-Command; no reboot, service changes or patches are installed.
    The latest hotfix date is not proof that a particular deployment succeeded.
    Automatic (Delayed Start) services with a TriggerInfo registry subkey are
    excluded from the stopped-auto-service count to reduce false positives.
#>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, ValueFromPipeline, ValueFromPipelineByPropertyName)]
        [Alias('Name','CN','Server')]
        [ValidateNotNullOrEmpty()]
        [string[]]$ComputerName,

        [pscredential]$Credential,

        [ValidateRange(1,99)]
        [int]$DiskWarningPercent = 15,

        [ValidateRange(1,99)]
        [int]$MemoryWarningPercent = 10,

        [ValidateRange(1,100)]
        [int]$CpuWarningPercent = 90,

        [switch]$IncludeEvents,

        [ValidateRange(1,720)]
        [int]$EventLookbackHours = 24,

        [switch]$NoProgress
    )
    begin {
        $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $remoteScript = {
            param($DiskWarn,$MemoryWarn,$CpuWarn,$GetEvents,$Lookback)
            $errors = [System.Collections.Generic.List[string]]::new()
            $warnings = [System.Collections.Generic.List[string]]::new()
            $os = $null; $cs = $null
            try { $os = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop } catch { $errors.Add("OS: $($_.Exception.Message)") }
            try { $cs = Get-CimInstance Win32_ComputerSystem -ErrorAction Stop } catch { $errors.Add("Computer: $($_.Exception.Message)") }

            $boot = $null; $uptime = $null; $uptimeDays = $null
            if ($os) {
                $boot = $os.LastBootUpTime
                if ($boot) { $uptime = (Get-Date) - $boot; $uptimeDays = [math]::Round($uptime.TotalDays,2) }
            }

            $pendingReasons = [System.Collections.Generic.List[string]]::new()
            $pendingCheckComplete = $true
            foreach ($entry in @(
                @{Name='CBS RebootPending';Path='HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending'},
                @{Name='Windows Update RebootRequired';Path='HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired'},
                @{Name='CBS PackagesPending';Path='HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\PackagesPending'}
            )) {
                try { if (Test-Path -LiteralPath $entry.Path -ErrorAction Stop) { $pendingReasons.Add($entry.Name) } }
                catch { $pendingCheckComplete = $false; $errors.Add("Reboot indicator $($entry.Name): $($_.Exception.Message)") }
            }
            try {
                $sm = Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager' -Name PendingFileRenameOperations -ErrorAction SilentlyContinue
                if ($sm -and $sm.PendingFileRenameOperations) { $pendingReasons.Add('PendingFileRenameOperations') }
            } catch { $pendingCheckComplete = $false; $errors.Add("PendingFileRenameOperations: $($_.Exception.Message)") }
            try {
                $au = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Updates' -Name UpdateExeVolatile -ErrorAction SilentlyContinue
                if ($au -and $au.UpdateExeVolatile) { $pendingReasons.Add('UpdateExeVolatile') }
            } catch { $pendingCheckComplete = $false; $errors.Add("UpdateExeVolatile: $($_.Exception.Message)") }
            $pending = if ($pendingReasons.Count) { $true } elseif ($pendingCheckComplete) { $false } else { $null }
            if ($pending) { $warnings.Add('Pending reboot') }
            if (-not $pendingCheckComplete) { $warnings.Add('Reboot indicators incompletely checked') }

            $stopped = @()
            try {
                $auto = @(Get-CimInstance Win32_Service -Filter "StartMode = 'Auto'" -ErrorAction Stop)
                $stopped = @($auto | Where-Object {
                    if ($_.State -eq 'Running') { return $false }
                    # Trigger-start services may legitimately be stopped even when StartMode=Auto.
                    $serviceKey = 'HKLM:\SYSTEM\CurrentControlSet\Services\' + $_.Name + '\TriggerInfo'
                    -not (Test-Path -LiteralPath $serviceKey -ErrorAction SilentlyContinue)
                } | Select-Object -ExpandProperty Name)
                if ($stopped.Count) { $warnings.Add("$($stopped.Count) automatic services stopped") }
            } catch { $errors.Add("Services: $($_.Exception.Message)") }

            $ips = @(); $gateway = @()
            try {
                $configs = @(Get-CimInstance Win32_NetworkAdapterConfiguration -Filter 'IPEnabled = TRUE' -ErrorAction Stop)
                $ips = @($configs | ForEach-Object { $_.IPAddress } | Where-Object { $_ -match '^\d{1,3}(\.\d{1,3}){3}$' -and $_ -notlike '169.254.*' } | Select-Object -Unique)
                $gateway = @($configs | ForEach-Object { $_.DefaultIPGateway } | Where-Object { $_ -match '^\d{1,3}(\.\d{1,3}){3}$' } | Select-Object -Unique)
            } catch { $errors.Add("Network: $($_.Exception.Message)") }

            $latestHotfix = $null; $latestHotfixDate = $null
            try {
                $hotfixes = @(Get-CimInstance Win32_QuickFixEngineering -ErrorAction Stop)
                $dated = @($hotfixes | ForEach-Object {
                    $dt = $null
                    if ($_.InstalledOn) { try { $dt = [datetime]::Parse([string]$_.InstalledOn, [Globalization.CultureInfo]::CurrentCulture) } catch {} }
                    if ($dt) { [pscustomobject]@{ HotFixID=$_.HotFixID; InstalledOn=$dt } }
                } | Sort-Object InstalledOn -Descending)
                if ($dated.Count) { $latestHotfix=$dated[0].HotFixID; $latestHotfixDate=$dated[0].InstalledOn }
            } catch { $errors.Add("Hotfixes: $($_.Exception.Message)") }

            $cpu = $null
            try {
                $cpuInstances = @(Get-CimInstance Win32_Processor -ErrorAction Stop)
                if ($cpuInstances.Count) {
                    $cpu = [math]::Round((($cpuInstances | Measure-Object LoadPercentage -Average).Average),1)
                    if ($cpu -ge $CpuWarn) { $warnings.Add("CPU >= $CpuWarn%") }
                }
            } catch { $errors.Add("CPU: $($_.Exception.Message)") }
            $memoryFreePercent = $null; $memoryFreeGB = $null
            if ($os -and $os.TotalVisibleMemorySize -gt 0) {
                $memoryFreePercent = [math]::Round(100*$os.FreePhysicalMemory/$os.TotalVisibleMemorySize,1)
                $memoryFreeGB = [math]::Round($os.FreePhysicalMemory/1MB,2)
                if ($memoryFreePercent -lt $MemoryWarn) { $warnings.Add("Free memory < $MemoryWarn%") }
            }
            $diskDetails = @(); $lowDisks = @(); $minDiskFreePercent = $null
            try {
                $disks = @(Get-CimInstance Win32_LogicalDisk -Filter 'DriveType = 3' -ErrorAction Stop)
                $diskDetails = @($disks | Where-Object { $_.Size -gt 0 } | ForEach-Object {
                    $freePct = [math]::Round(100*$_.FreeSpace/$_.Size,1)
                    [pscustomobject]@{Drive=$_.DeviceID;FreeGB=[math]::Round($_.FreeSpace/1GB,2);FreePercent=$freePct;SizeGB=[math]::Round($_.Size/1GB,2)}
                })
                $lowDisks = @($diskDetails | Where-Object { $_.FreePercent -lt $DiskWarn } | ForEach-Object { $_.Drive })
                if ($diskDetails.Count) { $minDiskFreePercent = ($diskDetails | Measure-Object FreePercent -Minimum).Minimum }
                if ($lowDisks.Count) { $warnings.Add("Low disk space: $($lowDisks -join ', ')") }
            } catch { $errors.Add("Disks: $($_.Exception.Message)") }

            $eventErrorCount = $null; $eventCriticalCount = $null
            if ($GetEvents) {
                try {
                    $events = @(Get-WinEvent -FilterHashtable @{LogName='System';Level=1,2;StartTime=(Get-Date).AddHours(-$Lookback)} -ErrorAction Stop)
                    $eventCriticalCount = @($events | Where-Object Level -eq 1).Count
                    $eventErrorCount = @($events | Where-Object Level -eq 2).Count
                } catch {
                    if ($_.FullyQualifiedErrorId -like '*NoMatchingEventsFound*') { $eventCriticalCount=0; $eventErrorCount=0 }
                    else { $errors.Add("System events: $($_.Exception.Message)") }
                }
            }
            # Events are informational: Windows often logs non-actionable errors.
            $status = if ($errors.Count) { 'Warning' } elseif ($warnings.Count) { 'Warning' } else { 'Healthy' }
            [pscustomobject]@{
                ComputerName=$env:COMPUTERNAME; Status=$status; CheckedAt=Get-Date
                OS=$os.Caption; OSVersion=$os.Version; OSBuild=$os.BuildNumber
                LastBootTime=$boot; UptimeDays=$uptimeDays
                PendingReboot=$pending; PendingRebootReasons=($pendingReasons -join '; ')
                StoppedAutoServiceCount=$stopped.Count; StoppedAutoServices=($stopped -join '; ')
                IPv4Addresses=($ips -join '; '); DefaultGateways=($gateway -join '; ')
                LatestHotfix=$latestHotfix; LatestHotfixInstalledOn=$latestHotfixDate
                CpuPercent=$cpu; FreeMemoryGB=$memoryFreeGB; FreeMemoryPercent=$memoryFreePercent
                MinimumDiskFreePercent=$minDiskFreePercent; LowDiskCount=$lowDisks.Count
                LowDisks=($lowDisks -join '; ')
                DiskDetails=($diskDetails | ForEach-Object { '{0}: {1} GB ({2}%) free' -f $_.Drive,$_.FreeGB,$_.FreePercent }) -join '; '
                SystemCriticalEvents=$eventCriticalCount; SystemErrorEvents=$eventErrorCount
                Warnings=($warnings -join '; '); CollectionErrors=($errors -join '; ')
            }
        }
    }
    process {
        $batchTotal = @($ComputerName).Count
        $batchIndex = 0
        foreach ($computer in $ComputerName) {
            $computer = $computer.Trim()
            if (-not $computer -or $computer.StartsWith('#') -or -not $seen.Add($computer)) { continue }
            $batchIndex++
            if (-not $NoProgress) {
                Write-Progress -Id 3 -Activity 'GCH | Windows health collection' `
                    -Status ('Checking {0} ({1}/{2})' -f $computer,$batchIndex,$batchTotal) `
                    -CurrentOperation ('Collecting OS, reboot, services, hotfixes and resources from {0}' -f $computer) `
                    -PercentComplete ([int](100 * ($batchIndex - 1) / [math]::Max(1,$batchTotal)))
            }
            Write-Verbose "Checking $computer"
            $invokeParams = @{
                ComputerName=$computer
                ScriptBlock=$remoteScript
                ArgumentList=@($DiskWarningPercent,$MemoryWarningPercent,$CpuWarningPercent,[bool]$IncludeEvents,$EventLookbackHours)
                ErrorAction='Stop'
            }
            if ($PSBoundParameters.ContainsKey('Credential')) { $invokeParams.Credential=$Credential }
            try {
                $result = Invoke-Command @invokeParams
                foreach ($item in $result) {
                    # Remove remoting metadata and keep a consistent display-friendly object.
                    [pscustomobject][ordered]@{
                        ComputerName=$computer; Status=$item.Status; CheckedAt=$item.CheckedAt
                        OS=$item.OS; OSVersion=$item.OSVersion; OSBuild=$item.OSBuild
                        LastBootTime=$item.LastBootTime; UptimeDays=$item.UptimeDays
                        PendingReboot=$item.PendingReboot; PendingRebootReasons=$item.PendingRebootReasons
                        StoppedAutoServiceCount=$item.StoppedAutoServiceCount; StoppedAutoServices=$item.StoppedAutoServices
                        IPv4Addresses=$item.IPv4Addresses; DefaultGateways=$item.DefaultGateways
                        LatestHotfix=$item.LatestHotfix; LatestHotfixInstalledOn=$item.LatestHotfixInstalledOn
                        CpuPercent=$item.CpuPercent; FreeMemoryGB=$item.FreeMemoryGB; FreeMemoryPercent=$item.FreeMemoryPercent
                        MinimumDiskFreePercent=$item.MinimumDiskFreePercent; LowDiskCount=$item.LowDiskCount
                        LowDisks=$item.LowDisks; DiskDetails=$item.DiskDetails
                        SystemCriticalEvents=$item.SystemCriticalEvents; SystemErrorEvents=$item.SystemErrorEvents
                        Warnings=$item.Warnings; CollectionErrors=$item.CollectionErrors
                    }
                }
            } catch {
                [pscustomobject][ordered]@{
                    ComputerName=$computer; Status='Unreachable'; CheckedAt=Get-Date
                    OS=$null; OSVersion=$null; OSBuild=$null; LastBootTime=$null; UptimeDays=$null
                    PendingReboot=$null; PendingRebootReasons=$null
                    StoppedAutoServiceCount=$null; StoppedAutoServices=$null
                    IPv4Addresses=$null; DefaultGateways=$null
                    LatestHotfix=$null; LatestHotfixInstalledOn=$null
                    CpuPercent=$null; FreeMemoryGB=$null; FreeMemoryPercent=$null
                    MinimumDiskFreePercent=$null; LowDiskCount=$null; LowDisks=$null; DiskDetails=$null
                    SystemCriticalEvents=$null; SystemErrorEvents=$null
                    Warnings=$null; CollectionErrors=$_.Exception.Message
                }
            }
        }
        if (-not $NoProgress) { Write-Progress -Id 3 -Activity 'GCH | Windows health collection' -Completed }
    }
}

function Invoke-GCHPatchHealthCheck {
<#
.SYNOPSIS
    Runs an internal computer-alive precheck before collecting Windows patch health.
.DESCRIPTION
    Uses a private, self-contained Invoke-GCHPatchAlivePrecheck helper within
    this module. No dependency on Tools.psm1. For each target,
    collects an AD/DNS/ICMP/TCP precheck, then runs Get-GCHServerPatchHealth only
    if the name resolves and the target responds to one of the network probes.
    Skipped servers are still returned as objects for GridView and CSV reports.

    Passing the precheck does not guarantee WinRM is working; for example, SMB
    may be reachable while TCP 5985 is blocked. The patch-health function will
    report Unreachable if remoting fails.
.PARAMETER ComputerName
    Computer names, an array of names, or piped input such as Get-Content.
.PARAMETER Credential
    Optional remoting credentials, not prompted for unless you explicitly
    provide them. The precheck uses current Windows credentials.
.PARAMETER IncludeEvents
    Include event-log error and critical counts in patch-health checks.
.PARAMETER EventLookbackHours
    System event lookback hours, default 24.
.PARAMETER DiskWarningPercent
    Disk free-space warning threshold, default 15.
.PARAMETER MemoryWarningPercent
    Available-memory warning threshold, default 10.
.PARAMETER CpuWarningPercent
    CPU utilisation warning threshold, default 90.
.PARAMETER IncludeLoggedOnUsers
    Include optional logged-on session checks in the precheck. Normally omitted
    to reduce collection time and avoid unnecessary RPC calls.
.PARAMETER FullPreCheck
    Also attempt remote CIM hardware and boot queries during preflight; otherwise
    uses lightweight AD/DNS/ICMP/TCP checks (-SkipRemoteDetails).
.EXAMPLE
    Import-Module '.\GCH-ServerPatchHealth.psm1' -Force
    Invoke-GCHPatchHealthCheck -ComputerName (Get-Content C:\servers.txt) | Out-GridView
.EXAMPLE
    $serverlist = 'SERVER01','SERVER02'
    $serverlist | Invoke-GCHPatchHealthCheck -IncludeEvents | Out-GridView
.EXAMPLE
    Invoke-GCHPatchHealthCheck -ComputerName $serverlist |
        Where-Object Status -eq 'SkippedOffline' | Out-GridView
.PARAMETER NoProgress
    Suppress server progress for scheduled or unattended collection.
.NOTES
    Read-only. AD/DNS lookup failures are recorded but should not be treated as
    proof that a machine has been decommissioned. No AD, DNS, or server changes.
    PreCheckReasons summarises AD, DNS, ping and TCP findings without red errors.
    Use -Verbose for optional progress output.
#>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory,ValueFromPipeline,ValueFromPipelineByPropertyName)]
        [Alias('Name','CN','Server')]
        [ValidateNotNullOrEmpty()]
        [string[]]$ComputerName,
        [pscredential]$Credential,
        [ValidateRange(1,99)][int]$DiskWarningPercent = 15,
        [ValidateRange(1,99)][int]$MemoryWarningPercent = 10,
        [ValidateRange(1,100)][int]$CpuWarningPercent = 90,
        [switch]$IncludeEvents,
        [ValidateRange(1,720)][int]$EventLookbackHours = 24,
        [switch]$IncludeLoggedOnUsers,
        [switch]$FullPreCheck,
        [switch]$NoProgress
    )
    begin {
        $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    }
    process {
        $batchTotal = @($ComputerName).Count
        $batchIndex = 0
        foreach ($raw in $ComputerName) {
            $computer = $raw.Trim()
            if (-not $computer -or $computer.StartsWith('#') -or -not $seen.Add($computer)) { continue }
            $batchIndex++
            if (-not $NoProgress) {
                Write-Progress -Id 2 -Activity 'GCH | Alive precheck and patch health' `
                    -Status ('Prechecking {0} ({1}/{2})' -f $computer,$batchIndex,$batchTotal) `
                    -CurrentOperation ('AD / DNS / ping / TCP: {0}' -f $computer) `
                    -PercentComplete ([int](100 * ($batchIndex - 1) / [math]::Max(1,$batchTotal)))
            }
            $pre = $null
            $preError = $null
            try {
                $preArgs = @{ ComputerName = $computer; ErrorAction = 'Stop' }
                if (-not $FullPreCheck) { $preArgs.SkipRemoteDetails = $true }
                if ($IncludeLoggedOnUsers) { $preArgs.IncludeLoggedOnUsers = $true }
                $pre = Invoke-GCHPatchAlivePrecheck @preArgs | Select-Object -First 1
            } catch { $preError = $_.Exception.Message }

            # Precheck findings are data, not errors written to the console.
            # AD lookup unavailable is explicitly Unknown, not "Not in AD".
            $reasons = [System.Collections.Generic.List[string]]::new()
            if ($preError) {
                $reasons.Add('Precheck failed: ' + $preError)
            } elseif (-not $pre) {
                $reasons.Add('Precheck returned no result')
            } else {
                if (-not $pre.ADLookupAvailable) {
                    $reasons.Add('AD not checked (ActiveDirectory module unavailable)')
                } elseif ($null -eq $pre.ADObjectFound) {
                    $reasons.Add('AD lookup inconclusive')
                } elseif (-not $pre.ADObjectFound) {
                    $reasons.Add('No matching AD computer object found')
                } elseif ($pre.ADEnabled -eq $false) {
                    $reasons.Add('AD computer account disabled')
                }
                if (-not $pre.DNSResolved) { $reasons.Add('No DNS A record resolved') }
                if (-not $pre.Ping) { $reasons.Add('No ICMP ping response') }
                if ([string]::IsNullOrWhiteSpace($pre.OpenTCPPorts)) {
                    $reasons.Add('No tested TCP ports responded (5985, 445)')
                }
            }
            $eligible = $pre -and $pre.DNSResolved -and $pre.Status -eq 'Online'
            $base = [ordered]@{
                ComputerName=$computer; Status='SkippedOffline'; CheckedAt=Get-Date
                OS=$null; OSVersion=$null; OSBuild=$null; LastBootTime=$null; UptimeDays=$null
                PendingReboot=$null; PendingRebootReasons=$null
                StoppedAutoServiceCount=$null; StoppedAutoServices=$null
                IPv4Addresses=$null; DefaultGateways=$null
                LatestHotfix=$null; LatestHotfixInstalledOn=$null
                CpuPercent=$null; FreeMemoryGB=$null; FreeMemoryPercent=$null
                MinimumDiskFreePercent=$null; LowDiskCount=$null; LowDisks=$null; DiskDetails=$null
                SystemCriticalEvents=$null; SystemErrorEvents=$null
                Warnings=$null; CollectionErrors=$null
            }
            if ($eligible) {
                if (-not $NoProgress) {
                    Write-Progress -Id 2 -Activity 'GCH | Alive precheck and patch health' `
                        -Status ('Collecting health: {0} ({1}/{2})' -f $computer,$batchIndex,$batchTotal) `
                        -CurrentOperation ('Remote Windows health collection: {0}' -f $computer) `
                        -PercentComplete ([int](100 * ($batchIndex - 1) / [math]::Max(1,$batchTotal)))
                }
                $healthArgs = @{
                    ComputerName=$computer
                    DiskWarningPercent=$DiskWarningPercent
                    MemoryWarningPercent=$MemoryWarningPercent
                    CpuWarningPercent=$CpuWarningPercent
                    IncludeEvents=$IncludeEvents
                    EventLookbackHours=$EventLookbackHours
                    ErrorAction='Stop'
                    NoProgress=$true # Parent function already displays current server
                }
                if ($PSBoundParameters.ContainsKey('Credential')) { $healthArgs.Credential = $Credential }
                try {
                    $health = Get-GCHServerPatchHealth @healthArgs
                    if ($health) {
                        # Snapshot keys before assigning values. Mutating an OrderedDictionary
                        # while enumerating its live Keys collection can throw:
                        # "Collection was modified; enumeration operation may not execute."
                        foreach ($property in @($base.Keys)) {
                            $base[$property] = $health.$property
                        }
                    } else {
                        $base.Status = 'CollectionFailed'
                        $base.CollectionErrors = 'Patch health returned no result.'
                    }
                } catch {
                    $base.Status = 'CollectionFailed'
                    $base.CollectionErrors = $_.Exception.Message
                }
                if ($base.Status -eq 'Unreachable' -or $base.Status -eq 'CollectionFailed') {
                    $reasons.Add('WinRM/remote patch collection failed; see CollectionErrors')
                }
            } elseif ($preError -or -not $pre) {
                $base.Status = 'PreCheckFailed'
                $base.CollectionErrors = $preError
            } else {
                # No red Write-Error: the report contains actionable precheck fields instead.
                $base.CollectionErrors = $null
            }
            # Store actionable precheck findings for the report.
            $base['PreCheckReasons'] = ($reasons -join '; ')
            $base['PreCheckStatus'] = if ($pre) { $pre.Status } elseif ($preError) { 'Error' } else { 'Unknown' }
            $base['PreCheckADLookupAvailable'] = if ($pre) { $pre.ADLookupAvailable } else { $false }
            $base['PreCheckADFound'] = if ($pre) { $pre.ADObjectFound } else { $null }
            $base['PreCheckADEnabled'] = if ($pre) { $pre.ADEnabled } else { $null }
            $base['PreCheckADDescription'] = if ($pre) { $pre.ADDescription } else { $null }
            $base['PreCheckADLastLogon'] = if ($pre) { $pre.ADLastLogonApprox } else { $null }
            $base['PreCheckADPasswordLastSet'] = if ($pre) { $pre.ADPasswordLastSet } else { $null }
            $base['PreCheckADOperatingSystem'] = if ($pre) { $pre.ADOperatingSystem } else { $null }
            $base['PreCheckDNSResolved'] = if ($pre) { $pre.DNSResolved } else { $null }
            $base['PreCheckDNSLookupName'] = if ($pre) { $pre.DNSLookupName } else { $null }
            $base['PreCheckIPAddresses'] = if ($pre) { $pre.IPAddresses } else { $null }
            $base['PreCheckReverseDNS'] = if ($pre) { $pre.ReverseDNS } else { $null }
            $base['PreCheckPing'] = if ($pre) { $pre.Ping } else { $null }
            $base['PreCheckOpenTCPPorts'] = if ($pre) { $pre.OpenTCPPorts } else { $null }
            $base['PreCheckNotes'] = if ($pre) { $pre.Notes } else { $preError }
            $base['PreCheckErrors'] = if ($pre) { $pre.Errors } else { $preError }
            # Ensure the most useful columns appear first in Out-GridView.
            $orderedResult = [ordered]@{}
            foreach ($key in @('ComputerName','Status','PreCheckReasons','PreCheckStatus',
                'PreCheckADFound','PreCheckADEnabled','PreCheckADDescription',
                'PreCheckDNSResolved','PreCheckPing','PreCheckOpenTCPPorts',
                'PreCheckIPAddresses','PreCheckADLastLogon','PreCheckADPasswordLastSet')) {
                $orderedResult[$key] = $base[$key]
            }
            foreach ($key in $base.Keys) {
                if (-not $orderedResult.Contains($key)) { $orderedResult[$key] = $base[$key] }
            }
            [pscustomobject]$orderedResult
        }
        if (-not $NoProgress) { Write-Progress -Id 2 -Activity 'GCH | Alive precheck and patch health' -Completed }
    }
}

function Export-GCHServerList {
    <#
    .SYNOPSIS
        Exports AD Windows Server computer names to a headerless text file.
    .DESCRIPTION
        Finds AD computers with OperatingSystem containing Server; exports one
        trimmed unique computer name per line. Disabled objects are included
        unless -EnabledOnly is supplied. Does not assert computers are online.
    .PARAMETER Path
        Output file (default computers.txt beside the module).
    .PARAMETER SearchBase
        Optional AD OU distinguished name to scope the search.
    .PARAMETER EnabledOnly
        Export only enabled computer accounts.
    .PARAMETER PassThru
        Also output server names to the pipeline.
    .EXAMPLE
        Export-GCHServerList -EnabledOnly
    .EXAMPLE
        $servers = Export-GCHServerList -PassThru
    .EXAMPLE
        Export-GCHServerList -SearchBase 'OU=Servers,DC=GCDTS,DC=AD'
    .NOTES
        Requires the ActiveDirectory module. Read-only AD lookup; writes a file.
    #>
    [CmdletBinding()]
    param(
        [string]$Path,
        [string]$SearchBase,
        [switch]$EnabledOnly,
        [switch]$PassThru
    )
    try {
        Write-Progress -Id 4 -Activity 'GCH | AD server discovery' -Status 'Querying Active Directory for Windows Server objects' -PercentComplete 10
        Import-Module ActiveDirectory -ErrorAction Stop
        $adParams = @{
            Filter = 'OperatingSystem -like "*Server*"'
            Properties = @('OperatingSystem','Enabled')
            ErrorAction = 'Stop'
        }
        if ($SearchBase) { $adParams.SearchBase = $SearchBase }
        $computers = @(Get-ADComputer @adParams)
        Write-Progress -Id 4 -Activity 'GCH | AD server discovery' -Status ('Preparing {0} AD computer objects' -f $computers.Count) -PercentComplete 75
        if ($EnabledOnly) { $computers = @($computers | Where-Object { $_.Enabled -eq $true }) }
        $names = @($computers | Where-Object { -not [string]::IsNullOrWhiteSpace($_.Name) } |
            ForEach-Object { $_.Name.Trim() } | Sort-Object -Unique)
        if ($names.Count -eq 0) {
            Write-Warning 'No matching AD server objects found. File not overwritten.'
            return
        }
        if ([string]::IsNullOrWhiteSpace($Path)) {
            $Path = Join-Path $PSScriptRoot 'computers.txt'
        }
        $fullPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
        $directory = Split-Path -Path $fullPath -Parent
        if (-not (Test-Path -LiteralPath $directory -PathType Container)) {
            New-Item -Path $directory -ItemType Directory -Force -ErrorAction Stop | Out-Null
        }
        # Save to a staging file first so failed exports do not destroy the previous list.
        $stagingPath = Join-Path $directory ('.computers-{0}.tmp' -f [guid]::NewGuid().ToString('N'))
        try {
            $names | Out-File -LiteralPath $stagingPath -Encoding ascii -ErrorAction Stop
            Move-Item -LiteralPath $stagingPath -Destination $fullPath -Force -ErrorAction Stop
        } finally {
            if (Test-Path -LiteralPath $stagingPath) { Remove-Item -LiteralPath $stagingPath -Force -ErrorAction SilentlyContinue }
        }
        Write-Host 'GCH Server List Export Complete' -ForegroundColor Cyan
        Write-Host "Servers found : $($names.Count)" -ForegroundColor Green
        Write-Host "Saved to      : $fullPath" -ForegroundColor Green
        Write-Progress -Id 4 -Activity 'GCH | AD server discovery' -Completed
        if ($PassThru) { $names }
    } catch {
        Write-Progress -Id 4 -Activity 'GCH | AD server discovery' -Completed
        Write-Error "Failed to export GCH server list: $($_.Exception.Message)"
    }
}

function Export-GCHPatchHtmlReport {
    <#
    .SYNOPSIS
        Exports an interactive, self-contained Windows patch-health HTML dashboard.
    .DESCRIPTION
        Accepts objects from Invoke-GCHPatchHealthCheck (preferred) or
        Get-GCHServerPatchHealth. Creates a single HTML file with status cards,
        finding filters, search, detail views, evidence, next-check suggestions,
        and client-side CSV export. No internet connection or external files.
        Recommendations are investigative suggestions; they do not change servers.
        No fresh remote checks are performed when exporting existing results.
    .PARAMETER InputObject
        Objects to report. Can be passed by pipeline or directly.
    .PARAMETER Path
        HTML output file. Default: .\GCHPatchHealth.html
    .PARAMETER Open
        Open the generated HTML report in the default browser.
    .EXAMPLE
        $results = Invoke-GCHPatchHealthCheck -ComputerName $servers -IncludeEvents
        $results | Export-GCHPatchHtmlReport -Path '.\PatchHealth.html' -Open
    .EXAMPLE
        Export-GCHPatchHtmlReport -InputObject $results -Path C:\Temp\PatchHealth.html
    .NOTES
        Read-only report generation; writes only to the specified output path.
        Store the report under approved controls; it contains infrastructure data.
        Healthy does not establish Tanium patch deployment compliance.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, ValueFromPipeline)]
        [ValidateNotNull()]
        [object[]]$InputObject,
        [string]$Path = '.\GCHPatchHealth.html',
        [switch]$Open
    )
    begin {
        $items = New-Object 'System.Collections.Generic.List[object]'
    }
    process {
        foreach ($item in $InputObject) {
            if ($null -ne $item) { $items.Add($item) }
        }
    }
    end {
        if ($items.Count -eq 0) {
            Write-Warning 'No server results supplied. No report generated.'
            return
        }
        try {
            # Supplying the array as -InputObject ensures singleton reports stay arrays.
            $json = ConvertTo-Json -InputObject @($items.ToArray()) -Depth 10 -Compress -ErrorAction Stop
            # Prevent data values from terminating the embedded script tag.
            $json = $json.Replace('<','\u003c').Replace('>','\u003e').Replace('&','\u0026')
            $generated = ConvertTo-Json -InputObject (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') -Compress
            $html = @'
<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>GCH | Server Patch Health</title>
<style>
:root{color-scheme:dark;--bg:#0a1322;--panel:#111e31;--panel2:#18283f;--line:#2b3c55;--text:#e8f0fb;--muted:#9db0c9;--blue:#61c7e8;--green:#47d3a0;--amber:#f1bb66;--red:#fa8291}*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--text);font:14px/1.5 Segoe UI,Arial,sans-serif}button,input,select{font:inherit}button{cursor:pointer}.wrap{max-width:1500px;margin:auto;padding:26px}header{display:flex;justify-content:space-between;align-items:center;gap:12px;flex-wrap:wrap;margin-bottom:21px}h1{font-size:25px;margin:0 0 5px}h2{font-size:16px;margin:0 0 13px}.sub,.muted{color:var(--muted)}.small{font-size:12px}.pill{display:inline-block;border:1px solid var(--line);background:var(--panel2);padding:5px 10px;border-radius:24px}.cards{display:grid;grid-template-columns:repeat(6,minmax(140px,1fr));gap:10px;margin-bottom:19px}.card{border:1px solid var(--line);background:var(--panel);border-radius:12px;padding:15px;text-align:left;color:var(--text);min-height:105px}.card:hover,.card.active{border-color:var(--blue);background:#1c314a}.number{display:block;font-size:29px;font-weight:700;margin-top:7px}.blue{color:var(--blue)}.green{color:var(--green)}.amber{color:var(--amber)}.red{color:var(--red)}.section{border:1px solid var(--line);background:var(--panel);border-radius:13px;padding:18px;margin:0 0 17px}.cols{display:grid;grid-template-columns:1.25fr 1fr;gap:15px}.findings{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:9px}.finding{color:var(--text);text-align:left;border:1px solid var(--line);background:var(--panel2);border-radius:10px;padding:11px}.finding:hover{border-color:var(--blue)}.finding strong{font-size:20px;float:right}.finding span{display:block;color:var(--muted);font-size:12px}.stack{height:12px;border-radius:9px;overflow:hidden;background:var(--panel2);display:flex;margin:18px 0}.stack>div{height:100%}.note{background:#16263d;border-left:3px solid var(--blue);border-radius:6px;padding:11px;margin:11px 0;color:var(--muted)}.toolbar{display:flex;gap:9px;flex-wrap:wrap;margin:10px 0 15px}.field{min-height:37px;border-radius:8px;background:#0b1729;border:1px solid var(--line);padding:8px 10px;color:var(--text)}input{flex:1;min-width:180px}.btn{border:1px solid var(--line);border-radius:8px;background:var(--panel2);color:var(--text);padding:8px 11px}.btn:hover{border-color:var(--blue)}.table-wrap{overflow:auto;max-height:650px}table{border-collapse:collapse;width:100%;min-width:900px}th{text-align:left;position:sticky;top:0;background:#1c2d44;color:var(--muted);font-weight:600;font-size:12px}td,th{padding:11px 12px;border-bottom:1px solid var(--line)}tbody tr:hover{background:#20334c;cursor:pointer}.badge{border-radius:14px;padding:3px 9px;font-size:12px;background:#25364d;white-space:nowrap}.badge.Healthy{background:#124436;color:#a6f7da}.badge.Warning{background:#554020;color:#ffe0a8}.badge.SkippedOffline,.badge.Unreachable,.badge.CollectionFailed,.badge.PreCheckFailed{background:#592a36;color:#ffb6c1}.link{color:var(--blue);font-weight:600}.overlay{position:fixed;inset:0;background:#020713bb;z-index:10;display:none}.overlay.show{display:block}.drawer{position:fixed;right:0;top:0;bottom:0;width:min(720px,100vw);background:#101d30;border-left:1px solid var(--line);z-index:11;overflow:auto;display:none;padding:23px}.drawer.show{display:block}.drawer-head{display:flex;justify-content:space-between;gap:10px;align-items:start}.detail-grid{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:9px}.kv{background:#192a40;border:1px solid var(--line);border-radius:8px;padding:11px;min-width:0}.kv label{display:block;font-size:11px;color:var(--muted);margin-bottom:5px}.kv div{overflow-wrap:anywhere}.recommend{padding:12px;border:1px solid var(--line);border-left:3px solid var(--amber);border-radius:7px;background:#192a40;margin:9px 0}.recommend strong{display:block;margin-bottom:5px}.raw{white-space:pre-wrap;overflow-wrap:anywhere;background:#071321;border:1px solid var(--line);border-radius:8px;padding:13px;font:12px/1.5 Consolas,monospace}.hide{display:none!important}@media(max-width:1100px){.cards{grid-template-columns:repeat(3,1fr)}.cols{grid-template-columns:1fr}}@media(max-width:600px){.wrap{padding:12px}.cards{grid-template-columns:repeat(2,1fr)}.findings,.detail-grid{grid-template-columns:1fr}h1{font-size:21px}}
@media print{body{background:#fff;color:#111}.section,.card{background:#fff;border-color:#ccc;color:#111}.drawer,.overlay,.toolbar,.btn{display:none!important}.table-wrap{max-height:none}}
</style></head><body><main class="wrap"><header><div><div class="small blue" style="font-weight:700;letter-spacing:1.8px">GCH INFRASTRUCTURE</div><h1>Windows Server Patch Health</h1><div class="sub small">Collected <span id="generated"></span> · <span id="count"></span> servers · Standalone, offline HTML report</div></div><div><span class="pill">Read-only validation</span></div></header>
<div class="cards" id="cards"></div>
<div class="cols"><section class="section"><h2>Issue breakdown <span class="small muted">· click to filter</span></h2><div class="findings" id="findings"></div><div class="note small">Findings can overlap: one server may have DNS, AD and remoting problems. Missing evidence is displayed as unknown, not passed.</div></section><section class="section"><h2>Health distribution</h2><div id="distribution"></div><div class="stack" id="stack"></div><div class="small muted" id="legend"></div><div class="note small">“Healthy” means the collected Windows checks did not report warnings or errors. It does not independently prove that a specific Tanium deployment or KB succeeded. Confirm deployment compliance in Tanium.</div></section></div>
<section class="section"><h2>Server inventory <span class="small muted">· click any row for evidence and recommendations</span></h2><div class="toolbar"><input class="field" id="search" placeholder="Search server, status, reason, OS, IP or AD description" aria-label="Search servers"><select class="field" id="status"><option value="all">All statuses</option></select><button class="btn" id="clear">Clear filters</button><button class="btn" id="csv">Export filtered CSV</button></div><div id="showing" class="muted small" style="margin-bottom:8px"></div><div class="table-wrap"><table><thead><tr><th>Server</th><th>Status</th><th>Reason / evidence</th><th>AD</th><th>DNS</th><th>Ping</th><th>Pending reboot</th><th>Uptime (days)</th><th>Stopped auto services</th></tr></thead><tbody id="rows"></tbody></table></div></section>
<div class="small muted">Generated by Export-GCHPatchHtmlReport. No external web requests, scripts, fonts or CDNs are used. This file may contain internal hostnames, IPs and directory metadata — store and share under approved GCH controls.</div></main>
<div class="overlay" id="overlay"></div><aside class="drawer" id="drawer" role="dialog" aria-modal="true" aria-label="Server details"><div class="drawer-head"><div><div class="small blue">SERVER EVIDENCE</div><h1 id="detailTitle"></h1><div id="detailStatus"></div></div><button class="btn" id="close">Close ✕</button></div><h2 style="margin-top:23px">Assessment & next checks</h2><div id="recommendations"></div><h2 style="margin-top:22px">Connectivity and Active Directory</h2><div class="detail-grid" id="adDetails"></div><h2 style="margin-top:22px">Patching and operating system</h2><div class="detail-grid" id="patchDetails"></div><h2 style="margin-top:22px">Health and capacity</h2><div class="detail-grid" id="healthDetails"></div><h2 style="margin-top:22px">Diagnostic messages</h2><div class="raw" id="diagnostics"></div><h2 style="margin-top:22px">All recorded properties</h2><div class="raw" id="raw"></div></aside>
<script>const DATA=__DATA_JSON__;const CREATED=__GENERATED_JSON__;
const $=id=>document.getElementById(id);const records=Array.isArray(DATA)?DATA:[];let selected='all',issue='all',query='';
function str(v){if(v===null||v===undefined||v==='')return 'Not collected';if(typeof v==='boolean')return v?'Yes':'No';if(typeof v==='object')return JSON.stringify(v);return String(v)}
function lower(v){return str(v).toLowerCase()};function addText(el,text){el.textContent=String(text);return el}function elt(name,cls,txt){const e=document.createElement(name);if(cls)e.className=cls;if(txt!==undefined)addText(e,txt);return e}
function known(v){return v!==null&&v!==undefined&&v!==''}function trueVal(v){return v===true||String(v).toLowerCase()==='true'}function falseVal(v){return v===false||String(v).toLowerCase()==='false'}
function issues(r){const a=[];const s=str(r.Status);if(s==='SkippedOffline')a.push('Offline / unresponsive');if(['Unreachable','CollectionFailed','PreCheckFailed'].includes(s))a.push('Collection / remoting failure');if(r.PreCheckADLookupAvailable===false)a.push('AD not checked');else if(falseVal(r.PreCheckADFound))a.push('Missing AD object');if(falseVal(r.PreCheckADEnabled))a.push('Disabled AD account');if(falseVal(r.PreCheckDNSResolved))a.push('DNS resolution failed');if(falseVal(r.PreCheckPing))a.push('No ping response');if(trueVal(r.PendingReboot))a.push('Pending reboot');if(Number(r.StoppedAutoServiceCount)>0)a.push('Stopped automatic services');if(Number(r.LowDiskCount)>0)a.push('Low disk space');if(Number(r.SystemCriticalEvents)>0)a.push('Critical system events');if(str(r.Status)==='Warning'&&a.length===0)a.push('Other Windows warning');return [...new Set(a)]}
function guidance(r){const a=[];const push=(title,detail)=>a.push({title,detail});if(r.PreCheckADLookupAvailable===false)push('AD evidence unavailable','Install or enable the ActiveDirectory RSAT module and confirm domain/DC connectivity; do not interpret a missing lookup as an absent object.');else if(falseVal(r.PreCheckADFound))push('Check the computer object','Verify the computer name, target domain, and OU; search AD for alternate names or a retired/decommissioned entry before cleanup.');if(falseVal(r.PreCheckADEnabled))push('Review disabled account','Check the decommissioning/change record before enabling or removing the computer object.');if(falseVal(r.PreCheckDNSResolved))push('Investigate name resolution','Check the AD dNSHostName, forward A record, DNS suffix and expected DNS zone. Try the FQDN and verify the record is current.');if(falseVal(r.PreCheckPing))push('Check network reachability','ICMP received no response. Confirm TCP probe results, routing and firewall policy; an ICMP failure alone does not prove the host is off.');if(str(r.Status)==='SkippedOffline')push('Verify host existence / accessibility','Review last AD logon, computer password change, DNS and inventory/change records. Do not delete an AD object or assume retirement from probes alone.');if(['Unreachable','CollectionFailed'].includes(str(r.Status)))push('Investigate WinRM and permissions','DNS/network precheck responded but PowerShell collection failed. Test Test-WSMan, TCP 5985/5986, listener, firewall, remoting endpoints and access rights.');if(str(r.Status)==='PreCheckFailed')push('Fix the precheck first','Review precheck errors and retry the collection from an approved management workstation.');if(trueVal(r.PendingReboot))push('Pending reboot detected','Review PendingRebootReasons and the approved maintenance window. Correlate with Tanium before scheduling another reboot.');if(Number(r.StoppedAutoServiceCount)>0)push('Review stopped automatic services','Review StoppedAutoServices for critical workloads; some trigger-start services are intentionally stopped. Validate each before starting it.');if(Number(r.LowDiskCount)>0)push('Review low-space volumes','Check LowDisks and DiskDetails. Investigate growth and approved cleanup options before the next patch cycle.');if(known(r.CollectionErrors))push('Review collection gaps','CollectionErrors records failed checks. Do not interpret missing or null health fields as passing.');if(known(r.Warnings))push('Review Windows warnings',str(r.Warnings));if(str(r.Status)==='Healthy')push('Windows health collection completed','No warnings/errors were reported by the collected checks. Verify LastBootTime, LatestHotfix and patch rollout results independently in Tanium.');if(r.SystemCriticalEvents===null||r.SystemCriticalEvents===undefined)push('System event history not collected','Use -IncludeEvents when running Invoke-GCHPatchHealthCheck to collect System error/critical event counts.');if(!a.length)push('Review recorded evidence','No automatic recommendation matched. Inspect status, timestamps, connectivity and the collected properties.');return a}
function rule(r,k){if(k==='all')return true;return issues(r).includes(k)}
function selectedMatch(r){if(selected==='all')return true;if(selected==='remote-failures')return ['Unreachable','CollectionFailed','PreCheckFailed'].includes(str(r.Status));if(selected==='pending-reboots')return trueVal(r.PendingReboot);return str(r.Status)===selected}function shown(){return records.filter(r=>selectedMatch(r)&&rule(r,issue)&&(!query||[r.ComputerName,r.Status,r.PreCheckReasons,r.PreCheckADDescription,r.PreCheckIPAddresses,r.CollectionErrors,r.OS,r.Warnings].some(v=>lower(v).includes(query))))}
function countStatus(s){return records.filter(r=>str(r.Status)===s).length}function metric(label,value,filter,color){let b=elt('button','card'+(selected===filter?' active':''));b.append(elt('span','small muted',label));b.append(elt('span','number '+(color||''),value));b.addEventListener('click',()=>{selected=selected===filter?'all':filter;issue='all';if(selected==='remote-failures'||selected==='pending-reboots'){let opt=elt('option','',selected==='remote-failures'?'Remote failures':'Pending reboots');opt.value=selected;$('status').append(opt)}$('status').value=selected;render()});$('cards').append(b)}
function render(){const statuses=[...new Set(records.map(r=>str(r.Status)))].sort();$('cards').replaceChildren();metric('All servers',records.length,'all','blue');metric('Healthy',countStatus('Healthy'),'Healthy','green');metric('Warnings',countStatus('Warning'),'Warning','amber');metric('Unresponsive',countStatus('SkippedOffline'),'SkippedOffline','red');metric('Remote failures',countStatus('Unreachable')+countStatus('CollectionFailed')+countStatus('PreCheckFailed'),'remote-failures','red');metric('Pending reboots',records.filter(r=>trueVal(r.PendingReboot)).length,'pending-reboots','amber');
$('status').replaceChildren(elt('option','', 'All statuses'));$('status').firstChild.value='all';statuses.forEach(s=>{const o=elt('option','',s);o.value=s;$('status').append(o)});if(selected==='remote-failures'||selected==='pending-reboots'){let opt=elt('option','',selected==='remote-failures'?'Remote failures':'Pending reboots');opt.value=selected;$('status').append(opt)}$('status').value=selected;
$('findings').replaceChildren();const issueCounts={};records.forEach(r=>issues(r).forEach(k=>issueCounts[k]=(issueCounts[k]||0)+1));const keys=Object.keys(issueCounts).sort((a,b)=>issueCounts[b]-issueCounts[a]);if(!keys.length)$('findings').append(elt('p','muted','No issues detected in supplied data.'));keys.forEach(k=>{const b=elt('button','finding'+(issue===k?' active':''));b.append(elt('strong','',issueCounts[k]));b.append(elt('div','',k));b.append(elt('span','',issue===k?'Click to clear filter':'Click to view affected servers'));b.addEventListener('click',()=>{issue=issue===k?'all':k;selected='all';render()});$('findings').append(b)});
let healthy=countStatus('Healthy'),warn=countStatus('Warning'),other=records.length-healthy-warn;let total=records.length||1;$('distribution').textContent=`${healthy} healthy · ${warn} warning · ${other} other statuses`;$('stack').replaceChildren();[[healthy,'#47d3a0'],[warn,'#f1bb66'],[other,'#fa8291']].forEach(([n,c])=>{const d=elt('div');d.style.width=(n/total*100)+'%';d.style.background=c;$('stack').append(d)});$('legend').textContent=`Healthy ${Math.round(healthy/total*100)}% · Warning ${Math.round(warn/total*100)}% · Other ${Math.round(other/total*100)}%`;
const visible=shown();$('showing').textContent=`Showing ${visible.length} of ${records.length} servers${issue==='all'?'':' · '+issue}`;$('rows').replaceChildren();visible.forEach(r=>{const tr=elt('tr');const vals=[r.ComputerName,r.Status,r.PreCheckReasons||r.Warnings||r.CollectionErrors||'No recorded warnings',r.PreCheckADFound,r.PreCheckDNSResolved,r.PreCheckPing,r.PendingReboot,r.UptimeDays,r.StoppedAutoServiceCount];vals.forEach((v,i)=>{let td=elt('td');if(i===0)td.className='link';if(i===1){td.append(elt('span','badge '+str(v),str(v)))}else if([3,4,5,6].includes(i))addText(td,known(v)?str(v):'Unknown');else addText(td,str(v));tr.append(td)});tr.tabIndex=0;tr.addEventListener('click',()=>openDetail(r));tr.addEventListener('keydown',e=>{if(e.key==='Enter')openDetail(r)});$('rows').append(tr)});
}
function kv(parent,key,val){const box=elt('div','kv');box.append(elt('label','',key));box.append(elt('div','',str(val)));parent.append(box)}
function fields(target,r,pairs){$(target).replaceChildren();pairs.forEach(([label,key])=>kv($(target),label,r[key]))}
function openDetail(r){$('detailTitle').textContent=str(r.ComputerName);$('detailStatus').replaceChildren(elt('span','badge '+str(r.Status),str(r.Status)));$('recommendations').replaceChildren();guidance(r).forEach(g=>{const div=elt('div','recommend');div.append(elt('strong','',g.title));div.append(elt('div','muted',g.detail));$('recommendations').append(div)});
fields('adDetails',r,[['AD lookup available','PreCheckADLookupAvailable'],['AD object found','PreCheckADFound'],['Account enabled','PreCheckADEnabled'],['AD description','PreCheckADDescription'],['Last AD logon (approximate)','PreCheckADLastLogon'],['Computer password last set','PreCheckADPasswordLastSet'],['AD operating system','PreCheckADOperatingSystem'],['DNS resolved','PreCheckDNSResolved'],['DNS lookup name','PreCheckDNSLookupName'],['Resolved IPs','PreCheckIPAddresses'],['Reverse DNS','PreCheckReverseDNS'],['Ping response','PreCheckPing'],['Open TCP ports','PreCheckOpenTCPPorts'],['Precheck status','PreCheckStatus']]);
fields('patchDetails',r,[['Operating system','OS'],['OS version','OSVersion'],['OS build','OSBuild'],['Last boot','LastBootTime'],['Uptime in days','UptimeDays'],['Pending reboot','PendingReboot'],['Pending reboot reasons','PendingRebootReasons'],['Latest reported hotfix','LatestHotfix'],['Hotfix installed on','LatestHotfixInstalledOn'],['Checked at','CheckedAt']]);
fields('healthDetails',r,[['CPU (%)','CpuPercent'],['Free memory (GB)','FreeMemoryGB'],['Free memory (%)','FreeMemoryPercent'],['Lowest disk free (%)','MinimumDiskFreePercent'],['Low disk count','LowDiskCount'],['Low disks','LowDisks'],['Disk details','DiskDetails'],['Stopped auto services count','StoppedAutoServiceCount'],['Stopped auto services','StoppedAutoServices'],['IPv4 addresses','IPv4Addresses'],['Default gateways','DefaultGateways'],['System critical events','SystemCriticalEvents'],['System error events','SystemErrorEvents']]);
$('diagnostics').textContent=['Precheck reasons: '+str(r.PreCheckReasons),'Precheck notes: '+str(r.PreCheckNotes),'Precheck errors: '+str(r.PreCheckErrors),'Windows warnings: '+str(r.Warnings),'Collection errors: '+str(r.CollectionErrors)].join('\n\n');$('raw').textContent=JSON.stringify(r,null,2);$('overlay').classList.add('show');$('drawer').classList.add('show');$('drawer').scrollTop=0}
function closeDetail(){$('overlay').classList.remove('show');$('drawer').classList.remove('show')}
$('generated').textContent=CREATED;$('count').textContent=records.length;$('search').addEventListener('input',e=>{query=e.target.value.toLowerCase().trim();render()});$('status').addEventListener('change',e=>{selected=e.target.value;issue='all';render()});$('clear').addEventListener('click',()=>{selected='all';issue='all';query='';$('search').value='';render()});$('close').addEventListener('click',closeDetail);$('overlay').addEventListener('click',closeDetail);document.addEventListener('keydown',e=>{if(e.key==='Escape')closeDetail()});
$('csv').addEventListener('click',()=>{const rows=shown();const keys=['ComputerName','Status','PreCheckReasons','PreCheckADFound','PreCheckADEnabled','PreCheckADDescription','PreCheckDNSResolved','PreCheckPing','PreCheckOpenTCPPorts','PendingReboot','PendingRebootReasons','LastBootTime','UptimeDays','LatestHotfix','StoppedAutoServices','LowDisks','Warnings','CollectionErrors'];const csv=[keys.join(','),...rows.map(r=>keys.map(k=>'"'+str(r[k]).replaceAll('"','""')+'"').join(','))].join('\r\n');const blob=new Blob([csv],{type:'text/csv;charset=utf-8;'});const url=URL.createObjectURL(blob);const a=document.createElement('a');a.href=url;a.download='GCHPatchHealth-filtered.csv';a.click();setTimeout(()=>URL.revokeObjectURL(url),500)});
render();</script></body></html>

'@
            $html = $html.Replace('__DATA_JSON__',$json).Replace('__GENERATED_JSON__',$generated)
            $fullPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
            $dir = Split-Path -Path $fullPath -Parent
            if (-not (Test-Path -LiteralPath $dir -PathType Container)) {
                New-Item -ItemType Directory -Path $dir -Force -ErrorAction Stop | Out-Null
            }
            [System.IO.File]::WriteAllText($fullPath, $html, (New-Object System.Text.UTF8Encoding($false)))
            Write-Host ('GCH Patch Health | {0} servers | {1}' -f $items.Count, $fullPath) -ForegroundColor Cyan
            if ($Open) { Invoke-Item -LiteralPath $fullPath }
        } catch {
            Write-Error "HTML report generation failed: $($_.Exception.Message)"
        }
    }
}

function Start-GCHPatchHealthReport {
    <#
    .SYNOPSIS
        Exports AD servers, runs prechecks and patch health, then opens an HTML dashboard.
    .DESCRIPTION
        One-command, standalone workflow using functions in this module.
        Saves collected results to CLIXML before creating the dashboard, allowing
        dashboard regeneration without repeating remote checks.
    .PARAMETER ServerListPath
        Plain text file to write the discovered server names to. Defaults to
        computers.txt alongside this .psm1 file.
    .PARAMETER ReportPath
        Destination HTML report file. Defaults to Reports\GCHPatchHealth.html
        beneath the folder containing this .psm1 file.
    .PARAMETER SearchBase
        Optional AD search base.
    .PARAMETER EnabledOnly
        Export only enabled AD computer accounts.
    .PARAMETER IncludeEvents
        Collect Windows System event-log information.
    .PARAMETER EventLookbackHours
        Hours of event history to collect (default 24).
    .PARAMETER NoProgress
        Suppress progress bars during the full run.
    .PARAMETER PassThru
        Return collected server-health objects to the pipeline.
    .EXAMPLE
        Start-GCHPatchHealthReport
    .EXAMPLE
        Start-GCHPatchHealthReport -EnabledOnly -IncludeEvents -PassThru
    .EXAMPLE
        Start-GCHPatchHealthReport -SearchBase 'OU=Servers,DC=GCDTS,DC=AD'
    .NOTES
        Read-only AD and server checks. Writes server list, CLIXML snapshot and HTML.
        Store reports with approved GCH access controls.
    #>
    [CmdletBinding()]
    param(
        [string]$ServerListPath,
        [string]$ReportPath,
        [string]$SearchBase,
        [switch]$EnabledOnly,
        [switch]$IncludeEvents,
        [ValidateRange(1,720)][int]$EventLookbackHours = 24,
        [switch]$PassThru,
        [switch]$NoProgress
    )
    $needed = @('Export-GCHServerList','Invoke-GCHPatchHealthCheck','Export-GCHPatchHtmlReport')
    foreach ($name in $needed) {
        if (-not (Get-Command $name -CommandType Function -ErrorAction SilentlyContinue)) {
            throw "Required function '$name' is missing from the loaded module."
        }
    }
    $started = Get-Date
    Write-Host ''
    Write-Host 'GCH Infrastructure | Windows Patch Health Report' -ForegroundColor Cyan
    Write-Host ('-' * 78) -ForegroundColor DarkGray
    try {
        if (-not $NoProgress) { Write-Progress -Id 1 -Activity 'GCH | Full patch-health report' -Status 'Stage 1 of 3: Exporting AD server list' -PercentComplete 0 }
        Write-Host '[1/3] Exporting Windows Server list from AD...' -ForegroundColor Cyan
        # Anchor default output to the actual module directory, never C:\ or the caller's current folder.
        if ([string]::IsNullOrWhiteSpace($ServerListPath)) {
            $ServerListPath = Join-Path $PSScriptRoot 'computers.txt'
        }
        if ([string]::IsNullOrWhiteSpace($ReportPath)) {
            $ReportPath = Join-Path (Join-Path $PSScriptRoot 'Reports') 'GCHPatchHealth.html'
        }
        $listPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ServerListPath)
        # Do not delete the previous file before AD discovery; the exporter safely replaces it.
        $ep = @{ Path=$listPath; ErrorAction='Stop' }
        if ($SearchBase) { $ep.SearchBase=$SearchBase }
        if ($EnabledOnly) { $ep.EnabledOnly=$true }
        # PassThru ensures discovery is based on this run, not an old file.
        $ep.PassThru = $true
        $servers = @(Export-GCHServerList @ep |
            Where-Object { -not [string]::IsNullOrWhiteSpace($_) } |
            ForEach-Object { $_.Trim() } | Sort-Object -Unique)
        if (-not (Test-Path -LiteralPath $listPath -PathType Leaf)) { throw "AD server list not created: $listPath" }
        if ($servers.Count -eq 0) { throw 'AD export returned no server names.' }
        Write-Host "Servers discovered: $($servers.Count)" -ForegroundColor Green

        if (-not $NoProgress) { Write-Progress -Id 1 -Activity 'GCH | Full patch-health report' -Status 'Stage 2 of 3: Checking servers' -PercentComplete 33 }
        Write-Host '[2/3] Running alive prechecks and Windows health checks...' -ForegroundColor Cyan
        $cp = @{ ComputerName=$servers; ErrorAction='Stop'; NoProgress=$NoProgress }
        if ($IncludeEvents) {
            $cp.IncludeEvents=$true
            $cp.EventLookbackHours=$EventLookbackHours
        }
        $results = @(Invoke-GCHPatchHealthCheck @cp)
        if ($results.Count -eq 0) { throw 'No patch health results returned.' }
        Write-Host "Results collected: $($results.Count)" -ForegroundColor Green

        # Persist results BEFORE HTML rendering so a failed browser/export step does
        # not force a repeat of all remote checks.
        $fullReportPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ReportPath)
        $reportDir = Split-Path -Path $fullReportPath -Parent
        if (-not (Test-Path -LiteralPath $reportDir -PathType Container)) {
            New-Item -ItemType Directory -Path $reportDir -Force -ErrorAction Stop | Out-Null
        }
        $archive = Join-Path $reportDir ('GCHPatchHealth-{0}.clixml' -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
        $results | Export-Clixml -LiteralPath $archive -Depth 8 -ErrorAction Stop
        Write-Host "Saved results: $archive" -ForegroundColor Green

        if (-not $NoProgress) { Write-Progress -Id 1 -Activity 'GCH | Full patch-health report' -Status 'Stage 3 of 3: Rendering HTML dashboard' -PercentComplete 90 }
        Write-Host '[3/3] Generating and opening dashboard...' -ForegroundColor Cyan
        $results | Export-GCHPatchHtmlReport -Path $fullReportPath -Open -ErrorAction Stop
        if (-not (Test-Path -LiteralPath $fullReportPath -PathType Leaf)) {
            throw "Dashboard not created: $fullReportPath"
        }
        if (-not $NoProgress) { Write-Progress -Id 1 -Activity 'GCH | Full patch-health report' -Completed }
        $duration = (Get-Date) - $started
        Write-Host ('-' * 78) -ForegroundColor DarkGray
        Write-Host "Complete: $($results.Count) servers; dashboard: $fullReportPath" -ForegroundColor Green
        Write-Host ('Duration: {0:hh\:mm\:ss}' -f $duration)
        if ($PassThru) { $results }
    }
    catch {
        if (-not $NoProgress) { Write-Progress -Id 1 -Activity 'GCH | Full patch-health report' -Completed }
        Write-Error "GCH Patch Health workflow failed: $($_.Exception.Message)"
    }
}

function Get-GCHServerHotfixInventory {
    <#
    .SYNOPSIS
        Retrieves one installed hotfix object per KB from Windows servers.
    .DESCRIPTION
        If no ComputerName is specified, discovers enabled Windows Server computer
        accounts from the current AD domain. Collects remotely through WinRM
        using the short hostname provided or returned by AD; no Tanium dependency.
        Uses Win32_QuickFixEngineering, falling back to Get-HotFix if necessary.
        Returns a CollectionFailed row for unreachable servers and a NoRecords
        row when collection succeeds but no QFE entries are returned.
        Win32_QuickFixEngineering and Get-HotFix share a source and do not prove
        complete patch compliance, applicability or cumulative update status.
    .PARAMETER ComputerName
        Single or multiple server names; accepts pipeline input.
    .PARAMETER SearchBase
        Optional AD search base when discovering servers automatically.
    .PARAMETER IncludeDisabled
        Include disabled computer accounts during automatic AD discovery.
    .PARAMETER NoProgress
        Suppress console and Write-Progress output, useful for scheduled tasks.
    .EXAMPLE
        $patches = Get-GCHServerHotfixInventory
        $patches | Out-GridView
    .EXAMPLE
        Get-GCHServerHotfixInventory -ComputerName 'SERVER01' | Format-Table
    .EXAMPLE
        $servers = Get-Content '.\computers.txt'
        Get-GCHServerHotfixInventory -ComputerName $servers | Out-GridView
    .EXAMPLE
        Get-GCHServerHotfixInventory -ComputerName 'SERVER01','SERVER02' |
            Where-Object HotFixID -eq 'KB5082118'
    .NOTES
        Read-only. Requires WinRM for remote queries and ActiveDirectory RSAT only
        for automatic AD discovery. Authorisation and firewall policies apply.
    #>
    [CmdletBinding()]
    param(
        [Parameter(ValueFromPipeline,ValueFromPipelineByPropertyName,Position=0)]
        [Alias('Name','CN','Server')]
        [string[]]$ComputerName,
        [string]$SearchBase,
        [switch]$IncludeDisabled,
        [switch]$NoProgress
    )
    begin {
        $targets = New-Object 'System.Collections.Generic.List[string]'
        $explicitNames = $false
    }
    process {
        foreach ($name in @($ComputerName)) {
            if (-not [string]::IsNullOrWhiteSpace($name)) {
                $targets.Add($name.Trim())
                $explicitNames = $true
            }
        }
    }
    end {
        if (-not $explicitNames) {
            try {
                if (-not $NoProgress) {
                    Write-Host 'GCH Infrastructure | Installed Hotfix Inventory' -ForegroundColor Cyan
                    Write-Host 'Discovering Windows servers from the current AD domain...'
                    Write-Progress -Id 5 -Activity 'GCH | Hotfix inventory' -Status 'Discovering Windows servers in AD' -PercentComplete 0
                }
                Import-Module ActiveDirectory -ErrorAction Stop
                $adParams = @{
                    Filter = 'OperatingSystem -like "*Server*"'
                    Properties = @('Enabled')
                    ErrorAction = 'Stop'
                }
                if ($SearchBase) { $adParams.SearchBase = $SearchBase }
                $adServers = @(Get-ADComputer @adParams)
                if (-not $IncludeDisabled) {
                    $adServers = @($adServers | Where-Object { $_.Enabled -eq $true })
                }
                foreach ($adItem in $adServers) { $targets.Add($adItem.Name) }
            } catch {
                Write-Error ('AD discovery failed: {0}' -f $_.Exception.Message)
                if (-not $NoProgress) { Write-Progress -Id 5 -Activity 'GCH | Hotfix inventory' -Completed }
                return
            }
        }
        $servers = @($targets | Where-Object { $_ -and -not $_.StartsWith('#') } | Sort-Object -Unique)
        if ($servers.Count -eq 0) {
            Write-Warning 'No servers selected for hotfix collection.'
            if (-not $NoProgress) { Write-Progress -Id 5 -Activity 'GCH | Hotfix inventory' -Completed }
            return
        }
        if (-not $NoProgress) { Write-Host ('Servers to check: {0}' -f $servers.Count) -ForegroundColor Cyan }
        $remoteScript = {
            $method = 'Win32_QuickFixEngineering'
            try { $updates = @(Get-CimInstance -ClassName Win32_QuickFixEngineering -ErrorAction Stop) }
            catch {
                $method = 'Get-HotFix'
                $updates = @(Get-HotFix -ErrorAction Stop)
            }
            foreach ($update in $updates) {
                [pscustomobject]@{
                    HotFixID = $update.HotFixID
                    Description = $update.Description
                    InstalledBy = $update.InstalledBy
                    InstalledOn = $update.InstalledOn
                    Caption = $update.Caption
                    CollectionMethod = $method
                }
            }
        }
        $index = 0
        foreach ($server in $servers) {
            $index++
            if (-not $NoProgress) {
                Write-Progress -Id 5 -Activity 'GCH | Hotfix inventory' `
                    -Status ('Checking {0} ({1}/{2})' -f $server,$index,$servers.Count) `
                    -CurrentOperation ('Retrieving QFE records: {0}' -f $server) `
                    -PercentComplete ([int](100 * ($index - 1) / $servers.Count))
                Write-Host ('[{0}/{1}] {2}' -f $index,$servers.Count,$server) -ForegroundColor Cyan
            }
            try {
                $updates = @(Invoke-Command -ComputerName $server -ScriptBlock $remoteScript -ErrorAction Stop)
                if (-not $NoProgress) { Write-Host ('    {0} hotfix records' -f $updates.Count) -ForegroundColor Green }
                if ($updates.Count -eq 0) {
                    [pscustomobject][ordered]@{
                        ComputerName=$server; Status='NoRecords'; HotFixID=$null;
                        Description=$null; InstalledBy=$null; InstalledOn=$null;
                        Caption=$null; CollectionMethod=$null;
                        CollectedAt=Get-Date; ErrorMessage=$null
                    }
                }
                foreach ($update in $updates) {
                    [pscustomobject][ordered]@{
                        ComputerName=$server; Status='Success'; HotFixID=$update.HotFixID;
                        Description=$update.Description; InstalledBy=$update.InstalledBy;
                        InstalledOn=$update.InstalledOn; Caption=$update.Caption;
                        CollectionMethod=$update.CollectionMethod;
                        CollectedAt=Get-Date; ErrorMessage=$null
                    }
                }
            } catch {
                $message = $_.Exception.Message
                if (-not $NoProgress) { Write-Host ('    Failed: {0}' -f $message) -ForegroundColor Yellow }
                [pscustomobject][ordered]@{
                    ComputerName=$server; Status='CollectionFailed'; HotFixID=$null;
                    Description=$null; InstalledBy=$null; InstalledOn=$null;
                    Caption=$null; CollectionMethod=$null;
                    CollectedAt=Get-Date; ErrorMessage=$message
                }
            }
        }
        if (-not $NoProgress) {
            Write-Progress -Id 5 -Activity 'GCH | Hotfix inventory' -Completed
            Write-Host ('Hotfix inventory complete: {0} servers processed.' -f $servers.Count) -ForegroundColor Green
        }
    }
}


function Start-GCHPatchInventoryReport {
    <#
    .SYNOPSIS
        One-command Windows patch inventory across all enabled AD Windows servers.
    .DESCRIPTION
        Discovers servers from the current AD domain by default. On each server,
        collects QFE-installed KBs, Windows Update Agent history and updates
        currently reported as applicable/not installed. Produces CSV, CLIXML,
        and a self-contained searchable HTML report alongside this module.

        A history failure is a historical event, not necessarily a current failure.
        Applicable updates depend on the server's local WUA configuration and
        last-known update catalogue; they do not prove Tanium targeting or policy.
        Search uses the local scan metadata (Online=$false) and does not install,
        download, approve, or reboot anything. Some WUA COM methods may refuse
        execution from PowerShell remoting; those results are explicitly Unknown.
    .PARAMETER ComputerName
        Specific server(s). Defaults to all enabled Windows Server objects in AD.
    .PARAMETER SearchBase
        Restrict default AD discovery to a particular OU or domain DN.
    .PARAMETER IncludeDisabled
        Include disabled AD server accounts during automatic discovery.
    .PARAMETER HistoryCount
        Maximum Windows Update history entries requested per server (default 50).
    .PARAMETER ReportPath
        HTML output path; defaults to Reports\GCHPatchInventory.html under module.
    .PARAMETER NoOpen
        Do not open the HTML report after writing it.
    .PARAMETER PassThru
        Return all individual update rows to the pipeline.
    .PARAMETER NoProgress
        Suppress Write-Progress and per-server terminal messages.
    .EXAMPLE
        Start-GCHPatchInventoryReport
        Discovers all enabled Windows Server objects and opens the patch inventory.
    .EXAMPLE
        Start-GCHPatchInventoryReport -ComputerName SERVER01
        Investigates installed KBs, available updates and update history for one server.
    .EXAMPLE
        Start-GCHPatchInventoryReport -ComputerName $servers -PassThru | Out-GridView
        Reports an existing server list and displays the underlying objects.
    .EXAMPLE
        Start-GCHPatchInventoryReport -SearchBase 'OU=Servers,DC=GCDTS,DC=AD' -NoOpen
        Runs against a particular AD OU and saves the report without opening it.
    .NOTES
        Read-only server operations. Windows PowerShell 5.1 and domain access.
        Uses WinRM; the local WUA API may be blocked by remoting security policy.
        Outputs sensitive server inventory to the module's Reports folder.
    #>
    [CmdletBinding()]
    param(
        [string[]]$ComputerName,
        [string]$SearchBase,
        [switch]$IncludeDisabled,
        [ValidateRange(1,500)][int]$HistoryCount = 50,
        [string]$ReportPath,
        [switch]$NoOpen,
        [switch]$PassThru,
        [switch]$NoProgress
    )
    $started = Get-Date
    if (-not $ComputerName -or @($ComputerName | Where-Object { $_ -and $_.Trim() }).Count -eq 0) {
        Import-Module ActiveDirectory -ErrorAction Stop
        $adParams = @{Filter='OperatingSystem -like "*Server*"';ErrorAction='Stop'}
        if ($SearchBase) { $adParams.SearchBase = $SearchBase }
        $found = @(Get-ADComputer @adParams)
        if (-not $IncludeDisabled) { $found = @($found | Where-Object Enabled -eq $true) }
        $ComputerName = @($found | Select-Object -ExpandProperty Name)
    }
    $targets = @($ComputerName | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } |
        ForEach-Object { $_.Trim() } | Sort-Object -Unique)
    if ($targets.Count -eq 0) { throw 'No Windows servers were discovered or supplied.' }

    Write-Host ''
    Write-Host 'GCH Infrastructure | Windows Update Inventory' -ForegroundColor Cyan
    Write-Host ('-' * 78) -ForegroundColor DarkGray
    Write-Host ('Target servers: {0}' -f $targets.Count)

    # COM objects are instantiated on the target. This is a local WUA read-only
    # search, not an external Tanium or online Windows Update scan.
    $remote = {
        param([int]$MaxHistory)
        $when = Get-Date
        $rows = New-Object 'System.Collections.Generic.List[object]'
        function Add-Row {
            param($Type,$State,$KB,$Title,$Date,$Code,$Method,$Detail)
            $rows.Add([pscustomobject]@{
                RecordType=$Type; State=$State; KB=$KB; Title=$Title;
                EventDate=$Date; ErrorCode=$Code; Source=$Method;
                Detail=$Detail; CollectedAt=$when
            })
        }
        try {
            $qfe = @(Get-CimInstance -ClassName Win32_QuickFixEngineering -ErrorAction Stop)
            foreach ($patch in $qfe) {
                Add-Row 'InstalledQFE' 'Installed' $patch.HotFixID $patch.Description `
                    $patch.InstalledOn '' 'Win32_QuickFixEngineering' $patch.InstalledBy
            }
            if ($qfe.Count -eq 0) {
                Add-Row 'Diagnostic' 'NoQFERecords' '' 'No QFE records returned' $null '' 'QFE' ''
            }
        } catch {
            try {
                $hotfixes = @(Get-HotFix -ErrorAction Stop)
                foreach ($patch in $hotfixes) {
                    Add-Row 'InstalledQFE' 'Installed' $patch.HotFixID $patch.Description `
                        $patch.InstalledOn '' 'Get-HotFix' $patch.InstalledBy
                }
                if ($hotfixes.Count -eq 0) { Add-Row 'Diagnostic' 'NoQFERecords' '' 'No QFE records returned' $null '' 'Get-HotFix' '' }
            } catch {
                Add-Row 'Diagnostic' 'QFEUnavailable' '' 'Installed hotfix inventory could not be collected' `
                    $null '' 'QFE' $_.Exception.Message
            }
        }
        try {
            $session = New-Object -ComObject Microsoft.Update.Session -ErrorAction Stop
            $searcher = $session.CreateUpdateSearcher()
        } catch {
            Add-Row 'Diagnostic' 'WUAUnavailable' '' 'Windows Update Agent could not be initialized' `
                $null '' 'WUA' $_.Exception.Message
            return $rows.ToArray()
        }
        try {
            $total = [int]$searcher.GetTotalHistoryCount()
            $count = [math]::Min($total,$MaxHistory)
            if ($count -gt 0) {
                $history = $searcher.QueryHistory(0,$count)
                foreach ($entry in $history) {
                    $code = [int]$entry.ResultCode
                    $state = switch ($code) { 2 {'Succeeded'} 3 {'SucceededWithErrors'} 4 {'Failed'} 5 {'Aborted'} default {'Other'} }
                    $operation = switch ([int]$entry.Operation) { 1 {'Install'} 2 {'Uninstall'} 3 {'Other'} default {'Unknown'} }
                    $hex = ('0x{0:X8}' -f ([BitConverter]::ToUInt32([BitConverter]::GetBytes([int32]$entry.HResult),0)))
                    $kb = if ($entry.Title -match 'KB\d{5,8}') { $matches[0] } else { '' }
                    Add-Row 'UpdateHistory' $state $kb ([string]$entry.Title) `
                        $entry.Date $hex 'WUAHistory' $operation
                }
            } else {
                Add-Row 'Diagnostic' 'NoHistoryRecords' '' 'No WUA history entries found' $null '' 'WUAHistory' ''
            }
        } catch {
            Add-Row 'Diagnostic' 'HistoryUnavailable' '' 'WUA history could not be queried' `
                $null '' 'WUAHistory' $_.Exception.Message
        }
        try {
            # No online metadata download: use configured local WUA data.
            $searcher.Online = $false
            $found = $searcher.Search('IsInstalled=0 and IsHidden=0')
            if ($found.Updates.Count -eq 0) {
                Add-Row 'Diagnostic' 'NoApplicableUpdates' '' 'WUA reported zero currently applicable non-hidden updates' `
                    $null '' 'WUASearch' 'Based on local WUA metadata, not a Tanium compliance assessment.'
            }
            foreach ($update in $found.Updates) {
                $kb = @($update.KBArticleIDs | ForEach-Object { 'KB' + $_ }) -join ', '
                $state = if ($update.IsDownloaded) { 'DownloadedNotInstalled' } else { 'ApplicableNotInstalled' }
                Add-Row 'ApplicableUpdate' $state $kb ([string]$update.Title) `
                    $null '' 'WUASearch' 'Local WUA applicability; update was not installed at scan time.'
            }
        } catch {
            Add-Row 'Diagnostic' 'ApplicabilityUnknown' '' 'WUA applicability search was not available' `
                $null '' 'WUASearch' $_.Exception.Message
        }
        return $rows.ToArray()
    }
    $data = New-Object 'System.Collections.Generic.List[object]'
    $index=0
    foreach ($server in $targets) {
        $index++
        if (-not $NoProgress) {
            Write-Progress -Id 8 -Activity 'GCH | Windows Update Inventory' `
                -Status ('{0} ({1}/{2})' -f $server,$index,$targets.Count) `
                -PercentComplete ([int](100*($index-1)/$targets.Count))
            Write-Host ('[{0}/{1}] Checking {2}' -f $index,$targets.Count,$server) -ForegroundColor Cyan
        }
        try {
            $items = @(Invoke-Command -ComputerName $server -ScriptBlock $remote `
                -ArgumentList $HistoryCount -ErrorAction Stop)
            foreach ($item in $items) {
                $data.Add([pscustomobject][ordered]@{
                    ComputerName=$server; RecordType=$item.RecordType; State=$item.State;
                    KB=$item.KB; Title=$item.Title; EventDate=$item.EventDate;
                    ErrorCode=$item.ErrorCode; Source=$item.Source; Detail=$item.Detail;
                    CollectedAt=$item.CollectedAt
                })
            }
            if (-not $NoProgress) {
                $qfecount = @($items | Where-Object RecordType -eq 'InstalledQFE').Count
                $pending = @($items | Where-Object RecordType -eq 'ApplicableUpdate').Count
                $blocked = @($items | Where-Object { $_.State -in @('WUAUnavailable','ApplicabilityUnknown') }).Count
                Write-Host ('    Installed QFE: {0} | Applicable not installed: {1} | WUA gaps: {2}' -f $qfecount,$pending,$blocked) -ForegroundColor Green
            }
        } catch {
            $data.Add([pscustomobject][ordered]@{
                ComputerName=$server; RecordType='Diagnostic'; State='ConnectionFailed';
                KB=''; Title='Remote collection failed'; EventDate=$null; ErrorCode='';
                Source='WinRM'; Detail=$_.Exception.Message; CollectedAt=Get-Date
            })
            if (-not $NoProgress) { Write-Host ('    Failed: {0}' -f $_.Exception.Message) -ForegroundColor Yellow }
        }
    }
    if (-not $NoProgress) { Write-Progress -Id 8 -Activity 'GCH | Windows Update Inventory' -Completed }

    if ([string]::IsNullOrWhiteSpace($ReportPath)) {
        $ReportPath = Join-Path (Join-Path $PSScriptRoot 'Reports') 'GCHPatchInventory.html'
    }
    $full = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ReportPath)
    $dir = Split-Path -Parent $full
    if (-not (Test-Path -LiteralPath $dir -PathType Container)) {
        New-Item -Path $dir -ItemType Directory -Force -ErrorAction Stop | Out-Null
    }
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $csv = Join-Path $dir "GCHPatchInventory-$stamp.csv"
    $clixml = Join-Path $dir "GCHPatchInventory-$stamp.clixml"
    $data | Export-Csv -LiteralPath $csv -NoTypeInformation -Encoding UTF8 -ErrorAction Stop
    $data | Export-Clixml -LiteralPath $clixml -Depth 5 -ErrorAction Stop

    # Escape HTML-embedded JSON to avoid inadvertent script termination.
    $json = ConvertTo-Json -InputObject @($data.ToArray()) -Depth 6 -Compress
    $json = $json.Replace('<','\u003c').Replace('>','\u003e').Replace('&','\u0026')
    $page = @'
<!doctype html><html lang="en"><head><meta charset="utf-8"/>
<meta name="viewport" content="width=device-width,initial-scale=1"/>
<title>GCH Windows Update Inventory</title>
<style>
:root{font-family:Segoe UI,Arial,sans-serif;color-scheme:dark}
body{background:#0b1421;color:#e7edf5;margin:0;padding:24px} h1{font-size:25px}
.muted{color:#a8b9cc}.cards{display:flex;gap:12px;flex-wrap:wrap;margin:24px 0}
.card{background:#162437;border:1px solid #31435b;color:#e7edf5;border-radius:9px;padding:16px;text-align:left;cursor:pointer;min-width:170px}
.card strong{display:block;font-size:27px;margin:7px 0}input,select{background:#162437;border:1px solid #42546c;border-radius:7px;color:#f1f5fa;padding:10px;margin:3px}
.tablebox{overflow:auto;max-height:65vh}table{width:100%;border-collapse:collapse;font-size:13px}td,th{padding:9px 12px;text-align:left;border-bottom:1px solid #304055;vertical-align:top}th{position:sticky;top:0;background:#1c2a40;white-space:nowrap}tr:hover{background:#18283a}
.controls{display:flex;gap:8px;flex-wrap:wrap;margin-bottom:12px} .notice{max-width:1000px;line-height:1.5}
</style></head><body>
<h1>GCH | Windows Update Inventory</h1>
<p class="muted notice">Windows QFE installed records, Windows Update Agent history, and currently applicable updates. Historical failures may have been resolved; applicability depends on local WUA scan data and management policy. An unavailable query is not a zero-patch result.</p>
<div class="cards" id="cards"></div>
<div class="controls"><input id="query" placeholder="Search server, KB, error, title" style="min-width:310px"/><select id="type"><option value="all">All records</option><option value="InstalledQFE">Installed QFE</option><option value="ApplicableUpdate">Applicable not installed</option><option value="UpdateHistory">Update history</option><option value="Diagnostic">Diagnostics</option></select><button id="reset" class="card">Clear filters</button></div>
<p id="count" class="muted"></p><div class="tablebox"><table><thead><tr><th>Server</th><th>Type</th><th>State</th><th>KB</th><th>Title</th><th>Date</th><th>Error</th><th>Source</th><th>Detail</th></tr></thead><tbody id="rows"></tbody></table></div>
<script id="dataset" type="application/json">__DATA__</script>
<script>
const records=JSON.parse(document.getElementById('dataset').textContent);
const filter=document.getElementById('type'),search=document.getElementById('query'),body=document.getElementById('rows');
const values=[['All records','all'],['Installed QFE','InstalledQFE'],['Applicable not installed','ApplicableUpdate'],['Update history','UpdateHistory'],['Diagnostics','Diagnostic']];
const el=(tag,txt)=>{const x=document.createElement(tag);x.textContent=txt===null||txt===undefined?'':String(txt);return x};
const cards=document.getElementById('cards');
values.forEach(([name,type])=>{const c=el('button','');c.className='card';c.append(el('span',name));c.append(el('strong',type==='all'?records.length:records.filter(r=>r.RecordType===type).length));c.addEventListener('click',()=>{filter.value=type;render()});cards.append(c)});
function render(){const q=search.value.toLowerCase().trim(),type=filter.value;body.replaceChildren();
const matches=records.filter(r=>(type==='all'||r.RecordType===type)&&(!q||[r.ComputerName,r.State,r.KB,r.Title,r.Detail,r.ErrorCode].some(v=>String(v??'').toLowerCase().includes(q))));
document.getElementById('count').textContent=matches.length+' of '+records.length+' records';
for(const r of matches.slice(0,6000)){const tr=document.createElement('tr');for(const key of ['ComputerName','RecordType','State','KB','Title','EventDate','ErrorCode','Source','Detail'])tr.append(el('td',r[key]));body.append(tr)}
if(matches.length>6000)document.getElementById('count').textContent+=' (first 6000 rows displayed; use search to narrow)';}
filter.addEventListener('change',render);search.addEventListener('input',render);
document.getElementById('reset').addEventListener('click',()=>{filter.value='all';search.value='';render()});render();
</script></body></html>
'@
    $page = $page.Replace('__DATA__',$json)
    [System.IO.File]::WriteAllText($full,$page,(New-Object System.Text.UTF8Encoding($false)))
    Write-Host ('Windows update inventory saved: {0}' -f $full) -ForegroundColor Green
    Write-Host ('CSV: {0}' -f $csv) -ForegroundColor Green
    Write-Host ('CLIXML: {0}' -f $clixml) -ForegroundColor Green
    Write-Host ('Duration: {0:hh\:mm\:ss}' -f ((Get-Date)-$started))
    if (-not $NoOpen) { Invoke-Item -LiteralPath $full }
    if ($PassThru) { $data.ToArray() }
}

function Get-GCHPatchMenu {
    <#
    .SYNOPSIS
        Displays GCH patch toolkit function descriptions and quick commands.
    .EXAMPLE
        Get-GCHPatchMenu
    #>
    [CmdletBinding()]
    param()
    Write-Host ''
    Write-Host 'GCH Infrastructure | Windows Patch Tools' -ForegroundColor Cyan
    Write-Host ('-' * 78) -ForegroundColor DarkGray
    Write-Host ('{0,-32} {1}' -f 'Export-GCHServerList', 'Export AD Windows Server names to text')
    Write-Host ('{0,-32} {1}' -f 'Get-GCHServerPatchHealth', 'Direct Windows health; one object per server')
    Write-Host ('{0,-32} {1}' -f 'Invoke-GCHPatchHealthCheck', 'Alive precheck + Windows health; one per server')
    Write-Host ('{0,-32} {1}' -f 'Get-GCHServerHotfixInventory', 'All QFE hotfixes; one object per installed KB')
    Write-Host ('{0,-32} {1}' -f 'Export-GCHPatchHtmlReport', 'Build interactive HTML from existing health results')
    Write-Host ('{0,-32} {1}' -f 'Start-GCHPatchHealthReport', 'Full AD discovery, checks, archive, HTML dashboard')
    Write-Host ('{0,-32} {1}' -f 'Start-GCHPatchInventoryReport', 'One-command QFE, WUA history and applicability report')
    Write-Host ('{0,-32} {1}' -f 'Get-GCHPatchMenu', 'Show this command reference')
    Write-Host ''
    Write-Host ('Module folder: {0}' -f $PSScriptRoot) -ForegroundColor DarkGray
    Write-Host 'Quick Commands | One command per workflow' -ForegroundColor Cyan
    Write-Host ('-' * 78) -ForegroundColor DarkGray
    Write-Host 'Start-GCHPatchHealthReport -EnabledOnly -IncludeEvents'
    Write-Host 'Start-GCHPatchInventoryReport'
    Write-Host 'Start-GCHPatchInventoryReport -ComputerName SERVER01'

}

Export-ModuleMember -Function @(
    'Get-GCHServerPatchHealth',
    'Invoke-GCHPatchHealthCheck',
    'Export-GCHServerList',
    'Export-GCHPatchHtmlReport',
    'Start-GCHPatchHealthReport',
    'Get-GCHPatchMenu',
    'Get-GCHServerHotfixInventory',
    'Start-GCHPatchInventoryReport'
)
