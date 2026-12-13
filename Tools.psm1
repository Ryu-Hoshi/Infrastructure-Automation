function Get-Computer {
    <#
    .SYNOPSIS
        Discovers AD computers and queries Windows inventory over DCOM.
    .DESCRIPTION
        Returns one object per reachable server, or failed targets with IncludeOffline.
        ADOnly returns AD inventory without a live CIM query. MemberOf contains
        direct group memberships only (excluding the primary group). Group names
        are derived from the group distinguished names, without extra AD queries.
    .PARAMETER ComputerName
        Optional single AD computer name or FQDN.
    .PARAMETER SearchBase
        Optional AD OU distinguished name.
    .PARAMETER NameFilter
        Wildcard filter for server discovery.
    .PARAMETER TimeoutSeconds
        CIM operation timeout in seconds.
    .PARAMETER IncludeOffline
        Include servers whose live query fails.
    .PARAMETER ADOnly
        Skip live CIM queries and return all matching AD computer objects.
    .EXAMPLE
        Get-Computer -ADOnly | Out-GridView
    .EXAMPLE
        (Get-Computer -ComputerName SERVER01 -ADOnly).MemberOf | Out-GridView
    .EXAMPLE
        Get-Computer -NameFilter 'BAT-*' -IncludeOffline | Out-GridView
    .EXAMPLE
        Get-Computer -ComputerName SERVER01
    #>
    [CmdletBinding()]
    param(
        [string]$ComputerName,

        [string]$SearchBase,

        [string]$NameFilter = '*',

        [int]$TimeoutSeconds = 5,

        [switch]$IncludeOffline,

        [switch]$ADOnly
    )

    Import-Module ActiveDirectory -ErrorAction Stop

    $Properties = @(
        'OperatingSystem',
        'OperatingSystemVersion',
        'IPv4Address',
        'LastLogonDate',
        'Enabled',
        'DNSHostName',
        'CanonicalName',
        'WhenCreated',
        'MemberOf'
    )

    # Retrieve a single computer or all domain servers.
    if ($ComputerName) {

        if ($ComputerName -match '\.') {
            # Support fully qualified domain names.
            $Servers = @(
                Get-ADComputer `
                    -Filter { DNSHostName -eq $ComputerName } `
                    -Properties $Properties `
                    -ErrorAction Stop
            )
        }
        else {
            # Direct AD lookup for a single computer.
            $Servers = @(
                Get-ADComputer `
                    -Identity $ComputerName `
                    -Properties $Properties `
                    -ErrorAction Stop
            )
        }
    }
    else {
        $ADParams = @{
            Filter     = "OperatingSystem -like '*Server*'"
            Properties = $Properties
        }

        if ($SearchBase) {
            $ADParams.SearchBase = $SearchBase
        }

        $Servers = @(
            Get-ADComputer @ADParams |
                Where-Object { $_.Name -like $NameFilter } |
                Sort-Object Name
        )
    }

    foreach ($Server in $Servers) {

        # Extract the first RDN, respecting escaped commas in group names.
        $Groups = @(
            foreach ($GroupDN in ($Server.MemberOf | Sort-Object)) {
                if (-not $GroupDN) { continue }
                $Rdn = [regex]::Match($GroupDN, '^(?:\\.|[^,\\])*').Value
                $GroupName = $Rdn -replace '^CN=', ''
                # Decode escaped punctuation; retain hex escapes as supplied by AD.
                $GroupName = $GroupName -replace '\\([,=+<>#;"\\ ])', '$1'
                [PSCustomObject]@{
                    Name              = $GroupName
                    DistinguishedName = [string]$GroupDN
                }
            }
        )

        # A canonical path can contain escaped slashes in object names.
        $OUPath = if ($Server.CanonicalName) {
            $Server.CanonicalName -replace '(?<!\\)/(?:\\.|[^/])*$', ''
        }
        else { $null }

        $Result = [ordered]@{
            ComputerName    = $Server.Name
            DNSHostName     = $Server.DNSHostName
            CanonicalName   = $Server.CanonicalName
            OUPath          = $OUPath
            WhenCreated     = $Server.WhenCreated
            GroupCount      = $Groups.Count
            GroupNames      = ($Groups.Name -join '; ')
            MemberOf        = $Groups
            OperatingSystem = $Server.OperatingSystem
            OSVersion       = $Server.OperatingSystemVersion
            IPAddress       = $Server.IPv4Address
            LastBoot        = $null
            UptimeDays      = $null
            TotalMemoryGB   = $null
            LogicalCPUs     = $null
            LastLogon       = $Server.LastLogonDate
            Enabled         = $Server.Enabled
            Status          = 'Unknown'
            CollectionError = $null
        }

        if ($ADOnly) {
            $Result.Status = 'AD Only'
            [PSCustomObject]$Result
            continue
        }

        $Computer = if ($Server.DNSHostName) {
            $Server.DNSHostName
        }
        else {
            $Server.Name
        }

        $Session = $null

        try {
            # DCOM avoids requiring WinRM.
            $Options = New-CimSessionOption -Protocol Dcom

            $Session = New-CimSession `
                -ComputerName $Computer `
                -SessionOption $Options `
                -OperationTimeoutSec $TimeoutSeconds `
                -ErrorAction Stop

            $OS = Get-CimInstance `
                -ClassName Win32_OperatingSystem `
                -CimSession $Session `
                -ErrorAction Stop

            $CS = Get-CimInstance `
                -ClassName Win32_ComputerSystem `
                -CimSession $Session `
                -ErrorAction Stop

            $BootTime = $OS.LastBootUpTime
            $Uptime = (Get-Date) - $BootTime

            $Result.OperatingSystem = $OS.Caption
            $Result.OSVersion = $OS.Version
            $Result.LastBoot = $BootTime
            $Result.UptimeDays = [math]::Round(
                $Uptime.TotalDays, 2
            )
            $Result.TotalMemoryGB = [math]::Round(
                $CS.TotalPhysicalMemory / 1GB, 2
            )
            $Result.LogicalCPUs = $CS.NumberOfLogicalProcessors
            $Result.Status = 'Online'
        }
        catch {
            $Result.Status = 'Query Failed'
            $Result.CollectionError = $_.Exception.Message
        }
        finally {
            if ($Session) {
                Remove-CimSession $Session
            }
        }

        # Stream results immediately to the pipeline.
        if (
            $Result.Status -eq 'Online' -or
            $IncludeOffline -or
            $ComputerName
        ) {
            [PSCustomObject]$Result
        }
            }
}






function Get-ServerHealth {
    <#
    .SYNOPSIS
        Collects Windows or Linux server health snapshots.
    .DESCRIPTION
        Uses DCOM for Windows and SSH for Linux. Auto may attempt SSH after Windows fails.
    .PARAMETER ComputerName
        Target names or pipeline objects.
    .PARAMETER Platform
        Auto, Windows or Linux.
    .PARAMETER TimeoutSeconds
        CIM operation timeout in seconds.
    .PARAMETER MemoryWarningPct
        Memory utilisation warning threshold.
    .PARAMETER CPUWarningPct
        CPU utilisation warning threshold.
    .PARAMETER DiskWarningPct
        Disk utilisation warning threshold.
    .PARAMETER DiskLatencyWarningMs
        Disk latency warning threshold in milliseconds.
    .PARAMETER SSHUser
        Optional Linux SSH username.
    .PARAMETER CheckSMB
        Check TCP 445 and Windows SMB service.
    .EXAMPLE
        Get-ServerHealth -ComputerName SERVER01,SERVER02 -Platform Windows | Out-GridView
    .EXAMPLE
        Get-Computer | Get-ServerHealth -Platform Windows
    #>
    [CmdletBinding()]
    param(
        [Parameter(
            Mandatory,
            ValueFromPipeline,
            ValueFromPipelineByPropertyName
        )]
        [Alias('Name', 'DNSHostName')]
        [string[]]$ComputerName,

        [ValidateSet('Auto', 'Windows', 'Linux')]
        [string]$Platform = 'Auto',

        [int]$TimeoutSeconds = 5,

        [int]$MemoryWarningPct = 85,

        [int]$CPUWarningPct = 90,

        [int]$DiskWarningPct = 90,

        [int]$DiskLatencyWarningMs = 30,

        [string]$SSHUser,

        [switch]$CheckSMB
    )

    begin {
        $CimOptions = New-CimSessionOption -Protocol Dcom

        $SSHCommand = Get-Command ssh.exe `
            -ErrorAction SilentlyContinue

        # Executed remotely only for Linux targets.
        $LinuxScript = @'
LC_ALL=C
export LC_ALL

OS=$(awk -F= '/^PRETTY_NAME=/ {
    gsub(/"/,"",$2); print $2; exit
}' /etc/os-release 2>/dev/null)
[ -z "$OS" ] && OS=$(uname -s)

HOST=$(hostname)
KERNEL=$(uname -r)
CPUS=$(getconf _NPROCESSORS_ONLN 2>/dev/null)
UPTIME=$(cut -d. -f1 /proc/uptime 2>/dev/null)

awk '
/^MemTotal:/ {total=$2}
/^MemAvailable:/ {avail=$2}
/^MemFree:/ {free=$2}
END {
    if (avail==0) avail=free
    if (total>0) {
        printf "MEMTOTAL=%.3f\n",total/1048576
        printf "MEMFREE=%.3f\n",avail/1048576
    }
}' /proc/meminfo

read_cpu() {
    awk '/^cpu / {
        idle=$5+$6
        total=0
        for(i=2;i<=NF;i++) total+=$i
        print idle,total
        exit
    }' /proc/stat
}

read IDLE1 TOTAL1 <<EOF
$(read_cpu)
EOF
sleep 1
read IDLE2 TOTAL2 <<EOF
$(read_cpu)
EOF

CPU=$(awk -v i1="$IDLE1" -v i2="$IDLE2" \
-v t1="$TOTAL1" -v t2="$TOTAL2" \
'BEGIN {
    d=t2-t1
    if(d>0) printf "%.2f",100*(1-(i2-i1)/d)
}')

echo "HOST=$HOST"
echo "OS=$OS"
echo "KERNEL=$KERNEL"
echo "CPUS=$CPUS"
echo "UPTIME=$UPTIME"
echo "CPU=$CPU"

# Fixed-width POSIX df output, in 1 KB blocks.
df -P -k -l 2>/dev/null | awk '
NR>1 && $2>0 {
    gsub(/%/,"",$5)
    if ($6 ~ /^\/(dev|run|sys|proc)($|\/)/) next
    if ($1 ~ /^(tmpfs|devtmpfs|overlay)$/) next
    print "DISK=" $6 "|" $5 "|" $4 "|" $2
}'
'@
    }

    process {
        foreach ($Computer in $ComputerName) {

            if ([string]::IsNullOrWhiteSpace($Computer)) {
                continue
            }

            $Computer = $Computer.Trim()
            $Session = $null
            $Errors = @()
            $DiskDetails = @()
            $OperatingSystem = $null
            $OSVersion = $null
            $LastBoot = $null
            $UptimeDays = $null
            $CPU = $null
            $LogicalCPUs = $null
            $MemoryTotal = $null
            $MemoryFree = $null
            $MemoryUsedPct = $null
            $WorstDiskPct = $null
            $DiskLatencyMs = $null
            $SMBPort445 = $null
            $SMBService = $null
            $DetectedPlatform = $null
            $Success = $false

            # Windows collection
            if ($Platform -in @('Auto', 'Windows')) {
                try {
                    $Session = New-CimSession `
                        -ComputerName $Computer `
                        -SessionOption $CimOptions `
                        -OperationTimeoutSec $TimeoutSeconds `
                        -ErrorAction Stop

                    $OS = Get-CimInstance `
                        -ClassName Win32_OperatingSystem `
                        -CimSession $Session `
                        -ErrorAction Stop

                    $CS = Get-CimInstance `
                        -ClassName Win32_ComputerSystem `
                        -CimSession $Session `
                        -ErrorAction Stop

                    $OperatingSystem = $OS.Caption
                    $OSVersion = $OS.Version
                    $LogicalCPUs = $CS.NumberOfLogicalProcessors
                    $MemoryTotal = [math]::Round(
                        $CS.TotalPhysicalMemory / 1GB, 2
                    )

                    $MemoryFree = [math]::Round(
                        $OS.FreePhysicalMemory / 1MB, 2
                    )

                    if ($MemoryTotal -gt 0) {
                        $MemoryUsedPct = [math]::Round(
                            100 * (1 - $MemoryFree / $MemoryTotal), 1
                        )
                    }

                    $LastBoot = $OS.LastBootUpTime
                    $UptimeDays = [math]::Round(
                        ((Get-Date) - $LastBoot).TotalDays, 2
                    )

                    # Fixed disks only.
                    $Disks = @(
                        Get-CimInstance `
                            -ClassName Win32_LogicalDisk `
                            -Filter 'DriveType=3' `
                            -CimSession $Session `
                            -ErrorAction Stop
                    )

                    foreach ($Disk in $Disks) {
                        if ($Disk.Size -gt 0) {
                            $UsedPct = [math]::Round(
                                100 * (1 - $Disk.FreeSpace / $Disk.Size), 1
                            )

                            $FreeGB = [math]::Round(
                                $Disk.FreeSpace / 1GB, 1
                            )

                            $DiskDetails += (
                                '{0} {1}% used ({2} GB free)' -f
                                $Disk.DeviceID, $UsedPct, $FreeGB
                            )

                            if (
                                $null -eq $WorstDiskPct -or
                                $UsedPct -gt $WorstDiskPct
                            ) {
                                $WorstDiskPct = $UsedPct
                            }
                        }
                    }

                    # Performance counters can occasionally be
                    # unavailable, so they are non-fatal.
                    try {
                        $Proc = Get-CimInstance `
                            -ClassName Win32_PerfFormattedData_PerfOS_Processor `
                            -Filter "Name='_Total'" `
                            -CimSession $Session `
                            -ErrorAction Stop

                        $CPU = [math]::Round(
                            [double]$Proc.PercentProcessorTime, 1
                        )
                    }
                    catch {
                        $Errors += 'CPU counter unavailable'
                    }

                    try {
                        $PerfDisk = Get-CimInstance `
                            -ClassName Win32_PerfFormattedData_PerfDisk_PhysicalDisk `
                            -Filter "Name='_Total'" `
                            -CimSession $Session `
                            -ErrorAction Stop

                        # Counter is in seconds; convert to ms.
                        $DiskLatencyMs = [math]::Round(
                            [double]$PerfDisk.AvgDisksecPerTransfer *
                            1000, 2
                        )
                    }
                    catch {
                        $Errors += 'Disk latency counter unavailable'
                    }

                    if ($CheckSMB) {
                        try {
                            $Service = Get-CimInstance `
                                -ClassName Win32_Service `
                                -Filter "Name='LanmanServer'" `
                                -CimSession $Session `
                                -ErrorAction Stop

                            $SMBService = $Service.State
                        }
                        catch {
                            $Errors += 'SMB service query unavailable'
                        }
                    }

                    $DetectedPlatform = 'Windows'
                    $Success = $true
                }
                catch {
                    $Errors += "Windows: $($_.Exception.Message)"
                }
                finally {
                    if ($null -ne $Session) {
                        Remove-CimSession $Session -ErrorAction SilentlyContinue
                    }
                }
            }

            # Linux collection using SSH.
            if (-not $Success -and
                $Platform -in @('Auto', 'Linux')) {

                if (-not $SSHCommand) {
                    $Errors += 'OpenSSH client not installed'
                }
                else {
                    try {
                        $Target = if ($SSHUser) {
                            "${SSHUser}@${Computer}"
                        }
                        else {
                            $Computer
                        }

                        $SSHArgs = @(
                            '-T',
                            '-o', 'BatchMode=yes',
                            '-o', "ConnectTimeout=$TimeoutSeconds",
                            '-o', 'StrictHostKeyChecking=yes',
                            $Target,
                            'sh -s'
                        )

                        $RawOutput = @(
                            $LinuxScript | & $SSHCommand.Source `
                                @SSHArgs 2>$null
                        )

                        if ($LASTEXITCODE -ne 0) {
                            throw "SSH returned exit code $LASTEXITCODE"
                        }

                        $Info = @{}
                        $LinuxDisks = @()

                        foreach ($Line in $RawOutput) {
                            if ($Line -match '^DISK=(.*)$') {
                                $LinuxDisks += $Matches[1]
                            }
                            elseif ($Line -match '^([^=]+)=(.*)$') {
                                $Info[$Matches[1]] = $Matches[2]
                            }
                        }

                        if (-not $Info.ContainsKey('OS') -or
                            -not $Info.ContainsKey('MEMTOTAL')) {
                            throw 'Incomplete Linux inventory'
                        }

                        $OperatingSystem = $Info.OS
                        $OSVersion = $Info.KERNEL
                        $LogicalCPUs = [int]$Info.CPUS
                        $MemoryTotal = [math]::Round(
                            [double]$Info.MEMTOTAL, 2
                        )
                        $MemoryFree = [math]::Round(
                            [double]$Info.MEMFREE, 2
                        )
                        $MemoryUsedPct = [math]::Round(
                            100 * (1 - $MemoryFree / $MemoryTotal), 1
                        )
                        $CPU = [math]::Round(
                            [double]$Info.CPU, 1
                        )

                        $UptimeDays = [math]::Round(
                            [double]$Info.UPTIME / 86400, 2
                        )

                        # Approximate boot time from uptime.
                        $LastBoot = (Get-Date).AddSeconds(
                            -[double]$Info.UPTIME
                        )

                        foreach ($Entry in $LinuxDisks) {
                            $Parts = $Entry -split '\|'

                            if ($Parts.Count -ge 4) {
                                $UsedPct = [double]$Parts[1]
                                $FreeGB = [math]::Round(
                                    [double]$Parts[2] / 1048576, 1
                                )

                                $DiskDetails += (
                                    '{0} {1}% used ({2} GB free)' -f
                                    $Parts[0], $UsedPct, $FreeGB
                                )

                                if (
                                    $null -eq $WorstDiskPct -or
                                    $UsedPct -gt $WorstDiskPct
                                ) {
                                    $WorstDiskPct = $UsedPct
                                }
                            }
                        }

                        $DetectedPlatform = 'Linux'
                        $Success = $true
                    }
                    catch {
                        $Errors += "Linux: $($_.Exception.Message)"
                    }
                }
            }

            # Optional SMB TCP port check.
            # This checks TCP reachability, NOT share performance.
            if ($CheckSMB -and $Success) {
                try {
                    $Tcp = New-Object System.Net.Sockets.TcpClient
                    try {
                        $Async = $Tcp.BeginConnect(
                            $Computer, 445, $null, $null
                        )

                        if ($Async.AsyncWaitHandle.WaitOne(1000)) {
                            try {
                                $Tcp.EndConnect($Async)
                                $SMBPort445 = $true
                            }
                            catch {
                                $SMBPort445 = $false
                            }
                        }
                        else {
                            $SMBPort445 = $false
                        }
                    }
                    finally {
                        $Tcp.Close()
                    }
                }
                catch {
                    $SMBPort445 = $false
                }
            }

            # Determine snapshot health.
            $Health = if (-not $Success) {
                'Query Failed'
            }
            elseif (
                ($null -ne $MemoryUsedPct -and
                    $MemoryUsedPct -ge $MemoryWarningPct) -or
                ($null -ne $CPU -and
                    $CPU -ge $CPUWarningPct) -or
                ($null -ne $WorstDiskPct -and
                    $WorstDiskPct -ge $DiskWarningPct) -or
                ($null -ne $DiskLatencyMs -and
                    $DiskLatencyMs -ge $DiskLatencyWarningMs)
            ) {
                'Warning'
            }
            elseif (
                $null -eq $CPU -or
                $null -eq $WorstDiskPct -or
                ($DetectedPlatform -eq 'Windows' -and
                    $null -eq $DiskLatencyMs)
            ) {
                'Incomplete'
            }
            else {
                'Healthy'
            }

            if ($CheckSMB -and $Success -and
                ($SMBPort445 -eq $false -or
                ($DetectedPlatform -eq 'Windows' -and
                    $SMBService -ne 'Running'))) {
                $Health = 'Warning'
            }

            # Every server produces exactly one result object.
            [PSCustomObject]@{
                ComputerName  = $Computer
                Platform      = $DetectedPlatform
                OperatingSystem = $OperatingSystem
                OSVersion     = $OSVersion
                HealthStatus  = $Health
                CPUPercent    = $CPU
                LogicalCPUs   = $LogicalCPUs
                MemoryUsedPct = $MemoryUsedPct
                MemoryTotalGB = $MemoryTotal
                MemoryFreeGB  = $MemoryFree
                WorstDiskPct  = $WorstDiskPct
                DiskLatencyMs = $DiskLatencyMs
                Disks         = $DiskDetails -join '; '
                SMBPort445    = $SMBPort445
                SMBService    = $SMBService
                LastBoot      = $LastBoot
                UptimeDays    = $UptimeDays
                CheckedAt     = Get-Date
                Errors        = $Errors -join ' | '
            }
        }
    }
}






function Get-NetworkConfiguration {
    <#
    .SYNOPSIS
        Collects Windows Server network configuration for backup.

    .DESCRIPTION
        Retrieves network configuration from local or remote
        Windows computers using Windows networking cmdlets.

        Captures IP addresses, subnet masks, gateways,
        DNS servers, DHCP, MAC addresses, interface metrics
        and other useful recovery information.

        Returns one PowerShell object per network adapter.

        Remote collection uses PowerShell Remoting (WinRM).
        Does not require VMware or VMware Tools.

        Read-only. No configuration changes are performed.

    .PARAMETER ComputerName
        One or more Windows computer names.
        Defaults to the local computer.

        Accepts computer names from the pipeline.

    .PARAMETER Credential
        Optional credentials for remote connections.

    .EXAMPLE
        Get-NetworkConfiguration | Out-GridView

    .EXAMPLE
        Get-NetworkConfiguration -ComputerName SERVER01

    .EXAMPLE
        Get-NetworkConfiguration -ComputerName SERVER01,SERVER02 |
            Out-GridView

    .EXAMPLE
        Get-ADComputer -Filter * |
            Get-NetworkConfiguration |
            Out-GridView

    .EXAMPLE
        Get-NetworkConfiguration -ComputerName SERVER01 |
            Export-Csv C:\Reports\NetworkBackup.csv -NoTypeInformation
    #>

    [CmdletBinding()]
    param(
        [Parameter(
            ValueFromPipeline = $true,
            ValueFromPipelineByPropertyName = $true
        )]
        [Alias('Name', 'DNSHostName')]
        [string[]]$ComputerName = @($env:COMPUTERNAME),

        [PSCredential]$Credential
    )

    begin {
        $Computers = [System.Collections.Generic.List[string]]::new()
        $CollectedAt = Get-Date

        # Network collection runs inside each target computer
        $Collector = {

            function ConvertTo-SubnetMask {
                param([int]$Prefix)

                if ($Prefix -lt 0 -or $Prefix -gt 32) {
                    return $null
                }

                $Octets = for ($i = 0; $i -lt 4; $i++) {

                    $Bits = [math]::Max(
                        0,
                        [math]::Min(8, $Prefix - ($i * 8))
                    )

                    if ($Bits -eq 0) {
                        0
                    }
                    else {
                        [int](256 - [math]::Pow(2, 8 - $Bits))
                    }
                }

                $Octets -join '.'
            }

            $Adapters = @(Get-NetAdapter -ErrorAction Stop)

            foreach ($Adapter in $Adapters) {

                $Index = $Adapter.ifIndex
                $Warnings = @()

                $IPAddresses = @(
                    Get-NetIPAddress `
                        -InterfaceIndex $Index `
                        -ErrorAction SilentlyContinue
                )

                $IPv4 = @(
                    $IPAddresses |
                        Where-Object AddressFamily -eq IPv4
                )

                $IPv6 = @(
                    $IPAddresses |
                        Where-Object AddressFamily -eq IPv6
                )

                $DNS = @(
                    Get-DnsClientServerAddress `
                        -InterfaceIndex $Index `
                        -ErrorAction SilentlyContinue |
                    ForEach-Object { $_.ServerAddresses } |
                    Where-Object { $_ } |
                    Select-Object -Unique
                )

                $Routes = @(
                    Get-NetRoute `
                        -InterfaceIndex $Index `
                        -ErrorAction SilentlyContinue |
                    Where-Object {
                        $_.DestinationPrefix -in @(
                            '0.0.0.0/0',
                            '::/0'
                        )
                    }
                )

                $IPv4Settings = Get-NetIPInterface `
                    -InterfaceIndex $Index `
                    -AddressFamily IPv4 `
                    -ErrorAction SilentlyContinue |
                    Select-Object -First 1

                $DNSClient = Get-DnsClient `
                    -InterfaceIndex $Index `
                    -ErrorAction SilentlyContinue |
                    Select-Object -First 1

                $IPv4Masks = @(
                    foreach ($IP in $IPv4) {
                        "{0}: {1}" -f (
                            $IP.IPAddress
                        ), (
                            ConvertTo-SubnetMask $IP.PrefixLength
                        )
                    }
                )

                if ($IPv4.Count -eq 0) {
                    $Warnings += 'No IPv4 address'
                }

                if ($DNS.Count -eq 0) {
                    $Warnings += 'No DNS servers'
                }

                if ($Routes.Count -eq 0) {
                    $Warnings += 'No default gateway'
                }

                $BackupStatus = if ($Warnings.Count -gt 0) {
                    'REVIEW'
                }
                else {
                    'COLLECTED'
                }

                [pscustomobject]@{
                    ComputerName      = $env:COMPUTERNAME
                    InterfaceAlias    = $Adapter.Name
                    InterfaceIndex    = $Index
                    InterfaceDesc     = $Adapter.InterfaceDescription
                    MACAddress        = $Adapter.MacAddress
                    NetworkStatus     = [string]$Adapter.Status
                    LinkSpeed         = [string]$Adapter.LinkSpeed

                    IPv4Address       = (
                        $IPv4.IPAddress -join '; '
                    )

                    IPv6Address       = (
                        $IPv6.IPAddress -join '; '
                    )

                    SubnetMask        = (
                        $IPv4Masks -join '; '
                    )

                    PrefixLength      = (
                        @(
                            $IPv4 | ForEach-Object {
                                "$($_.IPAddress)/$($_.PrefixLength)"
                            }
                        ) -join '; '
                    )

                    DefaultGateway    = (
                        @(
                            $Routes |
                                ForEach-Object { $_.NextHop } |
                                Where-Object { $_ } |
                                Select-Object -Unique
                        ) -join '; '
                    )

                    DNSServers        = ($DNS -join '; ')

                    DNSDomainSuffix   = $DNSClient.ConnectionSpecificSuffix

                    DHCPEnabled       = (
                        [string]$IPv4Settings.Dhcp
                    )

                    InterfaceMetric   = $IPv4Settings.InterfaceMetric

                    BackupStatus      = $BackupStatus
                    Warning           = ($Warnings -join '; ')
                    CollectionError   = $null
                    CollectedAt       = Get-Date
                }
            }
        }
    }

    process {
        foreach ($Computer in $ComputerName) {
            if (-not [string]::IsNullOrWhiteSpace($Computer)) {
                [void]$Computers.Add($Computer)
            }
        }
    }

    end {
        $Targets = @($Computers | Select-Object -Unique)
        $i = 0

        try {
            foreach ($Computer in $Targets) {

                $i++

                Write-Progress `
                    -Activity 'Collecting Windows Network Configuration' `
                    -Status "$i / $($Targets.Count): $Computer" `
                    -PercentComplete ([int](100 * $i / $Targets.Count))

                Write-Verbose "Querying $Computer"

                try {
                    $IsLocal = $Computer -in @(
                        '.',
                        'localhost',
                        $env:COMPUTERNAME
                    )

                    if ($IsLocal) {
                        $Results = @(& $Collector)
                    }
                    else {
                        $Params = @{
                            ComputerName = $Computer
                            ScriptBlock  = $Collector
                            ErrorAction  = 'Stop'
                        }

                        if ($Credential) {
                            $Params.Credential = $Credential
                        }

                        $Results = @(
                            Invoke-Command @Params
                        )
                    }

                    if ($Results.Count -eq 0) {
                        throw 'No network adapter information returned.'
                    }

                    foreach ($Result in $Results) {
                        $Result
                    }
                }
                catch {

                    Write-Warning (
                        "Unable to query {0}: {1}" -f
                        $Computer, $_.Exception.Message
                    )

                    [pscustomobject]@{
                        ComputerName      = $Computer
                        InterfaceAlias    = $null
                        InterfaceIndex    = $null
                        InterfaceDesc     = $null
                        MACAddress        = $null
                        NetworkStatus     = $null
                        LinkSpeed         = $null
                        IPv4Address       = $null
                        IPv6Address       = $null
                        SubnetMask        = $null
                        PrefixLength      = $null
                        DefaultGateway    = $null
                        DNSServers        = $null
                        DNSDomainSuffix   = $null
                        DHCPEnabled       = $null
                        InterfaceMetric   = $null
                        BackupStatus      = 'FAILED'
                        Warning           = 'Remote collection failed'
                        CollectionError   = $_.Exception.Message
                        CollectedAt       = $CollectedAt
                    }
                }
            }
        }
        finally {
            Write-Progress `
                -Activity 'Collecting Windows Network Configuration' `
                -Completed
        }
    }
}


function Invoke-ToolsCimQuery {
    <#
    .SYNOPSIS
        Internal helper for read-only CIM collection and session cleanup.
    .EXAMPLE
        Invoke-ToolsCimQuery -ComputerName SERVER01 -TimeoutSeconds 15 -Collector { param($Session) Get-CimInstance Win32_OperatingSystem -CimSession $Session }
    #>
    param([string]$ComputerName, [int]$TimeoutSeconds, [scriptblock]$Collector)
    $Session = $null
    try {
        $Session = New-CimSession -ComputerName $ComputerName -SessionOption (New-CimSessionOption -Protocol Dcom) -OperationTimeoutSec $TimeoutSeconds -ErrorAction Stop
        $Rows = @(& $Collector $Session)
        if ($Rows.Count -eq 0) {
            [pscustomobject]@{ ComputerName = $ComputerName; QueryStatus = 'No Results'; CollectionError = $null }
        } else {
            foreach ($Row in $Rows) {
                $Row | Add-Member -NotePropertyMembers @{ ComputerName = $ComputerName; QueryStatus = 'Success'; CollectionError = $null; CollectedAt = Get-Date } -Force
                $Row
            }
        }
    } catch {
        Write-Warning "$ComputerName : $($_.Exception.Message)"
        [pscustomobject]@{ ComputerName = $ComputerName; QueryStatus = 'Failed'; CollectionError = $_.Exception.Message; CollectedAt = Get-Date }
    } finally {
        if ($Session) { Remove-CimSession $Session -ErrorAction SilentlyContinue }
    }
}

function Get-ServerDisk {
    <#
    .SYNOPSIS
        Lists fixed volumes, mount points and free capacity.
    .DESCRIPTION
        Read-only Windows collection using CIM over DCOM and current credentials.
        Returns objects for reporting; query failures are returned as separate status rows.
    .PARAMETER ComputerName
        One or more target names; accepts pipeline input by value or property name.
    .PARAMETER TimeoutSeconds
        CIM operation timeout in seconds (not a total connection deadline).
    .PARAMETER WarningPct
        Used capacity percentage at which to flag a warning.
    .EXAMPLE
        Get-ServerDisk -ComputerName SERVER01,SERVER02 | Out-GridView
    .EXAMPLE
        Get-Content C:\Scripts\Servers.txt | Get-ServerDisk | Out-GridView
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, ValueFromPipeline, ValueFromPipelineByPropertyName)]
        [Alias('Name','DNSHostName')]
        [string[]]$ComputerName,
        [ValidateRange(1,600)][int]$TimeoutSeconds = 15,
        [ValidateRange(1,100)][int]$WarningPct = 90
    )
    process {
        foreach ($Computer in $ComputerName) {
            if ([string]::IsNullOrWhiteSpace($Computer)) { continue }
            Invoke-ToolsCimQuery -ComputerName $Computer.Trim() -TimeoutSeconds $TimeoutSeconds -Collector {
                param($Session)
                Get-CimInstance Win32_Volume -Filter 'DriveType=3' -CimSession $Session -ErrorAction Stop | ForEach-Object {
                    $Used = if ($_.Capacity -gt 0 -and $null -ne $_.FreeSpace) { [math]::Round(100 * (1 - $_.FreeSpace / $_.Capacity), 2) }
                    [pscustomobject]@{ DriveLetter = $_.DriveLetter; VolumePath = $_.Name; Label = $_.Label; FileSystem = $_.FileSystem; CapacityGB = if ($null -ne $_.Capacity) { [math]::Round($_.Capacity / 1GB,2) }; FreeGB = if ($null -ne $_.FreeSpace) { [math]::Round($_.FreeSpace / 1GB,2) }; UsedPct = $Used; DiskStatus = if ($null -eq $Used) { 'Unknown' } elseif ($Used -ge $WarningPct) { 'Warning' } else { 'OK' }; VolumeID = $_.DeviceID }
                }
            }
        }
    }
}

function Get-ServerPhysicalDisk {
    <#
    .SYNOPSIS
        Lists OS-visible disks, models, sizes and reported status.
    .DESCRIPTION
        Read-only Windows collection using CIM over DCOM and current credentials.
        Returns objects for reporting; query failures are returned as separate status rows.
    .PARAMETER ComputerName
        One or more target names; accepts pipeline input by value or property name.
    .PARAMETER TimeoutSeconds
        CIM operation timeout in seconds (not a total connection deadline).
    .EXAMPLE
        Get-ServerPhysicalDisk -ComputerName SERVER01,SERVER02 | Out-GridView
    .EXAMPLE
        Get-Content C:\Scripts\Servers.txt | Get-ServerPhysicalDisk | Out-GridView
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, ValueFromPipeline, ValueFromPipelineByPropertyName)]
        [Alias('Name','DNSHostName')]
        [string[]]$ComputerName,
        [ValidateRange(1,600)][int]$TimeoutSeconds = 15
    )
    process {
        foreach ($Computer in $ComputerName) {
            if ([string]::IsNullOrWhiteSpace($Computer)) { continue }
            Invoke-ToolsCimQuery -ComputerName $Computer.Trim() -TimeoutSeconds $TimeoutSeconds -Collector {
                param($Session)
                Get-CimInstance Win32_DiskDrive -CimSession $Session -ErrorAction Stop | ForEach-Object {
                    [pscustomobject]@{ DiskNumber = $_.Index; Model = $_.Model; SerialNumber = $_.SerialNumber; InterfaceType = $_.InterfaceType; SizeGB = if ($null -ne $_.Size) { [math]::Round($_.Size / 1GB,2) }; Partitions = $_.Partitions; DiskStatus = $_.Status; DeviceID = $_.DeviceID }
                }
            }
        }
    }
}

function Get-ServerService {
    <#
    .SYNOPSIS
        Lists Windows services and flags stopped automatic services for review.
    .DESCRIPTION
        Read-only Windows collection using CIM over DCOM and current credentials.
        Returns objects for reporting; query failures are returned as separate status rows.
    .PARAMETER ComputerName
        One or more target names; accepts pipeline input by value or property name.
    .PARAMETER TimeoutSeconds
        CIM operation timeout in seconds (not a total connection deadline).
    .PARAMETER ServiceName
        Service name wildcard.
    .PARAMETER AutomaticOnly
        Return automatic services only.
    .PARAMETER StoppedOnly
        Return stopped services only.
    .EXAMPLE
        Get-ServerService -ComputerName SERVER01,SERVER02 | Out-GridView
    .EXAMPLE
        Get-Content C:\Scripts\Servers.txt | Get-ServerService | Out-GridView
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, ValueFromPipeline, ValueFromPipelineByPropertyName)]
        [Alias('Name','DNSHostName')]
        [string[]]$ComputerName,
        [ValidateRange(1,600)][int]$TimeoutSeconds = 15,
        [string]$ServiceName = '*',
        [switch]$AutomaticOnly,
        [switch]$StoppedOnly
    )
    process {
        foreach ($Computer in $ComputerName) {
            if ([string]::IsNullOrWhiteSpace($Computer)) { continue }
            Invoke-ToolsCimQuery -ComputerName $Computer.Trim() -TimeoutSeconds $TimeoutSeconds -Collector {
                param($Session)
                Get-CimInstance Win32_Service -CimSession $Session -ErrorAction Stop | Where-Object { $_.Name -like $ServiceName -and (-not $AutomaticOnly -or $_.StartMode -eq 'Auto') -and (-not $StoppedOnly -or $_.State -eq 'Stopped') } | ForEach-Object {
                    [pscustomobject]@{ ServiceName = $_.Name; DisplayName = $_.DisplayName; State = $_.State; StartMode = $_.StartMode; StartAccount = $_.StartName; ProcessID = $_.ProcessId; ExitCode = $_.ExitCode; Review = ($_.StartMode -eq 'Auto' -and $_.State -ne 'Running') }
                }
            }
        }
    }
}

function Get-ServerInventory {
    <#
    .SYNOPSIS
        Collects OS, hardware, memory, CPU and boot information.
    .DESCRIPTION
        Read-only Windows collection using CIM over DCOM and current credentials.
        Returns objects for reporting; query failures are returned as separate status rows.
    .PARAMETER ComputerName
        One or more target names; accepts pipeline input by value or property name.
    .PARAMETER TimeoutSeconds
        CIM operation timeout in seconds (not a total connection deadline).
    .EXAMPLE
        Get-ServerInventory -ComputerName SERVER01,SERVER02 | Out-GridView
    .EXAMPLE
        Get-Content C:\Scripts\Servers.txt | Get-ServerInventory | Out-GridView
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, ValueFromPipeline, ValueFromPipelineByPropertyName)]
        [Alias('Name','DNSHostName')]
        [string[]]$ComputerName,
        [ValidateRange(1,600)][int]$TimeoutSeconds = 15
    )
    process {
        foreach ($Computer in $ComputerName) {
            if ([string]::IsNullOrWhiteSpace($Computer)) { continue }
            Invoke-ToolsCimQuery -ComputerName $Computer.Trim() -TimeoutSeconds $TimeoutSeconds -Collector {
                param($Session)
                $OS = Get-CimInstance Win32_OperatingSystem -CimSession $Session -ErrorAction Stop
                $CS = Get-CimInstance Win32_ComputerSystem -CimSession $Session -ErrorAction Stop
                $BIOS = Get-CimInstance Win32_BIOS -CimSession $Session -ErrorAction Stop
                [pscustomobject]@{ OperatingSystem = $OS.Caption; Version = $OS.Version; Build = $OS.BuildNumber; LastBoot = $OS.LastBootUpTime; UptimeDays = [math]::Round(((Get-Date)-$OS.LastBootUpTime).TotalDays,2); Manufacturer = $CS.Manufacturer; Model = $CS.Model; Domain = $CS.Domain; MemoryGB = [math]::Round($CS.TotalPhysicalMemory / 1GB,2); LogicalCPUs = $CS.NumberOfLogicalProcessors; SerialNumber = $BIOS.SerialNumber; BIOSVersion = $BIOS.SMBIOSBIOSVersion }
            }
        }
    }
}

function Get-ServerHotfix {
    <#
    .SYNOPSIS
        Lists installed updates reported by Win32_QuickFixEngineering.
    .DESCRIPTION
        Read-only Windows collection using CIM over DCOM and current credentials.
        Returns objects for reporting; query failures are returned as separate status rows.
    .PARAMETER ComputerName
        One or more target names; accepts pipeline input by value or property name.
    .PARAMETER TimeoutSeconds
        CIM operation timeout in seconds (not a total connection deadline).
    .EXAMPLE
        Get-ServerHotfix -ComputerName SERVER01,SERVER02 | Out-GridView
    .EXAMPLE
        Get-Content C:\Scripts\Servers.txt | Get-ServerHotfix | Out-GridView
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, ValueFromPipeline, ValueFromPipelineByPropertyName)]
        [Alias('Name','DNSHostName')]
        [string[]]$ComputerName,
        [ValidateRange(1,600)][int]$TimeoutSeconds = 15
    )
    process {
        foreach ($Computer in $ComputerName) {
            if ([string]::IsNullOrWhiteSpace($Computer)) { continue }
            Invoke-ToolsCimQuery -ComputerName $Computer.Trim() -TimeoutSeconds $TimeoutSeconds -Collector {
                param($Session)
                Get-CimInstance Win32_QuickFixEngineering -CimSession $Session -ErrorAction Stop | ForEach-Object {
                    [pscustomobject]@{ HotFixID = $_.HotFixID; Description = $_.Description; InstalledOn = $_.InstalledOn; InstalledBy = $_.InstalledBy }
                }
            }
        }
    }
}

function Get-ServerShare {
    <#
    .SYNOPSIS
        Lists SMB shares and local paths.
    .DESCRIPTION
        Read-only Windows collection using CIM over DCOM and current credentials.
        Returns objects for reporting; query failures are returned as separate status rows.
    .PARAMETER ComputerName
        One or more target names; accepts pipeline input by value or property name.
    .PARAMETER TimeoutSeconds
        CIM operation timeout in seconds (not a total connection deadline).
    .EXAMPLE
        Get-ServerShare -ComputerName SERVER01,SERVER02 | Out-GridView
    .EXAMPLE
        Get-Content C:\Scripts\Servers.txt | Get-ServerShare | Out-GridView
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, ValueFromPipeline, ValueFromPipelineByPropertyName)]
        [Alias('Name','DNSHostName')]
        [string[]]$ComputerName,
        [ValidateRange(1,600)][int]$TimeoutSeconds = 15
    )
    process {
        foreach ($Computer in $ComputerName) {
            if ([string]::IsNullOrWhiteSpace($Computer)) { continue }
            Invoke-ToolsCimQuery -ComputerName $Computer.Trim() -TimeoutSeconds $TimeoutSeconds -Collector {
                param($Session)
                Get-CimInstance Win32_Share -CimSession $Session -ErrorAction Stop | ForEach-Object {
                    [pscustomobject]@{ ShareName = $_.Name; Path = $_.Path; Description = $_.Description; ShareType = $_.Type; Administrative = ($_.Name -like '*$') }
                }
            }
        }
    }
}

function Get-ServerPendingReboot {
    <#
    .SYNOPSIS
        Checks common Windows pending reboot registry indicators.
    .DESCRIPTION
        Read-only Windows collection using CIM over DCOM and current credentials.
        Returns objects for reporting; query failures are returned as separate status rows.
    .PARAMETER ComputerName
        One or more target names; accepts pipeline input by value or property name.
    .PARAMETER TimeoutSeconds
        CIM operation timeout in seconds (not a total connection deadline).
    .EXAMPLE
        Get-ServerPendingReboot -ComputerName SERVER01,SERVER02 | Out-GridView
    .EXAMPLE
        Get-Content C:\Scripts\Servers.txt | Get-ServerPendingReboot | Out-GridView
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, ValueFromPipeline, ValueFromPipelineByPropertyName)]
        [Alias('Name','DNSHostName')]
        [string[]]$ComputerName,
        [ValidateRange(1,600)][int]$TimeoutSeconds = 15
    )
    process {
        foreach ($Computer in $ComputerName) {
            if ([string]::IsNullOrWhiteSpace($Computer)) { continue }
            Invoke-ToolsCimQuery -ComputerName $Computer.Trim() -TimeoutSeconds $TimeoutSeconds -Collector {
                param($Session)
                $HKLM = [uint32]2147483650
                $Root = 'SOFTWARE\Microsoft\Windows\CurrentVersion'
                $Checks = @{
                    CBS = "$Root\Component Based Servicing\RebootPending"
                    WindowsUpdate = "$Root\WindowsUpdate\Auto Update\RebootRequired"
                }
                $Flags = @{}
                foreach ($Key in $Checks.Keys) {
                    $R = Invoke-CimMethod -Namespace root/default -ClassName StdRegProv -MethodName EnumKey -Arguments @{hDefKey=$HKLM; sSubKeyName=$Checks[$Key]} -CimSession $Session -ErrorAction Stop
                    if ($R.ReturnValue -notin @(0,2)) { throw "Registry check $Key returned $($R.ReturnValue)" }
                    $Flags[$Key] = ($R.ReturnValue -eq 0)
                }
                $R = Invoke-CimMethod -Namespace root/default -ClassName StdRegProv -MethodName GetMultiStringValue -Arguments @{hDefKey=$HKLM; sSubKeyName='SYSTEM\CurrentControlSet\Control\Session Manager'; sValueName='PendingFileRenameOperations'} -CimSession $Session -ErrorAction Stop
                if ($R.ReturnValue -notin @(0,2)) { throw "File rename check returned $($R.ReturnValue)" }
                $Rename = ($R.ReturnValue -eq 0 -and @($R.sValue | Where-Object { $_ }).Count -gt 0)
                [pscustomobject]@{ PendingReboot = ($Flags.CBS -or $Flags.WindowsUpdate -or $Rename); CBS = $Flags.CBS; WindowsUpdate = $Flags.WindowsUpdate; PendingFileRename = $Rename }
            }
        }
    }
}

function Get-ServerNetwork {
    <#
    .SYNOPSIS
        Lists IP-enabled adapters and addressing through DCOM.
    .DESCRIPTION
        Read-only Windows collection using CIM over DCOM and current credentials.
        Returns objects for reporting; query failures are returned as separate status rows.
    .PARAMETER ComputerName
        One or more target names; accepts pipeline input by value or property name.
    .PARAMETER TimeoutSeconds
        CIM operation timeout in seconds (not a total connection deadline).
    .EXAMPLE
        Get-ServerNetwork -ComputerName SERVER01,SERVER02 | Out-GridView
    .EXAMPLE
        Get-Content C:\Scripts\Servers.txt | Get-ServerNetwork | Out-GridView
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, ValueFromPipeline, ValueFromPipelineByPropertyName)]
        [Alias('Name','DNSHostName')]
        [string[]]$ComputerName,
        [ValidateRange(1,600)][int]$TimeoutSeconds = 15
    )
    process {
        foreach ($Computer in $ComputerName) {
            if ([string]::IsNullOrWhiteSpace($Computer)) { continue }
            Invoke-ToolsCimQuery -ComputerName $Computer.Trim() -TimeoutSeconds $TimeoutSeconds -Collector {
                param($Session)
                Get-CimInstance Win32_NetworkAdapterConfiguration -Filter 'IPEnabled=True' -CimSession $Session -ErrorAction Stop | ForEach-Object {
                    [pscustomobject]@{ InterfaceIndex = $_.InterfaceIndex; Description = $_.Description; MACAddress = $_.MACAddress; IPAddress = $_.IPAddress -join '; '; Subnet = $_.IPSubnet -join '; '; Gateway = $_.DefaultIPGateway -join '; '; DNSServers = $_.DNSServerSearchOrder -join '; '; DNSDomain = $_.DNSDomain; DHCPEnabled = $_.DHCPEnabled; DHCPServer = $_.DHCPServer }
                }
            }
        }
    }
}

function Get-ServerProcess {
    <#
    .SYNOPSIS
        Lists processes with memory usage and cumulative CPU time.
    .DESCRIPTION
        Read-only Windows collection using CIM over DCOM and current credentials.
        Returns objects for reporting; query failures are returned as separate status rows.
    .PARAMETER ComputerName
        One or more target names; accepts pipeline input by value or property name.
    .PARAMETER TimeoutSeconds
        CIM operation timeout in seconds (not a total connection deadline).
    .PARAMETER Top
        Maximum processes per server, ordered by working set.
    .EXAMPLE
        Get-ServerProcess -ComputerName SERVER01,SERVER02 | Out-GridView
    .EXAMPLE
        Get-Content C:\Scripts\Servers.txt | Get-ServerProcess | Out-GridView
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, ValueFromPipeline, ValueFromPipelineByPropertyName)]
        [Alias('Name','DNSHostName')]
        [string[]]$ComputerName,
        [ValidateRange(1,600)][int]$TimeoutSeconds = 15,
        [ValidateRange(1,10000)][int]$Top = 20
    )
    process {
        foreach ($Computer in $ComputerName) {
            if ([string]::IsNullOrWhiteSpace($Computer)) { continue }
            Invoke-ToolsCimQuery -ComputerName $Computer.Trim() -TimeoutSeconds $TimeoutSeconds -Collector {
                param($Session)
                Get-CimInstance Win32_Process -CimSession $Session -ErrorAction Stop | Sort-Object WorkingSetSize -Descending | Select-Object -First $Top | ForEach-Object {
                    [pscustomobject]@{ ProcessName = $_.Name; ProcessID = $_.ProcessId; WorkingSetMB = [math]::Round($_.WorkingSetSize / 1MB,2); CPUSeconds = [math]::Round(([double]$_.KernelModeTime + [double]$_.UserModeTime)/10000000,2); ThreadCount = $_.ThreadCount; Created = $_.CreationDate }
                }
            }
        }
    }
}

function Get-ToolsMenu {
    <#
    .SYNOPSIS
        Displays available infrastructure toolkit commands.
    .EXAMPLE
        Get-ToolsMenu
    #>
    [CmdletBinding()]
    param()
    Write-Host ''
    Write-Host 'GCH Infrastructure | Windows Server Tools' -ForegroundColor Cyan
    Write-Host ('-' * 78) -ForegroundColor DarkGray
    Write-Host ('{0,-32} {1}' -f 'Get-Computer', 'Discover AD servers and basic inventory.')
    Write-Host ('{0,-32} {1}' -f 'Test-GCHComputerAlive', 'Discover AD servers status.')
    Write-Host ('{0,-32} {1}' -f 'Get-ServerHealth', 'Windows/Linux health snapshot.')
    Write-Host ('{0,-32} {1}' -f 'Get-NetworkConfiguration', 'Detailed adapter configuration via WinRM.')
    Write-Host ('{0,-32} {1}' -f 'Get-ServerDisk', 'Lists fixed volumes, mount points and free capacity.')
    Write-Host ('{0,-32} {1}' -f 'Get-ServerPhysicalDisk', 'Lists OS-visible disks, models, sizes and reported status.')
    Write-Host ('{0,-32} {1}' -f 'Get-ServerService', 'Lists Windows services and flags stopped automatic services for review.')
    Write-Host ('{0,-32} {1}' -f 'Get-ServerInventory', 'Collects OS, hardware, memory, CPU and boot information.')
    Write-Host ('{0,-32} {1}' -f 'Get-ServerHotfix', 'Lists installed updates reported by Win32_QuickFixEngineering.')
    Write-Host ('{0,-32} {1}' -f 'Get-ServerShare', 'Lists SMB shares and local paths.')
    Write-Host ('{0,-32} {1}' -f 'Get-ServerPendingReboot', 'Checks common Windows pending reboot registry indicators.')
    Write-Host ('{0,-32} {1}' -f 'Get-ServerNetwork', 'Lists IP-enabled adapters and addressing through DCOM.')
    Write-Host ('{0,-32} {1}' -f 'Get-ServerProcess', 'Lists processes with memory usage and cumulative CPU time.')
    Write-Host ('{0,-32} {1}' -f 'Get-ToolsMenu', 'Display this menu.')
    Write-Host ''
    Write-Host 'Help: Get-Help <command> -Full' -ForegroundColor Yellow
}


function Test-GCHComputerAlive {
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
    Test-GCHComputerAlive -ComputerName 'SERVER01'
.EXAMPLE
    $serverlist = Get-Content C:\servers.txt
    Test-GCHComputerAlive -ComputerName $serverlist | Out-GridView
.EXAMPLE
    Get-Content C:\servers.txt | Test-GCHComputerAlive -SkipRemoteDetails |
        Where-Object Status -eq 'Offline' | Out-GridView
.EXAMPLE
    Test-GCHComputerAlive -ComputerName $serverlist -IncludeLoggedOnUsers |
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



function Get-GCHInstalledSoftware {
    <#
    .SYNOPSIS
        Retrieves installed software inventory from Windows servers.

    .DESCRIPTION
        Queries the Windows uninstall registry keys on remote servers
        to retrieve installed software, versions, publishers,
        installation dates, installation locations and other metadata.

        Supports both 32-bit and 64-bit registry views.

        Accepts individual computer names, multiple computer names,
        pipeline input or a text file containing server names.

        Returns PowerShell objects suitable for filtering, reporting,
        CSV export and database ingestion.

        This function is read-only and does not use Win32_Product.

    .PARAMETER ComputerName
        One or more Windows server names or FQDNs.

    .PARAMETER Path
        Path to a text file containing one server name per line.
        Blank lines and lines beginning with # are ignored.

    .PARAMETER Name
        Filters installed software by name. Supports wildcards.

    .PARAMETER Publisher
        Filters installed software by publisher. Supports wildcards.

    .PARAMETER Credential
        Optional credentials for PowerShell remoting.

    .EXAMPLE
        Get-GCHInstalledSoftware -ComputerName "SERVER01"

    .EXAMPLE
        Get-GCHInstalledSoftware -ComputerName "SERVER01","SERVER02"

    .EXAMPLE
        $Servers = Get-Content "C:\Scripts\GC Servers.txt"
        Get-GCHInstalledSoftware -ComputerName $Servers

    .EXAMPLE
        Get-GCHInstalledSoftware -Path "C:\Scripts\GC Servers.txt"

    .EXAMPLE
        Get-GCHInstalledSoftware -ComputerName $Servers -Name "*SQL*"

    .EXAMPLE
        Get-GCHInstalledSoftware -ComputerName $Servers `
            -Publisher "*Microsoft*"

    .EXAMPLE
        $Servers | Get-GCHInstalledSoftware | Out-GridView

    .EXAMPLE
        $Results = Get-GCHInstalledSoftware -ComputerName $Servers
        $Results | Export-Csv "C:\Reports\InstalledSoftware.csv" `
            -NoTypeInformation

    .NOTES
        GCH Infrastructure Automation
        Requires PowerShell remoting access to target servers.

        Install dates and other optional properties depend on the
        information registered by the software installer.

        RegistryView identifies the registry view containing the
        application entry, not necessarily its actual architecture.
    #>

    [CmdletBinding(DefaultParameterSetName = 'ComputerName')]
    param (
        [Parameter(
            Mandatory,
            Position = 0,
            ValueFromPipeline,
            ValueFromPipelineByPropertyName,
            ParameterSetName = 'ComputerName'
        )]
        [Alias('Servers', 'Server', 'CN')]
        [ValidateNotNullOrEmpty()]
        [string[]]$ComputerName,

        [Parameter(
            Mandatory,
            ParameterSetName = 'Path'
        )]
        [ValidateNotNullOrEmpty()]
        [string]$Path,

        [Parameter()]
        [Alias('SoftwareName')]
        [string]$Name = '*',

        [Parameter()]
        [string]$Publisher = '*',

        [Parameter()]
        [PSCredential]$Credential
    )

    begin {

        $ProcessedServers = 
            [System.Collections.Generic.HashSet[string]]::new(
                [System.StringComparer]::OrdinalIgnoreCase
            )

        $Collector = {

            param (
                [string]$NameFilter,
                [string]$PublisherFilter,
                [string]$TargetServer
            )

            $CollectedAtUtc = [datetime]::UtcNow

            $UninstallPath = 
                'SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall'

            # Determine available registry views.

            if ([Environment]::Is64BitOperatingSystem) {

                $RegistryViews = @(
                    [Microsoft.Win32.RegistryView]::Registry64
                    [Microsoft.Win32.RegistryView]::Registry32
                )

            }
            else {

                $RegistryViews = @(
                    [Microsoft.Win32.RegistryView]::Registry32
                )
            }

            foreach ($View in $RegistryViews) {

                $BaseKey = $null
                $UninstallKey = $null

                try {

                    $BaseKey = 
                        [Microsoft.Win32.RegistryKey]::OpenBaseKey(
                            [Microsoft.Win32.RegistryHive]::LocalMachine,
                            $View
                        )

                    $UninstallKey = 
                        $BaseKey.OpenSubKey($UninstallPath)

                    if ($null -eq $UninstallKey) {
                        continue
                    }

                    foreach ($SubKeyName in 
                        $UninstallKey.GetSubKeyNames()) {

                        $AppKey = $null

                        try {

                            $AppKey = 
                                $UninstallKey.OpenSubKey($SubKeyName)

                            if ($null -eq $AppKey) {
                                continue
                            }

                            $DisplayName = 
                                [string]$AppKey.GetValue('DisplayName')

                            $SoftwarePublisher = 
                                [string]$AppKey.GetValue('Publisher')

                            # Ignore entries without a display name.

                            if ([string]::IsNullOrWhiteSpace(
                                $DisplayName)) {
                                continue
                            }

                            # Apply software and publisher filters.

                            if ($DisplayName -notlike $NameFilter) {
                                continue
                            }

                            if ($SoftwarePublisher -notlike 
                                $PublisherFilter) {
                                continue
                            }

                            # Convert install date where possible.

                            $RawInstallDate = 
                                $AppKey.GetValue('InstallDate')

                            $InstallDate = $null
                            $ParsedDate = [datetime]::MinValue

                            if ($RawInstallDate) {

                                $DateValid = [datetime]::TryParseExact(
                                    [string]$RawInstallDate,
                                    'yyyyMMdd',
                                    [System.Globalization.CultureInfo]::
                                        InvariantCulture,
                                    [System.Globalization.DateTimeStyles]::
                                        None,
                                    [ref]$ParsedDate
                                )

                                if ($DateValid) {
                                    $InstallDate = $ParsedDate
                                }
                            }

                            # Convert estimated size to MB.

                            $EstimatedSizeKB = 
                                $AppKey.GetValue('EstimatedSize')

                            $EstimatedSizeMB = $null

                            if ($null -ne $EstimatedSizeKB -and
                                "$EstimatedSizeKB" -match '^\d+$') {

                                $EstimatedSizeMB = [math]::Round(
                                    ([double]$EstimatedSizeKB / 1024),
                                    2
                                )
                            }

                            # Identify Windows Installer entries.

                            $IsWindowsInstaller = (
                                $AppKey.GetValue(
                                    'WindowsInstaller', 0
                                ) -eq 1
                            )

                            $IsSystemComponent = (
                                $AppKey.GetValue(
                                    'SystemComponent', 0
                                ) -eq 1
                            )

                            $ProductCode = $null
                            $ParsedGuid = [guid]::Empty

                            if ($IsWindowsInstaller -and
                                [guid]::TryParse(
                                    $SubKeyName,
                                    [ref]$ParsedGuid
                                )) {

                                $ProductCode = $SubKeyName
                            }

                            # Return software inventory object.

                            [PSCustomObject]@{

                                ComputerName       = $env:COMPUTERNAME
                                TargetServer       = $TargetServer

                                Name               = $DisplayName
                                Version            = $AppKey.GetValue(
                                    'DisplayVersion'
                                )
                                Publisher          = $SoftwarePublisher

                                InstallDate        = $InstallDate
                                InstallDateRaw     = $RawInstallDate

                                InstallLocation    = $AppKey.GetValue(
                                    'InstallLocation'
                                )
                                InstallSource      = $AppKey.GetValue(
                                    'InstallSource'
                                )

                                EstimatedSizeMB    = $EstimatedSizeMB
                                RegistryView       = $View.ToString()

                                IsWindowsInstaller = $IsWindowsInstaller
                                IsSystemComponent  = $IsSystemComponent

                                ProductCode        = $ProductCode
                                ReleaseType        = $AppKey.GetValue(
                                    'ReleaseType'
                                )

                                HelpLink           = $AppKey.GetValue(
                                    'HelpLink'
                                )
                                URLInfoAbout       = $AppKey.GetValue(
                                    'URLInfoAbout'
                                )

                                RegistryKeyName    = $SubKeyName
                                CollectedAtUtc     = $CollectedAtUtc
                            }

                        }
                        catch {

                            Write-Warning (
                                "[{0}] Failed to read registry entry " +
                                "'{1}': {2}" -f
                                $TargetServer,
                                $SubKeyName,
                                $_.Exception.Message
                            )

                        }
                        finally {

                            if ($null -ne $AppKey) {
                                $AppKey.Dispose()
                            }
                        }
                    }

                }
                catch {

                    Write-Warning (
                        "[{0}] Registry collection incomplete " +
                        "for {1}: {2}" -f
                        $TargetServer,
                        $View,
                        $_.Exception.Message
                    )

                }
                finally {

                    if ($null -ne $UninstallKey) {
                        $UninstallKey.Dispose()
                    }

                    if ($null -ne $BaseKey) {
                        $BaseKey.Dispose()
                    }
                }
            }
        }

        # Define the output properties to remove unnecessary
        # PowerShell remoting metadata.

        $OutputProperties = @(
            'ComputerName'
            'TargetServer'
            'Name'
            'Version'
            'Publisher'
            'InstallDate'
            'InstallDateRaw'
            'InstallLocation'
            'InstallSource'
            'EstimatedSizeMB'
            'RegistryView'
            'IsWindowsInstaller'
            'IsSystemComponent'
            'ProductCode'
            'ReleaseType'
            'HelpLink'
            'URLInfoAbout'
            'RegistryKeyName'
            'CollectedAtUtc'
        )
    }

    process {

        if ($PSCmdlet.ParameterSetName -eq 'Path') {

            $TargetServers = Get-Content -LiteralPath $Path `
                -ErrorAction Stop

        }
        else {

            $TargetServers = $ComputerName
        }

        foreach ($Entry in $TargetServers) {

            $Server = ([string]$Entry).Trim()

            # Ignore blank lines and comments.

            if ([string]::IsNullOrWhiteSpace($Server) -or
                $Server.StartsWith('#')) {
                continue
            }

            # Avoid querying duplicate servers.

            if (-not $ProcessedServers.Add($Server)) {
                continue
            }

            Write-Verbose "Collecting installed software from $Server"

            try {

                $InvokeParams = @{
                    ComputerName = $Server
                    ScriptBlock  = $Collector
                    ArgumentList = @($Name, $Publisher, $Server)
                    ErrorAction  = 'Stop'
                }

                if ($Credential) {
                    $InvokeParams.Credential = $Credential
                }

                Invoke-Command @InvokeParams |
                    Select-Object -Property $OutputProperties

            }
            catch {

                Write-Warning (
                    "[{0}] Software inventory collection failed: {1}" -f
                    $Server,
                    $_.Exception.Message
                )
            }
        }
    }
}


function Get-GCHInstalledPatches {
    <#
    .SYNOPSIS
        Retrieves installed Windows patches from one or more servers.

    .DESCRIPTION
        Collects installed Windows patches and hotfixes using WMIC
        QFE as the preferred collection method.

        Automatically falls back to Get-HotFix if WMIC is unavailable
        or the WMIC collection fails.

        Returns one PowerShell object per installed patch, per server.

        Supports individual computer names, multiple computer names,
        pipeline input and text files containing server names.

        Results can be filtered, grouped, exported to CSV, displayed
        in Out-GridView or ingested into a database.

    .PARAMETER ComputerName
        One or more Windows server names or FQDNs.

    .PARAMETER Path
        Path to a text file containing one server name per line.
        Blank lines and lines beginning with # are ignored.

    .PARAMETER HotFixID
        Filters results by KB number. Supports wildcards.

    .PARAMETER Description
        Filters results by patch description. Supports wildcards.

    .PARAMETER Credential
        Optional credentials for PowerShell remoting.

    .PARAMETER Method
        Specifies the preferred collection method.

        Auto      - Uses WMIC first, then Get-HotFix.
        WMIC      - Uses WMIC only.
        GetHotFix - Uses Get-HotFix only.

        Defaults to Auto.

    .EXAMPLE
        Get-GCHInstalledPatches -ComputerName "SERVER01"

    .EXAMPLE
        Get-GCHInstalledPatches -ComputerName "SERVER01","SERVER02"

    .EXAMPLE
        $Servers = Get-Content "C:\Scripts\GC Servers.txt"
        Get-GCHInstalledPatches -ComputerName $Servers

    .EXAMPLE
        Get-GCHInstalledPatches -Path "C:\Scripts\GC Servers.txt"

    .EXAMPLE
        Get-GCHInstalledPatches -ComputerName $Servers |
            Out-GridView

    .EXAMPLE
        Get-GCHInstalledPatches -ComputerName $Servers `
            -HotFixID "KB5039217"

    .EXAMPLE
        Get-GCHInstalledPatches -ComputerName $Servers `
            -Description "*Security*"

    .EXAMPLE
        Get-GCHInstalledPatches -ComputerName $Servers `
            -Method GetHotFix

    .EXAMPLE
        $Results = Get-GCHInstalledPatches -ComputerName $Servers
        $Results | Export-Csv ".\InstalledPatches.csv" `
            -NoTypeInformation

    .NOTES
        GCH Infrastructure Automation
        Requires PowerShell remoting access to target servers.

        Read-only collection.

        WMIC and Get-HotFix both use Win32_QuickFixEngineering.
        Results do not represent a complete Windows Update history
        or all Microsoft and third-party application updates.
    #>

    [CmdletBinding(DefaultParameterSetName = 'ComputerName')]
    param (
        [Parameter(
            Mandatory,
            Position = 0,
            ValueFromPipeline,
            ValueFromPipelineByPropertyName,
            ParameterSetName = 'ComputerName'
        )]
        [Alias('Servers', 'Server', 'CN')]
        [ValidateNotNullOrEmpty()]
        [string[]]$ComputerName,

        [Parameter(
            Mandatory,
            ParameterSetName = 'Path'
        )]
        [ValidateNotNullOrEmpty()]
        [string]$Path,

        [Parameter()]
        [Alias('KB')]
        [string]$HotFixID = '*',

        [Parameter()]
        [string]$Description = '*',

        [Parameter()]
        [PSCredential]$Credential,

        [Parameter()]
        [ValidateSet('Auto', 'WMIC', 'GetHotFix')]
        [string]$Method = 'Auto'
    )

    begin {

        $ProcessedServers =
            [System.Collections.Generic.HashSet[string]]::new(
                [System.StringComparer]::OrdinalIgnoreCase
            )

        $Collector = {

            param (
                [string]$TargetServer,
                [string]$CollectionPreference
            )

            $CollectedAtUtc = [datetime]::UtcNow
            $CollectionMethod = $null
            $CollectionNote = $null
            $Patches = @()

            # -------------------------------------------
            # Collect patches using WMIC
            # -------------------------------------------

            if ($CollectionPreference -in @('Auto', 'WMIC')) {

                try {

                    $WMIC = Get-Command wmic.exe `
                        -CommandType Application `
                        -ErrorAction Stop

                    # CSV format provides structured output
                    # instead of parsing the display table.

                    $RawOutput = @(
                        & $WMIC.Source qfe list full /format:csv 2>&1
                    )

                    $ExitCode = $LASTEXITCODE

                    if ($ExitCode -ne 0) {

                        throw "WMIC returned exit code $ExitCode."
                    }

                    $CsvLines = @(
                        $RawOutput |
                            ForEach-Object {
                                ([string]$_).Trim()
                            } |
                            Where-Object {
                                -not [string]::IsNullOrWhiteSpace($_)
                            }
                    )

                    $CsvHeader = $CsvLines |
                        Where-Object {
                            $_ -match '^"?Node"?,'
                        } |
                        Select-Object -First 1

                    if (-not $CsvHeader) {

                        throw "Valid WMIC CSV header was not found."
                    }

                    $HeaderIndex = [array]::IndexOf(
                        $CsvLines,
                        $CsvHeader
                    )

                    $Patches = @(
                        $CsvLines |
                            Select-Object -Skip $HeaderIndex |
                            ConvertFrom-Csv -ErrorAction Stop |
                            Where-Object {
                                $_.HotFixID -match '^KB\d+$'
                            }
                    )

                    if ($Patches.Count -eq 0) {

                        throw "WMIC returned no valid KB entries."
                    }

                    $CollectionMethod = 'WMIC'

                }
                catch {

                    $CollectionNote = $_.Exception.Message
                    $Patches = @()

                    if ($CollectionPreference -eq 'WMIC') {

                        throw
                    }

                    Write-Verbose (
                        "WMIC unavailable or failed. " +
                        "Falling back to Get-HotFix."
                    )
                }
            }

            # -------------------------------------------
            # Collect patches using Get-HotFix
            # -------------------------------------------

            if (-not $CollectionMethod) {

                $Patches = @(
                    Get-HotFix -ErrorAction Stop
                )

                $CollectionMethod = 'Get-HotFix'
            }

            if ($Patches.Count -eq 0) {

                Write-Warning (
                    "[$TargetServer] No installed QFE patches returned."
                )

                return
            }

            # -------------------------------------------
            # Build one object per installed patch
            # -------------------------------------------

            foreach ($Patch in $Patches) {

                $InstalledOn = $null
                $InstalledOnRaw = $null

                try {

                    $DateValue = $Patch.InstalledOn

                    if ($DateValue -is [datetime]) {

                        $InstalledOn = $DateValue

                        $InstalledOnRaw = $DateValue.ToString(
                            'yyyy-MM-dd HH:mm:ss'
                        )
                    }
                    elseif ($DateValue) {

                        $InstalledOnRaw = ([string]$DateValue).Trim()

                        $ParsedDate = [datetime]::MinValue

                        $DateValid = [datetime]::TryParse(
                            $InstalledOnRaw,
                            [System.Globalization.CultureInfo]::
                                CurrentCulture,
                            [System.Globalization.DateTimeStyles]::None,
                            [ref]$ParsedDate
                        )

                        if ($DateValid) {

                            $InstalledOn = $ParsedDate
                        }
                        elseif ($InstalledOnRaw -match '^[0-9A-Fa-f]{16}$') {

                            # Some older Windows versions store
                            # installation dates as hex FILETIME.

                            $FileTime = [convert]::ToInt64(
                                $InstalledOnRaw,
                                16
                            )

                            $InstalledOn = [datetime]::FromFileTime(
                                $FileTime
                            )
                        }
                    }

                }
                catch {

                    $InstalledOn = $null
                }

                # Calculate number of days since installation.

                $DaysSinceInstall = $null

                if ($InstalledOn) {

                    $DaysSinceInstall = (
                        (Get-Date).Date - $InstalledOn.Date
                    ).Days
                }

                [PSCustomObject]@{

                    ComputerName      = $env:COMPUTERNAME
                    TargetServer      = $TargetServer

                    HotFixID          = $Patch.HotFixID
                    Description       = $Patch.Description

                    InstalledOn       = $InstalledOn
                    InstalledOnRaw    = $InstalledOnRaw
                    InstalledBy       = $Patch.InstalledBy
                    DaysSinceInstall  = $DaysSinceInstall

                    Caption           = $Patch.Caption
                    ServicePack       = $Patch.ServicePackInEffect
                    Status            = $Patch.Status

                    CollectionMethod  = $CollectionMethod
                    CollectionNote    = $CollectionNote
                    CollectedAtUtc    = $CollectedAtUtc
                }
            }
        }

        $OutputProperties = @(
            'ComputerName'
            'TargetServer'
            'HotFixID'
            'Description'
            'InstalledOn'
            'InstalledOnRaw'
            'InstalledBy'
            'DaysSinceInstall'
            'Caption'
            'ServicePack'
            'Status'
            'CollectionMethod'
            'CollectionNote'
            'CollectedAtUtc'
        )
    }

    process {

        if ($PSCmdlet.ParameterSetName -eq 'Path') {

            $TargetServers = Get-Content -LiteralPath $Path `
                -ErrorAction Stop

        }
        else {

            $TargetServers = $ComputerName
        }

        foreach ($Entry in $TargetServers) {

            $Server = ([string]$Entry).Trim()

            # Ignore blank lines and comments.

            if ([string]::IsNullOrWhiteSpace($Server) -or
                $Server.StartsWith('#')) {

                continue
            }

            # Avoid querying duplicate servers.

            if (-not $ProcessedServers.Add($Server)) {

                continue
            }

            Write-Verbose "Collecting installed patches from $Server"

            try {

                $InvokeParams = @{
                    ComputerName = $Server
                    ScriptBlock  = $Collector
                    ArgumentList = @($Server, $Method)
                    ErrorAction  = 'Stop'
                }

                if ($Credential) {

                    $InvokeParams.Credential = $Credential
                }

                Invoke-Command @InvokeParams |
                    Where-Object {
                        $_.HotFixID -like $HotFixID -and
                        $_.Description -like $Description
                    } |
                    Select-Object -Property $OutputProperties

            }
            catch {

                Write-Warning (
                    "[{0}] Patch collection failed: {1}" -f
                    $Server,
                    $_.Exception.Message
                )
            }
        }
    }
}


function Get-GCHWindowsFeatures {
    <#
    .SYNOPSIS
        Retrieves Windows Server roles, features and IIS information.

    .DESCRIPTION
        Collects Windows Server roles, role services and features
        from one or more remote Windows servers.

        Returns one PowerShell object per feature, per server.

        Detects whether the IIS Web Server role service is installed
        and retrieves the IIS version from the Windows registry.

        Also retrieves the status of the World Wide Web Publishing
        Service (W3SVC) where IIS is installed.

        By default, only installed features are returned.

        Results are suitable for filtering, reporting, Out-GridView,
        CSV export and database ingestion.

    .PARAMETER ComputerName
        One or more Windows server names or FQDNs.

    .PARAMETER Path
        Path to a text file containing one server name per line.
        Blank lines and lines beginning with # are ignored.

    .PARAMETER Name
        Filters features by name or display name.
        Supports wildcards.

    .PARAMETER IncludeNotInstalled
        Includes available and removed features in the results.

    .PARAMETER Credential
        Optional credentials for PowerShell remoting.

    .EXAMPLE
        Get-GCHWindowsFeatures -ComputerName "SERVER01"

    .EXAMPLE
        Get-GCHWindowsFeatures -ComputerName "SERVER01","SERVER02"

    .EXAMPLE
        $Servers = Get-Content ".\GC Servers.txt"
        Get-GCHWindowsFeatures -ComputerName $Servers

    .EXAMPLE
        Get-GCHWindowsFeatures -Path ".\GC Servers.txt"

    .EXAMPLE
        Get-GCHWindowsFeatures -ComputerName $Servers |
            Out-GridView

    .EXAMPLE
        Get-GCHWindowsFeatures -ComputerName $Servers -Name "Web-*"

    .EXAMPLE
        Get-GCHWindowsFeatures -ComputerName $Servers `
            -Name "Web-WebServer" -IncludeNotInstalled

    .EXAMPLE
        Get-GCHWindowsFeatures -ComputerName $Servers `
            -Name "*NET-Framework*"

    .EXAMPLE
        $Servers | Get-GCHWindowsFeatures | Out-GridView

    .EXAMPLE
        $Results = Get-GCHWindowsFeatures -ComputerName $Servers
        $Results | Export-Csv ".\WindowsFeatures.csv" `
            -NoTypeInformation

    .NOTES
        GCH Infrastructure Automation
        Requires PowerShell remoting and the ServerManager module
        on the target Windows server.

        Compatible with Windows PowerShell 5.1.

        Read-only collection. No configuration changes are made.
    #>

    [CmdletBinding(DefaultParameterSetName = 'ComputerName')]
    param (
        [Parameter(
            Mandatory,
            Position = 0,
            ValueFromPipeline,
            ValueFromPipelineByPropertyName,
            ParameterSetName = 'ComputerName'
        )]
        [Alias('Servers', 'Server', 'CN')]
        [ValidateNotNullOrEmpty()]
        [string[]]$ComputerName,

        [Parameter(
            Mandatory,
            ParameterSetName = 'Path'
        )]
        [ValidateNotNullOrEmpty()]
        [string]$Path,

        [Parameter()]
        [Alias('FeatureName')]
        [string]$Name = '*',

        [Parameter()]
        [Alias('IncludeAvailable')]
        [switch]$IncludeNotInstalled,

        [Parameter()]
        [PSCredential]$Credential
    )

    begin {

        $ProcessedServers =
            [System.Collections.Generic.HashSet[string]]::new(
                [System.StringComparer]::OrdinalIgnoreCase
            )

        $Collector = {

            param (
                [string]$TargetServer,
                [string]$NameFilter,
                [bool]$IncludeAll
            )

            $CollectedAtUtc = [datetime]::UtcNow

            Import-Module ServerManager -ErrorAction Stop

            # -------------------------------------------
            # Collect all Windows roles and features
            # -------------------------------------------

            $Features = @(
                Get-WindowsFeature -ErrorAction Stop
            )

            if ($Features.Count -eq 0) {
                throw "No Windows features were returned."
            }

            # -------------------------------------------
            # Determine whether IIS is installed
            # -------------------------------------------

            $IISFeature = $Features |
                Where-Object Name -eq 'Web-WebServer' |
                Select-Object -First 1

            $IISInstalled = $null

            if ($null -ne $IISFeature) {
                $IISInstalled = [bool]$IISFeature.Installed
            }

            $IISVersion = $null
            $IISVersionString = $null
            $IISServiceStatus = $null
            $IISCollectionNote = $null

            # -------------------------------------------
            # Retrieve IIS version information
            # -------------------------------------------

            if ($IISInstalled -eq $true) {

                $RegistryPath = 
                    'HKLM:\SOFTWARE\Microsoft\InetStp'

                try {

                    $IISRegistry = Get-ItemProperty `
                        -LiteralPath $RegistryPath `
                        -ErrorAction Stop |
                        Select-Object MajorVersion,
                                      MinorVersion,
                                      VersionString

                    $IISVersionString = $IISRegistry.VersionString

                    if ($null -ne $IISRegistry.MajorVersion -and
                        $null -ne $IISRegistry.MinorVersion) {

                        $IISVersion = '{0}.{1}' -f
                            $IISRegistry.MajorVersion,
                            $IISRegistry.MinorVersion
                    }
                    elseif ($IISVersionString -match '\d+\.\d+') {

                        $IISVersion = $Matches[0]
                    }

                    if (-not $IISVersion) {

                        $IISCollectionNote =
                            'IIS installed but version unavailable.'
                    }

                }
                catch {

                    $IISCollectionNote = 
                        "IIS registry query failed: " +
                        $_.Exception.Message

                    Write-Warning (
                        "[{0}] {1}" -f
                        $TargetServer,
                        $IISCollectionNote
                    )
                }

                # Retrieve IIS web publishing service status.

                try {

                    $IISService = Get-Service `
                        -Name 'W3SVC' `
                        -ErrorAction Stop

                    $IISServiceStatus = 
                        $IISService.Status.ToString()

                }
                catch {

                    $IISServiceStatus = 'Unknown'

                    Write-Warning (
                        "[{0}] Unable to retrieve W3SVC status: {1}" -f
                        $TargetServer,
                        $_.Exception.Message
                    )
                }
            }

            # -------------------------------------------
            # Filter collected features
            # -------------------------------------------

            foreach ($Feature in $Features) {

                if (-not $IncludeAll -and
                    -not $Feature.Installed) {

                    continue
                }

                if ($Feature.Name -notlike $NameFilter -and
                    $Feature.DisplayName -notlike $NameFilter) {

                    continue
                }

                # ---------------------------------------
                # Return one object per feature
                # ---------------------------------------

                [PSCustomObject]@{

                    ComputerName      = $env:COMPUTERNAME
                    TargetServer      = $TargetServer

                    Name              = $Feature.Name
                    DisplayName       = $Feature.DisplayName
                    FeatureType       = [string]$Feature.FeatureType

                    Installed         = [bool]$Feature.Installed
                    InstallState      = [string]$Feature.InstallState

                    IsIISFeature      = (
                        $Feature.Name -like 'Web-*'
                    )

                    IISInstalled      = $IISInstalled
                    IISVersion        = $IISVersion
                    IISVersionString  = $IISVersionString
                    IISServiceStatus  = $IISServiceStatus
                    IISCollectionNote = $IISCollectionNote

                    Description       = $Feature.Description
                    CollectionMethod  = 'Get-WindowsFeature'
                    CollectedAtUtc    = $CollectedAtUtc
                }
            }
        }

        $OutputProperties = @(
            'ComputerName'
            'TargetServer'
            'Name'
            'DisplayName'
            'FeatureType'
            'Installed'
            'InstallState'
            'IsIISFeature'
            'IISInstalled'
            'IISVersion'
            'IISVersionString'
            'IISServiceStatus'
            'IISCollectionNote'
            'Description'
            'CollectionMethod'
            'CollectedAtUtc'
        )
    }

    process {

        if ($PSCmdlet.ParameterSetName -eq 'Path') {

            $TargetServers = Get-Content `
                -LiteralPath $Path `
                -ErrorAction Stop

        }
        else {

            $TargetServers = $ComputerName
        }

        foreach ($Entry in $TargetServers) {

            $Server = ([string]$Entry).Trim()

            # Ignore blank lines and comments.

            if ([string]::IsNullOrWhiteSpace($Server) -or
                $Server.StartsWith('#')) {

                continue
            }

            # Avoid collecting from duplicate servers.

            if (-not $ProcessedServers.Add($Server)) {

                continue
            }

            Write-Verbose (
                "Collecting Windows features from $Server"
            )

            try {

                $InvokeParams = @{
                    ComputerName = $Server
                    ScriptBlock  = $Collector
                    ArgumentList = @(
                        $Server
                        $Name
                        [bool]$IncludeNotInstalled
                    )
                    ErrorAction  = 'Stop'
                }

                if ($Credential) {

                    $InvokeParams.Credential = $Credential
                }

                Invoke-Command @InvokeParams |
                    Select-Object -Property $OutputProperties

            }
            catch {

                Write-Warning (
                    "[{0}] Windows feature collection failed: {1}" -f
                    $Server,
                    $_.Exception.Message
                )
            }
        }
    }
}



Export-ModuleMember -Function @(
    'Get-Computer',
    'Get-ServerHealth',
    'Get-NetworkConfiguration',
    'Get-ServerDisk',
    'Get-ServerPhysicalDisk',
    'Get-ServerService',
    'Get-ServerInventory',
    'Get-ServerHotfix',
    'Get-ServerShare',
    'Get-ServerPendingReboot',
    'Get-ServerNetwork',
    'Get-ServerProcess',
    'Test-GCHComputerAlive',
    'Get-GCHInstalledSoftware',
    'Get-GCHInstalledPatches',
    'Get-GCHWindowsFeatures',
    'Get-GCHServerHotfixInventory',
    'Get-ToolsMenu'
)
