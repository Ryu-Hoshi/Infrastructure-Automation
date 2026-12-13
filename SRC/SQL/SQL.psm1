

function Get-SQLMenu {
    <#
    .SYNOPSIS
        Displays the SQL Infrastructure Toolkit menu.

    .DESCRIPTION
        Shows the available Active Directory discovery,
        Windows Failover Cluster and SQL Availability
        Group health functions.

        Displays descriptions and quick usage examples.

        Does not connect to any servers.

    .EXAMPLE
        Get-SQLMenu

        Displays the SQL Toolkit command menu.
    #>

    [CmdletBinding()]
    param()

    $Line = "=" * 72

    Write-Host ""
    Write-Host $Line -ForegroundColor DarkCyan
    Write-Host "          SQL INFRASTRUCTURE MANAGEMENT TOOLKIT" `
        -ForegroundColor Cyan
    Write-Host "             Discovery, Clusters and AG Health" `
        -ForegroundColor Gray
    Write-Host $Line -ForegroundColor DarkCyan

    Write-Host ""
    Write-Host "  ACTIVE DIRECTORY DISCOVERY" -ForegroundColor Yellow
    Write-Host "  --------------------------" -ForegroundColor DarkGray

    Write-Host "  Get-ADWSFCCluster" -ForegroundColor Green
    Write-Host "    Discover Windows cluster objects in AD." `
        -ForegroundColor Gray

    Write-Host ""
    Write-Host "  Get-WSFCDiscovery" -ForegroundColor Green
    Write-Host "    Discover cluster nodes, states and voting weights." `
        -ForegroundColor Gray

    Write-Host ""
    Write-Host "  Get-WSFCActiveRole" -ForegroundColor Green
    Write-Host "    Find the current owner of each cluster role." `
        -ForegroundColor Gray

    Write-Host ""
    Write-Host "  WINDOWS FAILOVER CLUSTER HEALTH" -ForegroundColor Yellow
    Write-Host "  -------------------------------" -ForegroundColor DarkGray

    Write-Host "  Get-WSFCNodeHealth" -ForegroundColor Green
    Write-Host "    Check cluster node status and quorum voting." `
        -ForegroundColor Gray

    Write-Host ""
    Write-Host "  Get-WSFCGroupHealth" -ForegroundColor Green
    Write-Host "    Check cluster group health and resources." `
        -ForegroundColor Gray

    Write-Host ""
    Write-Host "  SQL AVAILABILITY GROUPS" -ForegroundColor Yellow
    Write-Host "  -----------------------" -ForegroundColor DarkGray

    Write-Host "  Get-SqlAGPrimary" -ForegroundColor Green
    Write-Host "    Identify the current primary AG replica." `
        -ForegroundColor Gray

    Write-Host ""
    Write-Host "  Get-SqlAGReplicaHealth" -ForegroundColor Green
    Write-Host "    Check replica roles, commit mode and sync health." `
        -ForegroundColor Gray

    Write-Host ""
    Write-Host "  Get-SqlAGDatabaseHealth" -ForegroundColor Green
    Write-Host "    Check database synchronisation and replica queues." `
        -ForegroundColor Gray

    Write-Host ""
    Write-Host "  Get-SqlAGSecondaryReplica" -ForegroundColor Green
    Write-Host "    List secondary and potential DR replicas, including" `
    -ForegroundColor Gray
    Write-Host "    commit mode, connectivity and sync health." `
    -ForegroundColor Gray

    Write-Host ""
    Write-Host "  Get-SqlInstanceDiscovery" -ForegroundColor Green
    Write-Host "    Discover SQL Server instances across Windows" `
    -ForegroundColor Gray
    Write-Host "    servers, including named and stopped instances." `
    -ForegroundColor Gray

    Write-Host ""
    Write-Host "  Get-SqlInfrastructureOverview" -ForegroundColor Green
    Write-Host "    Discover clusters, SQL instances, AG databases," `
    -ForegroundColor Gray
    Write-Host "    primary/secondary replicas and DR health." `
    -ForegroundColor Gray

    Write-Host ""
    Write-Host "  CONFIGURATION BASELINE" -ForegroundColor Yellow
    Write-Host "  ----------------------" -ForegroundColor DarkGray
    Write-Host "  Get-SqlClusterConfiguration" -ForegroundColor Green
    Write-Host "    Inventory WSFC, Windows and SQL configuration for lab design." `
        -ForegroundColor Gray
    Write-Host '    Get-SqlClusterConfiguration -ClusterName "SQLCLUSTER01"' `
        -ForegroundColor Cyan
    Write-Host '    Get-SqlClusterConfiguration -Examples' -ForegroundColor Cyan

    Write-Host "  Export-SqlClusterHtmlReport" -ForegroundColor Green
    Write-Host "    View cluster topology and configuration in an offline HTML report." -ForegroundColor Gray
    Write-Host '    Export-SqlClusterHtmlReport -ClusterName "SQLCLUSTER01" -Open' -ForegroundColor Cyan;Write-Host "   <---RUN THIS FOR INVENTORY REPORT" -ForegroundColor Magenta

    #Quick commands

    Write-Host ""
    Write-Host $Line -ForegroundColor DarkCyan
    Write-Host "  QUICK COMMANDS" -ForegroundColor Yellow
    Write-Host $Line -ForegroundColor DarkCyan

    Write-Host ""
    Write-Host "  Discover clusters:" -ForegroundColor Gray
    Write-Host '    Get-ADWSFCCluster | Out-GridView' `
        -ForegroundColor Cyan

    Write-Host ""
    Write-Host "  Discover cluster nodes:" -ForegroundColor Gray
    Write-Host '    Get-ADWSFCCluster | Get-WSFCDiscovery | Out-GridView' `
        -ForegroundColor Cyan

    Write-Host ""
    Write-Host "  Discover cluster role owners:" -ForegroundColor Gray
    Write-Host '    Get-ADWSFCCluster | Get-WSFCActiveRole | Out-GridView' `
        -ForegroundColor Cyan

    Write-Host ""
    Write-Host "  View function examples:" -ForegroundColor Gray
    Write-Host '    Get-WSFCDiscovery -Examples' `
        -ForegroundColor Cyan

    Write-Host ""
    Write-Host $Line -ForegroundColor DarkCyan
    Write-Host "  GREEN = Functions | CYAN = Commands | YELLOW = Sections" `
        -ForegroundColor DarkGray
    Write-Host $Line -ForegroundColor DarkCyan
    Write-Host ""

    Write-Host ""
    Write-Host "  Show SQL secondary and DR replicas:" `
    -ForegroundColor Gray
    Write-Host '    Get-SqlAGSecondaryReplica -ServerInstance "SQL01" | Out-GridView' `
    -ForegroundColor Cyan

    Write-Host ""
    Write-Host "  Discover SQL instances on cluster nodes:" `
    -ForegroundColor Gray
    Write-Host '    Get-ADWSFCCluster | Get-WSFCDiscovery | Get-SqlInstanceDiscovery | Out-GridView' `
    -ForegroundColor Cyan

    Write-Host ""
    Write-Host "  Full SQL infrastructure overview:" -ForegroundColor Gray
    Write-Host '    Get-SqlInfrastructureOverview | Out-GridView' `
    -ForegroundColor Cyan
}




function Get-WSFCNodeHealth {
    <#
    .SYNOPSIS
    Lists the nodes and voting status of one or more Windows failover clusters.

    .DESCRIPTION
    Queries Windows Server Failover Clustering (WSFC) for each cluster's nodes.
    Returns node name, Up/Down state, configured NodeWeight and current
    DynamicWeight as PowerShell objects. Emits a result with an error message
    if a cluster cannot be queried. Read-only.

    .PARAMETER ClusterName
    One or more WSFC cluster names. Accepts names from the pipeline.

    .PARAMETER Examples
    Show usage examples without querying a cluster. -Example is an alias.

    .EXAMPLE
    PS> Get-WSFCNodeHealth -ClusterName 'SQLCLUSTER01' | Out-GridView
    View the state and voting weight of every node in one cluster.

    .EXAMPLE
    PS> 'SQLCLUSTER01','SQLCLUSTER02' | Get-WSFCNodeHealth | Export-Csv C:\Temp\WSFCNodes.csv -NoTypeInformation
    Query multiple clusters and export the results.

    .EXAMPLE
    PS> Get-WSFCNodeHealth -Examples
    Display these examples without connecting to any cluster.

    .OUTPUTS
    System.Management.Automation.PSCustomObject

    .NOTES
    Requires the FailoverClusters module and suitable cluster permissions.
    DynamicWeight = 0 does not necessarily imply an unhealthy node.
    #>
    [CmdletBinding(DefaultParameterSetName='Query')]
    param(
        [Parameter(Mandatory, ValueFromPipeline, ValueFromPipelineByPropertyName,
                   ParameterSetName='Query')]
        [Alias('Name')]
        [string[]]$ClusterName,

        [Parameter(Mandatory, ParameterSetName='Help')]
        [Alias('Example')]
        [switch]$Examples
    )
    begin {
        if ($PSCmdlet.ParameterSetName -eq 'Query') {
            Import-Module FailoverClusters -ErrorAction Stop
        }
    }
    process {
        if ($PSCmdlet.ParameterSetName -eq 'Help') {
            Get-Help Get-WSFCNodeHealth -Examples | Out-Host
            return
        }
        foreach ($Cluster in $ClusterName) {
            try {
                $Nodes = Get-ClusterNode -Cluster $Cluster -ErrorAction Stop
                foreach ($Node in $Nodes) {
                    [PSCustomObject]@{
                        ClusterName   = $Cluster
                        NodeName      = $Node.Name
                        State         = [string]$Node.State
                        NodeWeight    = $Node.NodeWeight
                        DynamicWeight = $Node.DynamicWeight
                        HealthStatus  = if ($Node.State -eq 'Up') { 'Healthy' } else { 'Warning' }
                        CheckedAt     = Get-Date
                        ErrorMessage  = $null
                    }
                }
            }
            catch {
                [PSCustomObject]@{
                    ClusterName   = $Cluster
                    NodeName      = $null
                    State         = 'Query Failed'
                    NodeWeight    = $null
                    DynamicWeight = $null
                    HealthStatus  = 'Query Failed'
                    CheckedAt     = Get-Date
                    ErrorMessage  = $_.Exception.Message
                }
            }
        }
    }
}




function Get-WSFCGroupHealth {
    <#
    .SYNOPSIS
    Reports WSFC cluster groups, owners, resources and states.

    .DESCRIPTION
    Retrieves each cluster group's name, owner node, current state and
    constituent resource names. Produces one PowerShell object per group,
    or an error object when a cluster query fails. Read-only. A group
    reported Offline may be intentionally stopped and needs context.

    .PARAMETER ClusterName
    One or more WSFC cluster names. Accepts pipeline input.

    .PARAMETER Examples
    Display usage examples without querying a cluster. -Example is an alias.

    .EXAMPLE
    PS> Get-WSFCGroupHealth -ClusterName 'SQLCLUSTER01' | Out-GridView
    Show cluster roles and their current owner nodes.

    .EXAMPLE
    PS> Get-WSFCGroupHealth -ClusterName 'SQLCLUSTER01','SQLCLUSTER02' | Where-Object State -ne 'Online'
    List groups that are not currently online for review.

    .EXAMPLE
    PS> Get-WSFCGroupHealth -Example
    Display this function's examples without connecting to the cluster.

    .OUTPUTS
    System.Management.Automation.PSCustomObject

    .NOTES
    Requires FailoverClusters. A WSFC group owner is not a substitute
    for querying SQL Server to find an AG's current primary replica.
    #>
    [CmdletBinding(DefaultParameterSetName='Query')]
    param(
        [Parameter(Mandatory, ValueFromPipeline, ValueFromPipelineByPropertyName,
                   ParameterSetName='Query')]
        [Alias('Name')]
        [string[]]$ClusterName,

        [Parameter(Mandatory, ParameterSetName='Help')]
        [Alias('Example')]
        [switch]$Examples
    )
    begin {
        if ($PSCmdlet.ParameterSetName -eq 'Query') {
            Import-Module FailoverClusters -ErrorAction Stop
        }
    }
    process {
        if ($PSCmdlet.ParameterSetName -eq 'Help') {
            Get-Help Get-WSFCGroupHealth -Examples | Out-Host
            return
        }
        foreach ($Cluster in $ClusterName) {
            try {
                $Groups = Get-ClusterGroup -Cluster $Cluster -ErrorAction Stop
                foreach ($Group in $Groups) {
                    $Resources = @($Group | Get-ClusterResource -ErrorAction Stop)
                    $Unexpected = @($Resources | Where-Object {
                        $_.State -notin @('Online', 'Offline')
                    })
                    [PSCustomObject]@{
                        ClusterName  = $Cluster
                        GroupName    = $Group.Name
                        OwnerNode    = [string]$Group.OwnerNode
                        State        = [string]$Group.State
                        Resources    = ($Resources.Name -join '; ')
                        HealthStatus = if ($Group.State -eq 'Online' -and $Unexpected.Count -eq 0) {
                            'Online'
                        } else { 'Review' }
                        CheckedAt    = Get-Date
                        ErrorMessage = $null
                    }
                }
            }
            catch {
                [PSCustomObject]@{
                    ClusterName  = $Cluster
                    GroupName    = $null
                    OwnerNode    = $null
                    State        = 'Query Failed'
                    Resources    = $null
                    HealthStatus = 'Query Failed'
                    CheckedAt    = Get-Date
                    ErrorMessage = $_.Exception.Message
                }
            }
        }
    }
}







function Get-SqlAGPrimary {
    <#
    .SYNOPSIS
    Identifies the current primary replica for SQL Server Availability Groups.

    .DESCRIPTION
    Queries SQL Server Availability Group metadata and HADR runtime state
    through Invoke-Sqlcmd. Returns one object per AG visible from the
    specified SQL instance, including AG name and current primary replica.
    Does not change AG configuration or perform failover.

    .PARAMETER ServerInstance
    One or more SQL Server instance names (e.g. SQL01 or SQL01\INST1).
    Accepts pipeline input. Use a SQL instance, not necessarily the listener.

    .PARAMETER Examples
    Display usage examples without querying SQL Server. -Example is an alias.

    .EXAMPLE
    PS> Get-SqlAGPrimary -ServerInstance 'SQL01' | Out-GridView
    Show current primary replica for each AG on SQL01.

    .EXAMPLE
    PS> 'SQL01','SQL02' | Get-SqlAGPrimary | Export-Csv C:\Temp\AGPrimary.csv -NoTypeInformation
    Capture primary replica details from multiple SQL instances.
    An AG may appear more than once when multiple instances are queried.

    .EXAMPLE
    PS> Get-SqlAGPrimary -Examples
    Display this function's examples without connecting to SQL Server.

    .OUTPUTS
    System.Management.Automation.PSCustomObject

    .NOTES
    Requires SqlServer or legacy SQLPS containing Invoke-Sqlcmd.
    Requires suitable SQL visibility/DMV permissions. Returns no AG rows
    if the queried instance hosts no AGs or none are visible to the caller.
    #>
    [CmdletBinding(DefaultParameterSetName='Query')]
    param(
        [Parameter(Mandatory, ValueFromPipeline, ValueFromPipelineByPropertyName,
                   ParameterSetName='Query')]
        [Alias('ComputerName')]
        [string[]]$ServerInstance,

        [Parameter(Mandatory, ParameterSetName='Help')]
        [Alias('Example')]
        [switch]$Examples
    )
    begin {
        if ($PSCmdlet.ParameterSetName -eq 'Query') {
            if (-not (Get-Command Invoke-Sqlcmd -ErrorAction SilentlyContinue)) {
                if (Get-Module -ListAvailable -Name SqlServer) {
                    Import-Module SqlServer -ErrorAction Stop
                } elseif (Get-Module -ListAvailable -Name SQLPS) {
                    Import-Module SQLPS -DisableNameChecking -ErrorAction Stop
                } else {
                    throw 'Requires SqlServer or SQLPS module with Invoke-Sqlcmd.'
                }
            }
            $Query = @'
SELECT
    ag.name AS AvailabilityGroup,
    ags.primary_replica AS PrimaryReplica
FROM sys.availability_groups ag
LEFT JOIN sys.dm_hadr_availability_group_states ags
    ON ag.group_id = ags.group_id
ORDER BY ag.name;
'@
        }
    }
    process {
        if ($PSCmdlet.ParameterSetName -eq 'Help') {
            Get-Help Get-SqlAGPrimary -Examples | Out-Host
            return
        }
        foreach ($Instance in $ServerInstance) {
            try {
                $Rows = Invoke-Sqlcmd -ServerInstance $Instance -Database master -Query $Query `
                    -ConnectionTimeout 10 -QueryTimeout 30 -ErrorAction Stop
                foreach ($Row in $Rows) {
                    [PSCustomObject]@{
                        ServerInstance    = $Instance
                        AvailabilityGroup = $Row.AvailabilityGroup
                        PrimaryReplica    = $Row.PrimaryReplica
                        CheckedAt         = Get-Date
                        Status            = 'Success'
                        ErrorMessage      = $null
                    }
                }
            }
            catch {
                [PSCustomObject]@{
                    ServerInstance    = $Instance
                    AvailabilityGroup = $null
                    PrimaryReplica    = $null
                    CheckedAt         = Get-Date
                    Status            = 'Query Failed'
                    ErrorMessage      = $_.Exception.Message
                }
            }
        }
    }
}




function Get-SqlAGReplicaHealth {

 <#
    .SYNOPSIS
    Reports the primary and secondary SQL Always On AG replicas and their health.

    .DESCRIPTION
    Queries SQL Server Availability Group metadata and replica state DMVs
    using Invoke-Sqlcmd. Returns one object per AG replica, including the
    current primary, commit/failover modes, connection status, and reported
    synchronisation health. The primary instance offers the broadest view;
    secondary instances can show missing/null remote runtime fields.
    Read-only.

    .PARAMETER ServerInstance
    One or more SQL Server instances to query. Accepts pipeline input.

    .PARAMETER AvailabilityGroup
    Optional exact AG name filter (applied to returned results).

    .PARAMETER Examples
    Display usage examples without querying SQL Server. -Example is an alias.

    .EXAMPLE
    PS> Get-SqlAGReplicaHealth -ServerInstance 'SQL01' | Out-GridView
    Show replicas and health for AGs visible on SQL01.

    .EXAMPLE
    PS> Get-SqlAGReplicaHealth -ServerInstance 'SQL01' -AvailabilityGroup 'AG-Clinical' | Out-GridView
    Show only replicas belonging to AG-Clinical.

    .EXAMPLE
    PS> Get-SqlAGReplicaHealth -Examples
    Display examples without connecting to SQL Server.

    .OUTPUTS
    System.Management.Automation.PSCustomObject

    .NOTES
    Requires SqlServer or SQLPS, and suitable SQL DMV permissions.
    An async replica can report healthy while lagging the primary.
    #>

    [CmdletBinding(DefaultParameterSetName='Query')]
    param(
        [Parameter(Mandatory, ValueFromPipeline, ValueFromPipelineByPropertyName,
                   ParameterSetName='Query')]
        [Alias('ComputerName')]
        [string[]]$ServerInstance,

        [Parameter(ParameterSetName='Query')]
        [string]$AvailabilityGroup,

        [Parameter(Mandatory, ParameterSetName='Help')]
        [Alias('Example')]
        [switch]$Examples
    )
    begin {
        if ($PSCmdlet.ParameterSetName -eq 'Query') {
            if (-not (Get-Command Invoke-Sqlcmd -ErrorAction SilentlyContinue)) {
                if (Get-Module -ListAvailable -Name SqlServer) {
                    Import-Module SqlServer -ErrorAction Stop
                } elseif (Get-Module -ListAvailable -Name SQLPS) {
                    Import-Module SQLPS -DisableNameChecking -ErrorAction Stop
                } else {
                    throw 'Requires SqlServer or SQLPS module with Invoke-Sqlcmd.'
                }
            }
            $Query = @'
SELECT
    ag.name AS AvailabilityGroup,
    ags.primary_replica AS PrimaryReplica,
    ar.replica_server_name AS ReplicaServer,
    ars.role_desc AS ReportedLocalRole,
    ar.availability_mode_desc AS CommitMode,
    ar.failover_mode_desc AS FailoverMode,
    ars.connected_state_desc AS ConnectionState,
    ars.synchronization_health_desc AS SyncHealth,
    ars.operational_state_desc AS OperationalState
FROM sys.availability_groups ag
LEFT JOIN sys.dm_hadr_availability_group_states ags
    ON ag.group_id = ags.group_id
INNER JOIN sys.availability_replicas ar
    ON ag.group_id = ar.group_id
LEFT JOIN sys.dm_hadr_availability_replica_states ars
    ON ar.replica_id = ars.replica_id
ORDER BY ag.name, ar.replica_server_name;
'@
        }
    }
    process {
        if ($PSCmdlet.ParameterSetName -eq 'Help') {
            Get-Help Get-SqlAGReplicaHealth -Examples | Out-Host
            return
        }
        foreach ($Instance in $ServerInstance) {
            try {
                $Results = Invoke-Sqlcmd -ServerInstance $Instance -Database master -Query $Query `
                    -ConnectionTimeout 10 -QueryTimeout 30 -ErrorAction Stop
                foreach ($Row in $Results) {
                    if ($AvailabilityGroup -and $Row.AvailabilityGroup -ne $AvailabilityGroup) {
                        continue
                    }
                    $Role = if ($Row.ReplicaServer -eq $Row.PrimaryReplica) {
                        'PRIMARY'
                    } elseif ($null -ne $Row.PrimaryReplica) {
                        'SECONDARY'
                    } else {
                        'UNKNOWN'
                    }
                    [PSCustomObject]@{
                        QueriedInstance    = $Instance
                        AvailabilityGroup  = $Row.AvailabilityGroup
                        PrimaryReplica     = $Row.PrimaryReplica
                        ReplicaServer      = $Row.ReplicaServer
                        ReplicaRole        = $Role
                        CommitMode         = $Row.CommitMode
                        FailoverMode       = $Row.FailoverMode
                        ConnectionState    = $Row.ConnectionState
                        SyncHealth         = $Row.SyncHealth
                        OperationalState   = $Row.OperationalState
                        CheckedAt          = Get-Date
                        ErrorMessage       = $null
                    }
                }
            }
            catch {
                [PSCustomObject]@{
                    QueriedInstance    = $Instance
                    AvailabilityGroup  = $AvailabilityGroup
                    PrimaryReplica     = $null
                    ReplicaServer      = $null
                    ReplicaRole        = 'Query Failed'
                    CommitMode         = $null
                    FailoverMode       = $null
                    ConnectionState    = $null
                    SyncHealth         = $null
                    OperationalState   = $null
                    CheckedAt          = Get-Date
                    ErrorMessage       = $_.Exception.Message
                }
            }
        }
    }
}






function Get-SqlAGDatabaseHealth {
    <#
    .SYNOPSIS
    Checks SQL AG database synchronisation, suspension and log/redo queues.

    .DESCRIPTION
    Uses SQL Server HADR DMVs to report per-database replica state,
    synchronisation health, suspended data movement, log-send queue and
    redo queue. Queries should normally be run against the AG primary for
    the most complete picture. Does not resume or modify data movement.

    .PARAMETER ServerInstance
    One or more SQL Server instances to query. Accepts pipeline input.

    .PARAMETER AvailabilityGroup
    Optional exact AG name filter (applied to returned results).

    .PARAMETER Examples
    Display usage examples without querying SQL Server. -Example is an alias.

    .EXAMPLE
    PS> Get-SqlAGDatabaseHealth -ServerInstance 'SQL01' | Out-GridView
    Inspect AG databases on SQL01 and their synchronisation state.

    .EXAMPLE
    PS> Get-SqlAGDatabaseHealth -ServerInstance 'SQL01' -AvailabilityGroup 'AG-Clinical' | Where-Object IsSuspended -eq $true
    Find suspended database replicas for a specific AG.

    .EXAMPLE
    PS> Get-SqlAGDatabaseHealth -Examples
    Display usage examples without querying SQL Server.

    .OUTPUTS
    System.Management.Automation.PSCustomObject

    .NOTES
    Requires SqlServer or legacy SQLPS. For SQL Server 2016 DMV queries,
    VIEW SERVER STATE is typically required. Async SYNCHRONIZING can be
    normal; assess data lag and recovery objectives separately.
    #>

    [CmdletBinding(DefaultParameterSetName='Query')]
    param(
        [Parameter(Mandatory, ValueFromPipeline, ValueFromPipelineByPropertyName,
                   ParameterSetName='Query')]
        [Alias('ComputerName')]
        [string[]]$ServerInstance,

        [Parameter(ParameterSetName='Query')]
        [string]$AvailabilityGroup,

        [Parameter(Mandatory, ParameterSetName='Help')]
        [Alias('Example')]
        [switch]$Examples
    )
    begin {
        if ($PSCmdlet.ParameterSetName -eq 'Query') {
            if (-not (Get-Command Invoke-Sqlcmd -ErrorAction SilentlyContinue)) {
                if (Get-Module -ListAvailable -Name SqlServer) {
                    Import-Module SqlServer -ErrorAction Stop
                } elseif (Get-Module -ListAvailable -Name SQLPS) {
                    Import-Module SQLPS -DisableNameChecking -ErrorAction Stop
                } else {
                    throw 'Requires SqlServer or SQLPS module with Invoke-Sqlcmd.'
                }
            }
            $Query = @'
SELECT
    ag.name AS AvailabilityGroup,
    adc.database_name AS DatabaseName,
    ar.replica_server_name AS ReplicaServer,
    ars.role_desc AS ReplicaRole,
    drs.is_local AS IsLocal,
    drs.synchronization_state_desc AS SyncState,
    drs.synchronization_health_desc AS SyncHealth,
    drs.is_suspended AS IsSuspended,
    drs.suspend_reason_desc AS SuspendReason,
    drs.log_send_queue_size AS LogSendQueueKB,
    drs.redo_queue_size AS RedoQueueKB
FROM sys.dm_hadr_database_replica_states drs
INNER JOIN sys.availability_groups ag
    ON drs.group_id = ag.group_id
INNER JOIN sys.availability_databases_cluster adc
    ON drs.group_database_id = adc.group_database_id
INNER JOIN sys.availability_replicas ar
    ON drs.replica_id = ar.replica_id
LEFT JOIN sys.dm_hadr_availability_replica_states ars
    ON drs.replica_id = ars.replica_id
ORDER BY ag.name, adc.database_name, ar.replica_server_name;
'@
        }
    }
    process {
        if ($PSCmdlet.ParameterSetName -eq 'Help') {
            Get-Help Get-SqlAGDatabaseHealth -Examples | Out-Host
            return
        }
        foreach ($Instance in $ServerInstance) {
            try {
                $Results = Invoke-Sqlcmd -ServerInstance $Instance -Database master -Query $Query `
                    -ConnectionTimeout 10 -QueryTimeout 30 -ErrorAction Stop
                foreach ($Row in $Results) {
                    if ($AvailabilityGroup -and $Row.AvailabilityGroup -ne $AvailabilityGroup) {
                        continue
                    }
                    [PSCustomObject]@{
                        QueriedInstance    = $Instance
                        AvailabilityGroup  = $Row.AvailabilityGroup
                        DatabaseName       = $Row.DatabaseName
                        ReplicaServer      = $Row.ReplicaServer
                        ReplicaRole        = $Row.ReplicaRole
                        IsLocal            = $Row.IsLocal
                        SyncState          = $Row.SyncState
                        SyncHealth         = $Row.SyncHealth
                        IsSuspended        = $Row.IsSuspended
                        SuspendReason      = $Row.SuspendReason
                        LogSendQueueKB     = $Row.LogSendQueueKB
                        RedoQueueKB        = $Row.RedoQueueKB
                        CheckedAt          = Get-Date
                        ErrorMessage       = $null
                    }
                }
            }
            catch {
                [PSCustomObject]@{
                    QueriedInstance    = $Instance
                    AvailabilityGroup  = $AvailabilityGroup
                    DatabaseName       = $null
                    ReplicaServer      = $null
                    ReplicaRole        = 'Query Failed'
                    IsLocal            = $null
                    SyncState          = $null
                    SyncHealth         = $null
                    IsSuspended        = $null
                    SuspendReason      = $null
                    LogSendQueueKB     = $null
                    RedoQueueKB        = $null
                    CheckedAt          = Get-Date
                    ErrorMessage       = $_.Exception.Message
                }
            }
        }
    }
}









function Get-ADWSFCCluster {
    <#
    .SYNOPSIS
        Discovers Windows Failover Clusters in Active Directory.

    .DESCRIPTION
        Searches Active Directory for computer objects containing
        the MSServerCluster service principal name (SPN).

        These objects are candidates for Windows Server Failover
        Cluster Name Objects (CNOs).

        Returns the cluster name, DNS hostname, enabled status
        and distinguished name.

        Results are PowerShell objects suitable for Out-GridView
        and other pipeline functions.

        Discovery is best-effort. Clusters without the expected
        AD objects or SPNs may not be discovered.

    .PARAMETER SearchBase
        Optional Active Directory OU distinguished name used
        to restrict the search.

    .PARAMETER Examples
        Displays command examples without querying AD.

    .EXAMPLE
        Get-ADWSFCCluster | Out-GridView

        Discover cluster objects across the domain.

    .EXAMPLE
        Get-ADWSFCCluster -SearchBase "OU=Servers,DC=domain,DC=local"

        Search for cluster objects in a specific OU.

    .EXAMPLE
        Get-ADWSFCCluster | Get-WSFCDiscovery | Out-GridView

        Discover clusters and retrieve their member nodes.

    .EXAMPLE
        Get-ADWSFCCluster -Examples

        Display usage examples.

    .OUTPUTS
        System.Management.Automation.PSCustomObject

    .NOTES
        Requires the ActiveDirectory PowerShell module.
        Read-only. Does not modify Active Directory.
    #>

    [CmdletBinding(DefaultParameterSetName = 'Query')]
    param(
        [Parameter(ParameterSetName = 'Query')]
        [string]$SearchBase,

        [Parameter(
            Mandatory,
            ParameterSetName = 'Help'
        )]
        [Alias('Example')]
        [switch]$Examples
    )

    if ($PSCmdlet.ParameterSetName -eq 'Help') {
        Get-Help Get-ADWSFCCluster -Examples | Out-Host
        return
    }

    Import-Module ActiveDirectory -ErrorAction Stop

    $ADParams = @{
        LDAPFilter = '(servicePrincipalName=MSServerCluster/*)'
        Properties = @(
            'DNSHostName',
            'ServicePrincipalName',
            'Enabled',
            'DistinguishedName'
        )
        ErrorAction = 'Stop'
    }

    if ($SearchBase) {
        $ADParams.SearchBase = $SearchBase
    }

    $Clusters = Get-ADComputer @ADParams |
        Sort-Object Name

    foreach ($Cluster in $Clusters) {

        [PSCustomObject]@{
            ClusterName       = $Cluster.Name
            DNSHostName       = $Cluster.DNSHostName
            Enabled           = $Cluster.Enabled
            DistinguishedName = $Cluster.DistinguishedName
            DiscoverySource   = 'Active Directory'
            CheckedAt         = Get-Date
            ErrorMessage      = $null
        }
    }
}





function Get-WSFCDiscovery {
    <#
    .SYNOPSIS
        Discovers nodes belonging to Windows Failover Clusters.

    .DESCRIPTION
        Queries one or more Windows Server Failover Clusters
        and returns their member nodes.

        Includes node state, configured voting weight and
        current dynamic voting weight.

        Accepts cluster names directly or objects from
        Get-ADWSFCCluster through the PowerShell pipeline.

        Each cluster is queried only once.

        This function is read-only.

    .PARAMETER ClusterName
        One or more Windows Failover Cluster names.

        Accepts pipeline input by value or by property name.

    .PARAMETER Examples
        Displays usage examples without querying clusters.

    .EXAMPLE
        Get-WSFCDiscovery -ClusterName "SQLCLUSTER01"

        Displays the nodes belonging to SQLCLUSTER01.

    .EXAMPLE
        Get-ADWSFCCluster | Get-WSFCDiscovery | Out-GridView

        Discovers clusters from AD and lists their nodes.

    .EXAMPLE
        Get-WSFCDiscovery -ClusterName "CLUSTER01","CLUSTER02"

        Queries multiple clusters.

    .EXAMPLE
        Get-WSFCDiscovery -Examples

        Displays command examples.

    .OUTPUTS
        System.Management.Automation.PSCustomObject

    .NOTES
        Requires the FailoverClusters PowerShell module
        and suitable cluster permissions.

        NodeWeight and DynamicWeight relate to quorum voting,
        not SQL primary/secondary replica roles.
    #>

    [CmdletBinding(DefaultParameterSetName = 'Query')]
    param(
        [Parameter(
            Mandatory,
            ValueFromPipeline,
            ValueFromPipelineByPropertyName,
            ParameterSetName = 'Query'
        )]
        [Alias('Name')]
        [string[]]$ClusterName,

        [Parameter(
            Mandatory,
            ParameterSetName = 'Help'
        )]
        [Alias('Example')]
        [switch]$Examples
    )

    begin {
        if ($PSCmdlet.ParameterSetName -eq 'Query') {
            Import-Module FailoverClusters -ErrorAction Stop
        }

        $SeenClusters = @{}
    }

    process {
        if ($PSCmdlet.ParameterSetName -eq 'Help') {
            Get-Help Get-WSFCDiscovery -Examples | Out-Host
            return
        }

        foreach ($Cluster in $ClusterName) {

            if ([string]::IsNullOrWhiteSpace($Cluster)) {
                continue
            }

            if ($SeenClusters.ContainsKey($Cluster)) {
                continue
            }

            $SeenClusters[$Cluster] = $true

            try {
                $Nodes = Get-ClusterNode `
                    -Cluster $Cluster `
                    -ErrorAction Stop

                foreach ($Node in $Nodes) {

                    [PSCustomObject]@{
                        ClusterName   = $Cluster
                        NodeName      = $Node.Name
                        NodeState     = [string]$Node.State
                        NodeWeight    = $Node.NodeWeight
                        DynamicWeight = $Node.DynamicWeight
                        CheckedAt     = Get-Date
                        ErrorMessage  = $null
                    }
                }
            }
            catch {
                [PSCustomObject]@{
                    ClusterName   = $Cluster
                    NodeName      = $null
                    NodeState     = 'Query Failed'
                    NodeWeight    = $null
                    DynamicWeight = $null
                    CheckedAt     = Get-Date
                    ErrorMessage  = $_.Exception.Message
                }
            }
        }
    }
}





function Get-WSFCActiveRole {
    <#
    .SYNOPSIS
        Identifies the owner nodes of Windows cluster roles.

    .DESCRIPTION
        Queries Windows Server Failover Clusters and returns
        the current owner node for each cluster group.

        Provides cluster name, group name, owner node and
        current group status.

        Supports direct cluster names and pipeline input
        from Get-ADWSFCCluster or Get-WSFCDiscovery.

        Duplicate cluster names are queried only once.

        IMPORTANT:
        A WSFC group owner is not necessarily the primary
        SQL Availability Group replica.

        Use Get-SqlAGReplicaHealth or Get-SqlAGPrimary
        to confirm the SQL replica role.

    .PARAMETER ClusterName
        One or more Windows Failover Cluster names.

        Accepts pipeline input.

    .PARAMETER Examples
        Displays usage examples without querying clusters.

    .EXAMPLE
        Get-WSFCActiveRole -ClusterName "SQLCLUSTER01"

        Lists cluster roles and their owner nodes.

    .EXAMPLE
        Get-ADWSFCCluster | Get-WSFCActiveRole | Out-GridView

        Discovers clusters from AD and lists role ownership.

    .EXAMPLE
        Get-ADWSFCCluster |
            Get-WSFCDiscovery |
            Get-WSFCActiveRole |
            Out-GridView

        Discovers clusters, their nodes and current role
        ownership.

    .EXAMPLE
        Get-WSFCActiveRole -Examples

        Displays usage examples.

    .OUTPUTS
        System.Management.Automation.PSCustomObject

    .NOTES
        Requires the FailoverClusters PowerShell module
        and appropriate cluster read permissions.

        Read-only. Does not initiate failover or move roles.
    #>

    [CmdletBinding(DefaultParameterSetName = 'Query')]
    param(
        [Parameter(
            Mandatory,
            ValueFromPipeline,
            ValueFromPipelineByPropertyName,
            ParameterSetName = 'Query'
        )]
        [Alias('Name')]
        [string[]]$ClusterName,

        [Parameter(
            Mandatory,
            ParameterSetName = 'Help'
        )]
        [Alias('Example')]
        [switch]$Examples
    )

    begin {
        if ($PSCmdlet.ParameterSetName -eq 'Query') {
            Import-Module FailoverClusters -ErrorAction Stop
        }

        $SeenClusters = @{}
    }

    process {
        if ($PSCmdlet.ParameterSetName -eq 'Help') {
            Get-Help Get-WSFCActiveRole -Examples | Out-Host
            return
        }

        foreach ($Cluster in $ClusterName) {

            if ([string]::IsNullOrWhiteSpace($Cluster)) {
                continue
            }

            if ($SeenClusters.ContainsKey($Cluster)) {
                continue
            }

            $SeenClusters[$Cluster] = $true

            try {
                $Groups = Get-ClusterGroup `
                    -Cluster $Cluster `
                    -ErrorAction Stop

                foreach ($Group in $Groups) {

                    [PSCustomObject]@{
                        ClusterName  = $Cluster
                        GroupName    = $Group.Name
                        OwnerNode    = [string]$Group.OwnerNode
                        GroupState   = [string]$Group.State
                        CheckedAt    = Get-Date
                        ErrorMessage = $null
                    }
                }
            }
            catch {
                [PSCustomObject]@{
                    ClusterName  = $Cluster
                    GroupName    = $null
                    OwnerNode    = $null
                    GroupState   = 'Query Failed'
                    CheckedAt    = Get-Date
                    ErrorMessage = $_.Exception.Message
                }
            }
        }
    }
}



function Get-SqlAGSecondaryReplica {
    <#
    .SYNOPSIS
        Lists secondary replicas for SQL Availability Groups.

    .DESCRIPTION
        Queries SQL Server Availability Groups to identify
        their configured secondary replicas.

        Returns the current primary, secondary instance,
        commit mode, failover mode, connection state and
        synchronization health.

        Asynchronous replicas are identified as potential
        DR replicas. Their actual DR purpose is not assumed.

        For complete replica health, query the SQL instance
        currently hosting the PRIMARY replica.

        This function is read-only and returns objects
        suitable for Out-GridView.

    .PARAMETER ServerInstance
        One or more SQL Server instances to query.

        Accepts pipeline input and PrimaryReplica properties
        from Get-SqlAGPrimary.

    .PARAMETER AvailabilityGroup
        Optionally filter by Availability Group name.

    .PARAMETER AsynchronousOnly
        Show only asynchronous-commit secondary replicas.

    .PARAMETER Examples
        Display usage examples without querying SQL.

    .EXAMPLE
        Get-SqlAGSecondaryReplica -ServerInstance "SQL01"

        Lists secondary replicas for AGs hosted on SQL01.

    .EXAMPLE
        Get-SqlAGSecondaryReplica -ServerInstance "SQL01" |
            Out-GridView

        Displays replica information in GridView.

    .EXAMPLE
        Get-SqlAGSecondaryReplica -ServerInstance "SQL01" `
            -AsynchronousOnly

        Shows asynchronous replicas, often used for DR.

    .EXAMPLE
        Get-SqlAGSecondaryReplica -ServerInstance "SQL01" `
            -AvailabilityGroup "AG-Clinical"

        Lists secondary replicas for a specific AG.

    .EXAMPLE
        Get-SqlAGPrimary -ServerInstance "SQL01" |
            Get-SqlAGSecondaryReplica |
            Out-GridView

        Discovers primary instances, then their secondaries.

    .EXAMPLE
        Get-SqlAGSecondaryReplica -Examples

        Displays examples for this function.

    .OUTPUTS
        System.Management.Automation.PSCustomObject

    .NOTES
        Requires SqlServer or SQLPS PowerShell module.
        SQL Server 2016 compatible.

        Requires suitable SQL monitoring permissions.
        No database or cluster modifications are performed.
    #>

    [CmdletBinding(DefaultParameterSetName = 'Query')]
    param(
        [Parameter(
            Mandatory,
            ValueFromPipeline,
            ValueFromPipelineByPropertyName,
            ParameterSetName = 'Query'
        )]
        [Alias('PrimaryReplica', 'ComputerName')]
        [string[]]$ServerInstance,

        [Parameter(ParameterSetName = 'Query')]
        [string]$AvailabilityGroup,

        [Parameter(ParameterSetName = 'Query')]
        [switch]$AsynchronousOnly,

        [Parameter(
            Mandatory,
            ParameterSetName = 'Help'
        )]
        [Alias('Example')]
        [switch]$Examples
    )

    begin {
        $SeenInstances = @{}

        if ($PSCmdlet.ParameterSetName -eq 'Query') {

            if (-not (Get-Command Invoke-Sqlcmd `
                -ErrorAction SilentlyContinue)) {

                if (Get-Module -ListAvailable -Name SqlServer) {
                    Import-Module SqlServer -ErrorAction Stop
                }
                else {
                    Import-Module SQLPS `
                        -DisableNameChecking `
                        -ErrorAction Stop
                }
            }
        }

        $Query = @'
SELECT
    ag.name AS AvailabilityGroup,
    ags.primary_replica AS PrimaryReplica,
    localrs.role_desc AS QueriedInstanceRole,
    ar.replica_server_name AS ReplicaServer,
    rs.role_desc AS ReplicaRole,
    ar.availability_mode_desc AS CommitMode,
    ar.failover_mode_desc AS FailoverMode,
    ar.secondary_role_allow_connections_desc AS ReadableSecondary,
    rs.connected_state_desc AS ConnectionState,
    rs.synchronization_health_desc AS SyncHealth
FROM sys.availability_groups ag

INNER JOIN sys.availability_replicas ar
    ON ag.group_id = ar.group_id

LEFT JOIN sys.dm_hadr_availability_group_states ags
    ON ag.group_id = ags.group_id

LEFT JOIN sys.dm_hadr_availability_replica_states rs
    ON ar.replica_id = rs.replica_id

LEFT JOIN sys.dm_hadr_availability_replica_states localrs
    ON ag.group_id = localrs.group_id
    AND localrs.is_local = 1

ORDER BY
    ag.name,
    ar.replica_server_name;
'@
    }

    process {
        if ($PSCmdlet.ParameterSetName -eq 'Help') {
            Get-Help Get-SqlAGSecondaryReplica -Examples |
                Out-Host
            return
        }

        foreach ($Instance in $ServerInstance) {

            if ([string]::IsNullOrWhiteSpace($Instance)) {
                continue
            }

            $Instance = $Instance.Trim()

            # Prevent querying the same instance repeatedly.
            if ($SeenInstances.ContainsKey($Instance)) {
                continue
            }

            $SeenInstances[$Instance] = $true

            try {
                $Rows = @(
                    Invoke-Sqlcmd `
                        -ServerInstance $Instance `
                        -Database master `
                        -Query $Query `
                        -ConnectionTimeout 10 `
                        -QueryTimeout 30 `
                        -ErrorAction Stop
                )

                if ($AvailabilityGroup) {
                    $Rows = @(
                        $Rows | Where-Object {
                            $_.AvailabilityGroup -eq
                                $AvailabilityGroup
                        }
                    )
                }

                foreach ($Group in (
                    $Rows | Group-Object AvailabilityGroup
                )) {

                    $First = $Group.Group[0]

                    # Only the primary provides complete
                    # remote replica runtime information.
                    if ($First.QueriedInstanceRole -ne 'PRIMARY') {

                        [PSCustomObject]@{
                            QueriedInstance    = $Instance
                            AvailabilityGroup = $Group.Name
                            PrimaryReplica    = $First.PrimaryReplica
                            ReplicaServer     = $null
                            ReplicaRole       = $null
                            ReplicaPurpose    = $null
                            CommitMode        = $null
                            FailoverMode      = $null
                            ReadableSecondary = $null
                            ConnectionState   = $null
                            SyncHealth        = $null
                            Status            = 'NotPrimary'
                            CheckedAt         = Get-Date
                            ErrorMessage      = 'Query the current primary instance for complete secondary replica health.'
                        }

                        continue
                    }

                    # Exclude the primary itself.
                    $Secondaries = @(
                        $Group.Group | Where-Object {
                            $_.ReplicaServer -ne
                                $First.PrimaryReplica
                        }
                    )

                    if ($AsynchronousOnly) {
                        $Secondaries = @(
                            $Secondaries | Where-Object {
                                $_.CommitMode -eq
                                    'ASYNCHRONOUS_COMMIT'
                            }
                        )
                    }

                    foreach ($Replica in $Secondaries) {

                        $Purpose = if (
                            $Replica.CommitMode -eq
                                'ASYNCHRONOUS_COMMIT'
                        ) {
                            'Potential DR (Async)'
                        }
                        else {
                            'Synchronous Secondary'
                        }

                        $Status = if (
                            $Replica.ReplicaRole -eq 'SECONDARY' -and
                            $Replica.ConnectionState -eq 'CONNECTED' -and
                            $Replica.SyncHealth -eq 'HEALTHY'
                        ) {
                            'Healthy'
                        }
                        else {
                            'Review'
                        }

                        [PSCustomObject]@{
                            QueriedInstance    = $Instance
                            AvailabilityGroup = $Replica.AvailabilityGroup
                            PrimaryReplica    = $Replica.PrimaryReplica
                            ReplicaServer     = $Replica.ReplicaServer
                            ReplicaRole       = if ($Replica.ReplicaRole) {
                                $Replica.ReplicaRole
                            }
                            else {
                                'UNKNOWN'
                            }
                            ReplicaPurpose    = $Purpose
                            CommitMode        = $Replica.CommitMode
                            FailoverMode      = $Replica.FailoverMode
                            ReadableSecondary = $Replica.ReadableSecondary
                            ConnectionState   = $Replica.ConnectionState
                            SyncHealth        = $Replica.SyncHealth
                            Status            = $Status
                            CheckedAt         = Get-Date
                            ErrorMessage      = $null
                        }
                    }
                }
            }
            catch {
                [PSCustomObject]@{
                    QueriedInstance    = $Instance
                    AvailabilityGroup = $AvailabilityGroup
                    PrimaryReplica    = $null
                    ReplicaServer     = $null
                    ReplicaRole       = $null
                    ReplicaPurpose    = $null
                    CommitMode        = $null
                    FailoverMode      = $null
                    ReadableSecondary = $null
                    ConnectionState   = $null
                    SyncHealth        = $null
                    Status            = 'Query Failed'
                    CheckedAt         = Get-Date
                    ErrorMessage      = $_.Exception.Message
                }
            }
        }
    }
}





function Get-SqlInstanceDiscovery {
    <#
    .SYNOPSIS
        Discovers SQL Server instances on Windows servers.

    .DESCRIPTION
        Queries Windows servers using CIM/DCOM to discover
        installed SQL Server Database Engine services.

        Detects default and named SQL instances, including
        instances where the SQL service is stopped.

        Accepts individual servers, multiple servers, or
        pipeline input from Get-WSFCDiscovery.

        Preserves the ClusterName property when available.

        Results are returned as PowerShell objects suitable
        for Out-GridView, filtering and CSV export.

        This function does not connect to SQL Server itself
        and does not modify any configuration.

        IMPORTANT:
        SQL Failover Cluster Instances (FCIs) may require
        a virtual SQL network name for database connections.
        The generated ServerInstance property is a candidate
        endpoint, not a verified connection address.

    .PARAMETER ComputerName
        One or more Windows servers to query.

        Accepts strings or pipeline objects containing
        ComputerName, NodeName, Name or DNSHostName.

    .PARAMETER TimeoutSeconds
        CIM operation timeout in seconds.

        Defaults to 5 seconds. This is not a guaranteed
        total connection timeout.

    .PARAMETER Examples
        Displays usage examples without querying servers.

    .EXAMPLE
        Get-SqlInstanceDiscovery -ComputerName "SQL01"

        Discovers SQL instances on SQL01.

    .EXAMPLE
        Get-SqlInstanceDiscovery `
            -ComputerName "SQL01","SQL02" |
            Out-GridView

        Discovers instances across multiple servers.

    .EXAMPLE
        Get-ADWSFCCluster |
            Get-WSFCDiscovery |
            Get-SqlInstanceDiscovery |
            Out-GridView

        Discovers cluster nodes and their SQL instances.

    .EXAMPLE
        Get-SqlInstanceDiscovery -ComputerName "SQL01" |
            Where-Object ServiceState -eq "Running"

        Shows running SQL instances on SQL01.

    .EXAMPLE
        Get-ADWSFCCluster |
            Get-WSFCDiscovery |
            Get-SqlInstanceDiscovery |
            Out-GridView -Title "SQL Instance Discovery"

        Shows running SQL instances on all clusters.

    .EXAMPLE
        Get-SqlInstanceDiscovery -Examples

        Displays function usage examples.

    .OUTPUTS
        System.Management.Automation.PSCustomObject

    .NOTES
        Uses Windows CIM/DCOM.

        Designed for Windows PowerShell 5.1.

        Requires remote WMI/DCOM access and appropriate
        permissions on target servers.

        Discovers Database Engine services only.
        Does not independently identify AG/FCI roles,
        SQL version, or SQL replication health.

        Read-only.
    #>

    [CmdletBinding(DefaultParameterSetName = 'Query')]
    param(
        [Parameter(
            Mandatory,
            ValueFromPipeline,
            ValueFromPipelineByPropertyName,
            ParameterSetName = 'Query'
        )]
        [Alias('NodeName','Name','DNSHostName')]
        [string[]]$ComputerName,

        [Parameter(ParameterSetName = 'Query')]
        [ValidateRange(1,120)]
        [int]$TimeoutSeconds = 5,

        [Parameter(
            Mandatory,
            ParameterSetName = 'Help'
        )]
        [Alias('Example')]
        [switch]$Examples
    )

    begin {
        $SeenComputers = @{}

        if ($PSCmdlet.ParameterSetName -eq 'Query') {
            $CimOptions = New-CimSessionOption -Protocol Dcom
        }
    }

    process {

        if ($PSCmdlet.ParameterSetName -eq 'Help') {
            Get-Help Get-SqlInstanceDiscovery -Examples |
                Out-Host
            return
        }

        # Preserve cluster context from pipeline objects.
        $SourceCluster = $null

        if ($null -ne $_ -and $_ -isnot [string]) {
            $Property = $_.PSObject.Properties['ClusterName']

            if ($null -ne $Property) {
                $SourceCluster = [string]$Property.Value
            }
        }

        foreach ($Computer in $ComputerName) {

            if ([string]::IsNullOrWhiteSpace($Computer)) {
                continue
            }

            $Computer = $Computer.Trim()

            # Avoid querying the same server repeatedly.
            if ($SeenComputers.ContainsKey($Computer)) {
                continue
            }

            $SeenComputers[$Computer] = $true

            $Session = $null

            try {
                $Session = New-CimSession `
                    -ComputerName $Computer `
                    -SessionOption $CimOptions `
                    -OperationTimeoutSec $TimeoutSeconds `
                    -ErrorAction Stop

                # Find potential SQL Database Engine services.
                $Services = @(
                    Get-CimInstance `
                        -ClassName Win32_Service `
                        -Filter "Name LIKE 'MSSQL%'" `
                        -CimSession $Session `
                        -OperationTimeoutSec $TimeoutSeconds `
                        -ErrorAction Stop |
                    Where-Object {
                        $_.Name -eq 'MSSQLSERVER' -or
                        $_.Name -match '^MSSQL\$.+$'
                    }
                )

                if ($Services.Count -eq 0) {

                    [PSCustomObject]@{
                        ClusterName    = $SourceCluster
                        ComputerName   = $Computer
                        InstanceName   = $null
                        ServerInstance = $null
                        InstanceType   = $null
                        ServiceName    = $null
                        ServiceState   = $null
                        StartMode      = $null
                        ServiceAccount = $null
                        Status         = 'No Instances'
                        CheckedAt      = Get-Date
                        ErrorMessage   = $null
                    }

                    continue
                }

                foreach ($Service in $Services) {

                    if ($Service.Name -eq 'MSSQLSERVER') {

                        $InstanceName = 'MSSQLSERVER'
                        $InstanceType = 'Default'
                        $ServerInstance = $Computer
                    }
                    else {

                        $InstanceName = $Service.Name.Substring(6)
                        $InstanceType = 'Named'

                        $ServerInstance = '{0}\{1}' -f `
                            $Computer, $InstanceName
                    }

                    [PSCustomObject]@{
                        ClusterName    = $SourceCluster
                        ComputerName   = $Computer
                        InstanceName   = $InstanceName
                        ServerInstance = $ServerInstance
                        InstanceType   = $InstanceType
                        ServiceName    = $Service.Name
                        ServiceState   = $Service.State
                        StartMode      = $Service.StartMode
                        ServiceAccount = $Service.StartName
                        Status         = 'Found'
                        CheckedAt      = Get-Date
                        ErrorMessage   = $null
                    }
                }
            }
            catch {

                [PSCustomObject]@{
                    ClusterName    = $SourceCluster
                    ComputerName   = $Computer
                    InstanceName   = $null
                    ServerInstance = $null
                    InstanceType   = $null
                    ServiceName    = $null
                    ServiceState   = $null
                    StartMode      = $null
                    ServiceAccount = $null
                    Status         = 'Query Failed'
                    CheckedAt      = Get-Date
                    ErrorMessage   = $_.Exception.Message
                }
            }
            finally {

                if ($null -ne $Session) {
                    Remove-CimSession $Session `
                        -ErrorAction SilentlyContinue
                }
            }
        }
    }
}






function Get-SqlInfrastructureOverview {
    <#
    .SYNOPSIS
        Displays SQL AG databases, primary and secondary replicas.

    .DESCRIPTION
        Discovers Windows Failover Clusters, their nodes and
        SQL Server Database Engine instances.

        Identifies each Availability Group's current primary
        and queries it for database and replica information.

        Returns one row per AG database per replica, including
        synchronization, connectivity and health information.

        Can also accept cluster names, server names, or
        pipeline objects from the existing discovery functions.

        A SQL FCI may require its virtual SQL network name
        rather than the physical server name.

        This function is read-only.

    .PARAMETER ClusterName
        One or more Windows Failover Cluster names.

    .PARAMETER ComputerName
        One or more Windows servers to inspect.

    .PARAMETER InputObject
        Accepts pipeline objects from Get-WSFCDiscovery
        or Get-SqlInstanceDiscovery, or server-name strings.

    .PARAMETER Examples
        Shows usage examples without running discovery.

    .EXAMPLE
        Get-SqlInfrastructureOverview | Out-GridView

        Discovers SQL AG infrastructure starting from AD.

    .EXAMPLE
        Get-SqlInfrastructureOverview -ClusterName "SQLCLUSTER01" |
            Out-GridView

        Inspects SQL instances and AGs in one cluster.

    .EXAMPLE
        Get-SqlInfrastructureOverview -ComputerName "SQL01","SQL02" |
            Out-GridView

        Uses selected servers as discovery starting points.

    .EXAMPLE
        Get-ADWSFCCluster |
            Get-WSFCDiscovery |
            Get-SqlInfrastructureOverview |
            Out-GridView

        Uses previously discovered cluster nodes.

    .EXAMPLE
        Get-SqlInstanceDiscovery -ComputerName "SQL01" |
            Get-SqlInfrastructureOverview |
            Out-GridView

        Uses existing SQL instance discovery results.

    .EXAMPLE
        Get-SqlInfrastructureOverview -Examples

        Displays function usage examples.

    .OUTPUTS
        System.Management.Automation.PSCustomObject

    .NOTES
        Requires the existing discovery functions and
        SqlServer or SQLPS for Invoke-Sqlcmd.

        SQL Server 2016 compatible.
        Uses Windows Integrated Authentication.

        Requires SQL monitoring permissions, typically
        VIEW SERVER STATE on SQL Server 2016.

        AG databases only. Standalone databases are not
        included in this first version.

        No SQL or cluster configuration is modified.
    #>

    [CmdletBinding()]
    param(
        [string[]]$ClusterName,

        [string[]]$ComputerName,

        [Parameter(ValueFromPipeline)]
        [object]$InputObject,

        [Alias('Example')]
        [switch]$Examples
    )

    begin {
        $PipelineItems = New-Object System.Collections.ArrayList

        # Helper ensures all output rows have the same schema.
        function New-OverviewRecord {
            [PSCustomObject][ordered]@{
                ClusterName       = $null
                ComputerName      = $null
                InstanceName      = $null
                QueriedInstance   = $null
                AvailabilityGroup = $null
                DatabaseName      = $null
                PrimaryReplica    = $null
                ReplicaServer     = $null
                ReplicaRole       = $null
                ReplicaPurpose    = $null
                CommitMode        = $null
                FailoverMode      = $null
                ConnectionState   = $null
                SyncState         = $null
                SyncHealth        = $null
                IsSuspended       = $null
                LogSendQueueKB    = $null
                RedoQueueKB       = $null
                HealthStatus      = $null
                ErrorMessage      = $null
                CheckedAt         = Get-Date
            }
        }
    }

    process {
        if ($null -ne $InputObject) {
            [void]$PipelineItems.Add($InputObject)
        }
    }

    end {
        if ($Examples) {
            Get-Help Get-SqlInfrastructureOverview -Examples |
                Out-Host
            return
        }

        # Ensure the SQL query command is available.
        if (-not (Get-Command Invoke-Sqlcmd `
            -ErrorAction SilentlyContinue)) {

            if (Get-Module -ListAvailable SqlServer) {
                Import-Module SqlServer -ErrorAction Stop
            }
            elseif (Get-Module -ListAvailable SQLPS) {
                Import-Module SQLPS -DisableNameChecking `
                    -ErrorAction Stop
            }
            else {
                throw "SqlServer or SQLPS module is required."
            }
        }

        $NodeInputs = @()
        $InstanceInputs = @()

        # STEP 1: Build discovery targets.
        foreach ($Item in $PipelineItems) {

            if ($Item -is [string]) {
                $NodeInputs += [PSCustomObject]@{
                    ComputerName = $Item
                    ClusterName  = $null
                }
                continue
            }

            if ($Item.PSObject.Properties['ServerInstance']) {
                $InstanceInputs += $Item
                continue
            }

            $Node = if ($Item.PSObject.Properties['NodeName']) {
                $Item.NodeName
            }
            elseif ($Item.PSObject.Properties['ComputerName']) {
                $Item.ComputerName
            }
            else {
                $null
            }

            if ($Node) {
                $NodeInputs += [PSCustomObject]@{
                    ComputerName = [string]$Node
                    ClusterName  = [string]$Item.ClusterName
                }
            }
        }

        foreach ($Name in $ComputerName) {
            $NodeInputs += [PSCustomObject]@{
                ComputerName = $Name
                ClusterName  = $null
            }
        }

        foreach ($Name in $ClusterName) {
            $NodeInputs += @(
                Get-WSFCDiscovery -ClusterName $Name |
                    Where-Object { $_.NodeName }
            )
        }

        # No inputs: start with AD cluster discovery.
        if (
            $NodeInputs.Count -eq 0 -and
            $InstanceInputs.Count -eq 0
        ) {
            Write-Verbose "Discovering clusters from Active Directory"

            $NodeInputs = @(
                Get-ADWSFCCluster | Get-WSFCDiscovery |
                    Where-Object { $_.NodeName }
            )
        }

        # STEP 2: Discover SQL services.
        $Instances = @($InstanceInputs)

        if ($NodeInputs.Count -gt 0) {
            $Instances += @(
                $NodeInputs | Get-SqlInstanceDiscovery
            )
        }

        $SeenInstances = @{}
        $AGIndex = @{}

        # Query identifies AGs and their current primary.
        $DiscoveryQuery = @'
SELECT
    CONVERT(nvarchar(36), ag.group_id) AS AGId,
    ag.name AS AvailabilityGroup,
    ags.primary_replica AS PrimaryReplica
FROM sys.availability_groups AS ag
LEFT JOIN sys.dm_hadr_availability_group_states AS ags
    ON ag.group_id = ags.group_id;
'@

        # STEP 3: Identify AG primary instances.
        foreach ($Instance in $Instances) {

            $Endpoint = [string]$Instance.ServerInstance

            if ($Instance.Status -ne 'Found') {
                $Record = New-OverviewRecord
                $Record.ClusterName = $Instance.ClusterName
                $Record.ComputerName = $Instance.ComputerName
                $Record.HealthStatus = [string]$Instance.Status
                $Record.ErrorMessage = $Instance.ErrorMessage
                $Record
                continue
            }

            if ($Instance.ServiceState -ne 'Running') {
                $Record = New-OverviewRecord
                $Record.ClusterName = $Instance.ClusterName
                $Record.ComputerName = $Instance.ComputerName
                $Record.InstanceName = $Instance.InstanceName
                $Record.QueriedInstance = $Endpoint
                $Record.HealthStatus = 'Service Stopped'
                $Record
                continue
            }

            if ($SeenInstances.ContainsKey($Endpoint)) {
                continue
            }

            $SeenInstances[$Endpoint] = $true

            try {
                $Groups = @(
                    Invoke-Sqlcmd `
                        -ServerInstance $Endpoint `
                        -Database master `
                        -Query $DiscoveryQuery `
                        -ConnectionTimeout 10 `
                        -QueryTimeout 30 `
                        -ErrorAction Stop
                )

                if ($Groups.Count -eq 0) {
                    $Record = New-OverviewRecord
                    $Record.ClusterName = $Instance.ClusterName
                    $Record.ComputerName = $Instance.ComputerName
                    $Record.InstanceName = $Instance.InstanceName
                    $Record.QueriedInstance = $Endpoint
                    $Record.HealthStatus = 'No AG'
                    $Record
                }

                foreach ($Group in $Groups) {

                    $Id = [string]$Group.AGId
                    $Primary = [string]$Group.PrimaryReplica

                    if (-not $AGIndex.ContainsKey($Id)) {
                        $AGIndex[$Id] = [PSCustomObject]@{
                            AGId              = $Id
                            AvailabilityGroup = [string]$Group.AvailabilityGroup
                            PrimaryReplica    = $Primary
                            ClusterName       = [string]$Instance.ClusterName
                        }
                    }
                    elseif (
                        -not $AGIndex[$Id].PrimaryReplica -and
                        $Primary
                    ) {
                        $AGIndex[$Id].PrimaryReplica = $Primary
                    }
                }
            }
            catch {
                $Record = New-OverviewRecord
                $Record.ClusterName = $Instance.ClusterName
                $Record.ComputerName = $Instance.ComputerName
                $Record.InstanceName = $Instance.InstanceName
                $Record.QueriedInstance = $Endpoint
                $Record.HealthStatus = 'SQL Query Failed'
                $Record.ErrorMessage = $_.Exception.Message
                $Record
            }
        }

        # Query database status for all configured replicas,
        # but only when connected to the AG primary.
        $DetailsQuery = @'
SELECT
    CONVERT(nvarchar(36), ag.group_id) AS AGId,
    ag.name AS AvailabilityGroup,
    ags.primary_replica AS PrimaryReplica,
    adc.database_name AS DatabaseName,
    ar.replica_server_name AS ReplicaServer,
    CASE
        WHEN ar.replica_server_name = ags.primary_replica
            THEN 'PRIMARY'
        WHEN ags.primary_replica IS NOT NULL
            THEN 'SECONDARY'
        ELSE 'UNKNOWN'
    END AS ReplicaRole,
    ar.availability_mode_desc AS CommitMode,
    ar.failover_mode_desc AS FailoverMode,
    ars.connected_state_desc AS ConnectionState,
    drs.synchronization_state_desc AS SyncState,
    drs.synchronization_health_desc AS SyncHealth,
    drs.is_suspended AS IsSuspended,
    drs.log_send_queue_size AS LogSendQueueKB,
    drs.redo_queue_size AS RedoQueueKB
FROM sys.availability_groups AS ag
INNER JOIN sys.dm_hadr_availability_replica_states AS localrs
    ON ag.group_id = localrs.group_id
    AND localrs.is_local = 1
    AND localrs.role_desc = 'PRIMARY'
LEFT JOIN sys.dm_hadr_availability_group_states AS ags
    ON ag.group_id = ags.group_id
INNER JOIN sys.availability_replicas AS ar
    ON ag.group_id = ar.group_id
INNER JOIN sys.availability_databases_cluster AS adc
    ON ag.group_id = adc.group_id
LEFT JOIN sys.dm_hadr_availability_replica_states AS ars
    ON ar.replica_id = ars.replica_id
LEFT JOIN sys.dm_hadr_database_replica_states AS drs
    ON drs.group_id = ag.group_id
    AND drs.replica_id = ar.replica_id
    AND drs.group_database_id = adc.group_database_id
ORDER BY
    ag.name, adc.database_name, ar.replica_server_name;
'@

        # STEP 4: Query each distinct AG primary.
        $PrimaryTargets = @{}
        $ReportedAGs = @{}
        $ReportedRows = @{}

        foreach ($AG in $AGIndex.Values) {

            if (-not $AG.PrimaryReplica) {
                $Record = New-OverviewRecord
                $Record.ClusterName = $AG.ClusterName
                $Record.AvailabilityGroup = $AG.AvailabilityGroup
                $Record.HealthStatus = 'Primary Unknown'
                $Record.ErrorMessage = 'No primary reported by SQL Server'
                $Record
                continue
            }

            $PrimaryTargets[$AG.PrimaryReplica] = $true
        }

        foreach ($Primary in $PrimaryTargets.Keys) {

            try {
                $Rows = @(
                    Invoke-Sqlcmd `
                        -ServerInstance $Primary `
                        -Database master `
                        -Query $DetailsQuery `
                        -ConnectionTimeout 10 `
                        -QueryTimeout 30 `
                        -ErrorAction Stop
                )

                foreach ($Row in $Rows) {

                    $Id = [string]$Row.AGId

                    if (-not $AGIndex.ContainsKey($Id)) {
                        continue
                    }

                    $AG = $AGIndex[$Id]
                    $ReportedAGs[$Id] = $true

                    $Key = '{0}|{1}|{2}' -f `
                        $Id, $Row.DatabaseName, $Row.ReplicaServer

                    if ($ReportedRows.ContainsKey($Key)) {
                        continue
                    }

                    $ReportedRows[$Key] = $true

                    $Record = New-OverviewRecord

                    $Record.ClusterName = $AG.ClusterName
                    $Record.QueriedInstance = $Primary
                    $Record.AvailabilityGroup = $Row.AvailabilityGroup
                    $Record.DatabaseName = $Row.DatabaseName
                    $Record.PrimaryReplica = $Row.PrimaryReplica
                    $Record.ReplicaServer = $Row.ReplicaServer
                    $Record.ReplicaRole = $Row.ReplicaRole
                    $Record.CommitMode = $Row.CommitMode
                    $Record.FailoverMode = $Row.FailoverMode
                    $Record.ConnectionState = $Row.ConnectionState
                    $Record.SyncState = $Row.SyncState
                    $Record.SyncHealth = $Row.SyncHealth

                    $Record.ReplicaPurpose = if (
                        $Row.ReplicaRole -eq 'PRIMARY'
                    ) {
                        'Primary'
                    }
                    elseif (
                        $Row.CommitMode -eq 'ASYNCHRONOUS_COMMIT'
                    ) {
                        'Potential DR (Async)'
                    }
                    else {
                        'Secondary (Sync)'
                    }

                    $SuspendedValue = [string]$Row.IsSuspended

                    if ($SuspendedValue -in @('True','1')) {
                        $Record.IsSuspended = $true
                    }
                    elseif ($SuspendedValue -in @('False','0')) {
                        $Record.IsSuspended = $false
                    }

                    if ($Row.LogSendQueueKB -isnot [DBNull]) {
                        $Record.LogSendQueueKB = $Row.LogSendQueueKB
                    }

                    if ($Row.RedoQueueKB -isnot [DBNull]) {
                        $Record.RedoQueueKB = $Row.RedoQueueKB
                    }

                    $Record.HealthStatus = if (
                        $Record.IsSuspended -eq $true -or
                        $Record.ConnectionState -eq 'DISCONNECTED' -or
                        $Record.SyncHealth -eq 'NOT_HEALTHY' -or
                        $Record.SyncHealth -eq 'PARTIALLY_HEALTHY'
                    ) {
                        'Warning'
                    }
                    elseif (
                        $Record.SyncHealth -eq 'HEALTHY' -and
                        (
                            $Record.ReplicaRole -eq 'PRIMARY' -or
                            $Record.ConnectionState -eq 'CONNECTED'
                        )
                    ) {
                        'Healthy'
                    }
                    else {
                        'Review'
                    }

                    $Record
                }
            }
            catch {
                foreach ($AG in $AGIndex.Values) {

                    if ($AG.PrimaryReplica -ne $Primary) {
                        continue
                    }

                    $Record = New-OverviewRecord
                    $Record.ClusterName = $AG.ClusterName
                    $Record.AvailabilityGroup = $AG.AvailabilityGroup
                    $Record.PrimaryReplica = $Primary
                    $Record.QueriedInstance = $Primary
                    $Record.HealthStatus = 'Primary Query Failed'
                    $Record.ErrorMessage = $_.Exception.Message
                    $Record

                    $ReportedAGs[$AG.AGId] = $true
                }
            }
        }

        # STEP 5: Report AGs for which no database
        # details could be retrieved.
        foreach ($AG in $AGIndex.Values) {

            if (-not $AG.PrimaryReplica) {
                continue
            }

            if ($ReportedAGs.ContainsKey($AG.AGId)) {
                continue
            }

            $Record = New-OverviewRecord
            $Record.ClusterName = $AG.ClusterName
            $Record.AvailabilityGroup = $AG.AvailabilityGroup
            $Record.PrimaryReplica = $AG.PrimaryReplica
            $Record.HealthStatus = 'No AG Data'
            $Record.ErrorMessage = 'Primary did not return database details'
            $Record
        }
    }
}








function Get-SqlClusterConfiguration {
    <#
    .SYNOPSIS
        Collects a read-only WSFC and SQL configuration baseline.
    .DESCRIPTION
        Inventories cluster, Windows and SQL configuration in independently
        collected sections. Each section returns a status and structured data.
        Designed for standalone SQL instances hosting Always On AG replicas.
        Uses current Windows credentials and CIM/DCOM. No settings are changed.
    .PARAMETER ClusterName
        One or more cluster names, including pipeline input.
    .PARAMETER ServerInstance
        Explicit SQL endpoints. Overrides automatic instance discovery for the
        SQL connection phase. Use with a single cluster; include named instances
        or explicit TCP ports when needed. Only specify endpoints in that cluster.
    .PARAMETER TimeoutSeconds
        CIM operation and SQL connection timeout (not a total run timeout).
    .PARAMETER SkipSql
        Collect WSFC and Windows configuration without connecting to SQL.
    .PARAMETER Examples
        Displays examples without connecting. Alias: Example.
    .EXAMPLE
        Get-SqlClusterConfiguration -ClusterName 'SQLCLUSTER01'
    .EXAMPLE
        $Baseline = Get-SqlClusterConfiguration -ClusterName 'SQLCLUSTER01'
        $Baseline | Select-Object ClusterName,Section,Target,Status,Count,ErrorMessage | Out-GridView
    .EXAMPLE
        ($Baseline | Where-Object Section -eq 'ClusterIPParameters').Data | Out-GridView
    .EXAMPLE
        $Baseline | ConvertTo-Json -Depth 15 | Set-Content C:\Temp\SQL-Baseline.json -Encoding UTF8
    .EXAMPLE
        Get-SqlClusterConfiguration -ClusterName 'SQLCLUSTER01' -SkipSql
    .EXAMPLE
        Get-SqlClusterConfiguration -ClusterName 'SQLCLUSTER01' -ServerInstance 'SQL01','SQL02','SQL03'
    .EXAMPLE
        Get-SqlClusterConfiguration -Examples
    .OUTPUTS
        System.Management.Automation.PSCustomObject
    .NOTES
        Windows PowerShell 5.1. Requires FailoverClusters and, for SQL queries,
        Invoke-Sqlcmd (SqlServer or an existing compatible module). SQL metadata
        visibility depends on permissions. AG metadata may repeat across replicas.
        Does not test failover, validate the cluster, or retrieve credentials.
        Baselines contain sensitive infrastructure metadata; store securely.
        Future VCF/SPBM collectors can emit the same section record schema.
    #>
    [CmdletBinding(DefaultParameterSetName='Query')]
    param(
        [Parameter(Mandatory,ValueFromPipeline,ValueFromPipelineByPropertyName,ParameterSetName='Query')]
        [Alias('Name')][string[]]$ClusterName,
        [Parameter(ParameterSetName='Query')][string[]]$ServerInstance,
        [Parameter(ParameterSetName='Query')][ValidateRange(1,120)][int]$TimeoutSeconds=10,
        [Parameter(ParameterSetName='Query')][switch]$SkipSql,
        [Parameter(Mandatory,ParameterSetName='Help')][Alias('Example')][switch]$Examples
    )
    begin {
        $Seen = @{}
        $BaselineId = [guid]::NewGuid().ToString()
        function New-ConfigurationSection {
            param([string]$Section,[string]$Target,[scriptblock]$Collector)
            $Data = @(); $ErrorMessage = $null; $Status = 'Collected'
            try { $Data = @(& $Collector); if ($Data.Count -eq 0) { $Status = 'No Data' } }
            catch { $Status = 'Query Failed'; $ErrorMessage = $_.Exception.Message }
            [pscustomobject]@{
                SchemaVersion = '1.0'; BaselineId = $BaselineId; ClusterName = $Cluster
                Section = $Section; Target = $Target; Status = $Status
                Count = $Data.Count; CheckedAt = (Get-Date).ToString('o')
                ErrorMessage = $ErrorMessage; Data = $Data
            }
        }
        if ($PSCmdlet.ParameterSetName -eq 'Query') {
            Import-Module FailoverClusters -ErrorAction Stop
            if (-not $SkipSql -and -not (Get-Command Invoke-Sqlcmd -ErrorAction SilentlyContinue)) {
                Import-Module SqlServer -ErrorAction SilentlyContinue
            }
            $SqlAvailable = [bool](Get-Command Invoke-Sqlcmd -ErrorAction SilentlyContinue)
        }
    }
    process {
        if ($Examples) { Get-Help Get-SqlClusterConfiguration -Examples | Out-Host; return }
        if ($ServerInstance -and ($ClusterName.Count -ne 1 -or $MyInvocation.ExpectingInput)) {
            throw 'Use explicit ServerInstance endpoints with one directly specified cluster only.'
        }
        foreach ($Cluster in $ClusterName) {
            if ([string]::IsNullOrWhiteSpace($Cluster) -or $Seen.ContainsKey($Cluster)) { continue }
            $Seen[$Cluster] = $true
            Write-Verbose "Collecting configuration for $Cluster"
            New-ConfigurationSection Cluster $Cluster {
                Get-Cluster -Name $Cluster -ErrorAction Stop | Select-Object Name,Domain,ClusterFunctionalLevel,DynamicQuorum,WitnessDynamicWeight,SameSubnetDelay,SameSubnetThreshold,CrossSubnetDelay,CrossSubnetThreshold,LowerQuorumPriorityNode,PreferredSite
            }
            $NodeSection = New-ConfigurationSection ClusterNodes $Cluster {
                Get-ClusterNode -Cluster $Cluster -ErrorAction Stop | Select-Object Name,@{n='State';e={[string]$_.State}},NodeWeight,DynamicWeight,DrainStatus
            }
            $NodeSection
            New-ConfigurationSection Quorum $Cluster {
                Get-ClusterQuorum -Cluster $Cluster -ErrorAction Stop | Select-Object @{n='QuorumType';e={[string]$_.QuorumType}},@{n='QuorumResource';e={[string]$_.QuorumResource}}
            }
            New-ConfigurationSection ClusterNetworks $Cluster {
                Get-ClusterNetwork -Cluster $Cluster -ErrorAction Stop | Select-Object Name,Address,AddressMask,@{n='Role';e={[string]$_.Role}},@{n='State';e={[string]$_.State}},Metric,AutoMetric
            }
            New-ConfigurationSection ClusterInterfaces $Cluster {
                Get-ClusterNetworkInterface -Cluster $Cluster -ErrorAction Stop | Select-Object Name,@{n='Node';e={[string]$_.Node}},@{n='Network';e={[string]$_.Network}},Address,Adapter,@{n='State';e={[string]$_.State}}
            }
            New-ConfigurationSection ClusterGroups $Cluster {
                Get-ClusterGroup -Cluster $Cluster -ErrorAction Stop | Select-Object Name,@{n='OwnerNode';e={[string]$_.OwnerNode}},@{n='State';e={[string]$_.State}},FailoverThreshold,FailoverPeriod,AutoFailbackType
            }
            $ResourceSection = New-ConfigurationSection ClusterResources $Cluster {
                Get-ClusterResource -Cluster $Cluster -ErrorAction Stop | Select-Object Name,@{n='ResourceType';e={[string]$_.ResourceType}},@{n='OwnerGroup';e={[string]$_.OwnerGroup}},@{n='OwnerNode';e={[string]$_.OwnerNode}},@{n='State';e={[string]$_.State}},RestartAction,RestartThreshold,RestartPeriod
            }
            $ResourceSection
            foreach ($Resource in $ResourceSection.Data) {
                New-ConfigurationSection ResourceDependencies $Resource.Name {
                    Get-ClusterResourceDependency -Cluster $Cluster -Resource $Resource.Name -ErrorAction Stop | Select-Object Resource,DependencyExpression
                }
                $ParameterNames = @(); $Section = 'ResourceParameters'
                switch ($Resource.ResourceType) {
                    'IP Address' { $Section='ClusterIPParameters'; $ParameterNames=@('Address','SubnetMask','Network','EnableDhcp','OverrideAddressMatch') }
                    'IPv6 Address' { $Section='ClusterIPParameters'; $ParameterNames=@('Address','Network','PrefixLength') }
                    'Network Name' { $ParameterNames=@('Name','DnsName','RegisterAllProvidersIP','HostRecordTTL','PublishPTRRecords') }
                    'File Share Witness' { $ParameterNames=@('SharePath') }
                    'SQL Server Availability Group' { $ParameterNames=@('LeaseTimeout','HealthCheckTimeout','FailureConditionLevel') }
                }
                if ($ParameterNames.Count) {
                    New-ConfigurationSection $Section $Resource.Name {
                        Get-ClusterResource -Cluster $Cluster -Name $Resource.Name -ErrorAction Stop | Get-ClusterParameter -ErrorAction Stop | Where-Object Name -in $ParameterNames | Select-Object Name,Value
                    }
                }
            }
            $Endpoints = @()
            foreach ($Node in $NodeSection.Data) {
                $Computer = $Node.Name; $Session = $null
                try {
                    $Session = New-CimSession -ComputerName $Computer -SessionOption (New-CimSessionOption -Protocol Dcom) -OperationTimeoutSec $TimeoutSeconds -ErrorAction Stop
                    New-ConfigurationSection WindowsOS $Computer { Get-CimInstance Win32_OperatingSystem -CimSession $Session -ErrorAction Stop | Select-Object Caption,Version,BuildNumber,OSArchitecture,LastBootUpTime }
                    New-ConfigurationSection WindowsHardware $Computer { Get-CimInstance Win32_ComputerSystem -CimSession $Session -ErrorAction Stop | Select-Object Name,Domain,Manufacturer,Model,NumberOfLogicalProcessors,TotalPhysicalMemory }
                    New-ConfigurationSection WindowsNetwork $Computer { Get-CimInstance Win32_NetworkAdapterConfiguration -Filter 'IPEnabled=True' -CimSession $Session -ErrorAction Stop | Select-Object Description,InterfaceIndex,MACAddress,DHCPEnabled,IPAddress,IPSubnet,DefaultIPGateway,DNSServerSearchOrder,DNSDomain }
                    New-ConfigurationSection WindowsDisks $Computer { Get-Disk -CimSession $Session -ErrorAction Stop | Select-Object Number,FriendlyName,BusType,PartitionStyle,Size,LogicalSectorSize,PhysicalSectorSize,IsBoot,IsSystem }
                    New-ConfigurationSection WindowsPartitions $Computer { Get-Partition -CimSession $Session -ErrorAction Stop | Select-Object DiskNumber,PartitionNumber,DriveLetter,AccessPaths,Size,Offset,Type }
                    New-ConfigurationSection WindowsVolumes $Computer { Get-Volume -CimSession $Session -ErrorAction Stop | Select-Object DriveLetter,FileSystemLabel,FileSystem,AllocationUnitSize,Size,SizeRemaining,Path }
                    $Services = New-ConfigurationSection SqlServices $Computer {
                        Get-CimInstance Win32_Service -CimSession $Session -ErrorAction Stop | Where-Object Name -match '^(MSSQLSERVER$|MSSQL\$|SQLSERVERAGENT$|SQLAgent\$|SQLBrowser$|SQLWriter$)' | Select-Object Name,DisplayName,StartName,StartMode,State
                    }
                    $Services
                    foreach ($Service in $Services.Data) {
                        if ($Service.State -ne 'Running') { continue }
                        if ($Service.Name -eq 'MSSQLSERVER') { $Endpoints += $Computer }
                        elseif ($Service.Name -match '^MSSQL\$(.+)$') { $Endpoints += ('{0}\{1}' -f $Computer,$Matches[1]) }
                    }
                } catch {
                    $Failure = $_.Exception.Message
                    New-ConfigurationSection WindowsConnection $Computer { throw $Failure }
                } finally { if ($Session) { Remove-CimSession $Session -ErrorAction SilentlyContinue } }
            }
            if ($SkipSql) { continue }
            if (-not $SqlAvailable) { New-ConfigurationSection SqlDiscovery $Cluster { throw 'Invoke-Sqlcmd is unavailable.' }; continue }
            if ($ServerInstance) { $Endpoints = $ServerInstance }
            if (-not $Endpoints.Count) { New-ConfigurationSection SqlDiscovery $Cluster { throw 'No running SQL endpoints discovered. Supply -ServerInstance explicitly.' }; continue }
            $Queries = [ordered]@{
                SqlInstance = "SELECT SERVERPROPERTY('ServerName') AS ServerName, SERVERPROPERTY('MachineName') AS MachineName, SERVERPROPERTY('InstanceName') AS InstanceName, SERVERPROPERTY('Edition') AS Edition, SERVERPROPERTY('ProductVersion') AS ProductVersion, SERVERPROPERTY('ProductLevel') AS ProductLevel, SERVERPROPERTY('ProductUpdateLevel') AS ProductUpdateLevel, SERVERPROPERTY('Collation') AS Collation, SERVERPROPERTY('IsHadrEnabled') AS IsHadrEnabled, SERVERPROPERTY('IsClustered') AS IsClustered, SERVERPROPERTY('InstanceDefaultDataPath') AS DefaultDataPath, SERVERPROPERTY('InstanceDefaultLogPath') AS DefaultLogPath"
                SqlSettings = 'SELECT name, value, value_in_use, is_dynamic, is_advanced FROM sys.configurations ORDER BY name'
                AvailabilityGroups = 'SELECT name, group_id, failure_condition_level, health_check_timeout, automated_backup_preference_desc, basic_features, db_failover FROM sys.availability_groups'
                AvailabilityReplicas = 'SELECT ag.name AS AvailabilityGroup, ar.replica_server_name, ar.endpoint_url, ar.availability_mode_desc, ar.failover_mode_desc, ar.seeding_mode_desc, ar.backup_priority, ar.session_timeout, ar.primary_role_allow_connections_desc, ar.secondary_role_allow_connections_desc FROM sys.availability_replicas ar JOIN sys.availability_groups ag ON ar.group_id=ag.group_id'
                AvailabilityRoles = 'SELECT ag.name AS AvailabilityGroup, gs.primary_replica FROM sys.availability_groups ag LEFT JOIN sys.dm_hadr_availability_group_states gs ON ag.group_id=gs.group_id'
                AvailabilityListeners = 'SELECT ag.name AS AvailabilityGroup, l.dns_name, l.port, ip.ip_address, ip.ip_subnet_mask, ip.network_subnet_ip, ip.state_desc FROM sys.availability_group_listeners l JOIN sys.availability_groups ag ON l.group_id=ag.group_id LEFT JOIN sys.availability_group_listener_ip_addresses ip ON l.listener_id=ip.listener_id'
                AvailabilityDatabases = 'SELECT ag.name AS AvailabilityGroup, d.database_name FROM sys.availability_databases_cluster d JOIN sys.availability_groups ag ON d.group_id=ag.group_id'
                SqlDatabases = 'SELECT name, recovery_model_desc, state_desc, compatibility_level, collation_name, is_read_only FROM sys.databases'
                SqlFiles = 'SELECT DB_NAME(database_id) AS DatabaseName, name, type_desc, physical_name, CAST(size AS bigint)*8 AS SizeKB, growth, is_percent_growth, max_size FROM sys.master_files'
                SqlEndpoints = 'SELECT e.name, e.state_desc, t.port, m.role_desc, m.connection_auth_desc, m.encryption_algorithm_desc FROM sys.database_mirroring_endpoints m JOIN sys.endpoints e ON m.endpoint_id=e.endpoint_id JOIN sys.tcp_endpoints t ON e.endpoint_id=t.endpoint_id'
                SqlTcpListeners = 'SELECT ip_address, port, type_desc, state_desc FROM sys.dm_tcp_listener_states'
            }
            foreach ($Endpoint in ($Endpoints | Sort-Object -Unique)) {
                foreach ($QueryName in $Queries.Keys) {
                    New-ConfigurationSection $QueryName $Endpoint {
                        $Rows = Invoke-Sqlcmd -ServerInstance $Endpoint -Database master -Query $Queries[$QueryName] -ConnectionTimeout $TimeoutSeconds -QueryTimeout 30 -ErrorAction Stop
                        foreach ($Row in $Rows) {
                            $Clean = [ordered]@{}
                            foreach ($Property in $Row.PSObject.Properties) {
                                if ($Property.Name -in @('RowError','RowState','Table','ItemArray','HasErrors')) { continue }
                                $Value = $Property.Value
                                if ($Value -is [DBNull]) { $Value = $null }
                                $Clean[$Property.Name] = $Value
                            }
                            [pscustomobject]$Clean
                        }
                    }
                }
            }
            # Future extension: emit VCF/SPBM disk policy assignments as a
            # separate section using the same schema. No PowerCLI dependency here.
        }
    }
}

function Export-SqlClusterHtmlReport {
    <#
    .SYNOPSIS
        Exports a relationship-based SQL cluster configuration HTML report.
    .DESCRIPTION
        Uses Get-SqlClusterConfiguration or previously collected baseline records.
        Groups nodes, network interfaces, roles, resources and dependencies.
        SQL connections are skipped by default. HTML is self-contained and offline.
    .PARAMETER ClusterName
        Cluster to discover using the existing configuration collector.
    .PARAMETER InputObject
        Existing configuration section records, including pipeline input.
    .PARAMETER IncludeSql
        Opt in to SQL metadata queries when collecting a fresh baseline.
    .PARAMETER Path
        Destination HTML file. Defaults to a timestamped file in TEMP.
    .PARAMETER Open
        Opens the report in the default browser.
    .PARAMETER Examples
        Displays examples. Alias: Example.
    .EXAMPLE
        Export-SqlClusterHtmlReport -ClusterName 'SQLCL01' -Open
    .EXAMPLE
        $Baseline | Export-SqlClusterHtmlReport -Open
    .EXAMPLE
        Export-SqlClusterHtmlReport -InputObject $Baseline -Path C:\Temp\Cluster.html
    .EXAMPLE
        Export-SqlClusterHtmlReport -ClusterName 'SQLCL01' -IncludeSql -Open
    .OUTPUTS
        System.IO.FileInfo
    .NOTES
        Windows PowerShell 5.1 target. Read-only discovery; writes a local HTML file.
        Reports reflect capture time, not live status. Protect internal metadata.
        Unknown future collector sections are rendered automatically.
    #>
    [CmdletBinding(DefaultParameterSetName='Discover')]
    param(
        [Parameter(Mandatory,ParameterSetName='Discover')][string[]]$ClusterName,
        [Parameter(Mandatory,ValueFromPipeline,ParameterSetName='Baseline')][object[]]$InputObject,
        [Parameter(ParameterSetName='Discover')][switch]$IncludeSql,
        [string]$Path = (Join-Path ([IO.Path]::GetTempPath()) ('SQL-Cluster-{0}-{1}.html' -f (Get-Date -Format yyyyMMdd-HHmmss),([guid]::NewGuid().ToString('N').Substring(0,6)))),
        [switch]$Open,
        [Parameter(Mandatory,ParameterSetName='Help')][Alias('Example')][switch]$Examples
    )
    begin { $Records = New-Object 'System.Collections.Generic.List[object]' }
    process { if ($PSCmdlet.ParameterSetName -eq 'Baseline') { foreach ($Item in $InputObject) { $Records.Add($Item) } } }
    end {
        if ($Examples) { Get-Help Export-SqlClusterHtmlReport -Examples | Out-Host; return }
        if ($PSCmdlet.ParameterSetName -eq 'Discover') {
            Get-SqlClusterConfiguration -ClusterName $ClusterName -SkipSql:(-not $IncludeSql) | ForEach-Object { $Records.Add($_) }
        }
        if (-not $Records.Count) { throw 'No configuration records supplied.' }
        foreach ($Record in $Records) {
            foreach ($Required in 'ClusterName','Section','Target','Status','Data') {
                if (-not $Record.PSObject.Properties[$Required]) { throw "Invalid baseline: missing $Required" }
            }
        }
        function Enc($Value) {
            if ($null -eq $Value) { return '' }
            if ($Value -is [System.Collections.IEnumerable] -and $Value -isnot [string]) { $Value = ($Value | ForEach-Object { [string]$_ }) -join '; ' }
            [System.Net.WebUtility]::HtmlEncode([string]$Value)
        }
        $Html = New-Object System.Text.StringBuilder
        function AddHtml([string]$Text) { [void]$Html.AppendLine($Text) }
        function Rows([string]$Section,[string]$Target) {
            foreach ($R in $Current) { if ($R.Section -eq $Section -and (-not $Target -or $R.Target -eq $Target)) { $R.Data | Where-Object { $null -ne $_ } } }
        }
        function Table($Items) {
            $Items = @($Items | Where-Object { $null -ne $_ })
            if (-not $Items.Count) { AddHtml '<p class="muted">No records available.</p>'; return }
            $Columns = @($Items | ForEach-Object { $_.PSObject.Properties.Name } | Select-Object -Unique)
            AddHtml '<div class="scroll"><table><thead><tr>'
            foreach ($C in $Columns) { AddHtml "<th>$(Enc $C)</th>" }
            AddHtml '</tr></thead><tbody>'
            foreach ($I in $Items) { AddHtml '<tr>'; foreach ($C in $Columns) { AddHtml "<td>$(Enc $I.$C)</td>" }; AddHtml '</tr>' }
            AddHtml '</tbody></table></div>'
        }
        function Detail($R) {
            AddHtml "<details><summary>$(Enc $R.Section) &middot; $(Enc $R.Target) <span class='muted'>$(Enc $R.Status) / $(Enc $R.Count)</span></summary>"
            if ($R.ErrorMessage) { AddHtml "<p class='error'>$(Enc $R.ErrorMessage)</p>" }
            Table $R.Data
            AddHtml '</details>'
        }
        AddHtml @'
<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>SQL cluster configuration</title><style>
*{box-sizing:border-box}body{margin:0;background:#0e1726;color:#e2e8f0;font:15px system-ui,Segoe UI,Arial,sans-serif}main{max-width:1500px;margin:auto;padding:28px}h1,h2,h3{margin:0 0 12px}h2{margin-top:28px;color:#7dd3fc}h3{font-size:17px}.muted{color:#a1afc2;font-size:13px}.error{color:#fda4af}.grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(240px,1fr));gap:14px}.panel,details{background:#172436;border:1px solid #34465d;border-radius:9px;padding:15px;margin:10px 0;min-width:0}.tile strong{display:block;font-size:25px;color:#7dd3fc}.tile{padding:12px;background:#172436;border:1px solid #34465d;border-radius:9px}.center{text-align:center}.stem{height:24px;width:2px;background:#64748b;margin:auto}.branch{border-top:1px solid #64748b;padding-top:12px}.scroll{overflow:auto}table{border-collapse:collapse;width:100%;font-size:13px}td,th{text-align:left;padding:9px;border-bottom:1px solid #34465d;vertical-align:top;overflow-wrap:anywhere}th{background:#22354c;color:#bae6fd}summary{cursor:pointer;font-weight:600}summary .muted{font-weight:400;margin-left:10px}a{color:#7dd3fc}button,input{font:inherit;background:#22354c;color:#e2e8f0;border:1px solid #526781;border-radius:6px;padding:8px 12px}button{cursor:pointer}nav{display:flex;flex-wrap:wrap;gap:14px;margin:14px 0}.up{color:#86efac}.other{color:#fcd34d}p{overflow-wrap:anywhere}dt{color:#a1afc2;font-size:13px}dd{margin:0 0 8px;overflow-wrap:anywhere}@media print{body{background:white;color:black}main{padding:0}.panel,details,.tile,th{background:white;color:black}nav,button,input{display:none}.muted,dt,h2,a,.tile strong{color:#334155}}
</style></head><body><main><h1>SQL cluster configuration</h1><p class="muted">Captured configuration, not live monitoring. WSFC ownership is not proof of the SQL primary replica.</p><button onclick="document.querySelectorAll('details').forEach(d=>d.open=true)">Expand all</button> <button onclick="document.querySelectorAll('details').forEach(d=>d.open=false)">Collapse all</button> <button onclick="window.print()">Print</button>
'@
        $Index = 0
        foreach ($Group in ($Records | Group-Object ClusterName,BaselineId)) {
            $Current = @($Group.Group); $Index++; $Prefix = "c$Index"
            $Name = $Current[0].ClusterName
            $Nodes = @(Rows ClusterNodes); $Networks = @(Rows ClusterNetworks); $Roles = @(Rows ClusterGroups); $Resources = @(Rows ClusterResources); $Quorum = @(Rows Quorum)
            $Failed = @($Current | Where-Object Status -eq 'Query Failed').Count
            $SqlSections = @($Current | Where-Object Section -in @('SqlInstance','SqlSettings','AvailabilityGroups','AvailabilityReplicas','AvailabilityRoles','AvailabilityListeners','SqlDiscovery'))
            AddHtml "<h2>$(Enc $Name)</h2><p class='muted'>Capture: $(Enc $Current[0].CheckedAt) | Baseline: $(Enc $Current[0].BaselineId)</p><nav><a href='#$Prefix-nodes'>Nodes</a><a href='#$Prefix-net'>Networks and IPs</a><a href='#$Prefix-roles'>Roles and resources</a><a href='#$Prefix-all'>All collected data</a></nav><div class='grid'>"
            foreach ($Metric in @(@('Nodes',$Nodes.Count),@('Networks',$Networks.Count),@('Roles',$Roles.Count),@('Resources',$Resources.Count),@('Failed sections',$Failed))) { AddHtml "<div class='tile'><strong>$(Enc $Metric[1])</strong>$(Enc $Metric[0])</div>" }
            AddHtml '</div><h2>Cluster topology</h2>'
            AddHtml "<div class='panel center'><h3>$(Enc $Name)</h3><p>Quorum: $(Enc ($Quorum.QuorumType)) | Witness: $(Enc ($Quorum.QuorumResource))</p></div><div class='stem'></div><div class='grid branch' id='$Prefix-nodes'>"
            foreach ($N in $Nodes) {
                $NodeName = [string]$N.Name; $OS = @(Rows WindowsOS $NodeName); $HW = @(Rows WindowsHardware $NodeName); $NIC = @(Rows WindowsNetwork $NodeName)
                $Owned = @($Roles | Where-Object OwnerNode -eq $NodeName); $Ifaces = @((Rows ClusterInterfaces) | Where-Object Node -eq $NodeName)
                $StateClass = if ($N.State -eq 'Up') {'up'} else {'other'}
                AddHtml "<div class='panel'><h3>$(Enc $NodeName)</h3><p class='$StateClass'>$(Enc $N.State)</p><dl><dt>Configured / dynamic vote</dt><dd>$(Enc $N.NodeWeight) / $(Enc $N.DynamicWeight)</dd><dt>Operating system</dt><dd>$(Enc $OS.Caption) $(Enc $OS.BuildNumber)</dd><dt>Logical processors / RAM</dt><dd>$(Enc $HW.NumberOfLogicalProcessors) / $(if ($HW.Count -and $HW[0].TotalPhysicalMemory) { [math]::Round($HW[0].TotalPhysicalMemory/1GB,1).ToString() + ' GiB' } else { 'Unknown' })</dd><dt>Guest addresses</dt><dd>$(Enc @($NIC | ForEach-Object IPAddress))</dd><dt>Cluster networks</dt><dd>$(Enc @($Ifaces | ForEach-Object Network | Select-Object -Unique))</dd><dt>Owned WSFC roles</dt><dd>$(Enc $Owned.Name)</dd></dl>"
                foreach ($S in 'WindowsOS','WindowsHardware','WindowsNetwork','WindowsDisks','WindowsPartitions','WindowsVolumes','SqlServices','WindowsConnection') { foreach ($R in ($Current | Where-Object { $_.Section -eq $S -and $_.Target -eq $NodeName })) { Detail $R } }
                AddHtml '</div>'
            }
            if (-not $Nodes.Count) { AddHtml '<p class="muted">No node data collected.</p>' }
            AddHtml "</div><h2>Quorum and cluster settings</h2>"
            foreach ($R in ($Current | Where-Object Section -in @('Cluster','Quorum'))) { Detail $R }
            AddHtml "<h2 id='$Prefix-net'>Networks and IP allocation</h2><div class='grid'>"
            foreach ($Net in $Networks) {
                AddHtml "<div class='panel'><h3>$(Enc $Net.Name)</h3><p>$(Enc $Net.Address) / $(Enc $Net.AddressMask) | $(Enc $Net.Role) | $(Enc $Net.State)</p><h4>Member interfaces</h4>"
                Table @((Rows ClusterInterfaces) | Where-Object Network -eq $Net.Name)
                AddHtml '<h4>Associated IP resources</h4>'
                $IpRows = foreach ($R in ($Current | Where-Object Section -eq 'ClusterIPParameters')) {
                    if (@($R.Data | Where-Object { $_.Name -eq 'Network' -and $_.Value -eq $Net.Name }).Count) {
                        [pscustomobject]@{ Resource=$R.Target; Address=($R.Data | Where-Object Name -eq 'Address').Value; Mask=($R.Data | Where-Object Name -eq 'SubnetMask').Value; State=($Resources | Where-Object Name -eq $R.Target).State }
                    }
                }
                Table $IpRows; AddHtml '</div>'
            }
            AddHtml '</div><h3>All IP resources (including unmatched networks)</h3>'
            foreach ($R in ($Current | Where-Object Section -eq 'ClusterIPParameters')) { Detail $R }
            AddHtml "<h2 id='$Prefix-roles'>Roles, resources and dependencies</h2>"
            foreach ($Role in $Roles) {
                AddHtml "<div class='panel'><h3>$(Enc $Role.Name)</h3><p>Owner: $(Enc $Role.OwnerNode) | State: $(Enc $Role.State)</p>"
                foreach ($Res in ($Resources | Where-Object OwnerGroup -eq $Role.Name)) {
                    AddHtml "<details><summary>$(Enc $Res.Name) &middot; $(Enc $Res.ResourceType) &middot; $(Enc $Res.State)</summary>"
                    Table @($Res)
                    foreach ($R in ($Current | Where-Object { $_.Target -eq $Res.Name -and $_.Section -in @('ResourceDependencies','ResourceParameters','ClusterIPParameters') })) { Detail $R }
                    AddHtml '</details>'
                }
                AddHtml '</div>'
            }
            AddHtml '<h2>SQL metadata</h2>'
            if (-not $SqlSections.Count) { AddHtml '<p class="muted">SQL metadata not collected or not present in this baseline. Windows SQL services are shown under nodes.</p>' } else { AddHtml '<p class="muted">SQL metadata may be incomplete or repeated across replicas. Review individual collection statuses.</p>'; foreach ($R in $SqlSections) { Detail $R } }
            AddHtml "<h2>Collection status</h2>"
            Table @($Current | Select-Object Section,Target,Status,Count,ErrorMessage)
            AddHtml "<h2 id='$Prefix-all'>Complete baseline and future extensions</h2>"
            foreach ($R in $Current) { Detail $R }
        }
        AddHtml '</main></body></html>'
        $FullPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
        if ([IO.Path]::GetExtension($FullPath) -notin @('.html','.htm')) { throw 'Path must end in .html or .htm.' }
        $Parent = [IO.Path]::GetDirectoryName($FullPath)
        if (-not [IO.Directory]::Exists($Parent)) { throw "Output directory does not exist: $Parent" }
        [IO.File]::WriteAllText($FullPath,$Html.ToString(),(New-Object System.Text.UTF8Encoding($false)))
        if ($Open) { Invoke-Item -LiteralPath $FullPath }
        Get-Item -LiteralPath $FullPath
    }
}

Export-ModuleMember -Function @(
    'Get-SQLMenu',
    'Get-ADWSFCCluster',
    'Get-WSFCDiscovery',
    'Get-WSFCActiveRole',
    'Get-WSFCNodeHealth',
    'Get-WSFCGroupHealth',
    'Get-SqlAGPrimary',
    'Get-SqlAGReplicaHealth',
    'Get-SqlAGDatabaseHealth',
    'Get-SqlAGSecondaryReplica',
    'Get-SqlInstanceDiscovery',
    'Get-SqlInfrastructureOverview',
    'Get-SqlClusterConfiguration',
    'Export-SqlClusterHtmlReport',
    'Export-SqlClusterHtmlReport'
)
