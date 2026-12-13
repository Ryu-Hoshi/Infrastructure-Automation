#Requires -Version 5.1
<#
.SYNOPSIS
    GCH Infrastructure | Tanium Cloud API tools.
.DESCRIPTION
    Read-only Tanium REST API access using explicit QH proxy credentials
    and the complete Tanium API token in the 'session' HTTP header.
    Authentication is cached in this module for the current PowerShell process.
    No credentials are written to disk.
#>

$script:GCHTaniumApiUrl = 'https://gchhs-api.cloud.tanium.com'
$script:GCHTaniumProxyUrl = 'http://proxy-icf.health.qld.gov.au:8080'
$script:GCHTaniumConnection = $null

function Connect-GCHTanium {
    <#
    .SYNOPSIS
        Establishes and validates a reusable Tanium connection.
    .EXAMPLE
        Connect-GCHTanium
    .EXAMPLE
        Connect-GCHTanium -Force
    #>
    [CmdletBinding()]
    param(
        [switch]$Force,
        [pscredential]$ProxyCredential,
        [securestring]$ApiToken
    )

    Write-Host ''
    Write-Host 'GCH Infrastructure | Tanium API Connection' -ForegroundColor Cyan
    Write-Host ('-' * 78) -ForegroundColor DarkGray

    if ($null -ne $script:GCHTaniumConnection -and -not $Force) {
        Write-Host 'Existing session is cached. Use -Force to reauthenticate.' -ForegroundColor Green
        return Get-GCHTaniumConnection
    }

    $bstr = [IntPtr]::Zero
    $tokenText = $null
    $headers = $null
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

        if ($null -eq $ProxyCredential) {
            $ProxyCredential = Get-Credential -Message 'Enter approved QH proxy credentials'
        }
        if ($null -eq $ProxyCredential) {
            throw 'No proxy credentials supplied.'
        }
        if ($null -eq $ApiToken) {
            $ApiToken = Read-Host 'Enter complete Tanium API token (including prefix)' -AsSecureString
        }
        if ($null -eq $ApiToken) {
            throw 'No Tanium API token supplied.'
        }

        $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($ApiToken)
        $tokenText = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr)
        if ([string]::IsNullOrWhiteSpace($tokenText)) {
            throw 'Tanium API token is blank.'
        }

        $headers = @{ session = $tokenText; Accept = 'application/json' }
        Write-Host 'Validating Tanium API token (GET /api/v2/system_status)...' -ForegroundColor Cyan

        $response = Invoke-WebRequest -Uri ($script:GCHTaniumApiUrl + '/api/v2/system_status') `
            -Method Get -Proxy $script:GCHTaniumProxyUrl -ProxyCredential $ProxyCredential `
            -Headers $headers -UseBasicParsing -TimeoutSec 60 -ErrorAction Stop

        if ([int]$response.StatusCode -ne 200 -or
            [string]$response.Headers['Content-Type'] -notmatch '(?i)json') {
            throw 'Validation did not return HTTP 200 JSON.'
        }
        # Confirm parsable JSON, not just an HTTP 200 response.
        $null = $response.Content | ConvertFrom-Json -ErrorAction Stop

        $script:GCHTaniumConnection = @{
            ApiUrl          = $script:GCHTaniumApiUrl
            ProxyUrl        = $script:GCHTaniumProxyUrl
            ProxyCredential = $ProxyCredential
            Token           = $tokenText
            ConnectedAt     = Get-Date
        }
        Write-Host 'Tanium API connection validated and cached for this PowerShell process.' -ForegroundColor Green
        return Get-GCHTaniumConnection
    }
    catch {
        $httpResponse = $_.Exception.Response
        if ($null -ne $httpResponse) {
            $code = [int]$httpResponse.StatusCode
            throw "Tanium connection validation failed (HTTP $code): $($_.Exception.Message)"
        }
        throw
    }
    finally {
        if ($bstr -ne [IntPtr]::Zero) {
            [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
        }
        $headers = $null
        $tokenText = $null
    }
}

function Get-GCHTaniumConnection {
    <#
    .SYNOPSIS
        Displays cached connection metadata, not credentials or token.
    #>
    [CmdletBinding()]
    param()

    [PSCustomObject]@{
        Connected   = ($null -ne $script:GCHTaniumConnection)
        ApiUrl      = $script:GCHTaniumApiUrl
        ProxyUrl    = $script:GCHTaniumProxyUrl
        ConnectedAt = if ($null -ne $script:GCHTaniumConnection) { $script:GCHTaniumConnection.ConnectedAt } else { $null }
    }
}

function Invoke-GCHTaniumApi {
    <#
    .SYNOPSIS
        Calls a Tanium API endpoint with an authenticated, read-only GET.
    .EXAMPLE
        Invoke-GCHTaniumApi -Endpoint '/api/v2/system_status'
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$Endpoint
    )

    if ($null -eq $script:GCHTaniumConnection) {
        throw 'Not connected. Run Connect-GCHTanium first.'
    }
    if ($Endpoint -notmatch '^/(api|plugin)/[A-Za-z0-9/_\-\.]+$' -or
        $Endpoint.Contains('//') -or $Endpoint.Contains('..')) {
        throw 'Only relative Tanium /api/ or /plugin/ paths without query strings are supported.'
    }

    $uri = $script:GCHTaniumConnection.ApiUrl + $Endpoint
    $headers = @{ session = $script:GCHTaniumConnection.Token; Accept = 'application/json' }
    try {
        $response = Invoke-WebRequest -Uri $uri -Method Get `
            -Proxy $script:GCHTaniumConnection.ProxyUrl `
            -ProxyCredential $script:GCHTaniumConnection.ProxyCredential `
            -Headers $headers -UseBasicParsing -TimeoutSec 60 -ErrorAction Stop

        if ([string]$response.Headers['Content-Type'] -notmatch '(?i)json') {
            throw "Unexpected non-JSON response for $Endpoint (Content-Type: $($response.Headers['Content-Type']))."
        }
        return ($response.Content | ConvertFrom-Json -ErrorAction Stop)
    }
    catch {
        if ($null -ne $_.Exception.Response) {
            $status = [int]$_.Exception.Response.StatusCode
            throw "Tanium GET $Endpoint failed (HTTP $status): $($_.Exception.Message)"
        }
        throw
    }
    finally {
        $headers = $null
    }
}

function Get-GCHTaniumMaintenanceWindow {
    <#
    .SYNOPSIS
        Returns all accessible Patch maintenance-window definitions, or one by ID.
    .EXAMPLE
        Get-GCHTaniumMaintenanceWindow | Out-GridView
    .EXAMPLE
        Get-GCHTaniumMaintenanceWindow -Id 8 | Format-List *
    #>
    [CmdletBinding()]
    param([ValidateRange(1, 2147483647)][int]$Id)

    $result = Invoke-GCHTaniumApi -Endpoint '/plugin/products/patch/v1/maintenance-windows'
    if ($null -eq $result.PSObject.Properties['maintenanceWindows']) {
        throw "Unexpected Patch API response: 'maintenanceWindows' was not present."
    }
    $windows = @($result.maintenanceWindows | Where-Object { $null -ne $_ })
    if ($PSBoundParameters.ContainsKey('Id')) {
        $windows | Where-Object { $_.id -eq $Id }
    }
    else {
        $windows
    }
}

function Disconnect-GCHTanium {
    <#
    .SYNOPSIS
        Clears the cached Tanium credentials/token references in this module.
    #>
    [CmdletBinding()]
    param()
    $script:GCHTaniumConnection = $null
    Write-Host 'Tanium cached connection cleared.' -ForegroundColor Green
}


function Get-GCHTaniumWindowEnforcement {
    <#
    .SYNOPSIS
        Retrieves Tanium Patch maintenance-window enforcement mappings.

    .DESCRIPTION
        Returns maintenance-window to computer-group relationships.

        Uses the existing authenticated Tanium connection.
        Retrieves data using read-only GET requests.

        No Tanium configuration is modified.

    .PARAMETER Id
        Optional maintenance-window ID.

        When omitted, retrieves enforcement mappings for
        all accessible maintenance windows.

    .PARAMETER IncludeUnassigned
        Includes windows with no enforcement records.

    .EXAMPLE
        Get-GCHTaniumWindowEnforcement | Out-GridView

    .EXAMPLE
        Get-GCHTaniumWindowEnforcement -Id 8 | Format-List *

    .EXAMPLE
        Get-GCHTaniumWindowEnforcement |
            Select-Object MaintenanceWindowName, ComputerGroupName

    .EXAMPLE
        Get-GCHTaniumWindowEnforcement -IncludeUnassigned |
            Export-Csv .\Tanium-WindowEnforcements.csv -NoTypeInformation
    #>

    [CmdletBinding()]
    param(
        [ValidateRange(1, 2147483647)]
        [int]$Id,

        [switch]$IncludeUnassigned
    )

    if (-not (Get-GCHTaniumConnection).Connected) {
        throw "Not connected. Run Connect-GCHTanium first."
    }

    # --------------------------------------------------------
    # Get maintenance-window inventory
    # --------------------------------------------------------

    if ($PSBoundParameters.ContainsKey("Id")) {
        $Windows = @(Get-GCHTaniumMaintenanceWindow -Id $Id)

        if ($Windows.Count -eq 0) {
            throw "Maintenance window ID $Id was not found."
        }
    }
    else {
        $Windows = @(Get-GCHTaniumMaintenanceWindow)
    }

    Write-Verbose "Found $($Windows.Count) maintenance windows."

    # --------------------------------------------------------
    # Retrieve individual window enforcement records
    # --------------------------------------------------------

    foreach ($Window in $Windows) {

        $WindowId = [int]$Window.id

        $Endpoint = "/plugin/products/patch/v1/maintenance-windows/$WindowId"

        Write-Verbose "Retrieving enforcements for window ID $WindowId."

        try {
            $Details = Invoke-GCHTaniumApi `
                -Endpoint $Endpoint `
                -ErrorAction Stop
        }
        catch {
            Write-Warning "Failed to retrieve window ID $WindowId`: $($_.Exception.Message)"
            continue
        }

        if ($null -eq $Details.PSObject.Properties["enforcements"]) {
            Write-Warning "Window ID $WindowId returned no enforcements property."
            continue
        }

        $Enforcements = @(
            $Details.enforcements |
                Where-Object { $null -ne $_ }
        )

        if ($Enforcements.Count -eq 0) {

            if ($IncludeUnassigned) {
                [PSCustomObject]@{
                    MaintenanceWindowId   = $Details.id
                    MaintenanceWindowName = $Details.name
                    OSType                = $Details.osType
                    EnforcementId         = $null
                    ComputerGroupId       = $null
                    ComputerGroupName     = $null
                    IsInitialized         = $false
                    StartTime             = $Details.startTime
                    EndTime               = $Details.endTime
                    RepeatType            = $Details.repeatType
                    RepeatEvery           = $Details.repeatEvery
                    OffsetDays            = $Details.repeatByMonthlyRelativeDays
                    ClientTimeZone        = $Details.useTaniumClientTimeZone
                    IssuerTimeZone        = $Details.issuerTimezone
                    EnforcementCreatedAt  = $null
                }
            }

            continue
        }

        # ----------------------------------------------------
        # Return one object per enforcement
        # ----------------------------------------------------

        foreach ($Enforcement in $Enforcements) {

            [PSCustomObject]@{
                MaintenanceWindowId   = $Details.id
                MaintenanceWindowName = $Details.name
                OSType                = $Details.osType

                EnforcementId         = $Enforcement.id

                ComputerGroupId       = $Enforcement.taniumGroupId
                ComputerGroupName     = $Enforcement.taniumGroupName

                IsInitialized         = $Enforcement.isInitialized

                StartTime             = $Details.startTime
                EndTime               = $Details.endTime

                RepeatType            = $Details.repeatType
                RepeatEvery           = $Details.repeatEvery
                OffsetDays            = $Details.repeatByMonthlyRelativeDays

                ClientTimeZone        = $Details.useTaniumClientTimeZone
                IssuerTimeZone        = $Details.issuerTimezone

                EnforcementCreatedAt  = $Enforcement.createdAt
            }
        }
    }
}





function Export-GCHTaniumPatchHtmlReport {
    <#
    .SYNOPSIS
        Generates the GCH Tanium Patch Schedule HTML dashboard.

    .DESCRIPTION
        Read-only pre-patch reporting:
          - Maintenance windows and enforcement groups
          - Server-to-group membership
          - Group-to-window schedules
          - Servers assigned to multiple patching groups

        Uses the existing authenticated Tanium connection.

    .EXAMPLE
        Export-GCHTaniumPatchHtmlReport -Open

    .EXAMPLE
        Export-GCHTaniumPatchHtmlReport -Path "C:\Reports\Tanium.html"
    #>

    [CmdletBinding()]
    param(
        [string]$Path = (Join-Path $env:TEMP "GCH-Tanium-PatchReport.html"),
        [switch]$Open
    )

    if (-not (Get-GCHTaniumConnection).Connected) {
        throw "Not connected to Tanium. Run Connect-GCHTanium first."
    }

    Write-Host ""
    Write-Host "GCH Infrastructure | Tanium Patch Report" -ForegroundColor Cyan
    Write-Host ("-" * 78) -ForegroundColor DarkGray

    # --------------------------------------------------------
    # Helpers
    # --------------------------------------------------------

    function Encode-Html {
        param($Value)

        if ($null -eq $Value) { return "" }

        return [System.Net.WebUtility]::HtmlEncode(
            [string]$Value
        )
    }

    function Get-Clock {
        param($Value)

        if ([string]::IsNullOrWhiteSpace($Value)) {
            return ""
        }

        if ($Value -match 'T(\d{2}:\d{2})') {
            return $Matches[1]
        }

        return ""
    }

    # --------------------------------------------------------
    # 1. COLLECT DATA
    # --------------------------------------------------------

    Write-Host "Collecting maintenance-window mappings..."

    $Mappings = @(
        Get-GCHTaniumWindowEnforcement -IncludeUnassigned `
            -ErrorAction Stop
    )

    if ($Mappings.Count -eq 0) {
        throw "No maintenance-window mappings returned."
    }

    Write-Host "Collecting server group memberships..."

    $Members = @(
        Get-GCHTaniumComputerGroupMember `
            -AllEnforcedGroups `
            -ErrorAction Stop
    )

    Write-Host "Collection completed." -ForegroundColor Green

    $GeneratedAt = Get-Date -Format "dd MMM yyyy HH:mm:ss"

    # --------------------------------------------------------
    # 2. CALCULATE SUMMARY
    # --------------------------------------------------------

    $WindowCount = @(
        $Mappings |
            Select-Object -ExpandProperty MaintenanceWindowId -Unique
    ).Count

    $AssignedCount = @(
        $Mappings | Where-Object {
            $null -ne $_.ComputerGroupId
        }
    ).Count

    $UnassignedCount = @(
        $Mappings | Where-Object {
            $null -eq $_.ComputerGroupId
        }
    ).Count

    $MembershipCount = $Members.Count

    # Use endpoint IDs where available.
    # Fall back to computer name only if an ID is missing.
    $MemberRecords = @(
        foreach ($Member in $Members) {

            $Identity = if (
                -not [string]::IsNullOrWhiteSpace(
                    [string]$Member.EndpointId
                )
            ) {
                "ID:$($Member.EndpointId)"
            }
            else {
                "NAME:$($Member.ComputerName.ToLowerInvariant())"
            }

            [PSCustomObject]@{
                Identity = $Identity
                Member   = $Member
            }
        }
    )

    $GroupedServers = @(
        $MemberRecords | Group-Object Identity
    )

    $UniqueCount = $GroupedServers.Count

    # Detect membership in multiple DISTINCT computer groups.
    $Overlaps = @(
        foreach ($Server in $GroupedServers) {

            $Groups = @(
                $Server.Group |
                    ForEach-Object { $_.Member.ComputerGroupName } |
                    Sort-Object -Unique
            )

            if ($Groups.Count -gt 1) {
                [PSCustomObject]@{
                    ComputerName = $Server.Group[0].Member.ComputerName
                    GroupCount   = $Groups.Count
                    Groups       = $Groups -join "; "
                }
            }
        }
    )

    $OverlapCount = $Overlaps.Count

    # --------------------------------------------------------
    # 3. BUILD MAINTENANCE-WINDOW TABLE
    # --------------------------------------------------------

    $WindowRows = foreach ($Mapping in (
        $Mappings | Sort-Object MaintenanceWindowId
    )) {

        $Start = Get-Clock $Mapping.StartTime
        $End   = Get-Clock $Mapping.EndTime

        $GroupMembers = @(
            $Members | Where-Object {
                $null -ne $Mapping.ComputerGroupId -and
                [string]$_.ComputerGroupId -eq
                [string]$Mapping.ComputerGroupId
            }
        )

        $GroupCount = if ($null -ne $Mapping.ComputerGroupId) {
            $GroupMembers.Count
        }
        else {
            "-"
        }

        $WindowName = Encode-Html $Mapping.MaintenanceWindowName
        $GroupName  = Encode-Html $Mapping.ComputerGroupName

        $Status = if ($null -eq $Mapping.ComputerGroupId) {
            '<span class="status muted">Not assigned</span>'
        }
        elseif ($Mapping.IsInitialized) {
            '<span class="status good">Initialized</span>'
        }
        else {
            '<span class="status warning">Review</span>'
        }

        @"
<tr>
  <td>$($Mapping.MaintenanceWindowId)</td>
  <td>$WindowName</td>
  <td>$(Encode-Html $Mapping.OSType)</td>
  <td>$GroupName</td>
  <td>$($Mapping.ComputerGroupId)</td>
  <td>$GroupCount</td>
  <td>$Start</td>
  <td>$End</td>
  <td>$(Encode-Html $Mapping.RepeatType)</td>
  <td>$(Encode-Html $Mapping.OffsetDays)</td>
  <td>$Status</td>
</tr>
"@
    }

    # --------------------------------------------------------
    # 4. BUILD SERVER MEMBERSHIP TABLE
    # --------------------------------------------------------

    $ServerRows = foreach ($Member in (
        $Members | Sort-Object ComputerName, ComputerGroupName
    )) {

        $MatchingWindow = $Mappings | Where-Object {
            [string]$_.ComputerGroupId -eq
                [string]$Member.ComputerGroupId -and
            [string]$_.MaintenanceWindowId -eq
                [string]$Member.MaintenanceWindowId
        } | Select-Object -First 1

        $Start = ""
        $End = ""

        if ($MatchingWindow) {
            $Start = Get-Clock $MatchingWindow.StartTime
            $End   = Get-Clock $MatchingWindow.EndTime
        }

        $Identity = if (
            -not [string]::IsNullOrWhiteSpace(
                [string]$Member.EndpointId
            )
        ) {
            "ID:$($Member.EndpointId)"
        }
        else {
            "NAME:$($Member.ComputerName.ToLowerInvariant())"
        }

        $MatchingRecord = $GroupedServers |
            Where-Object { $_.Name -eq $Identity } |
            Select-Object -First 1

        $DistinctGroups = @(
            $MatchingRecord.Group |
                ForEach-Object { $_.Member.ComputerGroupName } |
                Sort-Object -Unique
        )

        $IsOverlap = $DistinctGroups.Count -gt 1

        $RowClass = if ($IsOverlap) { "overlap-row" } else { "" }

        $OverlapFlag = if ($IsOverlap) {
            '<span class="status warning">Multiple groups</span>'
        }
        else {
            '<span class="status good">Single group</span>'
        }

        $ComputerName = Encode-Html $Member.ComputerName
        $GroupName = Encode-Html $Member.ComputerGroupName
        $WindowName = Encode-Html $Member.MaintenanceWindow
        $EndpointId = Encode-Html $Member.EndpointId
        $GroupId = Encode-Html $Member.ComputerGroupId

        $HoverDetails = @"
<div class="server-popover">
  <strong>$ComputerName</strong>
  <div>Endpoint ID: $EndpointId</div>
  <div>Group: $GroupName</div>
  <div>Group ID: $GroupId</div>
  <div>Window: $WindowName</div>
  <div>Schedule: $Start - $End</div>
</div>
"@

        @"
<tr class="$RowClass">
  <td>
    <div class="server-cell" tabindex="0">
      <span class="server-link">$ComputerName</span>
      $HoverDetails
    </div>
  </td>
  <td>$EndpointId</td>
  <td>$GroupName</td>
  <td>$GroupId</td>
  <td>$(Encode-Html $Member.MaintenanceWindowId)</td>
  <td>$WindowName</td>
  <td>$Start</td>
  <td>$End</td>
  <td>$OverlapFlag</td>
</tr>
"@
    }

    # --------------------------------------------------------
    # 5. BUILD OVERLAP TABLE
    # --------------------------------------------------------

    $OverlapRows = foreach ($Overlap in (
        $Overlaps | Sort-Object ComputerName
    )) {
        @"
<tr>
  <td>$(Encode-Html $Overlap.ComputerName)</td>
  <td>$($Overlap.GroupCount)</td>
  <td>$(Encode-Html $Overlap.Groups)</td>
</tr>
"@
    }

    if ($OverlapCount -eq 0) {
        $OverlapRows = @(
            '<tr><td colspan="3">No overlapping memberships detected.</td></tr>'
        )
    }

    # --------------------------------------------------------
    # 6. HTML / CSS / JAVASCRIPT
    # --------------------------------------------------------

    $Html = @"
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>GCH Infrastructure | Tanium Patch Schedule</title>

<style>
* { box-sizing: border-box; }

body {
    font-family: Segoe UI, Arial, sans-serif;
    margin: 30px;
    background: #f5f7fa;
    color: #253547;
}

h1, h2 {
    color: #143b61;
}

h1 { margin-bottom: 8px; }

.subtitle {
    color: #65758a;
    margin-bottom: 24px;
}

.summary {
    display: flex;
    flex-wrap: wrap;
    gap: 14px;
    margin: 20px 0 30px;
}

.metric {
    background: white;
    border: 1px solid #dce4eb;
    border-radius: 9px;
    padding: 18px 22px;
    min-width: 155px;
}

.metric strong {
    display: block;
    font-size: 28px;
    color: #153b60;
}

.metric span {
    font-size: 12px;
    color: #64748b;
}

.section {
    margin-top: 34px;
}

.section-note {
    color: #64748b;
    font-size: 12px;
    margin-bottom: 12px;
}

.toolbar {
    display: flex;
    flex-wrap: wrap;
    gap: 10px;
    margin: 14px 0;
}

input, select {
    padding: 10px;
    border: 1px solid #cbd5e1;
    border-radius: 6px;
    font-family: inherit;
    font-size: 13px;
    background: white;
}

input { min-width: 260px; }
select { min-width: 250px; }

.table-container {
    overflow-x: auto;
    background: white;
    border: 1px solid #dce4eb;
    border-radius: 8px;
}

table {
    border-collapse: collapse;
    width: 100%;
    font-size: 12px;
}

th {
    background: #173b60;
    color: white;
    text-align: left;
    padding: 12px 10px;
    white-space: nowrap;
    cursor: pointer;
    user-select: none;
}

td {
    padding: 10px;
    border-bottom: 1px solid #e4eaf0;
    vertical-align: top;
}

tbody tr:nth-child(even) {
    background: #f0f5f9;
}

tbody tr:hover {
    background: #dfecfa;
}

.overlap-row {
    background: #fff8e8 !important;
}

.status {
    display: inline-block;
    padding: 3px 8px;
    border-radius: 5px;
    font-size: 11px;
    white-space: nowrap;
}

.good {
    background: #e7f4ea;
    color: #27633b;
}

.warning {
    background: #fff0c5;
    color: #8a5900;
}

.muted {
    background: #edf0f4;
    color: #64748b;
}

.server-cell {
    position: relative;
    display: inline-block;
    outline-offset: 3px;
}

.server-link {
    color: #1762a3;
    font-weight: 600;
    cursor: help;
}

.server-popover {
    display: none;
    position: absolute;
    left: 0;
    top: 22px;
    width: 320px;
    z-index: 30;
    background: #ffffff;
    border: 1px solid #b9cddd;
    border-radius: 8px;
    box-shadow: 0 10px 30px rgba(0,0,0,.17);
    padding: 14px;
    line-height: 1.8;
    overflow-wrap: anywhere;
}

.server-popover strong {
    display: block;
    color: #153b60;
    font-size: 14px;
    margin-bottom: 7px;
}

.server-cell:hover .server-popover,
.server-cell:focus .server-popover,
.server-cell:focus-within .server-popover {
    display: block;
}

.footer {
    margin-top: 30px;
    font-size: 12px;
    color: #64748b;
}
</style>
</head>

<body>

<h1>GCH Infrastructure | Tanium Patch Schedule</h1>
<div class="subtitle">
    Generated: $GeneratedAt |
    Source: Tanium Cloud API |
    Read-only configuration and membership report
</div>

<div class="summary">
    <div class="metric">
        <strong>$WindowCount</strong>
        <span>Maintenance Windows</span>
    </div>
    <div class="metric">
        <strong>$AssignedCount</strong>
        <span>Enforcement Mappings</span>
    </div>
    <div class="metric">
        <strong>$UnassignedCount</strong>
        <span>Windows Without Enforcement</span>
    </div>
    <div class="metric">
        <strong>$MembershipCount</strong>
        <span>Membership Records</span>
    </div>
    <div class="metric">
        <strong>$UniqueCount</strong>
        <span>Unique Endpoints</span>
    </div>
    <div class="metric">
        <strong>$OverlapCount</strong>
        <span>Servers in Multiple Groups</span>
    </div>
</div>

<div class="section">
    <h2>1. Maintenance Windows &amp; Computer Groups</h2>
    <p class="section-note">
        Configured maintenance windows and their associated Tanium
        computer groups. Times represent configured clock times.
        Next scheduled occurrences are not yet calculated.
        Member counts reflect the GCHHS patching-group collection.
    </p>

    <div class="toolbar">
        <input type="search" id="windowSearch"
               placeholder="Search windows or groups...">
    </div>

    <div class="table-container">
        <table id="windowTable">
            <thead>
                <tr>
                    <th>ID</th>
                    <th>Maintenance Window</th>
                    <th>OS</th>
                    <th>Computer Group</th>
                    <th>Group ID</th>
                    <th>Members</th>
                    <th>Start</th>
                    <th>End</th>
                    <th>Recurrence</th>
                    <th>Offset Days</th>
                    <th>Enforcement</th>
                </tr>
            </thead>
            <tbody>
                $($WindowRows -join "`n")
            </tbody>
        </table>
    </div>
</div>

<div class="section">
    <h2>2. Server Membership &amp; Patch Schedule</h2>
    <p class="section-note">
        Every returned endpoint-to-group membership, with its
        associated maintenance window. Hover over a server name
        to view additional details.
    </p>

    <div class="toolbar">
        <input type="search" id="serverSearch"
               placeholder="Search servers, groups or windows...">

        <select id="groupFilter">
            <option value="">All Computer Groups</option>
        </select>

        <select id="overlapFilter">
            <option value="">All Servers</option>
            <option value="multiple">Multiple Groups Only</option>
            <option value="single">Single Group Only</option>
        </select>
    </div>

    <p class="section-note" id="visibleCount"></p>

    <div class="table-container">
        <table id="serverTable">
            <thead>
                <tr>
                    <th>Server</th>
                    <th>Endpoint ID</th>
                    <th>Computer Group</th>
                    <th>Group ID</th>
                    <th>Window ID</th>
                    <th>Maintenance Window</th>
                    <th>Start</th>
                    <th>End</th>
                    <th>Membership</th>
                </tr>
            </thead>
            <tbody>
                $($ServerRows -join "`n")
            </tbody>
        </table>
    </div>
</div>

<div class="section">
    <h2>3. Servers in Multiple Patching Groups</h2>

    <p class="section-note">
        Multiple memberships are highlighted for review.
        An overlap is not automatically a configuration error.
    </p>

    <div class="table-container">
        <table id="overlapTable">
            <thead>
                <tr>
                    <th>Server</th>
                    <th>Group Count</th>
                    <th>Computer Groups</th>
                </tr>
            </thead>
            <tbody>
                $($OverlapRows -join "`n")
            </tbody>
        </table>
    </div>
</div>

<div class="footer">
    GCH Infrastructure Automation |
    Pre-Patch Dashboard - Phase 1

    <p>
        Deployment targeting, AutoPatch/ManualPatch classification,
        endpoint policy enforcement, patch applicability and reboot
        readiness will be added in later phases.
    </p>
</div>

<script>
(function () {
    function rows(tableId) {
        return Array.from(
            document.querySelectorAll('#' + tableId + ' tbody tr')
        );
    }

    function filterWindowTable() {
        const query = document.getElementById('windowSearch')
            .value.toLowerCase();

        rows('windowTable').forEach(function (row) {
            row.style.display =
                row.textContent.toLowerCase().includes(query)
                ? '' : 'none';
        });
    }

    document.getElementById('windowSearch')
        .addEventListener('input', filterWindowTable);

    const serverRows = rows('serverTable');
    const groupSelect = document.getElementById('groupFilter');

    const groups = Array.from(new Set(
        serverRows.map(function (row) {
            return row.cells[2].textContent.trim();
        })
    )).filter(Boolean).sort();

    groups.forEach(function (group) {
        const option = document.createElement('option');
        option.value = group;
        option.textContent = group;
        groupSelect.appendChild(option);
    });

    function filterServers() {
        const query = document.getElementById('serverSearch')
            .value.toLowerCase();

        const selectedGroup = groupSelect.value;
        const overlap = document.getElementById('overlapFilter').value;

        let visible = 0;

        serverRows.forEach(function (row) {
            const content = row.textContent.toLowerCase();
            const group = row.cells[2].textContent.trim();
            const isMultiple = row.classList.contains('overlap-row');

            const matches =
                content.includes(query) &&
                (!selectedGroup || group === selectedGroup) &&
                (!overlap ||
                    (overlap === 'multiple' && isMultiple) ||
                    (overlap === 'single' && !isMultiple));

            row.style.display = matches ? '' : 'none';

            if (matches) visible++;
        });

        document.getElementById('visibleCount').textContent =
            'Showing ' + visible + ' of ' +
            serverRows.length + ' membership records';
    }

    document.getElementById('serverSearch')
        .addEventListener('input', filterServers);

    groupSelect.addEventListener('change', filterServers);

    document.getElementById('overlapFilter')
        .addEventListener('change', filterServers);

    function enableSorting(tableId) {
        const table = document.getElementById(tableId);
        const headers = table.querySelectorAll('thead th');

        headers.forEach(function (header, column) {
            let ascending = true;

            header.addEventListener('click', function () {
                const body = table.querySelector('tbody');

                const sorted = Array.from(body.rows).sort(function (a, b) {
                    const av = a.cells[column].textContent.trim();
                    const bv = b.cells[column].textContent.trim();

                    return av.localeCompare(bv, undefined, {
                        numeric: true,
                        sensitivity: 'base'
                    }) * (ascending ? 1 : -1);
                });

                sorted.forEach(function (row) {
                    body.appendChild(row);
                });

                ascending = !ascending;
            });
        });
    }

    enableSorting('windowTable');
    enableSorting('serverTable');
    enableSorting('overlapTable');

    filterServers();
})();
</script>

</body>
</html>
"@

    # --------------------------------------------------------
    # 7. SAVE AND OPEN
    # --------------------------------------------------------

    $Folder = Split-Path -Path $Path -Parent

    if ($Folder -and -not (Test-Path -LiteralPath $Folder)) {
        New-Item -ItemType Directory -Path $Folder -Force |
            Out-Null
    }

    $Html | Set-Content -LiteralPath $Path -Encoding UTF8

    Write-Host ""
    Write-Host "GCH Infrastructure | Report Summary" -ForegroundColor Cyan
    Write-Host ("-" * 78) -ForegroundColor DarkGray

    Write-Host "Maintenance Windows : $WindowCount"
    Write-Host "Enforcement Mappings: $AssignedCount"
    Write-Host "Membership Records  : $MembershipCount"
    Write-Host "Unique Endpoints    : $UniqueCount"
    Write-Host "Overlapping Servers : $OverlapCount"

    Write-Host ""
    Write-Host "Report created: $Path" -ForegroundColor Green

    if ($Open) {
        Invoke-Item -Path $Path
    }

    Get-Item -LiteralPath $Path
}



function Get-GCHTaniumComputerGroupMember {
    <#
    .SYNOPSIS
        Retrieves servers belonging to Tanium computer groups.

    .DESCRIPTION
        Queries Tanium Gateway GraphQL using the cached
        authentication established by Connect-GCHTanium.

        Supports a single named group or all GCHHS
        maintenance-window enforcement groups.

        Uses read-only GraphQL queries only.
        No deployments, mutations or actions are executed.

    .PARAMETER ComputerGroupName
        Exact Tanium computer-group name.

    .PARAMETER AllEnforcedGroups
        Retrieves membership for all GCHHS maintenance
        window computer groups.

    .PARAMETER PageSize
        Number of endpoints per GraphQL request.

    .EXAMPLE
        Get-GCHTaniumComputerGroupMember `
            -ComputerGroupName "GCHHS Week 2 Production Non-Critical Patching 6pm"

    .EXAMPLE
        Get-GCHTaniumComputerGroupMember -AllEnforcedGroups |
            Out-GridView
    #>

    [CmdletBinding(DefaultParameterSetName = 'Single')]
    param(
        [Parameter(
            Mandatory,
            ParameterSetName = 'Single'
        )]
        [ValidateNotNullOrEmpty()]
        [string]$ComputerGroupName,

        [Parameter(
            Mandatory,
            ParameterSetName = 'All'
        )]
        [switch]$AllEnforcedGroups,

        [ValidateRange(1, 100)]
        [int]$PageSize = 100
    )

    if ($null -eq $script:GCHTaniumConnection) {
        throw "Not connected. Run Connect-GCHTanium first."
    }

    $GatewayUri = (
        $script:GCHTaniumConnection.ApiUrl.TrimEnd('/') +
        '/plugin/products/gateway/graphql'
    )

    # --------------------------------------------------------
    # Determine groups to collect
    # --------------------------------------------------------

    if ($AllEnforcedGroups) {

        $Groups = @(
            Get-GCHTaniumWindowEnforcement |
                Where-Object {
                    $_.ComputerGroupName -like 'GCHHS*' -and
                    $null -ne $_.ComputerGroupId
                } |
                Select-Object -Unique `
                    ComputerGroupId,
                    ComputerGroupName,
                    MaintenanceWindowId,
                    MaintenanceWindowName
        )
    }
    else {
        $Groups = @(
            [PSCustomObject]@{
                ComputerGroupId       = $null
                ComputerGroupName     = $ComputerGroupName
                MaintenanceWindowId   = $null
                MaintenanceWindowName = $null
            }
        )
    }

    Write-Verbose "Computer groups to query: $($Groups.Count)"

    # --------------------------------------------------------
    # Query endpoint membership
    # --------------------------------------------------------

    foreach ($Group in $Groups) {

        Write-Verbose "Querying group: $($Group.ComputerGroupName)"

        $Cursor = $null
        $PageNumber = 0
        $SeenCursors = @{}

        do {

            $PageNumber++

            if ($PageNumber -gt 100) {
                throw "Pagination safety limit exceeded for $($Group.ComputerGroupName)."
            }

            # Encode GraphQL string values safely
            $EncodedName = ConvertTo-Json `
                -InputObject ([string]$Group.ComputerGroupName) `
                -Compress

            $AfterClause = ""

            if ($null -ne $Cursor) {

                $EncodedCursor = ConvertTo-Json `
                    -InputObject ([string]$Cursor) `
                    -Compress

                $AfterClause = ", after: $EncodedCursor"
            }

            # Read-only GraphQL query.
            # Basic endpoint identity only for this first test.

            $Query = (
                'query {' +
                ' endpoints(' +
                'first: ' + $PageSize +
                $AfterClause +
                ', filter: { memberOf: { name: ' +
                $EncodedName +
                ' } }' +
                ') {' +
                ' edges { node { id name } }' +
                ' pageInfo { hasNextPage endCursor }' +
                ' }' +
                '}'
            )

            $Body = @{
                query = $Query
            } | ConvertTo-Json -Depth 5 -Compress

            $Headers = @{
                session = $script:GCHTaniumConnection.Token
                Accept  = 'application/json'
            }

            try {

                $Response = Invoke-WebRequest `
                    -Uri $GatewayUri `
                    -Method Post `
                    -Body $Body `
                    -ContentType 'application/json' `
                    -Headers $Headers `
                    -Proxy $script:GCHTaniumConnection.ProxyUrl `
                    -ProxyCredential $script:GCHTaniumConnection.ProxyCredential `
                    -UseBasicParsing `
                    -TimeoutSec 60 `
                    -ErrorAction Stop

                if ($Response.Headers['Content-Type'] -notmatch 'json') {
                    throw "GraphQL returned a non-JSON response."
                }

                $JsonText = [string]$Response.Content

                try {
                    $Result = ConvertFrom-Json `
                        -InputObject $JsonText `
                        -ErrorAction Stop
                }
                catch {
                    throw "Gateway JSON parsing failed. Response length: $($JsonText.Length) characters. Error: $($_.Exception.Message)"
                }

                if ($Result.errors) {
                    $Messages = @(
                        $Result.errors |
                            ForEach-Object { $_.message }
                    ) -join '; '

                    throw "GraphQL errors: $Messages"
                }

                if ($null -eq $Result.data -or
                    $null -eq $Result.data.endpoints) {
                    throw "GraphQL response did not contain data.endpoints."
                }

                $Endpoints = $Result.data.endpoints

                $Nodes = @(
                    $Endpoints.edges |
                        Where-Object { $null -ne $_.node } |
                        ForEach-Object { $_.node }
                )

                Write-Verbose (
                    "Group: {0} | Page: {1} | Records: {2}" -f
                    $Group.ComputerGroupName,
                    $PageNumber,
                    $Nodes.Count
                )

                foreach ($Node in $Nodes) {

                    [PSCustomObject]@{
                        ComputerName         = $Node.name
                        EndpointId           = $Node.id
                        ComputerGroupId      = $Group.ComputerGroupId
                        ComputerGroupName    = $Group.ComputerGroupName
                        MaintenanceWindowId  = $Group.MaintenanceWindowId
                        MaintenanceWindow    = $Group.MaintenanceWindowName
                        CollectedAt          = Get-Date
                    }
                }

                $HasNextPage = [bool]$Endpoints.pageInfo.hasNextPage
                $Cursor = $Endpoints.pageInfo.endCursor

                if ($HasNextPage) {

                    if ([string]::IsNullOrWhiteSpace($Cursor)) {
                        throw "GraphQL pagination reported more records without a cursor."
                    }

                    if ($SeenCursors.ContainsKey($Cursor)) {
                        throw "Repeated pagination cursor detected."
                    }

                    $SeenCursors[$Cursor] = $true
                }
            }
            catch {

                $Status = $null

                if ($_.Exception.Response) {
                    $Status = [int]$_.Exception.Response.StatusCode
                }

                $Details = if ($null -ne $Status) {
                    "HTTP $Status"
                }
                else {
                    $_.Exception.Message
                }

                throw (
                    "Computer-group membership query failed for '{0}': {1}" -f
                    $Group.ComputerGroupName,
                    $Details
                )
            }
            finally {
                $Headers = $null
            }

        } while ($HasNextPage)
    }
}



function Get-GCHTaniumPatchMode {
    <#
    .SYNOPSIS
        Classifies Tanium endpoints as AutoPatch or ManualPatch.

    .DESCRIPTION
        Correlates endpoint memberships across:
          - Maintenance-window computer groups
          - AutoPatch deployment-targeting group
          - ManualPatch deployment-targeting group

        Uses already collected PowerShell objects.
        No API requests or configuration changes.

        This describes group membership, not confirmed
        deployment applicability or installation behaviour.

    .EXAMPLE
        Get-GCHTaniumPatchMode `
            -Members $AllMembers `
            -AutoPatchMembers $AutoMembers `
            -ManualPatchMembers $ManualMembers |
            Out-GridView
    #>

    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object[]]$Members,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [object[]]$AutoPatchMembers,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [object[]]$ManualPatchMembers
    )

    function Get-EndpointKey {
        param($Record)

        if ($null -ne $Record.EndpointId -and
            -not [string]::IsNullOrWhiteSpace(
                [string]$Record.EndpointId
            )) {
            return "ID:$($Record.EndpointId)"
        }

        if (-not [string]::IsNullOrWhiteSpace(
            [string]$Record.ComputerName
        )) {
            return "NAME:$(
                $Record.ComputerName.Trim().ToLowerInvariant()
            )".Replace("`n", "").Replace(" ", "")
        }

        return $null
    }

    # Build lookup tables for deployment-targeting groups
    $AutoLookup = @{}
    $ManualLookup = @{}

    foreach ($Record in $AutoPatchMembers) {
        $Key = Get-EndpointKey $Record

        if ($Key) {
            $AutoLookup[$Key] = $true
        }
    }

    foreach ($Record in $ManualPatchMembers) {
        $Key = Get-EndpointKey $Record

        if ($Key) {
            $ManualLookup[$Key] = $true
        }
    }

    # Group maintenance-window memberships by endpoint
    $EndpointRecords = @(
        $Members |
            Where-Object {
                $null -ne (Get-EndpointKey $_)
            } |
            Group-Object -Property {
                Get-EndpointKey $_
            }
    )

    foreach ($Endpoint in $EndpointRecords) {

        $Key = $Endpoint.Name
        $Records = @($Endpoint.Group)
        $First = $Records[0]

        $IsAuto = $AutoLookup.ContainsKey($Key)
        $IsManual = $ManualLookup.ContainsKey($Key)

        $PatchMode = if ($IsAuto -and $IsManual) {
            "Both - Review"
        }
        elseif ($IsAuto) {
            "AutoPatch"
        }
        elseif ($IsManual) {
            "ManualPatch"
        }
        else {
            "Unclassified"
        }

        $Groups = @(
            $Records |
                Select-Object -ExpandProperty ComputerGroupName |
                Where-Object { $_ } |
                Sort-Object -Unique
        )

        $WindowIds = @(
            $Records |
                Select-Object -ExpandProperty MaintenanceWindowId |
                Where-Object { $null -ne $_ } |
                Sort-Object -Unique
        )

        $Windows = @(
            $Records |
                Select-Object -ExpandProperty MaintenanceWindow |
                Where-Object { $_ } |
                Sort-Object -Unique
        )

        [PSCustomObject]@{
            ComputerName       = $First.ComputerName
            EndpointId         = $First.EndpointId
            PatchMode          = $PatchMode
            AutoPatchMember    = $IsAuto
            ManualPatchMember  = $IsManual
            ComputerGroupCount = $Groups.Count
            ComputerGroups     = $Groups -join "; "
            MaintenanceWindows = $Windows -join "; "
            MaintenanceWindowIds = $WindowIds -join ", "
            CollectedAt        = Get-Date
        }
    }
}



function Get-GCHTaniumPatchDeployment {
    <#
    .SYNOPSIS
        Retrieves Tanium Patch deployment configuration.

    .DESCRIPTION
        Queries an individual Tanium Patch deployment by ID
        using the existing authenticated API connection.

        Read-only. Does not create, change, stop or trigger
        deployments.

        The -Raw switch returns the original API response,
        useful for discovering deployment properties.

    .PARAMETER Id
        Tanium Patch deployment ID.

    .PARAMETER Raw
        Returns the complete parsed API response.

    .EXAMPLE
        Get-GCHTaniumPatchDeployment -Id 14

    .EXAMPLE
        Get-GCHTaniumPatchDeployment -Id 14 -Raw |
            Format-List *
    #>

    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateRange(1, 2147483647)]
        [int]$Id,

        [switch]$Raw
    )

    if (-not (Get-GCHTaniumConnection).Connected) {
        throw "Not connected. Run Connect-GCHTanium first."
    }

    $Endpoint = "/plugin/products/patch/v1/deployments/$Id"

    Write-Verbose "Retrieving Patch deployment ID $Id."

    $Response = Invoke-GCHTaniumApi `
        -Endpoint $Endpoint `
        -ErrorAction Stop

    if ($null -eq $Response) {
        throw "Deployment ID $Id returned an empty API response."
    }

    if ($Raw) {
        return $Response
    }

    # Some APIs return the record directly, while others
    # wrap it in a data or deployment property.
    $Deployment = $Response

    if ($null -ne $Response.PSObject.Properties['deployment']) {
        $Deployment = $Response.deployment
    }
    elseif ($null -ne $Response.PSObject.Properties['data']) {
        $Deployment = $Response.data
    }

    if ($null -eq $Deployment -or
        $Deployment -is [System.Array]) {
        throw "Unexpected deployment response. Retry using -Raw."
    }

    # Preserve the original deployment object.
    # We will normalize its fields after verifying the
    # response schema in our Tanium environment.
    return $Deployment
}




function Get-GCHTaniumPatchDeploymentAssignment {
    <#
    .SYNOPSIS
        Correlates Tanium patch modes with deployment targets.

    .DESCRIPTION
        Joins previously collected patch-mode classifications
        with Tanium Patch deployment configuration.

        Returns one row per endpoint/deployment match.
        Unmatched endpoints are retained.

        Matching targeting groups does not prove that the
        endpoint has received or executed the deployment.

    .EXAMPLE
        Get-GCHTaniumPatchDeploymentAssignment `
            -PatchModes $PatchModes `
            -Deployments @($AutoDeployment, $ManualDeployment)
    #>

    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object[]]$PatchModes,

        [Parameter(Mandatory)]
        [object[]]$Deployments
    )

    foreach ($Server in $PatchModes) {

        $MatchingGroups = @()

        if ($Server.AutoPatchMember) {
            $MatchingGroups += 505077
        }

        if ($Server.ManualPatchMember) {
            $MatchingGroups += 505080
        }

        $Matches = @(
            foreach ($Deployment in $Deployments) {

                $Targets = @(
                    $Deployment.targetedComputerGroupIds
                )

                $MatchedIds = @(
                    foreach ($Target in $Targets) {
                        if (
                            [string]$Target -in @(
                                $MatchingGroups |
                                    ForEach-Object { [string]$_ }
                            )
                        ) {
                            $Target
                        }
                    }
                )

                if ($MatchedIds.Count -gt 0) {
                    [PSCustomObject]@{
                        Deployment    = $Deployment
                        MatchedGroups = $MatchedIds
                    }
                }
            }
        )

        if ($Matches.Count -eq 0) {

            [PSCustomObject]@{
                ComputerName                = $Server.ComputerName
                EndpointId                  = $Server.EndpointId
                PatchMode                   = $Server.PatchMode
                DeploymentId                = $null
                DeploymentName              = $null
                DeploymentStatus            = "No matching deployment"
                FrequencyType               = $null
                RestartEnabled              = $null
                OverrideMaintenanceWindows  = $null
                DownloadImmediately         = $null
                MatchedTargetGroupIds       = $null
                TargetingAssessment         = "Unmatched"
            }

            continue
        }

        foreach ($Match in $Matches) {

            $Deployment = $Match.Deployment

            [PSCustomObject]@{
                ComputerName               = $Server.ComputerName
                EndpointId                 = $Server.EndpointId
                PatchMode                  = $Server.PatchMode

                DeploymentId               = $Deployment.id
                DeploymentName             = $Deployment.name
                DeploymentStatus           = $Deployment.statusLabel
                FrequencyType              = $Deployment.frequencyType

                RestartEnabled             = $Deployment.restart
                OverrideMaintenanceWindows = $Deployment.overrideMaintenanceWindows
                DownloadImmediately        = $Deployment.downloadImmediately

                MatchedTargetGroupIds      = (
                    $Match.MatchedGroups -join ", "
                )

                TargetingAssessment        = if (
                    $Deployment.isActive -and
                    -not $Deployment.isEnded
                ) {
                    "Active configuration match"
                }
                else {
                    "Inactive configuration match"
                }
            }
        }
    }
}




function Get-GCHTaniumAgentHealth {
    <#
    .SYNOPSIS
        Retrieves Tanium endpoint check-in health.

    .DESCRIPTION
        Queries Tanium Gateway for endpoints in a computer
        group and retrieves their last-seen timestamps.

        Classifies reporting freshness using configurable
        thresholds.

        This is a connectivity/freshness assessment, not
        confirmation that Tanium Patch is functioning.

        Read-only. No endpoint actions are performed.

    .PARAMETER ComputerGroupName
        Exact Tanium computer-group name.

    .PARAMETER WarningHours
        Age in hours after which a check-in is stale.

    .PARAMETER CriticalHours
        Age in hours after which the status is critical.

    .PARAMETER PageSize
        Number of endpoints requested per page.

    .EXAMPLE
        Get-GCHTaniumAgentHealth `
            -ComputerGroupName "GCHHS AutoPatch" |
            Out-GridView
    #>

    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$ComputerGroupName,

        [ValidateRange(1, 8760)]
        [int]$WarningHours = 24,

        [ValidateRange(1, 8760)]
        [int]$CriticalHours = 72,

        [ValidateRange(1, 100)]
        [int]$PageSize = 100
    )

    if ($CriticalHours -le $WarningHours) {
        throw "CriticalHours must be greater than WarningHours."
    }

    if (-not (Get-GCHTaniumConnection).Connected) {
        throw "Not connected. Run Connect-GCHTanium first."
    }

    $GatewayUri = (
        $script:GCHTaniumConnection.ApiUrl.TrimEnd('/') +
        '/plugin/products/gateway/graphql'
    )

    $Headers = @{
        session = $script:GCHTaniumConnection.Token
        Accept  = 'application/json'
    }

    $CollectedAt = [datetimeoffset]::UtcNow
    $Cursor = $null
    $SeenCursors = @{}
    $PageNumber = 0

    # Encode computer-group name for GraphQL.
    $EncodedName = ConvertTo-Json `
        -InputObject $ComputerGroupName `
        -Compress

    Write-Verbose "Collecting agent health: $ComputerGroupName"

    do {
        $PageNumber++

        if ($PageNumber -gt 100) {
            throw "Pagination safety limit exceeded."
        }

        $AfterClause = ""

        if ($null -ne $Cursor) {
            $EncodedCursor = ConvertTo-Json `
                -InputObject ([string]$Cursor) `
                -Compress

            $AfterClause = ", after: $EncodedCursor"
        }

        # Only retrieve endpoint identity and last-seen data.
        $Query = (
            'query {' +
            ' endpoints(' +
            'first: ' + $PageSize +
            $AfterClause +
            ', filter: { memberOf: { name: ' +
            $EncodedName +
            ' } }' +
            ') {' +
            ' edges {' +
            ' node {' +
            ' id' +
            ' name' +
            ' computerID' +
            ' eidLastSeen' +
            ' }' +
            ' }' +
            ' pageInfo { hasNextPage endCursor }' +
            ' }' +
            '}'
        )

        $Body = @{
            query = $Query
        } | ConvertTo-Json -Depth 5 -Compress

        try {
            $Response = Invoke-WebRequest `
                -Uri $GatewayUri `
                -Method Post `
                -Body $Body `
                -ContentType 'application/json' `
                -Headers $Headers `
                -Proxy $script:GCHTaniumConnection.ProxyUrl `
                -ProxyCredential $script:GCHTaniumConnection.ProxyCredential `
                -UseBasicParsing `
                -TimeoutSec 60 `
                -ErrorAction Stop

            if ($Response.Headers['Content-Type'] -notmatch 'json') {
                throw "Gateway returned a non-JSON response."
            }

            $Result = $Response.Content | ConvertFrom-Json

            if ($Result.errors) {
                $Messages = @(
                    $Result.errors |
                        ForEach-Object { $_.message }
                ) -join '; '

                throw "GraphQL errors: $Messages"
            }

            if ($null -eq $Result.data -or
                $null -eq $Result.data.endpoints) {
                throw "Gateway response missing data.endpoints."
            }
        }
        catch {
            throw (
                "Agent health query failed for group '{0}', page {1}: {2}" -f
                $ComputerGroupName,
                $PageNumber,
                $_.Exception.Message
            )
        }

        $Connection = $Result.data.endpoints

        $Nodes = @(
            $Connection.edges |
                Where-Object { $null -ne $_.node } |
                ForEach-Object { $_.node }
        )

        Write-Verbose (
            "Page {0}: {1} endpoints" -f
            $PageNumber, $Nodes.Count
        )

        foreach ($Node in $Nodes) {

            $LastSeen = $null
            $AgeHours = $null
            $Status = "Unknown"
            $Assessment = "No valid last-seen data available."

            if (-not [string]::IsNullOrWhiteSpace(
                [string]$Node.eidLastSeen
            )) {
                $ParsedDate = [datetimeoffset]::MinValue

                $ValidDate = [datetimeoffset]::TryParse(
                    [string]$Node.eidLastSeen,
                    [ref]$ParsedDate
                )

                if ($ValidDate) {
                    $LastSeen = $ParsedDate

                    $AgeHours = [math]::Round(
                        ($CollectedAt - $ParsedDate.ToUniversalTime()).TotalHours,
                        2
                    )

                    if ($AgeHours -lt 0) {
                        $Status = "Unknown"
                        $Assessment = "Last-seen timestamp is in the future."
                    }
                    elseif ($AgeHours -ge $CriticalHours) {
                        $Status = "Critical"
                        $Assessment = "No recent Tanium check-in. Investigate connectivity and client state."
                    }
                    elseif ($AgeHours -ge $WarningHours) {
                        $Status = "Stale"
                        $Assessment = "Tanium check-in exceeds warning threshold."
                    }
                    else {
                        $Status = "Recent"
                        $Assessment = "Endpoint reported within the configured threshold."
                    }
                }
            }

            [PSCustomObject]@{
                ComputerName     = $Node.name
                EndpointId       = $Node.id
                ComputerId       = $Node.computerID
                ComputerGroup    = $ComputerGroupName
                LastSeen         = $LastSeen
                HoursSinceSeen   = $AgeHours
                AgentStatus      = $Status
                Assessment       = $Assessment
                WarningHours     = $WarningHours
                CriticalHours    = $CriticalHours
                CollectedAt      = $CollectedAt
            }
        }

        $HasNextPage = [bool]$Connection.pageInfo.hasNextPage
        $Cursor = $Connection.pageInfo.endCursor

        if ($HasNextPage) {

            if ([string]::IsNullOrWhiteSpace($Cursor)) {
                throw "Gateway pagination returned no next cursor."
            }

            if ($SeenCursors.ContainsKey($Cursor)) {
                throw "Gateway returned a repeated pagination cursor."
            }

            $SeenCursors[$Cursor] = $true
        }

    } while ($HasNextPage)
}



function Get-GCHTaniumPatchReadiness {
    <#
    .SYNOPSIS
        Assesses baseline Tanium pre-patch readiness.

    .DESCRIPTION
        Correlates deployment assignments with endpoint
        check-in health.

        Checks:
          - Patch-mode classification
          - Deployment configuration matching
          - Active deployment configuration
          - Agent check-in freshness

        Readiness is preliminary. Patch applicability,
        pending reboot, Patch scan health, endpoint
        deployment receipt and execution are not yet checked.

        Read-only; uses previously collected objects.

    .EXAMPLE
        Get-GCHTaniumPatchReadiness `
            -Assignments $Assignments `
            -AgentHealth $AgentHealth |
            Out-GridView
    #>

    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object[]]$Assignments,

        [Parameter(Mandatory)]
        [object[]]$AgentHealth
    )

    function Get-GCHEndpointKey {
        param($Record)

        if (-not [string]::IsNullOrWhiteSpace(
            [string]$Record.EndpointId
        )) {
            return "ID:$($Record.EndpointId)"
        }

        if (-not [string]::IsNullOrWhiteSpace(
            [string]$Record.ComputerName
        )) {
            return "NAME:$($Record.ComputerName.Trim().ToLowerInvariant())"
        }

        return $null
    }

    # Build agent-health lookup
    $HealthLookup = @{}

    foreach ($Health in $AgentHealth) {
        $Key = Get-GCHEndpointKey $Health

        if ($Key) {
            $HealthLookup[$Key] = $Health
        }
    }

    foreach ($Assignment in $Assignments) {

        $Key = Get-GCHEndpointKey $Assignment

        $Health = $null

        if ($Key -and $HealthLookup.ContainsKey($Key)) {
            $Health = $HealthLookup[$Key]
        }

        $Findings = New-Object 'System.Collections.Generic.List[string]'
        $Actions = New-Object 'System.Collections.Generic.List[string]'

        $Assessment = "Baseline Passed"
        $Severity = 0

        # ----------------------------------------------------
        # Patch mode assessment
        # ----------------------------------------------------

        switch ([string]$Assignment.PatchMode) {

            "AutoPatch" { }

            "ManualPatch" { }

            "Both - Review" {
                $Severity = [math]::Max($Severity, 2)

                $Findings.Add(
                    "Endpoint matches both AutoPatch and ManualPatch."
                )

                $Actions.Add(
                    "Review deployment-targeting group membership."
                )
            }

            default {
                $Severity = [math]::Max($Severity, 1)

                $Findings.Add(
                    "Patch mode is unknown or unclassified."
                )

                $Actions.Add(
                    "Check AutoPatch/ManualPatch targeting."
                )
            }
        }

        # ----------------------------------------------------
        # Deployment configuration assessment
        # ----------------------------------------------------

        if ($Assignment.TargetingAssessment -eq "Unmatched" -or
            $null -eq $Assignment.DeploymentId) {

            $Severity = [math]::Max($Severity, 2)

            $Findings.Add(
                "No matching Patch deployment configuration."
            )

            $Actions.Add(
                "Verify deployment targeting and group membership."
            )
        }
        elseif ($Assignment.TargetingAssessment -ne
                "Active configuration match") {

            $Severity = [math]::Max($Severity, 2)

            $Findings.Add(
                "Matching deployment is not confirmed active."
            )

            $Actions.Add(
                "Review deployment status in Tanium Patch."
            )
        }

        # ----------------------------------------------------
        # Agent check-in assessment
        # ----------------------------------------------------

        if ($null -eq $Health) {

            $Severity = [math]::Max($Severity, 1)

            $Findings.Add(
                "No agent-health observation in supplied dataset."
            )

            $Actions.Add(
                "Collect current endpoint check-in evidence."
            )
        }
        else {

            switch ([string]$Health.AgentStatus) {

                "Recent" { }

                "Stale" {
                    $Severity = [math]::Max($Severity, 2)

                    $Findings.Add(
                        "Tanium check-in exceeds warning threshold."
                    )

                    $Actions.Add(
                        "Check endpoint availability and Tanium Client connectivity."
                    )
                }

                "Critical" {
                    $Severity = [math]::Max($Severity, 3)

                    $Findings.Add(
                        "Tanium check-in exceeds critical threshold."
                    )

                    $Actions.Add(
                        "Investigate endpoint availability, Tanium Client service and connectivity."
                    )
                }

                default {
                    $Severity = [math]::Max($Severity, 1)

                    $Findings.Add(
                        "Agent check-in status could not be determined."
                    )

                    $Actions.Add(
                        "Verify endpoint identity and check-in timestamp."
                    )
                }
            }
        }

        # ----------------------------------------------------
        # Final preliminary assessment
        # ----------------------------------------------------

        switch ($Severity) {
            0 {
                $Assessment = "Baseline Passed"
            }
            1 {
                $Assessment = "Unknown"
            }
            2 {
                $Assessment = "Warning"
            }
            3 {
                $Assessment = "Critical"
            }
        }

        if ($Findings.Count -eq 0) {
            $Findings.Add(
                "Deployment targeting matched and agent check-in is recent."
            )

            $Actions.Add(
                "Continue with Patch-specific readiness checks."
            )
        }

        [PSCustomObject]@{
            ComputerName                = $Assignment.ComputerName
            EndpointId                  = $Assignment.EndpointId
            PatchMode                   = $Assignment.PatchMode
            DeploymentId                = $Assignment.DeploymentId
            DeploymentName              = $Assignment.DeploymentName
            DeploymentStatus            = $Assignment.DeploymentStatus
            FrequencyType               = $Assignment.FrequencyType
            RestartEnabled              = $Assignment.RestartEnabled
            OverrideMaintenanceWindows  = $Assignment.OverrideMaintenanceWindows
            AgentStatus                 = if ($Health) {
                $Health.AgentStatus
            } else {
                "Not Collected"
            }
            LastSeen                    = if ($Health) {
                $Health.LastSeen
            } else {
                $null
            }
            HoursSinceSeen              = if ($Health) {
                $Health.HoursSinceSeen
            } else {
                $null
            }
            Readiness                   = $Assessment
            Severity                    = $Severity
            Findings                    = ($Findings -join "; ")
            RecommendedActions          = ($Actions -join "; ")
            AssessmentScope             = "Baseline Only"
            AssessedAt                  = Get-Date
        }
    }
}





function Invoke-GCHTaniumPrePatchAudit {
    <#
    .SYNOPSIS
        Runs the GCH Tanium one-command Pre-Patch Audit.

    .DESCRIPTION
        Collects maintenance-window mappings, computer-group
        members, AutoPatch/ManualPatch membership, deployment
        configuration and Tanium agent check-in information.

        Correlates the data, performs baseline readiness checks
        and generates the interactive Pre-Patch HTML dashboard.

        All Tanium operations are read-only.

    .PARAMETER ComputerGroup
        Exact maintenance-window computer-group name.

    .PARAMETER AllEnforcedGroups
        Audit all GCHHS maintenance-window computer groups.

    .PARAMETER AutoDeploymentId
        AutoPatch deployment ID. Default: 14.

    .PARAMETER ManualDeploymentId
        ManualPatch deployment ID. Default: 15.

    .PARAMETER Path
        Optional HTML report output path.

    .PARAMETER Open
        Open the generated report in the default browser.

    .EXAMPLE
        Invoke-GCHTaniumPrePatchAudit `
            -ComputerGroup "GCHHS Week 2 Production Non-Critical Patching 6pm" `
            -Open

    .EXAMPLE
        Invoke-GCHTaniumPrePatchAudit -AllEnforcedGroups -Open
    #>

    [CmdletBinding(DefaultParameterSetName = 'Single')]
    param(
        [Parameter(
            Mandatory,
            ParameterSetName = 'Single'
        )]
        [ValidateNotNullOrEmpty()]
        [string]$ComputerGroup,

        [Parameter(
            Mandatory,
            ParameterSetName = 'All'
        )]
        [switch]$AllEnforcedGroups,

        [ValidateRange(1, 2147483647)]
        [int]$AutoDeploymentId = 14,

        [ValidateRange(1, 2147483647)]
        [int]$ManualDeploymentId = 15,

        [string]$Path,

        [switch]$Open
    )

    $ErrorActionPreference = 'Stop'
    $StartedAt = Get-Date

    Write-Host ""
    Write-Host "GCH Infrastructure | Tanium Pre-Patch Audit" -ForegroundColor Cyan
    Write-Host ("-" * 78) -ForegroundColor DarkGray

    # --------------------------------------------------------
    # 1. CONNECTION
    # --------------------------------------------------------

    if (-not (Get-GCHTaniumConnection).Connected) {
        Write-Host "Connecting to Tanium..."
        Connect-GCHTanium | Out-Null
    }
    else {
        Write-Host "Using cached Tanium connection."
    }

    # --------------------------------------------------------
    # 2. MAINTENANCE-WINDOW MAPPINGS
    # --------------------------------------------------------

    Write-Host "[1/7] Collecting maintenance-window mappings..."

    $AllMappings = @(
        Get-GCHTaniumWindowEnforcement `
            -IncludeUnassigned `
            -ErrorAction Stop
    )

    if ($AllMappings.Count -eq 0) {
        throw "No maintenance-window mappings returned."
    }

    if ($AllEnforcedGroups) {
        $Mappings = $AllMappings

        $TargetGroups = @(
            $Mappings |
                Where-Object {
                    $_.ComputerGroupName -like 'GCHHS*' -and
                    $null -ne $_.ComputerGroupId
                } |
                Select-Object ComputerGroupId, ComputerGroupName -Unique
        )
    }
    else {
        $Mappings = @(
            $AllMappings |
                Where-Object {
                    $_.ComputerGroupName -eq $ComputerGroup
                }
        )

        if ($Mappings.Count -eq 0) {
            throw "Computer group '$ComputerGroup' has no matching maintenance-window enforcement."
        }

        $TargetGroups = @(
            $Mappings |
                Select-Object ComputerGroupId, ComputerGroupName -Unique
        )
    }

    if ($TargetGroups.Count -eq 0) {
        throw "No target computer groups identified."
    }

    Write-Host "Target groups: $($TargetGroups.Count)"

    # --------------------------------------------------------
    # 3. SERVER MEMBERSHIP
    # --------------------------------------------------------

    Write-Host "[2/7] Collecting server memberships..."

    $Members = @(
        foreach ($Group in $TargetGroups) {

            $GroupMappings = @(
                $Mappings |
                    Where-Object {
                        [string]$_.ComputerGroupId -eq
                        [string]$Group.ComputerGroupId
                    }
            )

            $GroupMembers = @(
                Get-GCHTaniumComputerGroupMember `
                    -ComputerGroupName $Group.ComputerGroupName `
                    -ErrorAction Stop
            )

            Write-Verbose (
                "{0}: {1} members" -f
                $Group.ComputerGroupName,
                $GroupMembers.Count
            )

            # Preserve all associated maintenance windows.
            foreach ($Member in $GroupMembers) {
                foreach ($Mapping in $GroupMappings) {
                    [PSCustomObject]@{
                        ComputerName        = $Member.ComputerName
                        EndpointId          = $Member.EndpointId
                        ComputerGroupId     = $Group.ComputerGroupId
                        ComputerGroupName   = $Group.ComputerGroupName
                        MaintenanceWindowId = $Mapping.MaintenanceWindowId
                        MaintenanceWindow   = $Mapping.MaintenanceWindowName
                        CollectedAt         = Get-Date
                    }
                }
            }
        }
    )

    if ($Members.Count -eq 0) {
        throw "No server memberships returned. Report generation stopped."
    }

    # --------------------------------------------------------
    # 4. DEPLOYMENT CONFIGURATION
    # --------------------------------------------------------

    Write-Host "[3/7] Collecting Patch deployments..."

    $AutoDeployment = Get-GCHTaniumPatchDeployment `
        -Id $AutoDeploymentId -ErrorAction Stop

    $ManualDeployment = Get-GCHTaniumPatchDeployment `
        -Id $ManualDeploymentId -ErrorAction Stop

    # Resolve names automatically from deployment target groups.
    $AutoTarget = @(
        $AutoDeployment.taniumGroups |
            Where-Object {
                [string]$_.id -eq '505077'
            }
    )

    $ManualTarget = @(
        $ManualDeployment.taniumGroups |
            Where-Object {
                [string]$_.id -eq '505080'
            }
    )

    if ($AutoTarget.Count -ne 1 -or
        $ManualTarget.Count -ne 1) {
        throw "Expected AutoPatch/ManualPatch targeting groups were not found in deployment configuration."
    }

    $AutoGroupName = [string]$AutoTarget[0].name
    $ManualGroupName = [string]$ManualTarget[0].name

    Write-Host "AutoPatch group  : $AutoGroupName"
    Write-Host "ManualPatch group: $ManualGroupName"

    # --------------------------------------------------------
    # 5. PATCH-MODE CLASSIFICATION
    # --------------------------------------------------------

    Write-Host "[4/7] Classifying AutoPatch/ManualPatch..."

    $AutoMembers = @(
        Get-GCHTaniumComputerGroupMember `
            -ComputerGroupName $AutoGroupName `
            -ErrorAction Stop
    )

    $ManualMembers = @(
        Get-GCHTaniumComputerGroupMember `
            -ComputerGroupName $ManualGroupName `
            -ErrorAction Stop
    )

    if ($AutoMembers.Count -eq 0 -and
        $ManualMembers.Count -eq 0) {
        throw "Neither Patch targeting group returned members."
    }

    $PatchModes = @(
        Get-GCHTaniumPatchMode `
            -Members $Members `
            -AutoPatchMembers $AutoMembers `
            -ManualPatchMembers $ManualMembers `
            -ErrorAction Stop
    )

    $Assignments = @(
        Get-GCHTaniumPatchDeploymentAssignment `
            -PatchModes $PatchModes `
            -Deployments @($AutoDeployment, $ManualDeployment) `
            -ErrorAction Stop
    )

    # --------------------------------------------------------
    # 6. AGENT HEALTH
    # --------------------------------------------------------

    Write-Host "[5/7] Collecting Tanium agent check-in data..."

    $AgentHealthRaw = @(
        foreach ($Group in $TargetGroups) {

            $Health = @(
                Get-GCHTaniumAgentHealth `
                    -ComputerGroupName $Group.ComputerGroupName `
                    -ErrorAction Stop
            )

            if ($Health.Count -eq 0) {
                throw "No agent-health records returned for '$($Group.ComputerGroupName)'."
            }

            $Health
        }
    )

    # Remove duplicate observations for endpoints that belong
    # to more than one group in this collection.
    $AgentHealth = @(
        $AgentHealthRaw |
            Group-Object EndpointId |
            ForEach-Object {
                $_.Group |
                    Sort-Object CollectedAt -Descending |
                    Select-Object -First 1
            }
    )

    # --------------------------------------------------------
    # 7. BASELINE READINESS
    # --------------------------------------------------------

    Write-Host "[6/7] Assessing pre-patch readiness..."

    $Readiness = @(
        Get-GCHTaniumPatchReadiness `
            -Assignments $Assignments `
            -AgentHealth $AgentHealth `
            -ErrorAction Stop
    )

    if ($Readiness.Count -eq 0) {
        throw "No readiness assessment records returned."
    }

    # --------------------------------------------------------
    # 8. HTML REPORT
    # --------------------------------------------------------

    Write-Host "[7/7] Generating HTML dashboard..."

    if ([string]::IsNullOrWhiteSpace($Path)) {

        $Stamp = Get-Date -Format "yyyyMMdd-HHmmss"

        $ScopeName = if ($AllEnforcedGroups) {
            "All-GCHHS-Groups"
        }
        else {
            $ComputerGroup -replace '[^a-zA-Z0-9_-]', '-'
        }

        $FileName = "GCH-Tanium-PrePatch-$ScopeName-$Stamp.html"

        $Path = Join-Path $env:TEMP $FileName
    }

    
# --------------------------------------------------------
# Save the collected evidence BEFORE HTML generation
# --------------------------------------------------------

    $SnapshotPath = [System.IO.Path]::ChangeExtension(
        $Path,
        ".json"
    )

    $AuditScope = if ($AllEnforcedGroups) {
        "All GCHHS Patching Groups"
    }
    else {
        $ComputerGroup
    }

    $SnapshotFile = Export-GCHTaniumAuditSnapshot `
        -Mappings $Mappings `
        -Members $Members `
        -PatchModes $PatchModes `
        -Assignments $Assignments `
        -AgentHealth $AgentHealth `
        -Readiness $Readiness `
        -Scope $AuditScope `
        -Path $SnapshotPath `
        -ErrorAction Stop

    Write-Host "Audit evidence saved before report rendering." -ForegroundColor Green


    $Report = Export-GCHTaniumPrePatchHtmlReport `
        -Mappings $Mappings `
        -Members $Members `
        -PatchModes $PatchModes `
        -Assignments $Assignments `
        -AgentHealth $AgentHealth `
        -Readiness $Readiness `
        -Path $Path `
        -Open:$Open `
        -ErrorAction Stop

    # --------------------------------------------------------
    # 9. COLLECTION SUMMARY
    # --------------------------------------------------------

    $UniqueServers = @(
        $Members |
            Select-Object -ExpandProperty EndpointId -Unique
    ).Count

    $Findings = @(
        $Readiness |
            Where-Object {
                $_.Readiness -ne 'Baseline Passed'
            } |
            Select-Object -ExpandProperty EndpointId -Unique
    ).Count

    $Elapsed = [math]::Round(
        ((Get-Date) - $StartedAt).TotalSeconds, 2
    )

    Write-Host ""
    Write-Host "GCH Infrastructure | Pre-Patch Audit Summary" -ForegroundColor Cyan
    Write-Host ("-" * 78) -ForegroundColor DarkGray

    Write-Host "Computer Groups    : $($TargetGroups.Count)"
    Write-Host "Membership Records : $($Members.Count)"
    Write-Host "Unique Endpoints   : $UniqueServers"
    Write-Host "Deployment Matches : $($Assignments.Count)"
    Write-Host "Agent Observations : $($AgentHealth.Count)"
    Write-Host "Endpoints to Review: $Findings"
    Write-Host "Collection Seconds : $Elapsed"

    Write-Host ""
    Write-Host "HTML Report: $($Report.FullName)" -ForegroundColor Green

    return $Report
}





function Export-GCHTaniumAuditSnapshot {
    <#
    .SYNOPSIS
        Saves a point-in-time GCH Tanium audit dataset.

    .DESCRIPTION
        Saves maintenance windows, memberships, patch modes,
        deployment assignments, agent health and readiness
        to a JSON snapshot.

        Includes collection coverage information.
        Does not query Tanium or modify any endpoint.

    .EXAMPLE
        Export-GCHTaniumAuditSnapshot `
            -Mappings $Mappings `
            -Members $AllMembers `
            -PatchModes $PatchModes `
            -Assignments $Assignments `
            -AgentHealth $AgentHealth `
            -Readiness $Readiness `
            -Path "C:\Reports\PrePatch.json"
    #>

    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object[]]$Mappings,

        [Parameter(Mandatory)]
        [object[]]$Members,

        [Parameter(Mandatory)]
        [object[]]$PatchModes,

        [Parameter(Mandatory)]
        [object[]]$Assignments,

        [Parameter(Mandatory)]
        [object[]]$AgentHealth,

        [Parameter(Mandatory)]
        [object[]]$Readiness,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$Path,

        [string]$Scope = "GCHHS",

        [switch]$PassThru
    )

    function Get-SnapshotEndpointKey {
        param($Record)

        if ($null -eq $Record) {
            return $null
        }

        $Id = [string]$Record.EndpointId

        if (-not [string]::IsNullOrWhiteSpace($Id)) {
            return "ID:$($Id.Trim().ToLowerInvariant())"
        }

        $Name = [string]$Record.ComputerName

        if (-not [string]::IsNullOrWhiteSpace($Name)) {
            return "NAME:$($Name.Trim().ToLowerInvariant())"
        }

        return $null
    }

    # --------------------------------------------------------
    # Build endpoint identity lookup tables
    # --------------------------------------------------------

    $MemberLookup = @{}
    $HealthLookup = @{}
    $ReadinessLookup = @{}

    foreach ($Record in $Members) {
        $Key = Get-SnapshotEndpointKey $Record
        if ($Key) {
            $MemberLookup[$Key] = $Record
        }
    }

    foreach ($Record in $AgentHealth) {
        $Key = Get-SnapshotEndpointKey $Record
        if ($Key) {
            $HealthLookup[$Key] = $true
        }
    }

    foreach ($Record in $Readiness) {
        $Key = Get-SnapshotEndpointKey $Record
        if ($Key) {
            $ReadinessLookup[$Key] = $true
        }
    }

    # --------------------------------------------------------
    # Calculate collection coverage
    # --------------------------------------------------------

    $MissingHealth = @()
    $MissingReadiness = @()

    foreach ($Key in $MemberLookup.Keys) {

        $Server = $MemberLookup[$Key]

        if (-not $HealthLookup.ContainsKey($Key)) {
            $MissingHealth += [PSCustomObject]@{
                ComputerName = $Server.ComputerName
                EndpointId   = $Server.EndpointId
                Reason       = "No matching agent-health record"
            }
        }

        if (-not $ReadinessLookup.ContainsKey($Key)) {
            $MissingReadiness += [PSCustomObject]@{
                ComputerName = $Server.ComputerName
                EndpointId   = $Server.EndpointId
                Reason       = "No matching readiness assessment"
            }
        }
    }

    $UniqueEndpoints = $MemberLookup.Count

    $HealthMatched = $UniqueEndpoints - $MissingHealth.Count
    $ReadinessMatched = $UniqueEndpoints - $MissingReadiness.Count

    $HealthCoveragePercent = if ($UniqueEndpoints -gt 0) {
        [math]::Round(
            100 * $HealthMatched / $UniqueEndpoints, 2
        )
    }
    else { 0 }

    $ReadinessCoveragePercent = if ($UniqueEndpoints -gt 0) {
        [math]::Round(
            100 * $ReadinessMatched / $UniqueEndpoints, 2
        )
    }
    else { 0 }

    # --------------------------------------------------------
    # Construct the snapshot
    # --------------------------------------------------------

    $Snapshot = [ordered]@{
        SchemaVersion = "1.0"

        SnapshotType  = "PrePatch"
        Scope         = $Scope
        CollectedAt   = (Get-Date).ToString("o")
        Source        = "GCH Tanium Cloud API"

        Coverage = [ordered]@{
            MembershipRecords        = $Members.Count
            UniqueEndpoints          = $UniqueEndpoints
            AgentHealthRecords       = $AgentHealth.Count
            HealthMatchedEndpoints   = $HealthMatched
            HealthCoveragePercent    = $HealthCoveragePercent
            MissingHealthCount       = $MissingHealth.Count
            ReadinessRecords         = $Readiness.Count
            ReadinessMatchedEndpoints = $ReadinessMatched
            ReadinessCoveragePercent = $ReadinessCoveragePercent
            MissingReadinessCount    = $MissingReadiness.Count
            Completeness             = if (
                $MissingHealth.Count -eq 0 -and
                $MissingReadiness.Count -eq 0
            ) {
                "Complete"
            }
            else {
                "Partial"
            }
        }

        CollectionIssues = [ordered]@{
            MissingHealth    = $MissingHealth
            MissingReadiness = $MissingReadiness
        }

        Data = [ordered]@{
            MaintenanceWindows = $Mappings
            Members            = $Members
            PatchModes         = $PatchModes
            Assignments        = $Assignments
            AgentHealth        = $AgentHealth
            Readiness          = $Readiness
        }
    }

    # --------------------------------------------------------
    # Save JSON
    # --------------------------------------------------------

    $Directory = Split-Path -Path $Path -Parent

    if ($Directory -and
        -not (Test-Path -LiteralPath $Directory)) {
        New-Item -ItemType Directory `
            -Path $Directory -Force -ErrorAction Stop |
            Out-Null
    }

    $Json = ConvertTo-Json `
        -InputObject $Snapshot `
        -Depth 30

    $Encoding = New-Object System.Text.UTF8Encoding($true)

    $FullPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)

    # Write to a temporary file before replacing the target.
    $TempPath = "$FullPath.tmp"

    try {
        [System.IO.File]::WriteAllText(
            $TempPath,
            $Json,
            $Encoding
        )

        Move-Item -LiteralPath $TempPath `
            -Destination $FullPath `
            -Force -ErrorAction Stop
    }
    finally {
        if (Test-Path -LiteralPath $TempPath) {
            Remove-Item -LiteralPath $TempPath -Force
        }
    }

    Write-Host ""
    Write-Host "GCH Infrastructure | Audit Snapshot" -ForegroundColor Cyan
    Write-Host ("-" * 78) -ForegroundColor DarkGray

    Write-Host "Unique Endpoints   : $UniqueEndpoints"
    Write-Host "Agent Coverage     : $HealthCoveragePercent%"
    Write-Host "Readiness Coverage : $ReadinessCoveragePercent%"
    Write-Host "Missing Health     : $($MissingHealth.Count)"
    Write-Host "Missing Readiness  : $($MissingReadiness.Count)"
    Write-Host "Snapshot Status    : $($Snapshot.Coverage.Completeness)"

    Write-Host ""
    Write-Host "Snapshot saved: $FullPath" -ForegroundColor Green

    if ($MissingHealth.Count -gt 0 -or
        $MissingReadiness.Count -gt 0) {
        Write-Warning "Collection coverage is incomplete. Review snapshot CollectionIssues."
    }

    if ($PassThru) {
        return [PSCustomObject]$Snapshot
    }

    return Get-Item -LiteralPath $FullPath
}




function Import-GCHTaniumAuditSnapshot {
    <#
    .SYNOPSIS
        Loads a previously saved Tanium audit snapshot.

    .EXAMPLE
        $Snapshot = Import-GCHTaniumAuditSnapshot `
            -Path "C:\Reports\PrePatch.json"
    #>

    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateScript({
            if (-not (Test-Path -LiteralPath $_ -PathType Leaf)) {
                throw "Snapshot file does not exist: $_"
            }
            $true
        })]
        [string]$Path
    )

    $Json = Get-Content `
        -LiteralPath $Path `
        -Raw `
        -Encoding UTF8 `
        -ErrorAction Stop

    $Snapshot = $Json | ConvertFrom-Json -ErrorAction Stop

    if ($Snapshot.SnapshotType -ne "PrePatch" -or
        $Snapshot.SchemaVersion -ne "1.0" -or
        $null -eq $Snapshot.Data) {
        throw "Unsupported or invalid GCH Tanium snapshot."
    }

    return $Snapshot
}


function Export-GCHTaniumPrePatchHtmlReport {
    <#
    .SYNOPSIS
        Creates the GCH Tanium Pre-Patch Dashboard from collected read-only snapshots.
    .DESCRIPTION
        Joins maintenance-window enforcement mappings, endpoint memberships,
        patch mode, deployment assignment, agent check-in and readiness assessments.
        Missing inputs are shown as Not collected, never assumed healthy/compliant.
        No Tanium API calls are made by this reporting function.
    .EXAMPLE
        Export-GCHTaniumPrePatchHtmlReport -Mappings $Mappings -Members $AllMembers `
          -PatchModes $PatchModes -Assignments $Assignments `
          -AgentHealth $AgentHealth -Readiness $Readiness -Open
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Mappings,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Members,
        [AllowEmptyCollection()][object[]]$PatchModes = @(),
        [AllowEmptyCollection()][object[]]$Assignments = @(),
        [AllowEmptyCollection()][object[]]$AgentHealth = @(),
        [AllowEmptyCollection()][object[]]$Readiness = @(),
        [string]$Path = (Join-Path $env:TEMP 'GCH-Tanium-PrePatch.html'),
        [switch]$Open
    )

    function H([object]$Value) {
        if ($null -eq $Value) { return '' }
        return [System.Net.WebUtility]::HtmlEncode([string]$Value)
    }
    function Key([object]$Record) {
        if ($null -eq $Record) { return $null }
        $id = [string]$Record.EndpointId
        if (-not [string]::IsNullOrWhiteSpace($id)) { return 'ID:' + $id.Trim().ToLowerInvariant() }
        $name = [string]$Record.ComputerName
        if (-not [string]::IsNullOrWhiteSpace($name)) { return 'NAME:' + $name.Trim().ToLowerInvariant() }
        return $null
    }
    function Clock([object]$Value) {
        if ([string]$Value -match 'T(\d\d:\d\d)') { return $Matches[1] }
        return 'Unknown'
    }
    function IsTrue([object]$Value) { return ($null -ne $Value -and [bool]$Value) }

    if (@($Mappings).Count -eq 0) { throw 'Mappings is empty; collect Get-GCHTaniumWindowEnforcement -IncludeUnassigned first.' }

    # Index by stable endpoint ID (fallback to name where no ID is available).
    $modeByKey = @{}; $healthByKey = @{}; $readyByKey = @{}; $deployByKey = @{}
    foreach ($x in $PatchModes) { $k = Key $x; if ($k) { $modeByKey[$k] = $x } }
    foreach ($x in $AgentHealth) { $k = Key $x; if ($k) { $healthByKey[$k] = $x } }
    foreach ($x in $Readiness) {
        $k = Key $x
        if (-not $k) { continue }
        if (-not $readyByKey.ContainsKey($k) -or [int]$x.Severity -gt [int]$readyByKey[$k].Severity) {
            $readyByKey[$k] = $x
        }
    }
    foreach ($x in $Assignments) {
        $k = Key $x; if (-not $k) { continue }
        if (-not $deployByKey.ContainsKey($k)) {
            $deployByKey[$k] = New-Object 'System.Collections.Generic.List[object]'
        }
        $deployByKey[$k].Add($x)
    }

    $memberKeys = @{}; $groupsByKey = @{}; $countByGroup = @{}
    foreach ($m in $Members) {
        $k = Key $m; if (-not $k) { continue }
        $memberKeys[$k] = $true
        if (-not $groupsByKey.ContainsKey($k)) {
            $groupsByKey[$k] = @{}
        }
        if ($m.ComputerGroupName) { $groupsByKey[$k][([string]$m.ComputerGroupName).ToLowerInvariant()] = $true }
        $g = [string]$m.ComputerGroupId
        if (-not $countByGroup.ContainsKey($g)) { $countByGroup[$g] = 0 }
        $countByGroup[$g]++
    }
    $uniqueCount = $memberKeys.Count
    $overlapKeys = @($groupsByKey.Keys | Where-Object { $groupsByKey[$_].Count -gt 1 })
    $windowCount = @($Mappings | Select-Object -ExpandProperty MaintenanceWindowId -Unique).Count
    $mappedCount = @($Mappings | Where-Object { $null -ne $_.ComputerGroupId }).Count
    $healthCoverage = @($memberKeys.Keys | Where-Object { $healthByKey.ContainsKey($_) }).Count
    $readinessCoverage = @($memberKeys.Keys | Where-Object { $readyByKey.ContainsKey($_) }).Count
    $modeCoverage = @($memberKeys.Keys | Where-Object { $modeByKey.ContainsKey($_) }).Count
    $deploymentCoverage = @($memberKeys.Keys | Where-Object { $deployByKey.ContainsKey($_) }).Count
    $healthIssues = @($memberKeys.Keys | Where-Object {
        $healthByKey.ContainsKey($_) -and $healthByKey[$_].AgentStatus -in @('Stale','Critical','Unknown')
    }).Count

    $mappingByPair = @{}; $mappingByGroup = @{}
    foreach ($map in $Mappings) {
        if ($null -eq $map.ComputerGroupId) { continue }
        $pair = ([string]$map.ComputerGroupId) + '|' + ([string]$map.MaintenanceWindowId)
        $mappingByPair[$pair] = $map
        $mappingByGroup[[string]$map.ComputerGroupId] = $map
    }

    $windowRows = New-Object 'System.Collections.Generic.List[string]'
    foreach ($w in ($Mappings | Sort-Object MaintenanceWindowId,ComputerGroupName)) {
        $gid = [string]$w.ComputerGroupId
        $memberText = if ($null -eq $w.ComputerGroupId) { 'â€”' }
          elseif ($countByGroup.ContainsKey($gid)) { [string]$countByGroup[$gid] }
          else { 'Not collected' }
        $status = if ($null -eq $w.ComputerGroupId) { 'Not assigned' }
          elseif ($w.IsInitialized) { 'Initialized' } else { 'Review' }
        $start = Clock $w.StartTime; $end = Clock $w.EndTime
        $windowRows.Add(('<tr><td>{0}</td><td>{1}</td><td>{2}</td><td>{3}</td><td>{4}</td><td>{5}</td><td>{6}</td><td>{7}</td><td>{8}</td></tr>' -f `
          (H $w.MaintenanceWindowId),(H $w.MaintenanceWindowName),(H $w.OSType),(H $w.ComputerGroupName), `
          (H $w.ComputerGroupId),(H $memberText),(H ($start + 'â€“' + $end)),(H $w.RepeatType),(H $status)))
    }

    $serverRows = New-Object 'System.Collections.Generic.List[string]'
    foreach ($m in ($Members | Sort-Object ComputerName,ComputerGroupName)) {
        $k = Key $m
        if (-not $k) { continue }
        $mode = 'Not collected'; $agent = 'Not collected'; $age = 'â€”'
        $readiness = 'Not assessed'; $findings = 'Readiness not collected'; $actions = 'Collect readiness assessment'
        $deployment = 'Not collected'; $restart = 'Unknown'; $override = 'Unknown'
        if ($modeByKey.ContainsKey($k)) { $mode = [string]$modeByKey[$k].PatchMode }
        if ($healthByKey.ContainsKey($k)) {
            $agent = [string]$healthByKey[$k].AgentStatus
            if ($null -ne $healthByKey[$k].HoursSinceSeen) { $age = [string]$healthByKey[$k].HoursSinceSeen + 'h' }
        }
        if ($readyByKey.ContainsKey($k)) {
            $readiness = [string]$readyByKey[$k].Readiness
            $findings = [string]$readyByKey[$k].Findings
            $actions = [string]$readyByKey[$k].RecommendedActions
        }
        if ($deployByKey.ContainsKey($k)) {
            $ds = @($deployByKey[$k] | Where-Object { $null -ne $_.DeploymentId })
            if ($ds.Count) {
                $deployment = (@($ds | Select-Object -ExpandProperty DeploymentName -Unique) -join '; ')
                $restart = (@($ds | ForEach-Object { if ($null -eq $_.RestartEnabled) { 'Unknown' } elseif ($_.RestartEnabled) { 'Yes' } else { 'No' } } | Select-Object -Unique) -join ' / ')
                $override = (@($ds | ForEach-Object { if ($null -eq $_.OverrideMaintenanceWindows) { 'Unknown' } elseif ($_.OverrideMaintenanceWindows) { 'Yes' } else { 'No' } } | Select-Object -Unique) -join ' / ')
            } else { $deployment = 'No matching deployment' }
        }
        $pair = ([string]$m.ComputerGroupId) + '|' + ([string]$m.MaintenanceWindowId)
        $mapping = $null
        if ($mappingByPair.ContainsKey($pair)) { $mapping = $mappingByPair[$pair] }
        elseif ($mappingByGroup.ContainsKey([string]$m.ComputerGroupId)) { $mapping = $mappingByGroup[[string]$m.ComputerGroupId] }
        $schedule = if ($mapping) { (Clock $mapping.StartTime) + 'â€“' + (Clock $mapping.EndTime) } else { 'Unknown' }
        $overlap = if ($groupsByKey.ContainsKey($k) -and $groupsByKey[$k].Count -gt 1) { 'Multiple groups' } else { 'Single group' }
        $rowClass = if ($overlap -eq 'Multiple groups') { ' class="overlap"' } else { '' }
        $details = 'Endpoint: ' + [string]$m.EndpointId + ' | Group: ' + [string]$m.ComputerGroupName +
          ' | Window: ' + [string]$m.MaintenanceWindow + ' | Mode: ' + $mode +
          ' | Deployment: ' + $deployment + ' | Restart setting: ' + $restart +
          ' | Override window: ' + $override + ' | Last-seen age: ' + $age +
          ' | Finding: ' + $findings + ' | Suggested action: ' + $actions
        $serverRows.Add(('<tr{0}><td><span class="server-name" tabindex="0" data-detail="{1}">{2}</span></td><td>{3}</td><td>{4}</td><td>{5}</td><td>{6}</td><td>{7}</td><td>{8}</td><td>{9}</td><td>{10}</td><td>{11}</td><td>{12}</td></tr>' -f `
            $rowClass,(H $details),(H $m.ComputerName),(H $m.ComputerGroupName),(H $m.MaintenanceWindow), `
            (H $schedule),(H $mode),(H $deployment),(H $restart),(H $agent),(H $age),(H $readiness),(H $overlap)))
    }

    $findingsRows = New-Object 'System.Collections.Generic.List[string]'
    foreach ($k in ($memberKeys.Keys | Sort-Object)) {
        $r = if ($readyByKey.ContainsKey($k)) { $readyByKey[$k] } else { $null }
        $h = if ($healthByKey.ContainsKey($k)) { $healthByKey[$k] } else { $null }
        if (-not $r -and -not $h) { continue }
        $status = if ($r) { [string]$r.Readiness } else { 'Not assessed' }
        $agent = if ($h) { [string]$h.AgentStatus } else { 'Not collected' }
        if ($status -eq 'Baseline Passed' -and $agent -eq 'Recent') { continue }
        $name = if ($r) { $r.ComputerName } else { $h.ComputerName }
        $finding = if ($r) { $r.Findings } else { 'Readiness not collected' }
        $action = if ($r) { $r.RecommendedActions } else { 'Collect readiness assessment' }
        $findingsRows.Add(('<tr><td>{0}</td><td>{1}</td><td>{2}</td><td>{3}</td><td>{4}</td></tr>' -f `
          (H $name),(H $status),(H $agent),(H $finding),(H $action)))
    }
    if (-not $findingsRows.Count) {
        $findingsRows.Add('<tr><td colspan="5">No recorded issues within the supplied assessment data. This does not establish fleet-wide readiness.</td></tr>')
    }

    $generated = H ((Get-Date).ToString('yyyy-MM-dd HH:mm:ss zzz'))
    $note = 'No update applicability, pending-reboot state or Patch scan health collected in this version. "Baseline Passed" is NOT full patch readiness or compliance.'
    $html = @"
<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>GCH | Tanium Pre-Patch Dashboard</title>
<style>
:root{--navy:#173b60;--ink:#213247;--muted:#68788a;--line:#dde5ee;--bg:#f5f7fa}
*{box-sizing:border-box}body{margin:30px;font-family:Segoe UI,Arial,sans-serif;background:var(--bg);color:var(--ink)}
h1,h2{color:var(--navy)}h1{margin-bottom:4px}.sub,.note{color:var(--muted);font-size:12px}
.metrics{display:flex;flex-wrap:wrap;gap:12px;margin:22px 0}.metric{background:white;border:1px solid var(--line);border-radius:8px;padding:15px 20px;min-width:145px}.metric b{display:block;color:var(--navy);font-size:26px}.metric small{color:var(--muted)}
section{margin:28px 0}h2{font-size:20px}.toolbar{display:flex;flex-wrap:wrap;gap:10px;margin:12px 0}input,select,button{font:inherit;font-size:13px;padding:9px;border:1px solid #c4cfda;border-radius:6px;background:white}input{min-width:280px}button{cursor:pointer}button:hover{background:#e7f0fa}
.scroller{overflow-x:auto;border:1px solid var(--line);border-radius:8px;background:white}table{width:100%;border-collapse:collapse;font-size:12px}th{background:var(--navy);color:white;text-align:left;padding:11px;white-space:nowrap;cursor:pointer}td{padding:9px 11px;border-bottom:1px solid #e6edf3;vertical-align:top}tbody tr:nth-child(even){background:#f1f5f9}tbody tr:hover{background:#ddecf8}tr.overlap{background:#fff7e5!important}
.server-name{color:#1464a0;font-weight:600;cursor:help;outline-offset:3px}.status-note{background:white;border-left:3px solid #d6a149;padding:12px;font-size:12px;margin:12px 0}
#detail{display:none;position:fixed;max-width:390px;max-height:60vh;overflow:auto;z-index:100;background:white;border:1px solid #b8c8d8;box-shadow:0 10px 30px #0003;border-radius:9px;padding:13px 16px;font-size:12px;white-space:pre-wrap;overflow-wrap:anywhere;pointer-events:none}
footer{margin-top:30px;color:var(--muted);font-size:12px}
</style></head><body>
<h1>GCH Infrastructure | Tanium Pre-Patch Dashboard</h1>
<div class="sub">Generated $generated Â· Read-only snapshot Â· Tanium Cloud API</div>
<div class="status-note">$(H $note) Agent and readiness coverage reflect only the groups provided to this report. Missing observations are labelled Not collected.</div>
<div class="metrics">
<div class="metric"><b>$windowCount</b><small>Maintenance windows</small></div>
<div class="metric"><b>$mappedCount</b><small>Enforcement mappings</small></div>
<div class="metric"><b>$($Members.Count)</b><small>Membership records</small></div>
<div class="metric"><b>$uniqueCount</b><small>Unique endpoints</small></div>
<div class="metric"><b>$($overlapKeys.Count)</b><small>Group overlaps</small></div>
<div class="metric"><b>$modeCoverage/$uniqueCount</b><small>Patch mode assessed</small></div>
<div class="metric"><b>$deploymentCoverage/$uniqueCount</b><small>Deployment coverage</small></div>
<div class="metric"><b>$healthCoverage/$uniqueCount</b><small>Check-in coverage</small></div>
<div class="metric"><b>$readinessCoverage/$uniqueCount</b><small>Readiness assessed</small></div>
<div class="metric"><b>$healthIssues</b><small>Check-in findings</small></div>
</div>
<section><h2>1. Maintenance Windows &amp; Computer Groups</h2><div class="toolbar"><input id="windowSearch" type="search" placeholder="Search maintenance windows..."></div>
<div class="scroller"><table id="windowTable"><thead><tr><th>ID</th><th>Maintenance window</th><th>OS</th><th>Computer group</th><th>Group ID</th><th>Members</th><th>Clock time</th><th>Recurrence</th><th>Enforcement</th></tr></thead><tbody>$($windowRows -join "`n")</tbody></table></div></section>
<section><h2>2. Server Membership, Patch Mode &amp; Deployment</h2><p class="note">Hover or focus a server for details. Each row is one membership; overlapping servers appear more than once.</p>
<div class="toolbar"><input id="serverSearch" type="search" placeholder="Search server, group, deployment..."><select id="groupFilter"><option value="">All groups</option></select><select id="modeFilter"><option value="">All patch modes</option></select><select id="healthFilter"><option value="">All check-in statuses</option></select><select id="overlapFilter"><option value="">All memberships</option><option value="Multiple groups">Multiple groups only</option><option value="Single group">Single group only</option></select><button id="reset">Reset filters</button></div>
<div id="shown" class="note"></div>
<div class="scroller"><table id="serverTable"><thead><tr><th>Server</th><th>Computer group</th><th>Maintenance window</th><th>Clock time</th><th>Patch mode</th><th>Deployment</th><th>Restart enabled</th><th>Check-in</th><th>Hours since seen</th><th>Baseline readiness</th><th>Membership</th></tr></thead><tbody>$($serverRows -join "`n")</tbody></table></div></section>
<section><h2>3. Readiness &amp; Check-in Findings</h2><p class="note">Findings are limited to endpoints with collected health/readiness observations.</p><div class="toolbar"><input id="findingSearch" type="search" placeholder="Search findings or recommended actions..."></div>
<div class="scroller"><table id="findingTable"><thead><tr><th>Server</th><th>Readiness</th><th>Agent check-in</th><th>Findings</th><th>Recommended actions</th></tr></thead><tbody>$($findingsRows -join "`n")</tbody></table></div></section>
<div id="detail" role="tooltip"></div>
<footer>GCH Infrastructure Automation Â· This report does not establish patch compliance, install success, or confirmed endpoint deployment receipt.</footer>
<script>
(function(){
const rows=id=>Array.from(document.querySelectorAll('#'+id+' tbody tr'));
function search(id,input){const q=document.getElementById(input).value.trim().toLowerCase();rows(id).forEach(r=>r.hidden=!r.textContent.toLowerCase().includes(q));}
[['windowTable','windowSearch'],['findingTable','findingSearch']].forEach(x=>document.getElementById(x[1]).addEventListener('input',()=>search(x[0],x[1])));
const sr=rows('serverTable');
function addOptions(id,index){let values=[...new Set(sr.map(r=>r.cells[index].textContent.trim()))].filter(Boolean).sort();let s=document.getElementById(id);values.forEach(v=>{let o=document.createElement('option');o.value=v;o.textContent=v;s.appendChild(o)});}
addOptions('groupFilter',1);addOptions('modeFilter',4);addOptions('healthFilter',7);
function filter(){let q=document.getElementById('serverSearch').value.toLowerCase(),g=document.getElementById('groupFilter').value,m=document.getElementById('modeFilter').value,h=document.getElementById('healthFilter').value,o=document.getElementById('overlapFilter').value,n=0;
sr.forEach(r=>{let show=r.textContent.toLowerCase().includes(q)&&(!g||r.cells[1].textContent.trim()===g)&&(!m||r.cells[4].textContent.trim()===m)&&(!h||r.cells[7].textContent.trim()===h)&&(!o||r.cells[10].textContent.trim()===o);r.hidden=!show;if(show)n++});document.getElementById('shown').textContent='Showing '+n+' of '+sr.length+' membership records';}
['serverSearch','groupFilter','modeFilter','healthFilter','overlapFilter'].forEach(id=>document.getElementById(id).addEventListener('input',filter));
document.getElementById('reset').addEventListener('click',()=>{['serverSearch','groupFilter','modeFilter','healthFilter','overlapFilter'].forEach(id=>document.getElementById(id).value='');filter()});
['windowTable','serverTable','findingTable'].forEach(id=>{let t=document.getElementById(id);t.querySelectorAll('thead th').forEach((h,i)=>{let asc=true;h.addEventListener('click',()=>{let body=t.tBodies[0];Array.from(body.rows).sort((a,b)=>a.cells[i].textContent.trim().localeCompare(b.cells[i].textContent.trim(),undefined,{numeric:true,sensitivity:'base'})*(asc?1:-1)).forEach(r=>body.appendChild(r));asc=!asc})})});
let pop=document.getElementById('detail');function position(e){let x=Math.min(e.clientX+12,innerWidth-pop.offsetWidth-12);let y=Math.min(e.clientY+14,innerHeight-pop.offsetHeight-12);pop.style.left=Math.max(8,x)+'px';pop.style.top=Math.max(8,y)+'px';}
document.querySelectorAll('.server-name').forEach(el=>{function show(e){pop.textContent=el.dataset.detail.split(' | ').join('\n');pop.style.display='block';position(e.clientX===undefined?{clientX:el.getBoundingClientRect().left,clientY:el.getBoundingClientRect().bottom}:e)}el.addEventListener('mouseenter',show);el.addEventListener('mousemove',position);el.addEventListener('mouseleave',()=>pop.style.display='none');el.addEventListener('focus',show);el.addEventListener('blur',()=>pop.style.display='none')});
filter();
})();
</script></body></html>
"@

    $folder = Split-Path -Path $Path -Parent
    if ($folder -and -not (Test-Path -LiteralPath $folder)) { [void](New-Item -ItemType Directory -Path $folder -Force) }
    [System.IO.File]::WriteAllText($Path, $html, (New-Object System.Text.UTF8Encoding($false)))
    Write-Host ''
    Write-Host 'GCH Infrastructure | Tanium Pre-Patch Report' -ForegroundColor Cyan
    Write-Host ('-' * 78) -ForegroundColor DarkGray
    Write-Host ('Membership records : {0}' -f $Members.Count)
    Write-Host ('Unique endpoints   : {0}' -f $uniqueCount)
    Write-Host ('Patch mode coverage: {0}/{1}' -f $modeCoverage,$uniqueCount)
    Write-Host ('Deployment coverage: {0}/{1}' -f $deploymentCoverage,$uniqueCount)
    Write-Host ('Agent coverage     : {0}/{1}' -f $healthCoverage,$uniqueCount)
    Write-Host ('Readiness coverage : {0}/{1}' -f $readinessCoverage,$uniqueCount)
    Write-Host ('Report created     : {0}' -f $Path) -ForegroundColor Green
    if ($Open) { Invoke-Item -Path $Path }
    Get-Item -LiteralPath $Path
}





function Get-GCHTaniumPatchApiDiscovery {
    <#
    .SYNOPSIS
        Discovers Gateway API fields relevant to patching.

    .DESCRIPTION
        Inspects available GraphQL schema fields for
        patching, scans, updates, deployments, restarts,
        sensors and endpoint health.

        Uses the cached Tanium Cloud API connection.
        Read-only queries only.

    .PARAMETER ComputerGroupName
        Known Tanium group used to identify the endpoint type.

    .PARAMETER ShowAll
        Include fields unrelated to patching.

    .EXAMPLE
        Get-GCHTaniumPatchApiDiscovery |
            Out-GridView

    .EXAMPLE
        Get-GCHTaniumPatchApiDiscovery -ShowAll |
            Export-Csv .\GatewayFields.csv -NoTypeInformation
    #>

    [CmdletBinding()]
    param(
        [string]$ComputerGroupName =
            "GCHHS Week 2 Production Non-Critical Patching 6pm",

        [switch]$ShowAll
    )

    if (-not (Get-GCHTaniumConnection).Connected) {
        throw "Not connected. Run Connect-GCHTanium first."
    }

    $GatewayUri = (
        $script:GCHTaniumConnection.ApiUrl.TrimEnd('/') +
        '/plugin/products/gateway/graphql'
    )

    $Headers = @{
        session = $script:GCHTaniumConnection.Token
        Accept  = 'application/json'
    }

    
    function Invoke-GCHDiscoveryQuery {
        [CmdletBinding()]
        param(
            [Parameter(Mandatory)]
            [string]$Query
        )

        $Body = @{
            query = $Query
        } | ConvertTo-Json -Compress

        $Response = Invoke-WebRequest `
            -Uri $GatewayUri `
            -Method Post `
            -Headers $Headers `
            -Body $Body `
            -ContentType 'application/json' `
            -Proxy $script:GCHTaniumConnection.ProxyUrl `
            -ProxyCredential $script:GCHTaniumConnection.ProxyCredential `
            -UseBasicParsing `
            -TimeoutSec 60 `
            -ErrorAction Stop

        if ($Response.Headers['Content-Type'] -notmatch 'json') {
            throw "Gateway returned a non-JSON response."
        }

        $JsonText = [string]$Response.Content

        # --------------------------------------------------------
        # Special handling for simple schema-field discovery
        # --------------------------------------------------------

        if ($Query -match '__type\s*\(') {

            Write-Verbose "Processing simplified schema field response."

            if ($JsonText -match '"errors"\s*:') {
                throw "Gateway reported GraphQL errors: $JsonText"
            }

            if ($JsonText -match '"__type"\s*:\s*null') {
                return [PSCustomObject]@{
                    __type = $null
                }
            }

            if ($JsonText -notmatch '"fields"\s*:\s*\[') {
                throw "Schema response did not contain a fields array."
            }

            $MatchesFound = @(
                [regex]::Matches(
                    $JsonText,
                    '"name"\s*:\s*"([A-Za-z_][A-Za-z0-9_]*)"'
                )
            )

            if ($MatchesFound.Count -eq 0) {
                throw "No schema field names found."
            }

            # The first name is the GraphQL type name.
            # Remaining names are the fields of that type.

            $TypeName = $MatchesFound[0].Groups[1].Value

            $FieldNames = @(
                for ($i = 1; $i -lt $MatchesFound.Count; $i++) {
                    [PSCustomObject]@{
                        name = $MatchesFound[$i].Groups[1].Value
                    }
                }
            )

            Write-Verbose "Schema type: $TypeName"
            Write-Verbose "Fields discovered: $($FieldNames.Count)"

            return [PSCustomObject]@{
                __type = [PSCustomObject]@{
                    name   = $TypeName
                    fields = $FieldNames
                }
            }
        }

        # --------------------------------------------------------
        # Standard JSON handling for our smaller queries
        # --------------------------------------------------------

        try {
            $Result = ConvertFrom-Json `
                -InputObject $JsonText `
                -ErrorAction Stop
        }
        catch {
            throw "Gateway JSON parsing failed: $($_.Exception.Message)"
        }

        if ($Result.errors) {
            $Message = @(
                $Result.errors |
                    ForEach-Object { $_.message }
            ) -join "; "

            throw "Gateway GraphQL error: $Message"
        }

        if ($null -eq $Result.data) {
            throw "Gateway returned no data."
        }

        return $Result.data
    }


    # Identify the actual GraphQL endpoint type.
    $EncodedGroup = ConvertTo-Json `
        -InputObject $ComputerGroupName -Compress

    $Query = (
        'query {' +
        ' endpoints(first: 1, filter: {' +
        ' memberOf: {name: ' + $EncodedGroup + '}' +
        '}) {' +
        ' edges { node { __typename id name } }' +
        ' }' +
        '}'
    )

    Write-Verbose "Identifying endpoint schema type."

    $EndpointResult = Invoke-GCHDiscoveryQuery -Query $Query

    $Nodes = @(
        $EndpointResult.endpoints.edges |
            Where-Object { $null -ne $_.node } |
            ForEach-Object { $_.node }
    )

    if ($Nodes.Count -eq 0) {
        throw "No endpoint found in group '$ComputerGroupName'."
    }

    $EndpointType = [string]$Nodes[0].__typename

    Write-Verbose "Endpoint GraphQL type: $EndpointType"

    # Identify the root query type.
    $SchemaResult = Invoke-GCHDiscoveryQuery `
        -Query 'query { __schema { queryType { name } } }'

    $RootType = [string]$SchemaResult.__schema.queryType.name

    if ([string]::IsNullOrWhiteSpace($RootType)) {
        throw "Gateway schema introspection is not available."
    }

    Write-Verbose "Root query type: $RootType"

    $TypeNames = @($RootType, $EndpointType) |
        Sort-Object -Unique

    $Pattern = (
        'patch|scan|restart|reboot|deploy|' +
        'update|applicab|sensor|question|' +
        'interact|status|error|health|' +
        'endpoint|computer|compliance'
    )

    
        foreach ($TypeName in $TypeNames) {

            $EncodedType = ConvertTo-Json `
                -InputObject $TypeName `
                -Compress

            # Request field names only to keep JSON simple.
            $TypeQuery = (
                'query {' +
                ' __type(name: ' + $EncodedType + ') {' +
                ' name' +
                ' fields {' +
                ' name' +
                ' }' +
                ' }' +
                '}'
            )

            Write-Verbose "Inspecting schema: $TypeName"

            $Result = Invoke-GCHDiscoveryQuery -Query $TypeQuery

            if ($null -eq $Result.__type) {
                Write-Warning "Schema type not accessible: $TypeName"
                continue
            }

            foreach ($Field in @($Result.__type.fields)) {

                if ($null -eq $Field) {
                    continue
                }

                # Only show patch-related fields unless -ShowAll is used.
                if (-not $ShowAll -and
                    $Field.name -notmatch $Pattern) {
                    continue
                }

                [PSCustomObject]@{
                    SchemaType  = $TypeName
                    FieldName   = $Field.name
                    ReturnType  = $null
                    Description = $null
                }
            }
        }

}





function Get-GCHTaniumSensorReading {
    <#
    .SYNOPSIS
        Retrieves Tanium endpoint sensor readings.

    .DESCRIPTION
        Uses Gateway GraphQL sensorReadings to collect
        all visible columns for a named sensor.

        Supports single-column and multi-column sensors.
        Preserves column names and values for diagnosis.

        Read-only. No patch scans or endpoint actions
        are initiated by this function.

    .EXAMPLE
        Get-GCHTaniumSensorReading `
            -ComputerGroupName "GCHHS Week 2 Production Non-Critical Patching 6pm" `
            -SensorName "Patch - Scan Age"

    .EXAMPLE
        Get-GCHTaniumSensorReading `
            -ComputerGroupName "GCHHS Week 2 Production Non-Critical Patching 6pm" `
            -ComputerName "its-tmrrobvp01.gcdts.ad" `
            -SensorName "Patch - Deployment Statuses"
    #>

    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$ComputerGroupName,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$SensorName,

        [string]$ComputerName,

        [ValidateRange(1, 100)]
        [int]$PageSize = 50
    )

    if (-not (Get-GCHTaniumConnection).Connected) {
        throw "Not connected. Run Connect-GCHTanium first."
    }

    $GatewayUri = (
        $script:GCHTaniumConnection.ApiUrl.TrimEnd('/') +
        '/plugin/products/gateway/graphql'
    )

    $Headers = @{
        session = $script:GCHTaniumConnection.Token
        Accept  = 'application/json'
    }

    $EncodedGroup = ConvertTo-Json `
        -InputObject $ComputerGroupName -Compress

    $EncodedSensor = ConvertTo-Json `
        -InputObject $SensorName -Compress

    $Cursor = $null
    $SeenCursors = @{}
    $PageNumber = 0

    do {
        $PageNumber++

        if ($PageNumber -gt 100) {
            throw "Sensor pagination safety limit exceeded."
        }

        $AfterClause = ""

        if ($null -ne $Cursor) {
            $EncodedCursor = ConvertTo-Json `
                -InputObject ([string]$Cursor) -Compress

            $AfterClause = ", after: $EncodedCursor"
        }

        $Query = (
            'query {' +
            ' endpoints(' +
            'first: ' + $PageSize +
            $AfterClause +
            ', filter: {memberOf: {name: ' +
            $EncodedGroup +
            '}}) {' +
            ' edges { node {' +
            ' id name eidLastSeen' +
            ' sensorReadings(' +
            ' sensors: [{name: ' + $EncodedSensor + '}]' +
            ' includeHiddenColumns: false' +
            ' ) {' +
            ' columns {' +
            ' name values sensor { name }' +
            ' }' +
            ' }' +
            ' } }' +
            ' pageInfo { hasNextPage endCursor }' +
            ' }' +
            '}'
        )

        $Body = @{
            query = $Query
        } | ConvertTo-Json -Compress

        Write-Verbose (
            "Collecting {0} | Page {1}" -f
            $SensorName, $PageNumber
        )

        try {
            $Response = Invoke-WebRequest `
                -Uri $GatewayUri `
                -Method Post `
                -Headers $Headers `
                -Body $Body `
                -ContentType 'application/json' `
                -Proxy $script:GCHTaniumConnection.ProxyUrl `
                -ProxyCredential $script:GCHTaniumConnection.ProxyCredential `
                -UseBasicParsing `
                -TimeoutSec 60 `
                -ErrorAction Stop

            if ($Response.Headers['Content-Type'] -notmatch 'json') {
                throw "Gateway returned a non-JSON response."
            }

            $Result = ConvertFrom-Json `
                -InputObject ([string]$Response.Content) `
                -ErrorAction Stop

            if ($Result.errors) {
                $Messages = @(
                    $Result.errors |
                        ForEach-Object { $_.message }
                ) -join "; "

                throw "GraphQL error: $Messages"
            }

            if ($null -eq $Result.data -or
                $null -eq $Result.data.endpoints) {
                throw "Gateway response missing endpoint data."
            }
        }
        catch {
            throw (
                "Sensor collection failed on page {0}: {1}" -f
                $PageNumber, $_.Exception.Message
            )
        }

        $Connection = $Result.data.endpoints

        foreach ($Edge in @($Connection.edges)) {

            if ($null -eq $Edge.node) {
                continue
            }

            $Node = $Edge.node

            if (-not [string]::IsNullOrWhiteSpace($ComputerName) -and
                $Node.name -ine $ComputerName) {
                continue
            }

            $Columns = @(
                foreach ($Column in @(
                    $Node.sensorReadings.columns
                )) {
                    if ($null -eq $Column) {
                        continue
                    }

                    [PSCustomObject]@{
                        Name = [string]$Column.name
                        Values = @($Column.values)
                    }
                }
            )

            # Retain the original Values property for
            # backwards compatibility with single-column
            # sensors such as Reboot Required.
            $Values = @()

            if ($Columns.Count -eq 1) {
                $Values = @(
                    $Columns[0].Values |
                        Where-Object { $null -ne $_ }
                )
            }

            $DisplayValue = ""

            if ($Columns.Count -eq 1) {
                $DisplayValue = $Values -join '; '
            }
            elseif ($Columns.Count -gt 1) {
                $DisplayValue = (
                    $Columns |
                        ForEach-Object {
                            "{0}: {1}" -f
                            $_.Name,
                            ($_.Values -join ', ')
                        }
                ) -join ' | '
            }

            $HasValue = (
                @(
                    $Columns |
                        ForEach-Object { $_.Values } |
                        Where-Object {
                            $null -ne $_ -and
                            [string]$_ -ne ''
                        }
                ).Count -gt 0
            )

            [PSCustomObject]@{
                ComputerName = $Node.name
                EndpointId   = $Node.id
                ComputerGroup = $ComputerGroupName
                SensorName   = $SensorName

                Values       = $Values
                Columns      = $Columns
                ColumnCount  = $Columns.Count
                DisplayValue = $DisplayValue
                HasValue     = $HasValue

                LastSeen     = $Node.eidLastSeen
                CollectedAt  = Get-Date
            }
        }

        $HasNextPage = [bool]$Connection.pageInfo.hasNextPage
        $Cursor = $Connection.pageInfo.endCursor

        if ($HasNextPage) {
            if ([string]::IsNullOrWhiteSpace($Cursor)) {
                throw "Missing pagination cursor."
            }

            if ($SeenCursors.ContainsKey($Cursor)) {
                throw "Repeated pagination cursor."
            }

            $SeenCursors[$Cursor] = $true
        }

    } while ($HasNextPage)
}



function Get-GCHTaniumSensorInventory {
    <#
    .SYNOPSIS
        Discovers available Tanium sensors.

    .DESCRIPTION
        Retrieves the sensor inventory through Tanium
        Gateway GraphQL using cached API authentication.

        Supports name/description filtering and pagination.
        All queries are read-only.

        Filtering is performed locally after retrieval.

    .PARAMETER Pattern
        Regex pattern matching sensor name, description,
        category or content set.

    .PARAMETER ShowAll
        Returns all accessible sensors without filtering.

    .PARAMETER IncludeHidden
        Includes hidden sensors in the API request.

    .PARAMETER PageSize
        Number of sensors requested per page.

    .EXAMPLE
        Get-GCHTaniumSensorInventory |
            Out-GridView

    .EXAMPLE
        Get-GCHTaniumSensorInventory `
            -Pattern 'Patch|Reboot|Restart|Windows Update'

    .EXAMPLE
        Get-GCHTaniumSensorInventory -ShowAll |
            Export-Csv .\TaniumSensors.csv -NoTypeInformation
    #>

    [CmdletBinding()]
    param(
        [string]$Pattern = (
            'patch|reboot|restart|windows.update|' +
            'hotfix|pending|scan|install|failure|error'
        ),

        [switch]$ShowAll,

        [switch]$IncludeHidden,

        [ValidateRange(1, 100)]
        [int]$PageSize = 100
    )

    if (-not (Get-GCHTaniumConnection).Connected) {
        throw "Not connected. Run Connect-GCHTanium first."
    }

    $GatewayUri = (
        $script:GCHTaniumConnection.ApiUrl.TrimEnd('/') +
        '/plugin/products/gateway/graphql'
    )

    $Headers = @{
        session = $script:GCHTaniumConnection.Token
        Accept  = 'application/json'
    }

    $HiddenValue = if ($IncludeHidden) {
        'true'
    }
    else {
        'false'
    }

    $Cursor = $null
    $SeenCursors = @{}
    $PageNumber = 0
    $TotalCollected = 0
    $TotalMatched = 0

    Write-Verbose "Starting Tanium sensor inventory collection."

    do {
        $PageNumber++

        if ($PageNumber -gt 100) {
            throw "Sensor inventory pagination safety limit exceeded."
        }

        $AfterClause = ""

        if ($null -ne $Cursor) {
            $EncodedCursor = ConvertTo-Json `
                -InputObject ([string]$Cursor) `
                -Compress

            $AfterClause = ", after: $EncodedCursor"
        }

        $Query = (
            'query {' +
            ' sensors(' +
            ' first: ' + $PageSize +
            $AfterClause +
            ', includeHidden: ' + $HiddenValue +
            ') {' +
            ' totalRecords' +
            ' edges { node {' +
            ' name' +
            ' description' +
            ' contentSetName' +
            ' category' +
            ' valueType' +
            ' maxAgeSeconds' +
            ' virtual' +
            ' harvested' +
            ' hidden' +
            ' } }' +
            ' pageInfo { hasNextPage endCursor }' +
            ' }' +
            '}'
        )

        $Body = @{
            query = $Query
        } | ConvertTo-Json -Compress

        Write-Verbose "Retrieving sensor inventory page $PageNumber."

        try {
            $Response = Invoke-WebRequest `
                -Uri $GatewayUri `
                -Method Post `
                -Headers $Headers `
                -Body $Body `
                -ContentType 'application/json' `
                -Proxy $script:GCHTaniumConnection.ProxyUrl `
                -ProxyCredential $script:GCHTaniumConnection.ProxyCredential `
                -UseBasicParsing `
                -TimeoutSec 60 `
                -ErrorAction Stop

            if ($Response.Headers['Content-Type'] -notmatch 'json') {
                throw "Gateway returned a non-JSON response."
            }

            $Result = ConvertFrom-Json `
                -InputObject ([string]$Response.Content) `
                -ErrorAction Stop

            if ($Result.errors) {
                $Messages = @(
                    $Result.errors |
                        ForEach-Object { $_.message }
                ) -join "; "

                throw "Gateway GraphQL errors: $Messages"
            }

            if ($null -eq $Result.data -or
                $null -eq $Result.data.sensors) {
                throw "Gateway response missing data.sensors."
            }
        }
        catch {
            throw (
                "Sensor inventory failed on page {0}: {1}" -f
                $PageNumber,
                $_.Exception.Message
            )
        }

        $Connection = $Result.data.sensors

        $Nodes = @(
            $Connection.edges |
                Where-Object { $null -ne $_.node } |
                ForEach-Object { $_.node }
        )

        $TotalCollected += $Nodes.Count

        foreach ($Sensor in $Nodes) {

            $SearchText = @(
                $Sensor.name
                $Sensor.description
                $Sensor.category
                $Sensor.contentSetName
            ) -join " "

            if (-not $ShowAll -and
                $SearchText -notmatch $Pattern) {
                continue
            }

            $TotalMatched++

            [PSCustomObject]@{
                Name          = $Sensor.name
                Description   = $Sensor.description
                Category      = $Sensor.category
                ContentSet    = $Sensor.contentSetName
                ValueType     = $Sensor.valueType
                MaxAgeSeconds = $Sensor.maxAgeSeconds
                Virtual       = $Sensor.virtual
                Harvested     = $Sensor.harvested
                Hidden        = $Sensor.hidden
                CollectedAt   = Get-Date
            }
        }

        Write-Verbose (
            "Page {0}: {1} sensors | Total: {2} | Matched: {3}" -f
            $PageNumber,
            $Nodes.Count,
            $TotalCollected,
            $TotalMatched
        )

        $HasNextPage = [bool]$Connection.pageInfo.hasNextPage
        $Cursor = $Connection.pageInfo.endCursor

        if ($HasNextPage) {

            if ([string]::IsNullOrWhiteSpace($Cursor)) {
                throw "Sensor inventory pagination returned no cursor."
            }

            if ($SeenCursors.ContainsKey($Cursor)) {
                throw "Repeated sensor inventory pagination cursor."
            }

            $SeenCursors[$Cursor] = $true
        }

    } while ($HasNextPage)

    Write-Verbose (
        "Sensor inventory completed. Retrieved {0}; matched {1}." -f
        $TotalCollected,
        $TotalMatched
    )
}



function Get-GCHTaniumEndpointPatchHealth {
    <#
    .SYNOPSIS
        Collects initial endpoint patch-health evidence.

    .DESCRIPTION
        Stage 1 of GCH Tanium Patch Health.

        Collects the Reboot Required sensor and evaluates:
        - Pending reboot
        - Registry evidence
        - Endpoint last-seen age
        - Agent check-in freshness
        - Overall preliminary health assessment

        Read-only. Does not initiate scans, installations
        or endpoint restarts.

        A recent check-in does not confirm that a Patch
        applicability scan has recently completed.

    .EXAMPLE
        Get-GCHTaniumEndpointPatchHealth `
            -ComputerGroupName "GCHHS Week 2 Production Non-Critical Patching 6pm" |
            Out-GridView
    #>

    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$ComputerGroupName,

        [ValidateRange(1, 720)]
        [int]$StaleHours = 24,

        [ValidateRange(1, 2160)]
        [int]$CriticalHours = 72
    )

    if ($CriticalHours -le $StaleHours) {
        throw "CriticalHours must be greater than StaleHours."
    }

    $CollectedAtUtc = [DateTimeOffset]::UtcNow

    Write-Verbose "Collecting reboot evidence for $ComputerGroupName"

    $Results = @(
        Get-GCHTaniumSensorReading `
            -ComputerGroupName $ComputerGroupName `
            -SensorName "Reboot Required" `
            -Verbose:$false
    )

    foreach ($Item in $Results) {

        $RawEvidence = [string]$Item.DisplayValue

        $PendingReboot = "Unknown"
        $RebootReason = "No usable reboot evidence"

        if ($RawEvidence -match '^\s*No\s*$') {
            $PendingReboot = "No"
            $RebootReason = "No reboot required"
        }
        elseif ($RawEvidence -match '^\s*Yes(?:\s*;|$)') {

            $PendingReboot = "Yes"

            $Reasons = @()

            if ($RawEvidence -match 'PendingFileRenameOperations') {
                $Reasons += "Pending file operations"
            }

            if ($RawEvidence -match 'RunOnce') {
                $Reasons += "RunOnce registry entry"
            }

            if ($Reasons.Count -eq 0) {
                $RebootReason = "Reason not specified"
            }
            else {
                $RebootReason = $Reasons -join "; "
            }
        }

        # Calculate last-seen age using UTC.
        $LastSeenUtc = $null
        $HoursSinceSeen = $null
        $CheckInStatus = "Unknown"

        $ParsedDate = [DateTimeOffset]::MinValue

        if (
            -not [string]::IsNullOrWhiteSpace(
                [string]$Item.LastSeen
            ) -and
            [DateTimeOffset]::TryParse(
                [string]$Item.LastSeen,
                [ref]$ParsedDate
            )
        ) {
            $LastSeenUtc = $ParsedDate.ToUniversalTime()

            $AgeHours = (
                $CollectedAtUtc - $LastSeenUtc
            ).TotalHours

            if ($AgeHours -ge 0) {
                $HoursSinceSeen = [math]::Round(
                    $AgeHours, 2
                )

                if ($HoursSinceSeen -ge $CriticalHours) {
                    $CheckInStatus = "Critical"
                }
                elseif ($HoursSinceSeen -ge $StaleHours) {
                    $CheckInStatus = "Stale"
                }
                else {
                    $CheckInStatus = "Recent"
                }
            }
        }

        # Preliminary assessment.
        # Reboot required is attention, not automatically
        # an unhealthy or failed endpoint.
        $HealthStatus = "Unknown"
        $Recommendation = "Review endpoint evidence"

        if ($CheckInStatus -eq "Critical") {
            $HealthStatus = "Critical"
            $Recommendation = (
                "Investigate stale Tanium check-in"
            )
        }
        elseif ($CheckInStatus -eq "Stale") {
            $HealthStatus = "Warning"
            $Recommendation = (
                "Confirm endpoint connectivity and agent status"
            )
        }
        elseif ($CheckInStatus -eq "Unknown") {
            $HealthStatus = "Unknown"
            $Recommendation = (
                "Verify endpoint last-seen timestamp"
            )
        }
        elseif ($PendingReboot -eq "Yes") {
            $HealthStatus = "Attention Required"
            $Recommendation = (
                "Review reboot evidence and approved maintenance window"
            )
        }
        elseif ($PendingReboot -eq "No") {
            $HealthStatus = "Baseline Passed"
            $Recommendation = (
                "Continue with Patch scan and deployment verification"
            )
        }

        # Distinguish check-in and reboot evidence
        # from authoritative Patch scan evidence.
        [PSCustomObject]@{
            ComputerName        = $Item.ComputerName
            EndpointId          = $Item.EndpointId
            ComputerGroup       = $ComputerGroupName

            PendingReboot       = $PendingReboot
            RebootReason        = $RebootReason
            RebootEvidence      = $RawEvidence

            LastSeenUtc         = $LastSeenUtc
            HoursSinceSeen      = $HoursSinceSeen
            CheckInStatus       = $CheckInStatus

            PatchScanStatus     = "Not Collected"
            PatchScanLastRun    = $null
            PatchScanErrors     = $null
            PatchCompliance     = "Not Assessed"

            HealthStatus        = $HealthStatus
            Recommendation     = $Recommendation
            CollectedAtUtc      = $CollectedAtUtc
            EvidenceSource      = "Tanium Gateway"
        }
    }
}




function Get-GCHTaniumPatchScanHealth {
    <#
    .SYNOPSIS
        Diagnoses Tanium Patch scan health.

    .DESCRIPTION
        Combines three Tanium Patch sensors:
        - Patch - Coverage Status Details
        - Patch - Scan Age
        - Patch - Scan Errors

        Produces one result per endpoint with:
        - Scan health classification
        - Plain-English diagnosis
        - All recognised error categories
        - Suggested investigation
        - Original evidence
        - Collection completeness

        Does not install updates, initiate Patch scans,
        reset clients, clear caches or reboot endpoints.

    .PARAMETER ComputerGroupName
        Tanium computer group to assess.

    .PARAMETER Evidence
        Optional previously collected sensor results.
        When omitted, the function collects all three
        required sensors using Get-GCHTaniumSensorReading.

    .PARAMETER StaleScanDays
        Successful scan age at which to flag staleness.

    .EXAMPLE
        Get-GCHTaniumPatchScanHealth `
            -ComputerGroupName "GCHHS Week 2 Production Non-Critical Patching 6pm"

    .EXAMPLE
        Get-GCHTaniumPatchScanHealth `
            -ComputerGroupName "GCHHS Week 2 Production Non-Critical Patching 6pm" `
            -Evidence $GroupPatchEvidence
    #>

    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$ComputerGroupName,

        [object[]]$Evidence,

        [ValidateRange(1, 30)]
        [int]$StaleScanDays = 3
    )

    $RequiredSensors = @(
        'Patch - Coverage Status Details'
        'Patch - Scan Age'
        'Patch - Scan Errors'
    )

    $CollectedAt = [DateTimeOffset]::UtcNow

    # Use supplied evidence, or retrieve the required sensors.
    if (-not $PSBoundParameters.ContainsKey('Evidence')) {

        $Evidence = @(
            foreach ($SensorName in $RequiredSensors) {

                Write-Verbose "Collecting $SensorName"

                Get-GCHTaniumSensorReading `
                    -ComputerGroupName $ComputerGroupName `
                    -SensorName $SensorName `
                    -ErrorAction Stop
            }
        )
    }

    # Keep only required sensors and the selected group.
    $Relevant = @(
        $Evidence |
            Where-Object {
                $_ -and
                $_.SensorName -in $RequiredSensors -and
                $_.ComputerGroup -eq $ComputerGroupName
            }
    )

    if ($Relevant.Count -eq 0) {
        Write-Warning "No matching Patch scan evidence was supplied."
        return
    }

    # Group using the stable Tanium endpoint ID.
    $EndpointGroups = @(
        $Relevant |
            Where-Object {
                -not [string]::IsNullOrWhiteSpace(
                    [string]$_.EndpointId
                )
            } |
            Group-Object EndpointId
    )

    foreach ($EndpointGroup in $EndpointGroups) {

        $Items = @($EndpointGroup.Group)

        $First = $Items[0]

        $Findings = New-Object 'System.Collections.Generic.List[string]'
        $Actions = New-Object 'System.Collections.Generic.List[string]'
        $Categories = New-Object 'System.Collections.Generic.List[string]'
        $RawErrors = New-Object 'System.Collections.Generic.List[string]'

        $PresentSensors = @(
            $Items |
                Select-Object -ExpandProperty SensorName -Unique
        )

        $MissingSensors = @(
            $RequiredSensors |
                Where-Object { $_ -notin $PresentSensors }
        )

        # Retrieve a named column, preserving its values.
        function Get-GCHScanColumnValues {
            param(
                [object]$Record,
                [string]$ColumnName
            )

            if ($null -eq $Record) {
                return
            }

            foreach ($Column in @($Record.Columns)) {
                if ($null -eq $Column) {
                    continue
                }

                if ($Column.Name -ieq $ColumnName) {
                    foreach ($Value in @($Column.Values)) {
                        if ($null -ne $Value) {
                            Write-Output ([string]$Value)
                        }
                    }

                    return
                }
            }
        }

        $Coverage = @(
            $Items |
                Where-Object {
                    $_.SensorName -eq
                    'Patch - Coverage Status Details'
                }
        ) | Select-Object -First 1

        $ScanAgeRecord = @(
            $Items |
                Where-Object {
                    $_.SensorName -eq 'Patch - Scan Age'
                }
        ) | Select-Object -First 1

        $ErrorRecord = @(
            $Items |
                Where-Object {
                    $_.SensorName -eq 'Patch - Scan Errors'
                }
        ) | Select-Object -First 1

        $CoverageStatus = @(
            Get-GCHScanColumnValues `
                -Record $Coverage -ColumnName 'Status'
        ) -join '; '

        $CoverageDetail = @(
            Get-GCHScanColumnValues `
                -Record $Coverage -ColumnName 'Detail'
        ) -join '; '

        $ScanAgeRaw = @(
            Get-GCHScanColumnValues `
                -Record $ScanAgeRecord `
                -ColumnName 'Days Since Successful Scan'
        ) -join '; '

        $ScanAgeDays = $null
        $ScanStatus = 'Unknown'

        if ($ScanAgeRaw -match '^\s*(\d+)\s+Days?\s*$') {
            $ScanAgeDays = [int]$Matches[1]
        }
        elseif ($ScanAgeRaw -match '^\s*More than 30 days') {
            $ScanAgeDays = 31
        }
        elseif ($ScanAgeRaw -match 'No scan results found') {
            $ScanStatus = 'Missing Scan Results'
        }

        if ($null -ne $ScanAgeDays) {
            if ($ScanAgeDays -ge $StaleScanDays) {
                $ScanStatus = 'Stale'
            }
            else {
                $ScanStatus = 'Recent'
            }
        }

        # Preserve individual scan errors and their
        # associated configuration IDs.
        $ConfigIds = @(
            Get-GCHScanColumnValues `
                -Record $ErrorRecord `
                -ColumnName 'Scan Configuration ID'
        )

        $ErrorMessages = @(
            Get-GCHScanColumnValues `
                -Record $ErrorRecord `
                -ColumnName 'Error Message'
        )

        $ErrorRecords = @()

        $RowCount = [math]::Max(
            $ConfigIds.Count,
            $ErrorMessages.Count
        )

        for ($Index = 0; $Index -lt $RowCount; $Index++) {

            $ConfigId = ''
            $Message = ''

            if ($Index -lt $ConfigIds.Count) {
                $ConfigId = $ConfigIds[$Index]
            }

            if ($Index -lt $ErrorMessages.Count) {
                $Message = $ErrorMessages[$Index]
            }

            if ([string]::IsNullOrWhiteSpace($Message)) {
                continue
            }

            if ($Message.Trim() -eq 'No Scan Errors') {
                continue
            }

            $ErrorRecords += [PSCustomObject]@{
                ScanConfigurationId = $ConfigId
                Message             = $Message
            }

            $RawErrors.Add($Message)
        }

        $ErrorText = $RawErrors -join ' | '

        # Diagnose all matching symptoms, not just
        # the first category encountered.
        if (
            $ErrorText -match
            'updateinfo\.xml\.gz|repomd\.xml|repodata'
        ) {
            $Categories.Add('Linux Repository Metadata')

            $Findings.Add(
                'Linux repository metadata appears missing or unavailable.'
            )

            $Actions.Add(
                'Check affected repository files, metadata synchronisation and Tanium Patch repository cache.'
            )
        }

        if (
            $ErrorText -match
            'Failed to download|download repository|https://127\.0\.0\.1'
        ) {
            $Categories.Add('Repository Download Failure')

            $Findings.Add(
                'Patch reported a repository or cache download failure.'
            )

            $Actions.Add(
                'Check repository connectivity, configured proxy, local cache service and download logs.'
            )
        }

        if ($ErrorText -match '0x8007000e') {
            $Categories.Add('Windows Resource Error')

            $Findings.Add(
                'Windows Update scan reported insufficient memory resources.'
            )

            $Actions.Add(
                'Review memory availability, commit usage and Windows Update events around the failed scan.'
            )
        }

        if ($ErrorText -match 'code\s*-9') {
            $Categories.Add('Scan Process Failure')

            $Findings.Add(
                'The Patch scan process exited with code -9.'
            )

            $Actions.Add(
                'Inspect Patch process logs and investigate possible process termination or resource limits.'
            )
        }

        if (
            $ErrorText -and
            $Categories.Count -eq 0
        ) {
            $Categories.Add('Unclassified Scan Error')

            $Findings.Add(
                'Tanium reported a scan error not yet recognised by the diagnostic rules.'
            )

            $Actions.Add(
                'Review the exact error message, scan configuration and relevant Patch logs.'
            )
        }

        # Analyse coverage evidence independently.
        if ($CoverageStatus -match 'Needs Attention') {

            $Findings.Add(
                "Patch coverage needs attention: $CoverageDetail"
            )

            if ($CoverageDetail -match 'Unexpected Tools Error') {
                $Categories.Add('Patch Tools Error')
                $Actions.Add(
                    'Investigate Tanium Patch tool status and client extension diagnostics.'
                )
            }

            if ($CoverageDetail -match 'Client Extensions') {
                $Categories.Add('Client Extension Issue')
                $Actions.Add(
                    'Review Client Extensions - Status and related endpoint tool errors.'
                )
            }
        }

        if ($CoverageStatus -match 'Unsupported') {
            $Categories.Add('Unsupported Endpoint')
            $Findings.Add(
                'Patch reports that this endpoint is unsupported.'
            )
            $Actions.Add(
                'Verify the operating system and supported Patch scan type.'
            )
        }

        if ($ScanStatus -eq 'Missing Scan Results') {
            $Findings.Add(
                'No successful Patch scan results are available.'
            )

            $Actions.Add(
                'Check scan configuration enforcement, scan scheduling and Patch tool health.'
            )
        }
        elseif ($ScanStatus -eq 'Stale') {
            $Findings.Add(
                "The last successful Patch scan is at least $StaleScanDays days old."
            )

            $Actions.Add(
                'Check scan schedule, endpoint availability and scan configuration status.'
            )
        }

        if ($MissingSensors.Count -gt 0) {
            $Findings.Add(
                'Some required Patch evidence was not collected.'
            )

            $Actions.Add(
                'Check missing sensor results and Gateway collection permissions.'
            )
        }

        if (-not $CoverageStatus) {
            $Findings.Add(
                'Patch coverage status was not available.'
            )
        }

        if ($ScanStatus -eq 'Unknown') {
            $Findings.Add(
                'Patch scan age could not be established.'
            )
        }

        # Summary assessment. A previous successful
        # scan does not negate current scan errors.
        $HealthStatus = 'Unknown'

        if (
            $ErrorRecords.Count -gt 0 -or
            $CoverageStatus -match 'Needs Attention'
        ) {
            $HealthStatus = 'Needs Attention'
        }
        elseif (
            $ScanStatus -eq 'Missing Scan Results' -or
            $ScanStatus -eq 'Stale'
        ) {
            $HealthStatus = 'Warning'
        }
        elseif (
            $CoverageStatus -eq 'Optimal' -and
            $ScanStatus -eq 'Recent' -and
            $MissingSensors.Count -eq 0 -and
            $ErrorRecords.Count -eq 0
        ) {
            $HealthStatus = 'Healthy'
        }

        if ($CoverageStatus -match 'Unsupported') {
            $HealthStatus = 'Unsupported'
        }

        # Mark incomplete or contradictory evidence.
        $EvidenceComplete = (
            $MissingSensors.Count -eq 0 -and
            -not [string]::IsNullOrWhiteSpace($CoverageStatus) -and
            $ScanStatus -ne 'Unknown' -and
            $null -ne $ErrorRecord
        )

        if (-not $EvidenceComplete -and
            $HealthStatus -eq 'Healthy') {
            $HealthStatus = 'Unknown'
        }

        $Diagnosis = if ($Findings.Count -gt 0) {
            @($Findings | Select-Object -Unique) -join ' '
        }
        elseif ($HealthStatus -eq 'Healthy') {
            'Patch coverage is optimal, the scan is recent and no scan errors were reported.'
        }
        else {
            'Insufficient evidence to establish Patch scan health.'
        }

        $Recommendation = if ($Actions.Count -gt 0) {
            @($Actions | Select-Object -Unique) -join ' '
        }
        elseif ($HealthStatus -eq 'Healthy') {
            'Continue with deployment and patch compliance verification.'
        }
        else {
            'Review available Tanium Patch evidence.'
        }

        [PSCustomObject]@{
            ComputerName       = $First.ComputerName
            EndpointId         = $First.EndpointId
            ComputerGroup      = $ComputerGroupName

            HealthStatus       = $HealthStatus
            CoverageStatus     = $CoverageStatus
            CoverageDetail     = $CoverageDetail

            ScanStatus         = $ScanStatus
            ScanAgeRaw         = $ScanAgeRaw
            ScanAgeDays        = $ScanAgeDays
            StaleScanDays      = $StaleScanDays

            ScanErrorCount     = $ErrorRecords.Count
            ScanErrors         = @($ErrorRecords)
            ErrorCategories    = @(
                $Categories | Select-Object -Unique
            )

            Diagnosis          = $Diagnosis
            Recommendation     = $Recommendation

            EvidenceComplete   = $EvidenceComplete
            MissingSensors     = $MissingSensors
            RawErrorText       = $ErrorText

            LastSeen           = $First.LastSeen
            CollectedAtUtc     = $CollectedAt
            EvidenceSource     = 'Tanium Gateway Patch Sensors'
        }
    }
}




function Get-GCHTaniumPatchDeliveryEvidence {
    <#
    .SYNOPSIS
        Collects Tanium Patch delivery and installation evidence.

    .DESCRIPTION
        Stage 3 of GCH Tanium Patch Health.

        Collects endpoint Patch sensor data and preserves
        individual multi-column result rows.

        Sensor failures do not stop other sensors.
        Unavailable data is explicitly identified.

        Read-only. No downloads, installations, scans,
        reboots or endpoint actions are initiated.

    .PARAMETER ComputerGroupName
        Tanium computer group to assess.

    .PARAMETER ComputerName
        Optionally limit results to one endpoint.
        Filtering currently occurs after group collection.

    .PARAMETER IncludeInstallationState
        Also attempts Patch - Installation State.
        This sensor currently requires parameters that
        have not yet been discovered.

    .EXAMPLE
        Get-GCHTaniumPatchDeliveryEvidence `
            -ComputerGroupName "GCHHS Week 2 Production Non-Critical Patching 6pm" `
            -ComputerName "its-tmrrobvp01.gcdts.ad"

    .EXAMPLE
        Get-GCHTaniumPatchDeliveryEvidence `
            -ComputerGroupName "GCHHS Week 2 Production Non-Critical Patching 6pm" |
            Out-GridView
    #>

    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$ComputerGroupName,

        [string]$ComputerName,

        [switch]$IncludeInstallationState
    )

    $SensorNames = @(
        'Patch - Deployment Statuses'
        'Patch - Deployment Errors'
        'Patch - Patch Downloads'
        'Patch - Deployment Results'
    )

    if ($IncludeInstallationState) {
        $SensorNames += 'Patch - Installation State'
    }

    $CollectedAtUtc = [DateTimeOffset]::UtcNow

    foreach ($SensorName in $SensorNames) {

        Write-Verbose "Collecting: $SensorName"

        $Items = @()
        $CollectionError = $null

        try {
            $Items = @(
                Get-GCHTaniumSensorReading `
                    -ComputerGroupName $ComputerGroupName `
                    -ComputerName $ComputerName `
                    -SensorName $SensorName `
                    -ErrorAction Stop
            )
        }
        catch {
            $CollectionError = $_.Exception.Message
        }

        if ($null -ne $CollectionError) {

            $CollectionStatus = 'Collection Failed'

            if ($CollectionError -match
                'must be registered with Tanium Data Service') {

                $CollectionStatus = 'Not Registered'
            }
            elseif ($CollectionError -match
                'must contain all required parameters') {

                $CollectionStatus = 'Parameters Required'
            }
            elseif ($CollectionError -match
                'permission|unauthorized|forbidden|access denied') {

                $CollectionStatus = 'Access Denied'
            }

            Write-Warning (
                "{0}: {1}" -f
                $SensorName, $CollectionStatus
            )

            [PSCustomObject]@{
                ComputerName      = $ComputerName
                EndpointId        = $null
                ComputerGroup     = $ComputerGroupName
                SensorName        = $SensorName
                CollectionStatus  = $CollectionStatus
                CollectionError   = $CollectionError
                RowNumber         = $null
                ParsingStatus     = 'Not Collected'
                DeploymentId      = $null
                PatchUID          = $null
                PatchTitle        = $null
                KBArticles        = $null
                Status            = $null
                ParentStatus      = $null
                CurrentlyTargeted = $null
                Result            = $null
                ErrorNumber       = $null
                ErrorMessage      = $null
                RawFields         = $null
                LastSeen          = $null
                CollectedAtUtc    = $CollectedAtUtc
            }

            continue
        }

        if ($Items.Count -eq 0) {

            [PSCustomObject]@{
                ComputerName      = $ComputerName
                EndpointId        = $null
                ComputerGroup     = $ComputerGroupName
                SensorName        = $SensorName
                CollectionStatus  = 'No Endpoints Returned'
                CollectionError   = $null
                RowNumber         = $null
                ParsingStatus     = 'No Endpoint Data'
                DeploymentId      = $null
                PatchUID          = $null
                PatchTitle        = $null
                KBArticles        = $null
                Status            = $null
                ParentStatus      = $null
                CurrentlyTargeted = $null
                Result            = $null
                ErrorNumber       = $null
                ErrorMessage      = $null
                RawFields         = $null
                LastSeen          = $null
                CollectedAtUtc    = $CollectedAtUtc
            }

            continue
        }

        foreach ($Item in $Items) {

            $ColumnData = @{}
            $ColumnLengths = @()

            foreach ($Column in @($Item.Columns)) {

                if ($null -eq $Column) {
                    continue
                }

                $ColumnName = [string]$Column.Name

                if ([string]::IsNullOrWhiteSpace($ColumnName)) {
                    continue
                }

                if ($ColumnData.ContainsKey($ColumnName)) {
                    throw (
                        "Duplicate column '{0}' for sensor '{1}'." -f
                        $ColumnName, $SensorName
                    )
                }

                # Preserve nulls and positional order.
                # Column indices must remain aligned.
                $Values = @(
                    foreach ($Value in @($Column.Values)) {
                        if ($null -eq $Value) {
                            $null
                        }
                        else {
                            [string]$Value
                        }
                    }
                )

                $ColumnData[$ColumnName] = $Values
                $ColumnLengths += $Values.Count
            }

            $UniqueLengths = @(
                $ColumnLengths | Sort-Object -Unique
            )

            $Aligned = (
                $ColumnData.Count -gt 0 -and
                $UniqueLengths.Count -eq 1
            )

            $RowCount = 0

            if ($Aligned) {
                $RowCount = [int]$UniqueLengths[0]
            }

            if (-not $Aligned -or $RowCount -eq 0) {

                $ParsingStatus = 'No Sensor Rows'

                if (-not $Aligned) {
                    $ParsingStatus = 'Unverified Column Alignment'
                }

                [PSCustomObject]@{
                    ComputerName      = $Item.ComputerName
                    EndpointId        = $Item.EndpointId
                    ComputerGroup     = $ComputerGroupName
                    SensorName        = $SensorName
                    CollectionStatus  = 'Collected'
                    CollectionError   = $null
                    RowNumber         = $null
                    ParsingStatus     = $ParsingStatus
                    DeploymentId      = $null
                    PatchUID          = $null
                    PatchTitle        = $null
                    KBArticles        = $null
                    Status            = $null
                    ParentStatus      = $null
                    CurrentlyTargeted = $null
                    Result            = $null
                    ErrorNumber       = $null
                    ErrorMessage      = $null
                    RawFields         = $ColumnData
                    LastSeen          = $Item.LastSeen
                    CollectedAtUtc    = $CollectedAtUtc
                }

                continue
            }

            for ($Index = 0; $Index -lt $RowCount; $Index++) {

                $Fields = @{}

                foreach ($Key in $ColumnData.Keys) {
                    $Fields[$Key] = $ColumnData[$Key][$Index]
                }

                $DeploymentId = $null

                foreach ($Key in @(
                    'ID',
                    'Deployment Id',
                    'Deployment ID',
                    'Deployment IDs'
                )) {
                    if ($Fields.ContainsKey($Key)) {
                        $DeploymentId = $Fields[$Key]
                        break
                    }
                }

                $PatchUID = $null

                foreach ($Key in @(
                    'Patch UID',
                    'Tanium UID'
                )) {
                    if ($Fields.ContainsKey($Key)) {
                        $PatchUID = $Fields[$Key]
                        break
                    }
                }

                [PSCustomObject]@{
                    ComputerName      = $Item.ComputerName
                    EndpointId        = $Item.EndpointId
                    ComputerGroup     = $ComputerGroupName
                    SensorName        = $SensorName
                    CollectionStatus  = 'Collected'
                    CollectionError   = $null
                    RowNumber         = $Index + 1
                    ParsingStatus     = 'Aligned'

                    DeploymentId      = $DeploymentId
                    PatchUID          = $PatchUID
                    PatchTitle        = $Fields['Patch Title']
                    KBArticles        = $Fields['KB Articles']

                    Status            = $Fields['Status']
                    ParentStatus      = $Fields['Parent Status']
                    CurrentlyTargeted = $Fields['Currently Targeted']
                    Result            = $Fields['Result']

                    ErrorNumber       = $Fields['Error Number']
                    ErrorMessage      = $Fields['Error Message']

                    RawFields         = $Fields
                    LastSeen          = $Item.LastSeen
                    CollectedAtUtc    = $CollectedAtUtc
                }
            }
        }
    }
}



function Get-GCHTaniumPatchDeploymentHealth {
    <#
    .SYNOPSIS
        Diagnoses Tanium Patch deployment health.

    .DESCRIPTION
        Uses Patch - Deployment Statuses and
        Patch - Deployment Errors evidence.

        Correlates endpoint and deployment IDs, preserves
        reported errors and produces human-readable
        diagnoses and suggested investigations.

        Does not assume that Not Applicable means failure,
        or that no error rows means a successful installation.

        Read-only. Does not install, scan or reboot.

    .PARAMETER Evidence
        Previously collected output from
        Get-GCHTaniumPatchDeliveryEvidence.

    .PARAMETER ComputerGroupName
        Collect fresh evidence if -Evidence is omitted.

    .EXAMPLE
        Get-GCHTaniumPatchDeploymentHealth `
            -Evidence $DeliveryEvidence

    .EXAMPLE
        Get-GCHTaniumPatchDeploymentHealth `
            -ComputerGroupName "GCHHS Week 2 Production Non-Critical Patching 6pm"
    #>

    [CmdletBinding()]
    param(
        [object[]]$Evidence,

        [string]$ComputerGroupName
    )

    if (-not $PSBoundParameters.ContainsKey('Evidence')) {

        if ([string]::IsNullOrWhiteSpace($ComputerGroupName)) {
            throw "Specify -Evidence or -ComputerGroupName."
        }

        $Evidence = @(
            Get-GCHTaniumPatchDeliveryEvidence `
                -ComputerGroupName $ComputerGroupName `
                -ErrorAction Stop
        )
    }

    $CollectedAtUtc = [DateTimeOffset]::UtcNow

    # Preserve unavailable collection sources.
    $CollectionIssues = @(
        $Evidence |
            Where-Object {
                $_.CollectionStatus -ne 'Collected'
            }
    )

    foreach ($Issue in $CollectionIssues) {

        [PSCustomObject]@{
            RecordType        = 'Collection Issue'
            ComputerName      = $Issue.ComputerName
            EndpointId        = $Issue.EndpointId
            DeploymentId      = $null
            DeploymentStatus  = 'Unknown'
            ParentStatus      = $null
            CurrentlyTargeted = $null
            HealthStatus      = 'Unknown'
            ErrorCount        = 0
            ErrorDetails      = @()
            Diagnosis         = (
                "Evidence source unavailable: {0} ({1})" -f
                $Issue.SensorName,
                $Issue.CollectionStatus
            )
            Recommendation    = (
                "Review sensor availability or collection configuration."
            )
            EvidenceStatus    = $Issue.CollectionStatus
            CollectedAtUtc    = $CollectedAtUtc
        }
    }

    $Statuses = @(
        $Evidence |
            Where-Object {
                $_.SensorName -eq 'Patch - Deployment Statuses' -and
                $_.CollectionStatus -eq 'Collected' -and
                $_.ParsingStatus -eq 'Aligned'
            }
    )

    $Errors = @(
        $Evidence |
            Where-Object {
                $_.SensorName -eq 'Patch - Deployment Errors' -and
                $_.CollectionStatus -eq 'Collected' -and
                $_.ParsingStatus -eq 'Aligned'
            }
    )

    # Remove explicit no-error markers. Never assume
    # that every returned row represents a real failure.
    $ActualErrors = @(
        $Errors |
            Where-Object {
                $Message = [string]$_.ErrorMessage

                -not [string]::IsNullOrWhiteSpace($Message) -and
                $Message.Trim() -notmatch
                    '^(No Deployment Errors|No Errors|N/A|None)$'
            }
    )

    $KnownStatusKeys = @{}

    foreach ($StatusRecord in $Statuses) {

        $EndpointId = [string]$StatusRecord.EndpointId
        $DeploymentId = [string]$StatusRecord.DeploymentId

        if ([string]::IsNullOrWhiteSpace($EndpointId) -or
            [string]::IsNullOrWhiteSpace($DeploymentId)) {
            continue
        }

        $Key = "$EndpointId|$DeploymentId"
        $KnownStatusKeys[$Key] = $true

        $StatusText = [string]$StatusRecord.Status
        $ParentText = [string]$StatusRecord.ParentStatus
        $Targeted = [string]$StatusRecord.CurrentlyTargeted

        $MatchingErrors = @(
            $ActualErrors |
                Where-Object {
                    [string]$_.EndpointId -eq $EndpointId -and
                    [string]$_.DeploymentId -eq $DeploymentId
                }
        )

        $Health = 'Unknown'
        $Diagnosis = 'Deployment state requires review.'
        $Recommendation = (
            'Inspect deployment configuration and endpoint status.'
        )

        if ($MatchingErrors.Count -gt 0) {

            $Health = 'Needs Attention'
            $Diagnosis = (
                "Deployment reported {0} error record(s)." -f
                $MatchingErrors.Count
            )
            $Recommendation = (
                'Inspect the associated error messages, ' +
                'installation logs and Patch deployment configuration.'
            )
        }
        elseif ($StatusText -match
            'failed|error|rollback|timed out') {

            $Health = 'Needs Attention'
            $Diagnosis = (
                "Deployment reports a problem: $StatusText"
            )
            $Recommendation = (
                'Check deployment errors, Patch logs, ' +
                'download availability and installation prerequisites.'
            )
        }
        elseif ($StatusText -match
            'Not Applicable') {

            $Health = 'Not Applicable'
            $Diagnosis = (
                'Deployment is not applicable to this endpoint.'
            )
            $Recommendation = (
                'Verify deployment OS scope, patch applicability ' +
                'and targeting before investigating further.'
            )
        }
        elseif ($StatusText -match
            'Pending Restart|Restart Required|Pending Reboot') {

            $Health = 'Restart Pending'
            $Diagnosis = (
                'Deployment reports that a restart is required.'
            )
            $Recommendation = (
                'Correlate with the Reboot Required sensor and ' +
                'verify the approved restart window.'
            )
        }
        elseif ($StatusText -match
            'Waiting for Maintenance Window') {

            $Health = 'Waiting'
            $Diagnosis = (
                'Deployment is waiting for an approved maintenance window.'
            )
            $Recommendation = (
                'Verify maintenance-window enforcement, timing, ' +
                'download status and deployment eligibility.'
            )
        }
        elseif ($StatusText -match
            'Waiting for Required UUP Metadata') {

            $Health = 'Waiting'
            $Diagnosis = (
                'Deployment is waiting for required Windows UUP metadata.'
            )
            $Recommendation = (
                'Investigate update metadata availability ' +
                'and Patch download prerequisites.'
            )
        }
        elseif ($StatusText -match
            'download|installing|in progress|pending') {

            $Health = 'In Progress'
            $Diagnosis = (
                "Deployment reports an active or pending state: $StatusText"
            )
            $Recommendation = (
                'Review the deployment state again after ' +
                'the expected processing interval.'
            )
        }
        elseif ($StatusText -match
            'Complete|Succeeded|Success') {

            $Health = 'Reported Complete'
            $Diagnosis = (
                'Tanium reports deployment completion.'
            )
            $Recommendation = (
                'Verify installation state, required KBs ' +
                'and any pending restart before confirming compliance.'
            )
        }

        # Targeting is a separate property from applicability.
        if ($Targeted -match '^(?i:No|False)$') {
            $Diagnosis += (
                ' The endpoint is not currently targeted.'
            )
        }

        [PSCustomObject]@{
            RecordType        = 'Deployment'
            ComputerName      = $StatusRecord.ComputerName
            EndpointId        = $EndpointId
            DeploymentId      = $DeploymentId
            DeploymentStatus  = $StatusText
            ParentStatus      = $ParentText
            CurrentlyTargeted = $Targeted

            HealthStatus      = $Health
            ErrorCount        = $MatchingErrors.Count
            ErrorDetails      = @($MatchingErrors)

            Diagnosis         = $Diagnosis
            Recommendation    = $Recommendation

            EvidenceStatus    = 'Collected'
            CollectedAtUtc    = $CollectedAtUtc
        }
    }

    # Preserve errors that cannot be matched to a
    # deployment status instead of discarding them.
    foreach ($ErrorRecord in $ActualErrors) {

        $EndpointId = [string]$ErrorRecord.EndpointId
        $DeploymentId = [string]$ErrorRecord.DeploymentId
        $Key = "$EndpointId|$DeploymentId"

        if ($KnownStatusKeys.ContainsKey($Key)) {
            continue
        }

        [PSCustomObject]@{
            RecordType        = 'Unmatched Deployment Error'
            ComputerName      = $ErrorRecord.ComputerName
            EndpointId        = $EndpointId
            DeploymentId      = $DeploymentId
            DeploymentStatus  = 'Unknown'
            ParentStatus      = $null
            CurrentlyTargeted = $null

            HealthStatus      = 'Needs Attention'
            ErrorCount        = 1
            ErrorDetails      = @($ErrorRecord)

            Diagnosis         = (
                "Deployment error reported: {0}" -f
                $ErrorRecord.ErrorMessage
            )
            Recommendation    = (
                'Investigate this error and confirm the ' +
                'associated deployment status.'
            )

            EvidenceStatus    = 'Unmatched Error'
            CollectedAtUtc    = $CollectedAtUtc
        }
    }
}



function Get-GCHTaniumEndpointHealthAssessment {
    <#
    .SYNOPSIS
        Consolidates GCH Tanium Patch health evidence.

    .DESCRIPTION
        Combines endpoint/reboot health, Patch scan health
        and deployment health into one record per endpoint.

        Uses EndpointId as the join key.

        Preserves detailed diagnoses, recommendations,
        deployment records, errors and evidence gaps.

        Read-only and supports offline saved evidence.

    .PARAMETER EndpointHealth
        Output from Get-GCHTaniumEndpointPatchHealth.

    .PARAMETER ScanHealth
        Output from Get-GCHTaniumPatchScanHealth.

    .PARAMETER DeploymentHealth
        Output from Get-GCHTaniumPatchDeploymentHealth.

    .PARAMETER ComputerGroupName
        Optional group used to limit records.

    .EXAMPLE
        Get-GCHTaniumEndpointHealthAssessment `
            -EndpointHealth $PatchHealth `
            -ScanHealth $ScanHealth `
            -DeploymentHealth $GroupDeploymentHealth

    .NOTES
        Assessment is preliminary, not a declaration
        of Patch compliance or installation success.
    #>

    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object[]]$EndpointHealth,

        [Parameter(Mandatory)]
        [object[]]$ScanHealth,

        [Parameter(Mandatory)]
        [object[]]$DeploymentHealth,

        [string]$ComputerGroupName
    )

    $CollectedAtUtc = [DateTimeOffset]::UtcNow

    # Keep collection-level issues separate from
    # endpoint-specific deployment records.
    $CollectionIssues = @(
        $DeploymentHealth |
            Where-Object {
                $_ -and $_.RecordType -eq 'Collection Issue'
            }
    )

    $EndpointRecords = @(
        $EndpointHealth |
            Where-Object {
                $_ -and
                -not [string]::IsNullOrWhiteSpace(
                    [string]$_.EndpointId
                ) -and
                (
                    -not $ComputerGroupName -or
                    $_.ComputerGroup -eq $ComputerGroupName
                )
            }
    )

    $ScanRecords = @(
        $ScanHealth |
            Where-Object {
                $_ -and
                -not [string]::IsNullOrWhiteSpace(
                    [string]$_.EndpointId
                ) -and
                (
                    -not $ComputerGroupName -or
                    $_.ComputerGroup -eq $ComputerGroupName
                )
            }
    )

    $DeploymentRecords = @(
        $DeploymentHealth |
            Where-Object {
                $_ -and
                $_.RecordType -ne 'Collection Issue' -and
                -not [string]::IsNullOrWhiteSpace(
                    [string]$_.EndpointId
                ) -and
                (
                    -not $ComputerGroupName -or
                    -not $_.PSObject.Properties['ComputerGroup'] -or
                    $_.ComputerGroup -eq $ComputerGroupName
                )
            }
    )

    # Include endpoints discovered in any of the three
    # sources. Missing evidence must remain visible.
    $EndpointIds = @(
        @(
            $EndpointRecords | ForEach-Object { $_.EndpointId }
            $ScanRecords | ForEach-Object { $_.EndpointId }
            $DeploymentRecords | ForEach-Object { $_.EndpointId }
        ) |
            Where-Object {
                -not [string]::IsNullOrWhiteSpace(
                    [string]$_
                )
            } |
            Sort-Object -Unique
    )

    foreach ($EndpointId in $EndpointIds) {

        $EndpointId = [string]$EndpointId

        $BaseMatches = @(
            $EndpointRecords |
                Where-Object {
                    [string]$_.EndpointId -eq $EndpointId
                }
        )

        $ScanMatches = @(
            $ScanRecords |
                Where-Object {
                    [string]$_.EndpointId -eq $EndpointId
                }
        )

        # Use newest collection when duplicate evidence
        # exists, but identify the duplication.
        $Base = @(
            $BaseMatches |
                Sort-Object CollectedAtUtc -Descending
        ) | Select-Object -First 1

        $Scan = @(
            $ScanMatches |
                Sort-Object CollectedAtUtc -Descending
        ) | Select-Object -First 1

        $Deployments = @(
            $DeploymentRecords |
                Where-Object {
                    [string]$_.EndpointId -eq $EndpointId
                }
        )

        $ComputerName = @(
            $Base
            $Scan
            $Deployments
        ) |
            Where-Object {
                $_ -and $_.ComputerName
            } |
            Select-Object -First 1 -ExpandProperty ComputerName

        $GroupName = if ($ComputerGroupName) {
            $ComputerGroupName
        }
        elseif ($Base -and $Base.ComputerGroup) {
            $Base.ComputerGroup
        }
        elseif ($Scan -and $Scan.ComputerGroup) {
            $Scan.ComputerGroup
        }
        else {
            $null
        }

        $Findings = New-Object 'System.Collections.Generic.List[string]'
        $Recommendations = New-Object 'System.Collections.Generic.List[string]'
        $EvidenceGaps = New-Object 'System.Collections.Generic.List[string]'

        if (-not $Base) {
            $EvidenceGaps.Add('Endpoint/reboot evidence missing')
        }

        if (-not $Scan) {
            $EvidenceGaps.Add('Patch scan evidence missing')
        }

        if ($Deployments.Count -eq 0) {
            $EvidenceGaps.Add('Deployment diagnosis missing')
        }

        if ($BaseMatches.Count -gt 1) {
            $EvidenceGaps.Add('Duplicate endpoint health records')
        }

        if ($ScanMatches.Count -gt 1) {
            $EvidenceGaps.Add('Duplicate Patch scan records')
        }

        # Stage 1 - Agent and reboot evidence.
        $CheckInStatus = 'Unknown'
        $PendingReboot = 'Unknown'
        $RebootReason = $null
        $HoursSinceSeen = $null
        $LastSeenUtc = $null

        if ($Base) {
            $CheckInStatus = [string]$Base.CheckInStatus
            $PendingReboot = [string]$Base.PendingReboot
            $RebootReason = $Base.RebootReason
            $HoursSinceSeen = $Base.HoursSinceSeen
            $LastSeenUtc = $Base.LastSeenUtc

            if ($CheckInStatus -in @('Critical', 'Stale')) {
                $Findings.Add(
                    "Tanium check-in is $CheckInStatus."
                )
                $Recommendations.Add(
                    'Investigate agent connectivity and check-in freshness.'
                )
            }
            elseif ($CheckInStatus -notin @('Recent')) {
                $EvidenceGaps.Add(
                    'Endpoint check-in freshness unknown'
                )
            }

            if ($PendingReboot -eq 'Yes') {
                $Findings.Add(
                    "Reboot required: $RebootReason"
                )
                $Recommendations.Add(
                    'Review reboot reason and the approved maintenance window.'
                )
            }
            elseif ($PendingReboot -ne 'No') {
                $EvidenceGaps.Add(
                    'Pending reboot state unknown'
                )
            }
        }

        # Stage 2 - Patch scan evidence.
        $ScanHealthStatus = 'Unknown'
        $ScanStatus = 'Unknown'
        $ScanAgeDays = $null
        $CoverageStatus = $null
        $CoverageDetail = $null
        $ScanErrorCount = 0

        if ($Scan) {
            $ScanHealthStatus = [string]$Scan.HealthStatus
            $ScanStatus = [string]$Scan.ScanStatus
            $ScanAgeDays = $Scan.ScanAgeDays
            $CoverageStatus = $Scan.CoverageStatus
            $CoverageDetail = $Scan.CoverageDetail
            $ScanErrorCount = [int]$Scan.ScanErrorCount

            if ($ScanHealthStatus -notin @('Healthy')) {
                if ($Scan.Diagnosis) {
                    $Findings.Add([string]$Scan.Diagnosis)
                }
                if ($Scan.Recommendation) {
                    $Recommendations.Add(
                        [string]$Scan.Recommendation
                    )
                }
            }

            if (-not $Scan.EvidenceComplete) {
                $EvidenceGaps.Add(
                    'Patch scan evidence incomplete'
                )
            }
        }

        # Stage 3 - Deployment evidence.
        $ActiveDeploymentIssues = @(
            $Deployments |
                Where-Object {
                    $_.HealthStatus -eq 'Needs Attention'
                }
        )

        $WaitingDeployments = @(
            $Deployments |
                Where-Object {
                    $_.HealthStatus -eq 'Waiting'
                }
        )

        $RestartDeployments = @(
            $Deployments |
                Where-Object {
                    $_.HealthStatus -eq 'Restart Pending'
                }
        )

        $CompletedDeployments = @(
            $Deployments |
                Where-Object {
                    $_.HealthStatus -eq 'Reported Complete'
                }
        )

        $UnknownDeployments = @(
            $Deployments |
                Where-Object {
                    $_.HealthStatus -eq 'Unknown'
                }
        )

        foreach ($Deployment in $ActiveDeploymentIssues) {
            $Findings.Add(
                "Deployment $($Deployment.DeploymentId): $($Deployment.Diagnosis)"
            )

            if ($Deployment.Recommendation) {
                $Recommendations.Add(
                    [string]$Deployment.Recommendation
                )
            }
        }

        if ($WaitingDeployments.Count -gt 0) {
            $Findings.Add(
                "$($WaitingDeployments.Count) deployment(s) waiting."
            )
        }

        if ($RestartDeployments.Count -gt 0) {
            $Findings.Add(
                "$($RestartDeployments.Count) deployment(s) reporting restart pending."
            )
            $Recommendations.Add(
                'Correlate deployment restart state with endpoint reboot evidence.'
            )
        }

        if ($UnknownDeployments.Count -gt 0) {
            $EvidenceGaps.Add(
                "$($UnknownDeployments.Count) deployment status(es) unknown"
            )
        }

        # Overall priority. Distinguish operational issues
        # from missing evidence and expected waiting states.
        $Assessment = 'Review'
        $Priority = 3

        if (
            $CheckInStatus -eq 'Critical' -or
            $ActiveDeploymentIssues.Count -gt 0 -or
            $ScanHealthStatus -eq 'Needs Attention'
        ) {
            $Assessment = 'Needs Attention'
            $Priority = 1
        }
        elseif (
            $CheckInStatus -eq 'Stale' -or
            $ScanHealthStatus -eq 'Warning'
        ) {
            $Assessment = 'Warning'
            $Priority = 2
        }
        elseif ($EvidenceGaps.Count -gt 0) {
            $Assessment = 'Incomplete Evidence'
            $Priority = 3
        }
        elseif (
            $PendingReboot -eq 'Yes' -or
            $RestartDeployments.Count -gt 0
        ) {
            $Assessment = 'Restart Review'
            $Priority = 3
        }
        elseif ($WaitingDeployments.Count -gt 0) {
            $Assessment = 'Waiting'
            $Priority = 4
        }
        elseif (
            $CheckInStatus -eq 'Recent' -and
            $ScanHealthStatus -eq 'Healthy'
        ) {
            $Assessment = 'Baseline Healthy'
            $Priority = 5
        }

        if ($Findings.Count -eq 0) {
            $Findings.Add(
                'No issue identified in the available baseline evidence.'
            )
        }

        if ($Recommendations.Count -eq 0) {
            $Recommendations.Add(
                'Continue with patch installation and compliance verification.'
            )
        }

        # Collection-level gaps apply to the overall
        # report, not as fictitious endpoint failures.
        $UnavailableSources = @(
            $CollectionIssues |
                ForEach-Object {
                    "$($_.Diagnosis)"
                } |
                Sort-Object -Unique
        )

        [PSCustomObject]@{
            ComputerName             = $ComputerName
            EndpointId               = $EndpointId
            ComputerGroup            = $GroupName

            Assessment               = $Assessment
            Priority                 = $Priority

            CheckInStatus            = $CheckInStatus
            HoursSinceSeen           = $HoursSinceSeen
            LastSeenUtc              = $LastSeenUtc
            PendingReboot            = $PendingReboot
            RebootReason             = $RebootReason

            ScanHealthStatus         = $ScanHealthStatus
            ScanStatus               = $ScanStatus
            ScanAgeDays              = $ScanAgeDays
            CoverageStatus           = $CoverageStatus
            CoverageDetail           = $CoverageDetail
            ScanErrorCount           = $ScanErrorCount

            DeploymentCount          = $Deployments.Count
            DeploymentIssueCount     = $ActiveDeploymentIssues.Count
            WaitingDeploymentCount   = $WaitingDeployments.Count
            RestartDeploymentCount   = $RestartDeployments.Count
            CompleteDeploymentCount  = $CompletedDeployments.Count
            UnknownDeploymentCount   = $UnknownDeployments.Count

            Findings                 = @(
                $Findings | Select-Object -Unique
            )
            Recommendations          = @(
                $Recommendations | Select-Object -Unique
            )

            FindingSummary           = (
                @($Findings | Select-Object -Unique) -join ' '
            )

            RecommendationSummary    = (
                @($Recommendations | Select-Object -Unique) -join ' '
            )

            EvidenceGaps             = @(
                $EvidenceGaps | Select-Object -Unique
            )
            EvidenceComplete         = (
                $EvidenceGaps.Count -eq 0
            )

            UnavailableSources       = $UnavailableSources

            EndpointHealthEvidence   = $Base
            ScanHealthEvidence       = $Scan
            DeploymentDetails        = @($Deployments)

            PatchCompliance          = 'Not Assessed'
            InstallationVerified     = $false
            DownloadVerified         = $false

            CollectedAtUtc           = $CollectedAtUtc
        }
    }
}




function Get-GCHTaniumEndpointOSInventory {
    <#
    .SYNOPSIS
        Gets OS name and platform from registered Tanium sensors.
    .DESCRIPTION
        Uses the existing read-only Get-GCHTaniumSensorReading collector.
        Matches Operating System and OS Platform by Tanium EndpointId.
        Returns one inventory object per endpoint, with unknown values left
        explicit. Does not infer OS from name, domain or patch deployment.
    .EXAMPLE
        Get-GCHTaniumEndpointOSInventory -ComputerGroupName 'My Patch Group'
    .EXAMPLE
        Get-GCHTaniumEndpointOSInventory -ComputerGroupName 'My Patch Group' -ComputerName 'host.example.org'
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)]
        [ValidateNotNullOrEmpty()]
        [string]$ComputerGroupName,
        [string]$ComputerName
    )

    $Sensors = @('Operating System', 'OS Platform')
    $ById = @{}
    $Errors = @{}

    foreach ($Sensor in $Sensors) {
        Write-Verbose ("Collecting OS inventory sensor: {0}" -f $Sensor)
        try {
            $Args = @{
                ComputerGroupName = $ComputerGroupName
                SensorName = $Sensor
                ErrorAction = 'Stop'
            }
            if (-not [string]::IsNullOrWhiteSpace($ComputerName)) {
                $Args['ComputerName'] = $ComputerName
            }
            $Readings = @(Get-GCHTaniumSensorReading @Args)
        }
        catch {
            $Errors[$Sensor] = $_.Exception.Message
            Write-Warning ("OS sensor '{0}' unavailable: {1}" -f $Sensor, $_.Exception.Message)
            continue
        }

        foreach ($Reading in $Readings) {
            if ($null -eq $Reading) { continue }
            $Id = [string]$Reading.EndpointId
            if ([string]::IsNullOrWhiteSpace($Id)) { continue }

            if (-not $ById.ContainsKey($Id)) {
                $ById[$Id] = [PSCustomObject]@{
                    ComputerName = [string]$Reading.ComputerName
                    EndpointId = $Id
                    ComputerGroup = $ComputerGroupName
                    OperatingSystem = 'Unknown'
                    OSPlatform = 'Unknown'
                    OSDataStatus = 'Incomplete'
                    LastSeen = $Reading.LastSeen
                    Source = 'Tanium Gateway sensor readings'
                    CollectedAtUtc = [DateTimeOffset]::UtcNow
                }
            }

            $Target = $ById[$Id]
            $Value = $null
            # The sensors discovered in this tenant are single-column, but
            # read actual column values to avoid mixing names and metadata.
            $Columns = @($Reading.Columns | Where-Object { $null -ne $_ })
            if ($Columns.Count -eq 1) {
                $NonBlank = @(
                    $Columns[0].Values |
                        Where-Object { $null -ne $_ -and -not [string]::IsNullOrWhiteSpace([string]$_) }
                )
                if ($NonBlank.Count -eq 1) { $Value = [string]$NonBlank[0] }
            }
            elseif ($Columns.Count -eq 0) {
                $RawValues = @($Reading.Values | Where-Object { $null -ne $_ -and -not [string]::IsNullOrWhiteSpace([string]$_) })
                if ($RawValues.Count -eq 1) { $Value = [string]$RawValues[0] }
            }
            if ($Value) {
                $Value = $Value.Trim()
                if ($Value -match '^(?i:unknown|n/a|not available|no results)$') { $Value = $null }
            }

            if ($Sensor -eq 'Operating System' -and $Value) {
                $Target.OperatingSystem = $Value
            }
            if ($Sensor -eq 'OS Platform' -and $Value) {
                $Target.OSPlatform = $Value
            }
            if (-not $Target.ComputerName -and $Reading.ComputerName) {
                $Target.ComputerName = [string]$Reading.ComputerName
            }
        }
    }

    foreach ($Record in $ById.Values) {
        if ($Record.OperatingSystem -ne 'Unknown' -and $Record.OSPlatform -ne 'Unknown') {
            $Record.OSDataStatus = 'Complete'
        }
        elseif ($Record.OperatingSystem -eq 'Unknown' -and $Record.OSPlatform -eq 'Unknown') {
            $Record.OSDataStatus = 'Unavailable'
        }
        else {
            $Record.OSDataStatus = 'Partial'
        }
        $Record
    }
}




function Start-GCHTaniumEndpointHealthReport {
    <#
    .SYNOPSIS
        Collects Tanium Patch health evidence and opens the interactive HTML dashboard.
    .DESCRIPTION
        One-command read-only pipeline:
          1. Validate/reuse Tanium API connection
          2. Collect endpoint and reboot health
          3. Collect Patch scan health
          4. Collect deployment statuses/errors (unregistered sensors tolerated
             by Get-GCHTaniumPatchDeliveryEvidence)
          5. Consolidate endpoint assessments
          6. Collect operating-system inventory
          7. Export and optionally open the offline HTML report
        Does not patch endpoints, execute scans, or register sensors.
    .EXAMPLE
        Start-GCHTaniumEndpointHealthReport
        Uses the current Week 2 POC group.
    .EXAMPLE
        Start-GCHTaniumEndpointHealthReport -ComputerGroupName 'My Patch Group'
    .EXAMPLE
        Start-GCHTaniumEndpointHealthReport
        Uses the current Week 2 POC group.
    .EXAMPLE
        Start-GCHTaniumEndpointHealthReport -ComputerGroupName 'My Patch Group' -Path 'C:\Reports\Patch-Health.html' -Verbose
    .EXAMPLE
        Start-GCHTaniumEndpointHealthReport
        Uses the current Week 2 POC group.
    .EXAMPLE
        Start-GCHTaniumEndpointHealthReport -ComputerGroupName 'My Patch Group' -NoOpen
    #>
    [CmdletBinding()]
    param(
        [ValidateNotNullOrEmpty()]
        [string]$ComputerGroupName = 'GCHHS Week 2 Production Non-Critical Patching 6pm',

        [ValidateNotNullOrEmpty()]
        [string]$Path = (Join-Path $env:TEMP ('GCH-Tanium-Endpoint-Health-{0}.html' -f (Get-Date -Format 'yyyyMMdd-HHmmss'))),

        [switch]$NoOpen
    )

    $RequiredCommands = @(
        'Get-GCHTaniumConnection',
        'Connect-GCHTanium',
        'Get-GCHTaniumEndpointPatchHealth',
        'Get-GCHTaniumPatchScanHealth',
        'Get-GCHTaniumPatchDeliveryEvidence',
        'Get-GCHTaniumPatchDeploymentHealth',
        'Get-GCHTaniumEndpointHealthAssessment',
        'Get-GCHTaniumEndpointOSInventory',
        'Export-GCHTaniumEndpointHealthHtmlReport'
    )

    $Missing = @($RequiredCommands | Where-Object { -not (Get-Command -Name $_ -ErrorAction SilentlyContinue) })
    if ($Missing.Count -gt 0) {
        throw ('Required Tanium functions are not loaded: {0}. Import the current Tanium.psm1, including the dashboard and OS inventory functions.' -f ($Missing -join ', '))
    }

    Write-Host ''
    Write-Host 'GCH Infrastructure | Endpoint Patch Health Report' -ForegroundColor Cyan
    Write-Host ('-' * 78) -ForegroundColor DarkGray
    Write-Host ('Computer group: {0}' -f $ComputerGroupName)

    $Connection = Get-GCHTaniumConnection -ErrorAction Stop
    if (-not $Connection.Connected) {
        Write-Host 'No cached Tanium connection. Connecting...' -ForegroundColor Yellow
        $null = Connect-GCHTanium -ErrorAction Stop
    }
    else {
        Write-Verbose 'Using cached Tanium connection.'
    }

    Write-Host '[1/6] Collecting endpoint/reboot health...' -ForegroundColor Cyan
    $EndpointHealth = @(Get-GCHTaniumEndpointPatchHealth -ComputerGroupName $ComputerGroupName -ErrorAction Stop)
    if ($EndpointHealth.Count -eq 0) { throw 'Endpoint/reboot collection returned no records; report not generated.' }

    Write-Host '[2/6] Collecting Patch scan health...' -ForegroundColor Cyan
    $ScanHealth = @(Get-GCHTaniumPatchScanHealth -ComputerGroupName $ComputerGroupName -ErrorAction Stop)
    if ($ScanHealth.Count -eq 0) { throw 'Patch scan collection returned no records; report not generated.' }

    Write-Host '[3/6] Collecting deployment evidence and diagnoses...' -ForegroundColor Cyan
    $DeliveryEvidence = @(Get-GCHTaniumPatchDeliveryEvidence -ComputerGroupName $ComputerGroupName -ErrorAction Stop)
    if ($DeliveryEvidence.Count -eq 0) { throw 'Deployment evidence collection returned no records; report not generated.' }
    $DeploymentHealth = @(Get-GCHTaniumPatchDeploymentHealth -Evidence $DeliveryEvidence -ErrorAction Stop)
    if ($DeploymentHealth.Count -eq 0) { throw 'Deployment assessment returned no records; report not generated.' }

    Write-Host '[4/6] Consolidating endpoint diagnoses...' -ForegroundColor Cyan
    $Assessment = @(Get-GCHTaniumEndpointHealthAssessment -EndpointHealth $EndpointHealth -ScanHealth $ScanHealth -DeploymentHealth $DeploymentHealth -ComputerGroupName $ComputerGroupName -ErrorAction Stop)
    if ($Assessment.Count -eq 0) { throw 'Consolidated assessment returned no records; report not generated.' }

    Write-Host '[5/6] Collecting operating-system inventory...' -ForegroundColor Cyan
    $OSInventory = @()
    try {
        $OSInventory = @(Get-GCHTaniumEndpointOSInventory -ComputerGroupName $ComputerGroupName -ErrorAction Stop)
    }
    catch {
        Write-Warning ('OS inventory unavailable; the report will use Unknown where necessary: {0}' -f $_.Exception.Message)
    }
    if ($OSInventory.Count -eq 0) {
        Write-Warning 'No OS inventory records collected; operating-system values may show Unknown.'
    }

    Write-Host '[6/6] Generating offline HTML dashboard...' -ForegroundColor Cyan
    $ExportArgs = @{
        Assessment = $Assessment
        OperatingSystemEvidence = $OSInventory
        Path = $Path
        ErrorAction = 'Stop'
    }
    if (-not $NoOpen) { $ExportArgs['Open'] = $true }
    $File = Export-GCHTaniumEndpointHealthHtmlReport @ExportArgs

    Write-Host ''
    Write-Host ('Endpoints assessed: {0}' -f $Assessment.Count) -ForegroundColor Green
    Write-Host ('OS inventory rows: {0}' -f $OSInventory.Count)
    Write-Host ('Deployment diagnosis rows: {0}' -f $DeploymentHealth.Count)
    Write-Host ('Dashboard: {0}' -f $File.FullName) -ForegroundColor Green
    Write-Host ''
    $Assessment | Group-Object Assessment | Sort-Object Count -Descending |
        Select-Object Name, Count | Format-Table -AutoSize | Out-Host

    # Return useful metadata without flooding the pipeline with hundreds of records.
    [PSCustomObject]@{
        ComputerGroupName = $ComputerGroupName
        EndpointCount = $Assessment.Count
        DeploymentRecordCount = $DeploymentHealth.Count
        OSInventoryCount = $OSInventory.Count
        ReportPath = $File.FullName
        GeneratedAt = Get-Date
    }
}



function Get-GCHTaniumFleetPatchInventory {
    <#
    .SYNOPSIS
        Collects endpoint-level applicable patches and available installation history.
    .DESCRIPTION
        Read-only. One object per reported patch plus explicit collection/empty records.
        A successful Applicable Patches collection does NOT prove installation.
        Patch Installation History, if TDS-harvested, is historical evidence only.
        Supports multiple computer groups; deduplicates by Tanium EndpointId.
    .EXAMPLE
        $Fleet = @(Get-GCHTaniumFleetPatchInventory -ComputerGroupName 'My Group' -Verbose)
    .EXAMPLE
        $Fleet = @(Get-GCHTaniumFleetPatchInventory -ComputerGroupName @('Group A','Group B'))
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)][string[]]$ComputerGroupName,
        [string]$InstallationSensorName = 'Patch Installation History',
        [switch]$SkipInstallationHistory
    )

    # Sensor inventory is metadata only; verify installed-history availability first.
    $HistoryAvailable = $false
    if (-not $SkipInstallationHistory) {
        try {
            $Inventory = @(Get-GCHTaniumSensorInventory -ShowAll -ErrorAction Stop)
            $HistoryEntry = @($Inventory | Where-Object { $_.Name -eq $InstallationSensorName } | Select-Object -First 1)
            $HistoryAvailable = ($HistoryEntry.Count -eq 1 -and $HistoryEntry[0].Harvested -eq $true)
            if (-not $HistoryAvailable) {
                Write-Warning "Installation sensor '$InstallationSensorName' is not confirmed TDS-harvested; installed results remain unverified."
            }
        }
        catch {
            Write-Warning "Installation-sensor discovery unavailable: $($_.Exception.Message). Continuing with applicability only."
        }
    }

    $Seen = @{}
    foreach ($Group in $ComputerGroupName) {
        foreach ($Sensor in @('Applicable Patches', $InstallationSensorName)) {
            if ($Sensor -eq $InstallationSensorName -and (-not $HistoryAvailable -or $SkipInstallationHistory)) { continue }
            Write-Verbose "Collecting '$Sensor' from '$Group'"
            $Readings = @()
            try {
                $Readings = @(Get-GCHTaniumSensorReading -ComputerGroupName $Group -SensorName $Sensor -ErrorAction Stop)
            }
            catch {
                Write-Warning "Sensor '$Sensor' failed for '$Group': $($_.Exception.Message)"
                # A group-level collection issue; no endpoint-specific diagnosis is inferred.
                [PSCustomObject]@{ ComputerName=$null; EndpointId=$null; ComputerGroup=$Group; EvidenceType='Collection Issue'; PatchStatus='Unknown'; Title=$null; KBArticles=$null; CVEIds=$null; InstallStatus=$null; Severity=$null; Product=$null; Classification=$null; SourceSensor=$Sensor; EvidenceNote=$_.Exception.Message; LastSeen=$null; RawFields=$null }
                continue
            }
            foreach ($Reading in $Readings) {
                $Id = [string]$Reading.EndpointId
                if ([string]::IsNullOrWhiteSpace($Id)) { continue }
                # Avoid duplicate rows when groups overlap.
                $DedupPrefix = "$Id|$Sensor"
                if ($Seen.ContainsKey($DedupPrefix)) { continue }
                $Seen[$DedupPrefix] = $true
                $Cols = @{}
                $Lengths = @()
                foreach ($Column in @($Reading.Columns)) {
                    if ($null -eq $Column) { continue }
                    $Name = [string]$Column.Name
                    if ([string]::IsNullOrWhiteSpace($Name)) { continue }
                    if ($Cols.ContainsKey($Name)) { continue }
                    $Values = @($Column.Values)
                    $Cols[$Name] = $Values
                    $Lengths += $Values.Count
                }
                $Distinct = @($Lengths | Sort-Object -Unique)
                if ($Cols.Count -eq 0 -or $Distinct.Count -ne 1) {
                    [PSCustomObject]@{ ComputerName=$Reading.ComputerName; EndpointId=$Id; ComputerGroup=$Group; EvidenceType='Parse Issue'; PatchStatus='Unknown'; Title=$null; KBArticles=$null; CVEIds=$null; InstallStatus=$null; Severity=$null; Product=$null; Classification=$null; SourceSensor=$Sensor; EvidenceNote='Missing or unaligned sensor columns'; LastSeen=$Reading.LastSeen; RawFields=$Cols }
                    continue
                }
                $Count = [int]$Distinct[0]
                if ($Count -eq 0) {
                    [PSCustomObject]@{ ComputerName=$Reading.ComputerName; EndpointId=$Id; ComputerGroup=$Group; EvidenceType='Empty Result'; PatchStatus='Unknown'; Title=$null; KBArticles=$null; CVEIds=$null; InstallStatus=$null; Severity=$null; Product=$null; Classification=$null; SourceSensor=$Sensor; EvidenceNote='Sensor returned zero rows'; LastSeen=$Reading.LastSeen; RawFields=$Cols }
                    continue
                }
                for ($i = 0; $i -lt $Count; $i++) {
                    $Fields = @{}
                    foreach ($Key in $Cols.Keys) { $Fields[$Key] = $Cols[$Key][$i] }
                    $Title = [string]$Fields['Title']
                    $Type = 'Applicable Patch'
                    $State = 'Required (Reported Applicable)'
                    $Note = 'Tanium applicable-patch sensor; installation is not established'
                    if ($Sensor -eq $InstallationSensorName) {
                        $Type = 'Installation History'
                        $State = 'Installation Recorded (Historical)'
                        $Note = 'History is not proof the patch remains installed or that the CVE is remediated'
                    }
                    if ($Title -match '^(?i:No Patches Required|No Patches Found|No Results|No Data)$') {
                        $Type = 'No Patches Reported'
                        $State = 'Unknown'
                        $Note = 'No entries reported; verify scan health before concluding compliance'
                    }
                    elseif ([string]::IsNullOrWhiteSpace($Title)) {
                        $Type = 'Uninterpreted Row'
                        $State = 'Unknown'
                        $Note = 'No Title field; inspect RawFields before interpreting'
                    }
                    $KB = $Fields['KB Articles']
                    if (-not $KB) { $KB = $Fields['KB Article'] }
                    if (-not $KB) { $KB = $Fields['KB'] }
                    $CVE = $Fields['CVE IDs']
                    if (-not $CVE) { $CVE = $Fields['CVE ID'] }
                    [PSCustomObject]@{
                        ComputerName=$Reading.ComputerName; EndpointId=$Id; ComputerGroup=$Group
                        EvidenceType=$Type; PatchStatus=$State; Title=$Title
                        KBArticles=[string]$KB; CVEIds=[string]$CVE
                        InstallStatus=[string]$Fields['Install Status']
                        Severity=[string]$Fields['Severity']; Product=[string]$Fields['Product']
                        Classification=[string]$Fields['Classification']
                        SourceSensor=$Sensor; EvidenceNote=$Note
                        LastSeen=$Reading.LastSeen; RawFields=$Fields
                    }
                }
            }
        }
    }
}



function Find-GCHTaniumFleetPatch {
    <#
    .SYNOPSIS
        Filters collected fleet patch evidence for a KB or CVE, including unknown endpoints.
    .DESCRIPTION
        One result per endpoint per matching patch. Endpoints with no matching evidence
        remain Unknown, NOT Installed or Not Applicable. CVE-to-KB mapping for installation
        history needs an optional catalog such as deployment 14's resolved patches.
    .EXAMPLE
        Find-GCHTaniumFleetPatch -Evidence $Fleet -KB 'KB5139772' -IncludeUnknown
    .EXAMPLE
        Find-GCHTaniumFleetPatch -Evidence $Fleet -CVE 'CVE-2026-142748' -CatalogPatches $PatchList.patches -IncludeUnknown | Out-GridView
    #>
    [CmdletBinding(DefaultParameterSetName='KB')]
    param(
        [Parameter(Mandatory=$true)][object[]]$Evidence,
        [Parameter(ParameterSetName='KB',Mandatory=$true)][string]$KB,
        [Parameter(ParameterSetName='CVE',Mandatory=$true)][string]$CVE,
        [object[]]$CatalogPatches,
        [switch]$IncludeUnknown
    )
    if ($PSCmdlet.ParameterSetName -eq 'KB') {
        if ($KB -notmatch '^(?i:KB)?\d{5,8}$') { throw 'Specify a KB such as KB5139772.' }
        $Target = 'KB' + ($KB -replace '^(?i:KB)', '')
        $TokenRegex = '(?i)(?<![A-Za-z0-9])' + [regex]::Escape($Target) + '(?![0-9])'
    }
    else {
        if ($CVE -notmatch '^(?i:CVE)-\d{4}-\d{4,}$') { throw 'Specify a CVE such as CVE-2026-142748.' }
        $Target = $CVE.ToUpperInvariant()
        $TokenRegex = '(?i)(?<![A-Za-z0-9])' + [regex]::Escape($Target) + '(?![0-9])'
    }
    $CatalogKBs = @{}
    if ($CatalogPatches -and $PSCmdlet.ParameterSetName -eq 'CVE') {
        foreach ($P in $CatalogPatches) {
            if ([string]$P.cveIds -match $TokenRegex) {
                foreach ($M in [regex]::Matches([string]$P.kbArticles, '(?i)KB\d{5,8}')) {
                    $CatalogKBs[$M.Value.ToUpperInvariant()] = $true
                }
            }
        }
    }
    $ByEndpoint = @{}
    foreach ($Row in $Evidence) {
        if (-not $Row -or -not $Row.EndpointId) { continue }
        $Key = [string]$Row.EndpointId
        if (-not $ByEndpoint.ContainsKey($Key)) {
            $ByEndpoint[$Key] = New-Object 'System.Collections.Generic.List[object]'
        }
        $ByEndpoint[$Key].Add($Row)
    }
    foreach ($Id in $ByEndpoint.Keys) {
        $Rows = @($ByEndpoint[$Id].ToArray())
        $Name = [string]$Rows[0].ComputerName
        $Matches = @(
            foreach ($Row in $Rows) {
                $Matched = $false
                if ($PSCmdlet.ParameterSetName -eq 'KB') {
                    $Matched = ([string]$Row.KBArticles -match $TokenRegex -or [string]$Row.Title -match $TokenRegex)
                }
                else {
                    $Matched = ([string]$Row.CVEIds -match $TokenRegex)
                    if (-not $Matched -and $Row.EvidenceType -eq 'Installation History') {
                        foreach ($M in [regex]::Matches(([string]$Row.KBArticles + ' ' + [string]$Row.Title), '(?i)KB\d{5,8}')) {
                            if ($CatalogKBs.ContainsKey($M.Value.ToUpperInvariant())) { $Matched = $true; break }
                        }
                    }
                }
                if ($Matched -and $Row.EvidenceType -in @('Applicable Patch','Installation History')) { $Row }
            }
        )
        if ($Matches.Count -gt 0) {
            foreach ($Match in $Matches) {
                [PSCustomObject]@{
                    ComputerName=$Match.ComputerName; EndpointId=$Id; Query=$Target
                    PatchStatus=$Match.PatchStatus; EvidenceType=$Match.EvidenceType
                    KBArticles=$Match.KBArticles; CVEIds=$Match.CVEIds; Title=$Match.Title
                    InstallStatus=$Match.InstallStatus; SourceSensor=$Match.SourceSensor
                    EvidenceNote=$Match.EvidenceNote; ComputerGroup=$Match.ComputerGroup
                }
            }
        }
        elseif ($IncludeUnknown) {
            $Issue = (@($Rows | Where-Object { $_.EvidenceType -in @('Collection Issue','Parse Issue','Empty Result') } | Select-Object -First 1))
            $Note = 'No matching endpoint evidence. Not proof of Installed or Not Applicable.'
            if ($Issue.Count -gt 0) { $Note += ' Some data was incomplete.' }
            [PSCustomObject]@{
                ComputerName=$Name; EndpointId=$Id; Query=$Target; PatchStatus='Unknown'
                EvidenceType='No matching evidence'; KBArticles=$null; CVEIds=$null
                Title=$null; InstallStatus=$null; SourceSensor=$null
                EvidenceNote=$Note; ComputerGroup=$Rows[0].ComputerGroup
            }
        }
    }
}




function Get-GCHTaniumServerFleet {
    <#
    .SYNOPSIS
        Builds a deduplicated, read-only Tanium server inventory from authorised computer groups.
    .DESCRIPTION
        Queries the registered 'Operating System' and 'OS Platform' sensors through
        Get-GCHTaniumSensorReading, then joins results by Tanium EndpointId.
        Windows Server endpoints are classified as servers; Linux endpoints are
        included as Linux - role unverified (Linux could be a workstation).
        Unknown OS endpoints are retained as Unclassified - review so they cannot
        silently disappear from the inventory. Windows workstations and other
        known non-server platforms are excluded unless -IncludeNonServers is set.

        This inventories the UNION of the specified groups, NOT necessarily every
        endpoint in the Tanium tenant. Failed/inaccessible groups are recorded in
        -CollectionStatusVariable; they are never silently treated as empty.
        No changes are made to Tanium or endpoints.
    .PARAMETER ComputerGroupName
        One or more existing, authorised Tanium computer group names.
    .PARAMETER GroupFile
        Text file of computer-group names, one per line; blank and # lines ignored.
    .PARAMETER IncludeNonServers
        Include Windows workstations and other known non-server devices in output.
    .PARAMETER ExcludeUnclassified
        Exclude endpoints whose operating system cannot be classified. Default
        is to retain these so reporting gaps are visible.
    .PARAMETER CollectionStatusVariable
        Optional caller variable name receiving one collection-status object per
        group and sensor, including failures and number of endpoint readings.
    .PARAMETER CsvPath
        Optional output file for the inventory (creates destination directory).
    .PARAMETER NamesPath
        Optional output TXT file, containing unique computer names, one per line.
    .EXAMPLE
        $Fleet = @(Get-GCHTaniumServerFleet -ComputerGroupName 'GCHHS AutoPatch' -Verbose)
    .EXAMPLE
        $Fleet = @(Get-GCHTaniumServerFleet -GroupFile 'C:\Scripts\Tanium\ServerGroups.txt' -CollectionStatusVariable FleetStatus -CsvPath 'C:\Temp\GCH-Tanium-Servers.csv' -NamesPath 'C:\Temp\GCH-Tanium-Servers.txt')
        $FleetStatus | Format-Table -AutoSize
    .EXAMPLE
        Get-GCHTaniumServerFleet -ComputerGroupName @('Group A','Group B') -IncludeNonServers | Out-GridView
    .NOTES
        Requires Get-GCHTaniumSensorReading and a valid Connect-GCHTanium session.
        No group named 'All Computers' is assumed to exist.
    #>
    [CmdletBinding(DefaultParameterSetName='Groups')]
    param(
        [Parameter(Mandatory=$true, ParameterSetName='Groups')]
        [ValidateNotNullOrEmpty()]
        [string[]]$ComputerGroupName,

        [Parameter(Mandatory=$true, ParameterSetName='File')]
        [ValidateNotNullOrEmpty()]
        [string]$GroupFile,

        [switch]$IncludeNonServers,
        [switch]$ExcludeUnclassified,
        [string]$CollectionStatusVariable,
        [string]$CsvPath,
        [string]$NamesPath
    )

    if (-not (Get-Command Get-GCHTaniumSensorReading -ErrorAction SilentlyContinue)) {
        throw 'Get-GCHTaniumSensorReading is unavailable. Import Tanium.psm1 first.'
    }

    if ($PSCmdlet.ParameterSetName -eq 'File') {
        if (-not (Test-Path -LiteralPath $GroupFile -PathType Leaf)) {
            throw "Group file not found: $GroupFile"
        }
        $Groups = @(
            Get-Content -LiteralPath $GroupFile -ErrorAction Stop |
                ForEach-Object { $_.Trim() } |
                Where-Object { $_ -and -not $_.StartsWith('#') } |
                Sort-Object -Unique
        )
    }
    else {
        $Groups = @(
            $ComputerGroupName |
                ForEach-Object { $_.Trim() } |
                Where-Object { $_ } |
                Sort-Object -Unique
        )
    }

    if ($Groups.Count -eq 0) { throw 'No computer groups supplied.' }

    $ById = @{}
    $CollectionStatus = New-Object 'System.Collections.Generic.List[object]'
    $Sensors = @('Operating System', 'OS Platform')
    $CollectedAt = [DateTimeOffset]::UtcNow

    foreach ($Group in $Groups) {
        foreach ($Sensor in $Sensors) {
            Write-Verbose ("Collecting group '{0}', sensor '{1}'" -f $Group, $Sensor)
            try {
                $Readings = @(
                    Get-GCHTaniumSensorReading -ComputerGroupName $Group -SensorName $Sensor -ErrorAction Stop
                )
                $CollectionStatus.Add([PSCustomObject]@{
                    ComputerGroup = $Group
                    SensorName    = $Sensor
                    Status        = 'Success'
                    EndpointRows  = $Readings.Count
                    ErrorMessage  = $null
                })
            }
            catch {
                $Message = $_.Exception.Message
                $Kind = 'Failed'
                if ($Message -match '403|forbidden|permission|access denied') { $Kind = 'Access Denied / Forbidden' }
                elseif ($Message -match 'must be registered with Tanium Data Service') { $Kind = 'Not Registered' }
                elseif ($Message -match 'must contain all required parameters') { $Kind = 'Parameters Required' }

                $CollectionStatus.Add([PSCustomObject]@{
                    ComputerGroup = $Group
                    SensorName    = $Sensor
                    Status        = $Kind
                    EndpointRows  = 0
                    ErrorMessage  = $Message
                })
                Write-Warning ("Group '{0}' / '{1}': {2}" -f $Group, $Sensor, $Message)
                continue
            }

            foreach ($Reading in $Readings) {
                if ($null -eq $Reading) { continue }
                $Id = [string]$Reading.EndpointId
                if ([string]::IsNullOrWhiteSpace($Id)) {
                    Write-Warning ("Reading in '{0}' has no EndpointId; cannot safely deduplicate." -f $Group)
                    continue
                }

                if (-not $ById.ContainsKey($Id)) {
                    $ById[$Id] = [PSCustomObject]@{
                        ComputerName        = [string]$Reading.ComputerName
                        EndpointId          = $Id
                        OperatingSystem     = 'Unknown'
                        OSPlatform          = 'Unknown'
                        Classification      = 'Unclassified - review'
                        OSDataStatus        = 'Incomplete'
                        SourceGroups        = @()
                        LastSeen            = $Reading.LastSeen
                        CollectedAtUtc      = $CollectedAt
                        Source              = 'Tanium Gateway sensors'
                        ConflictingOSValues = $false
                    }
                }
                $Entry = $ById[$Id]
                if ($Group -notin @($Entry.SourceGroups)) {
                    $Entry.SourceGroups = @($Entry.SourceGroups) + $Group
                }
                if (-not $Entry.ComputerName -and $Reading.ComputerName) {
                    $Entry.ComputerName = [string]$Reading.ComputerName
                }
                if ($Reading.LastSeen) { $Entry.LastSeen = $Reading.LastSeen }

                # Sensors are expected to return exactly one column/value per endpoint.
                # Do not flatten several values into a fabricated OS name.
                $Values = @()
                $Columns = @($Reading.Columns | Where-Object { $null -ne $_ })
                if ($Columns.Count -eq 1) {
                    $Values = @($Columns[0].Values | Where-Object { $null -ne $_ -and [string]$_ -ne '' })
                }
                elseif ($Columns.Count -eq 0) {
                    $Values = @($Reading.Values | Where-Object { $null -ne $_ -and [string]$_ -ne '' })
                }
                if ($Values.Count -ne 1) { continue }
                $Value = ([string]$Values[0]).Trim()
                if ($Value -match '^(?i:unknown|n/a|not available|no results|)$') { continue }

                $Property = if ($Sensor -eq 'Operating System') { 'OperatingSystem' } else { 'OSPlatform' }
                $Current = [string]$Entry.$Property
                if ($Current -ne 'Unknown' -and $Current -ne $Value) {
                    $Entry.ConflictingOSValues = $true
                    Write-Warning ("Conflicting {0} for EndpointId {1}: '{2}' vs '{3}'" -f $Property, $Id, $Current, $Value)
                }
                else {
                    $Entry.$Property = $Value
                }
            }
        }
    }

    $Output = @(
        foreach ($Entry in $ById.Values) {
            $OS = [string]$Entry.OperatingSystem
            $Platform = [string]$Entry.OSPlatform

            if ($OS -ne 'Unknown' -and $Platform -ne 'Unknown') { $Entry.OSDataStatus = 'Complete' }
            elseif ($OS -eq 'Unknown' -and $Platform -eq 'Unknown') { $Entry.OSDataStatus = 'Unavailable' }
            else { $Entry.OSDataStatus = 'Partial' }

            if ($OS -match '(?i)Windows Server|Microsoft Server Operating System') {
                $Entry.Classification = 'Windows Server'
            }
            elseif ($Platform -match '(?i)^Linux$' -or $OS -match '(?i)Debian|Ubuntu|Red Hat|RHEL|Rocky|AlmaLinux|SUSE|Oracle Linux|CentOS') {
                $Entry.Classification = 'Linux - role unverified'
            }
            elseif ($OS -match '(?i)Windows (10|11|7|8|XP)|Windows Enterprise|Windows Pro' -or $Platform -match '(?i)macOS|Mac OS|ChromeOS') {
                $Entry.Classification = 'Non-server'
            }
            elseif ($OS -ne 'Unknown' -and $Platform -match '(?i)^Windows$') {
                $Entry.Classification = 'Windows - role unverified'
            }

            if ($Entry.ConflictingOSValues) {
                $Entry.OSDataStatus = 'Conflicting evidence'
            }
            $Entry.SourceGroups = @($Entry.SourceGroups | Sort-Object -Unique)
            if ($Entry.Classification -eq 'Non-server' -and -not $IncludeNonServers) { continue }
            if ($Entry.Classification -eq 'Unclassified - review' -and $ExcludeUnclassified) { continue }
            $Entry
        }
    ) | Sort-Object ComputerName

    if ($CollectionStatusVariable) {
        Set-Variable -Name $CollectionStatusVariable -Value @($CollectionStatus.ToArray()) -Scope 1
    }

    foreach ($FilePath in @($CsvPath, $NamesPath)) {
        if ([string]::IsNullOrWhiteSpace($FilePath)) { continue }
        $Parent = Split-Path -Parent $FilePath
        if ($Parent -and -not (Test-Path -LiteralPath $Parent)) {
            $null = New-Item -ItemType Directory -Path $Parent -Force -ErrorAction Stop
        }
    }

    if ($CsvPath) {
        $Output | Select-Object ComputerName, EndpointId, OperatingSystem, OSPlatform,
            Classification, OSDataStatus,
            @{Name='ComputerGroups';Expression={ $_.SourceGroups -join '; ' }},
            LastSeen, CollectedAtUtc, Source, ConflictingOSValues |
            Export-Csv -LiteralPath $CsvPath -NoTypeInformation -Encoding UTF8
        Write-Verbose "CSV saved: $CsvPath"
    }
    if ($NamesPath) {
        @($Output | Where-Object { $_.ComputerName } |
            Select-Object -ExpandProperty ComputerName -Unique | Sort-Object) |
            Set-Content -LiteralPath $NamesPath -Encoding UTF8
        Write-Verbose "Names saved: $NamesPath"
    }

    $Failed = @($CollectionStatus | Where-Object { $_.Status -ne 'Success' })
    if ($Failed.Count -gt 0) {
        Write-Warning ("Inventory PARTIAL: {0} of {1} group/sensor collections failed. Review collection status before interpreting fleet coverage." -f $Failed.Count, $CollectionStatus.Count)
    }
    Write-Verbose ("Inventory results: {0} unique returned endpoints from {1} supplied group(s). This does not prove tenant-wide coverage." -f $Output.Count, $Groups.Count)
    $Output
}





function Get-GCHTaniumVisibleServerFleet {
    <#
    .SYNOPSIS
        Lists all server-like endpoints visible to the Tanium API persona.
    .DESCRIPTION
        Queries Gateway endpoints directly (no computer-group name required),
        collects Operating System and OS Platform, and returns one object per
        endpoint. Windows Server is included; Linux is included with server role
        unverified; unknown-OS endpoints are retained so gaps are visible.
        Windows desktops and other recognised clients are excluded unless
        -IncludeNonServers is supplied. Visibility is limited by token permissions.
        If Gateway denies enumeration, the function fails rather than reporting
        a misleading partial fleet.
    .PARAMETER IncludeNonServers
        Also include known workstation and non-server endpoints.
    .PARAMETER CsvPath
        Optional CSV output location.
    .PARAMETER NamesPath
        Optional server-name TXT output location.
    .EXAMPLE
        $Fleet = @(Get-GCHTaniumVisibleServerFleet -Verbose)
        $Fleet | Out-GridView
    .EXAMPLE
        Get-GCHTaniumVisibleServerFleet -CsvPath 'C:\Temp\GCH-Fleet.csv' -NamesPath 'C:\Temp\GCH-Servers.txt'
    #>
    [CmdletBinding()]
    param(
        [switch]$IncludeNonServers,
        [ValidateRange(1,100)][int]$PageSize = 25,
        [string]$CsvPath,
        [string]$NamesPath
    )

    # Materialise before emitting: a late API failure must not output partial fleet.
    $Readings = @(Invoke-GCHTaniumFleetSensorPages -SensorName @('Operating System','OS Platform') -PageSize $PageSize -Verbose:($VerbosePreference -eq 'Continue'))
    $CollectedAt = [DateTimeOffset]::UtcNow
    $Fleet = @(
        foreach ($Item in $Readings) {
            $OS = 'Unknown'; $Platform = 'Unknown'
            $OSColumns = @($Item.Sensors['Operating System'])
            $OSValues = @($OSColumns | ForEach-Object { $_.Values } | Where-Object { $null -ne $_ -and [string]$_ -ne '' })
            if ($OSValues.Count -eq 1) { $OS = [string]$OSValues[0] }
            $PlatformColumns = @($Item.Sensors['OS Platform'])
            $PlatformValues = @($PlatformColumns | ForEach-Object { $_.Values } | Where-Object { $null -ne $_ -and [string]$_ -ne '' })
            if ($PlatformValues.Count -eq 1) { $Platform = [string]$PlatformValues[0] }
            $Classification = 'Unknown OS / role unverified'
            if ($OS -match '(?i)Windows Server|Microsoft Server Operating System') {
                $Classification = 'Windows Server'
            }
            elseif ($Platform -match '(?i)^Linux$' -or $OS -match '(?i)Debian|Ubuntu|Red Hat|RHEL|Rocky|AlmaLinux|SUSE|Oracle Linux|CentOS') {
                $Classification = 'Linux - role unverified'
            }
            elseif ($OS -match '(?i)Windows (10|11|7|8|XP)|Windows Enterprise|Windows Pro' -or $Platform -match '(?i)macOS|Mac OS|ChromeOS') {
                $Classification = 'Non-server'
            }
            elseif ($Platform -match '(?i)^Windows$') {
                $Classification = 'Windows - role unverified'
            }
            if ($Classification -eq 'Non-server' -and -not $IncludeNonServers) { continue }
            [PSCustomObject]@{
                ComputerName = $Item.ComputerName
                EndpointId = $Item.EndpointId
                OperatingSystem = $OS
                OSPlatform = $Platform
                Classification = $Classification
                LastSeen = $Item.LastSeen
                EvidenceStatus = if ($OS -eq 'Unknown' -or $Platform -eq 'Unknown') { 'Partial / Unknown OS' } else { 'Collected' }
                VisibilityScope = 'All endpoints visible to API persona; server role inferred from OS'
                CollectedAtUtc = $CollectedAt
            }
        }
    )
    $Fleet = @($Fleet | Sort-Object ComputerName)
    if ($CsvPath) {
        $Folder = Split-Path -Path $CsvPath -Parent
        if ($Folder -and -not (Test-Path -LiteralPath $Folder)) { New-Item -Path $Folder -ItemType Directory -Force -ErrorAction Stop | Out-Null }
        $Fleet | Export-Csv -LiteralPath $CsvPath -NoTypeInformation -Encoding UTF8
    }
    if ($NamesPath) {
        $Folder = Split-Path -Path $NamesPath -Parent
        if ($Folder -and -not (Test-Path -LiteralPath $Folder)) { New-Item -Path $Folder -ItemType Directory -Force -ErrorAction Stop | Out-Null }
        $Fleet | Where-Object ComputerName | Select-Object -ExpandProperty ComputerName -Unique | Set-Content -LiteralPath $NamesPath -Encoding UTF8
    }
    Write-Verbose ("Gateway-visible endpoints: {0}; returned server-like/unclassified: {1}" -f $Readings.Count, $Fleet.Count)
    $Fleet
}

function Get-GCHTaniumFleetCVEApplicability {
    <#
    .SYNOPSIS
        Checks whether a specified CVE is reported applicable across visible servers.
    .DESCRIPTION
        Queries the registered 'Applicable Patches' sensor for every Gateway-visible
        endpoint and correlates by EndpointId with operating-system inventory.
        Returns ONE ROW PER SERVER, with matching KBs and patch titles aggregated.
        'Not Reported' and 'No Patches Reported' are NOT proof of installation,
        non-applicability, or CVE remediation. A scan-health problem flags
        the result as unverified. No endpoint actions are performed.
    .PARAMETER CVE
        CVE identifier, for example CVE-2026-142748.
    .PARAMETER Fleet
        Optional previously collected output of Get-GCHTaniumVisibleServerFleet.
        If omitted the function collects fresh OS inventory first.
    .PARAMETER IncludeNonServers
        Include desktop endpoints when gathering fleet automatically.
    .EXAMPLE
        $Results = @(Get-GCHTaniumFleetCVEApplicability -CVE 'CVE-2026-142748' -Verbose)
        $Results | Group-Object ApplicabilityStatus | Select-Object Name,Count
    .EXAMPLE
        Get-GCHTaniumFleetCVEApplicability -CVE 'CVE-2026-142748' -Fleet $Fleet | Out-GridView
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)]
        [ValidatePattern('^(?i:CVE)-\d{4}-\d{4,}$')]
        [string]$CVE,
        [object[]]$Fleet,
        [switch]$IncludeNonServers,
        [ValidateRange(1,100)][int]$PageSize = 20,
        [string]$CsvPath
    )
    $CVE = $CVE.ToUpperInvariant()
    $HasFleet = $PSBoundParameters.ContainsKey('Fleet')
    if (-not $HasFleet) {
        $Fleet = @(Get-GCHTaniumVisibleServerFleet -IncludeNonServers:$IncludeNonServers -PageSize $PageSize -ErrorAction Stop)
    }
    if (@($Fleet).Count -eq 0) { throw 'Fleet is empty. Supply valid -Fleet evidence or check Gateway endpoint visibility.' }
    $ById = @{}
    foreach ($Server in $Fleet) {
        $Id = [string]$Server.EndpointId
        if ($Id -and -not $ById.ContainsKey($Id)) { $ById[$Id] = $Server }
    }
    if ($ById.Count -eq 0) { throw 'Fleet has no EndpointId values; cannot safely correlate.' }

    # Collect entire response BEFORE reporting; a failed page never looks compliant.
    $Readings = @(Invoke-GCHTaniumFleetSensorPages -SensorName @('Applicable Patches','Patch - Coverage Status Details','Patch - Scan Age') -PageSize $PageSize -Verbose:($VerbosePreference -eq 'Continue'))
    $ByEvidence = @{}
    foreach ($Reading in $Readings) { $ByEvidence[[string]$Reading.EndpointId] = $Reading }
    $MatchCVE = '(?i)(?<![A-Za-z0-9])' + [regex]::Escape($CVE) + '(?![0-9])'
    $CollectedAt = [DateTimeOffset]::UtcNow

    $Results = @(
        foreach ($Id in $ById.Keys) {
            $Server = $ById[$Id]
            $Item = $ByEvidence[$Id]
            $MatchedPatches = New-Object 'System.Collections.Generic.List[object]'
            $Status = 'Unknown - No endpoint evidence'
            $Note = 'Endpoint missing from current applicability collection.'
            $ScanCoverage = 'Unknown'; $ScanAge = 'Unknown'
            $AllRows = 0; $NoPatchesMarker = $false
            if ($null -ne $Item) {
                $CoverageColumn = @($Item.Sensors['Patch - Coverage Status Details'] | Where-Object { $_.Name -eq 'Status' } | Select-Object -First 1)
                if ($CoverageColumn.Count -gt 0 -and @($CoverageColumn[0].Values).Count -gt 0) {
                    $ScanCoverage = [string]$CoverageColumn[0].Values[0]
                }
                $AgeColumn = @($Item.Sensors['Patch - Scan Age'] | Where-Object { $_.Name -eq 'Days Since Successful Scan' } | Select-Object -First 1)
                if ($AgeColumn.Count -gt 0 -and @($AgeColumn[0].Values).Count -gt 0) {
                    $ScanAge = [string]$AgeColumn[0].Values[0]
                }
                $Cols = @($Item.Sensors['Applicable Patches'])
                $ColumnMap = @{}; $Lengths = @()
                foreach ($Col in $Cols) {
                    if ($ColumnMap.ContainsKey([string]$Col.Name)) { continue }
                    $ColumnMap[[string]$Col.Name] = @($Col.Values)
                    $Lengths += @($Col.Values).Count
                }
                $Distinct = @($Lengths | Sort-Object -Unique)
                if ($ColumnMap.Count -eq 0 -or $Distinct.Count -ne 1 -or [int]$Distinct[0] -eq 0) {
                    $Status = 'Unknown - Missing / unaligned Patch data'
                    $Note = 'Applicable Patches sensor returned no usable aligned rows.'
                }
                else {
                    $AllRows = [int]$Distinct[0]
                    for ($i=0; $i -lt $AllRows; $i++) {
                        $Title = [string]$ColumnMap['Title'][$i]
                        if ($Title -eq 'No Patches Required') { $NoPatchesMarker = $true; continue }
                        $CVEs = [string]$ColumnMap['CVE IDs'][$i]
                        if ($CVEs -match $MatchCVE) {
                            $MatchedPatches.Add([PSCustomObject]@{
                                Title=$Title; KBArticles=[string]$ColumnMap['KB Articles'][$i]
                                InstallStatus=[string]$ColumnMap['Install Status'][$i]
                                Severity=[string]$ColumnMap['Severity'][$i]
                                Product=[string]$ColumnMap['Product'][$i]
                            })
                        }
                    }
                    if ($MatchedPatches.Count -gt 0) {
                        $Status = 'Required (Reported Applicable)'
                        $Note = 'Matched current Applicable Patches sensor data; not an independent installed-state verification.'
                    }
                    elseif ($NoPatchesMarker) {
                        $Status = 'Not Reported (No Patches Required marker)'
                        $Note = 'No required patches reported; does not prove this CVE is remediated.'
                    }
                    else {
                        $Status = 'Not Reported (Unverified)'
                        $Note = 'CVE absent from currently reported applicable patches; not evidence of installed or not applicable.'
                    }
                }
            }
            $ScanIssue = $ScanCoverage -match '(?i)Needs Attention|Error|Missing|Unknown' -or $ScanAge -match '(?i)No scan results|More than 30|Unknown'
            if ($ScanIssue) {
                $Note += ' Scan/coverage evidence needs review before interpreting negative results.'
            }
            [PSCustomObject]@{
                ComputerName = $Server.ComputerName; EndpointId = $Id
                OperatingSystem = $Server.OperatingSystem; OSPlatform = $Server.OSPlatform
                Classification = $Server.Classification; CVE = $CVE
                ApplicabilityStatus = $Status; IsReportedRequired = ($MatchedPatches.Count -gt 0)
                MatchingPatchCount = $MatchedPatches.Count
                KBArticles = ((@($MatchedPatches | ForEach-Object { $_.KBArticles } | Where-Object { $_ }) | Sort-Object -Unique) -join '; ')
                PatchTitles = ((@($MatchedPatches | ForEach-Object { $_.Title } | Where-Object { $_ }) | Sort-Object -Unique) -join '; ')
                InstallStatuses = ((@($MatchedPatches | ForEach-Object { $_.InstallStatus } | Where-Object { $_ }) | Sort-Object -Unique) -join '; ')
                PatchDetails = @($MatchedPatches.ToArray())
                ScanCoverage = $ScanCoverage; ScanAge = $ScanAge
                EvidenceConfidence = if ($ScanIssue) { 'Scan review required' } elseif ($MatchedPatches.Count -gt 0) { 'Applicable patch reported' } else { 'Unverified negative' }
                EvidenceNote = $Note; LastSeen = $Server.LastSeen; CollectedAtUtc = $CollectedAt
            }
        }
    )
    $Results = @($Results | Sort-Object ComputerName)
    if ($CsvPath) {
        $Folder = Split-Path -Path $CsvPath -Parent
        if ($Folder -and -not (Test-Path -LiteralPath $Folder)) { New-Item -Path $Folder -ItemType Directory -Force -ErrorAction Stop | Out-Null }
        $Results | Select-Object * -ExcludeProperty PatchDetails | Export-Csv -LiteralPath $CsvPath -NoTypeInformation -Encoding UTF8
    }
    $Results
}




function Get-GCHTaniumFleetCVEApplicability {
    <#
    .SYNOPSIS
        Checks whether a specified CVE is reported applicable across visible servers.
    .DESCRIPTION
        Queries the registered 'Applicable Patches' sensor for every Gateway-visible
        endpoint and correlates by EndpointId with operating-system inventory.
        Returns ONE ROW PER SERVER, with matching KBs and patch titles aggregated.
        'Not Reported' and 'No Patches Reported' are NOT proof of installation,
        non-applicability, or CVE remediation. A scan-health problem flags
        the result as unverified. No endpoint actions are performed.
    .PARAMETER CVE
        CVE identifier, for example CVE-2026-142748.
    .PARAMETER Fleet
        Optional previously collected output of Get-GCHTaniumVisibleServerFleet.
        If omitted the function collects fresh OS inventory first.
    .PARAMETER IncludeNonServers
        Include desktop endpoints when gathering fleet automatically.
    .EXAMPLE
        $Results = @(Get-GCHTaniumFleetCVEApplicability -CVE 'CVE-2026-142748' -Verbose)
        $Results | Group-Object ApplicabilityStatus | Select-Object Name,Count
    .EXAMPLE
        Get-GCHTaniumFleetCVEApplicability -CVE 'CVE-2026-142748' -Fleet $Fleet | Out-GridView
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)]
        [ValidatePattern('^(?i:CVE)-\d{4}-\d{4,}$')]
        [string]$CVE,
        [object[]]$Fleet,
        [switch]$IncludeNonServers,
        [ValidateRange(1,100)][int]$PageSize = 20,
        [string]$CsvPath
    )
    $CVE = $CVE.ToUpperInvariant()
    $HasFleet = $PSBoundParameters.ContainsKey('Fleet')
    if (-not $HasFleet) {
        $Fleet = @(Get-GCHTaniumVisibleServerFleet -IncludeNonServers:$IncludeNonServers -PageSize $PageSize -ErrorAction Stop)
    }
    if (@($Fleet).Count -eq 0) { throw 'Fleet is empty. Supply valid -Fleet evidence or check Gateway endpoint visibility.' }
    $ById = @{}
    foreach ($Server in $Fleet) {
        $Id = [string]$Server.EndpointId
        if ($Id -and -not $ById.ContainsKey($Id)) { $ById[$Id] = $Server }
    }
    if ($ById.Count -eq 0) { throw 'Fleet has no EndpointId values; cannot safely correlate.' }

    # Collect entire response BEFORE reporting; a failed page never looks compliant.
    $Readings = @(Invoke-GCHTaniumFleetSensorPages -SensorName @('Applicable Patches','Patch - Coverage Status Details','Patch - Scan Age') -PageSize $PageSize -Verbose:($VerbosePreference -eq 'Continue'))
    $ByEvidence = @{}
    foreach ($Reading in $Readings) { $ByEvidence[[string]$Reading.EndpointId] = $Reading }
    $MatchCVE = '(?i)(?<![A-Za-z0-9])' + [regex]::Escape($CVE) + '(?![0-9])'
    $CollectedAt = [DateTimeOffset]::UtcNow

    $Results = @(
        foreach ($Id in $ById.Keys) {
            $Server = $ById[$Id]
            $Item = $ByEvidence[$Id]
            $MatchedPatches = New-Object 'System.Collections.Generic.List[object]'
            $Status = 'Unknown - No endpoint evidence'
            $Note = 'Endpoint missing from current applicability collection.'
            $ScanCoverage = 'Unknown'; $ScanAge = 'Unknown'
            $AllRows = 0; $NoPatchesMarker = $false
            if ($null -ne $Item) {
                $CoverageColumn = @($Item.Sensors['Patch - Coverage Status Details'] | Where-Object { $_.Name -eq 'Status' } | Select-Object -First 1)
                if ($CoverageColumn.Count -gt 0 -and @($CoverageColumn[0].Values).Count -gt 0) {
                    $ScanCoverage = [string]$CoverageColumn[0].Values[0]
                }
                $AgeColumn = @($Item.Sensors['Patch - Scan Age'] | Where-Object { $_.Name -eq 'Days Since Successful Scan' } | Select-Object -First 1)
                if ($AgeColumn.Count -gt 0 -and @($AgeColumn[0].Values).Count -gt 0) {
                    $ScanAge = [string]$AgeColumn[0].Values[0]
                }
                $Cols = @($Item.Sensors['Applicable Patches'])
                $ColumnMap = @{}; $Lengths = @()
                foreach ($Col in $Cols) {
                    if ($ColumnMap.ContainsKey([string]$Col.Name)) { continue }
                    $ColumnMap[[string]$Col.Name] = @($Col.Values)
                    $Lengths += @($Col.Values).Count
                }
                $Distinct = @($Lengths | Sort-Object -Unique)
                if ($ColumnMap.Count -eq 0 -or $Distinct.Count -ne 1 -or [int]$Distinct[0] -eq 0) {
                    $Status = 'Unknown - Missing / unaligned Patch data'
                    $Note = 'Applicable Patches sensor returned no usable aligned rows.'
                }
                else {
                    $AllRows = [int]$Distinct[0]
                    for ($i=0; $i -lt $AllRows; $i++) {
                        $Title = [string]$ColumnMap['Title'][$i]
                        if ($Title -eq 'No Patches Required') { $NoPatchesMarker = $true; continue }
                        $CVEs = [string]$ColumnMap['CVE IDs'][$i]
                        if ($CVEs -match $MatchCVE) {
                            $MatchedPatches.Add([PSCustomObject]@{
                                Title=$Title; KBArticles=[string]$ColumnMap['KB Articles'][$i]
                                InstallStatus=[string]$ColumnMap['Install Status'][$i]
                                Severity=[string]$ColumnMap['Severity'][$i]
                                Product=[string]$ColumnMap['Product'][$i]
                            })
                        }
                    }
                    if ($MatchedPatches.Count -gt 0) {
                        $Status = 'Required (Reported Applicable)'
                        $Note = 'Matched current Applicable Patches sensor data; not an independent installed-state verification.'
                    }
                    elseif ($NoPatchesMarker) {
                        $Status = 'Not Reported (No Patches Required marker)'
                        $Note = 'No required patches reported; does not prove this CVE is remediated.'
                    }
                    else {
                        $Status = 'Not Reported (Unverified)'
                        $Note = 'CVE absent from currently reported applicable patches; not evidence of installed or not applicable.'
                    }
                }
            }
            $ScanIssue = $ScanCoverage -match '(?i)Needs Attention|Error|Missing|Unknown' -or $ScanAge -match '(?i)No scan results|More than 30|Unknown'
            if ($ScanIssue) {
                $Note += ' Scan/coverage evidence needs review before interpreting negative results.'
            }
            [PSCustomObject]@{
                ComputerName = $Server.ComputerName; EndpointId = $Id
                OperatingSystem = $Server.OperatingSystem; OSPlatform = $Server.OSPlatform
                Classification = $Server.Classification; CVE = $CVE
                ApplicabilityStatus = $Status; IsReportedRequired = ($MatchedPatches.Count -gt 0)
                MatchingPatchCount = $MatchedPatches.Count
                KBArticles = ((@($MatchedPatches | ForEach-Object { $_.KBArticles } | Where-Object { $_ }) | Sort-Object -Unique) -join '; ')
                PatchTitles = ((@($MatchedPatches | ForEach-Object { $_.Title } | Where-Object { $_ }) | Sort-Object -Unique) -join '; ')
                InstallStatuses = ((@($MatchedPatches | ForEach-Object { $_.InstallStatus } | Where-Object { $_ }) | Sort-Object -Unique) -join '; ')
                PatchDetails = @($MatchedPatches.ToArray())
                ScanCoverage = $ScanCoverage; ScanAge = $ScanAge
                EvidenceConfidence = if ($ScanIssue) { 'Scan review required' } elseif ($MatchedPatches.Count -gt 0) { 'Applicable patch reported' } else { 'Unverified negative' }
                EvidenceNote = $Note; LastSeen = $Server.LastSeen; CollectedAtUtc = $CollectedAt
            }
        }
    )
    $Results = @($Results | Sort-Object ComputerName)
    if ($CsvPath) {
        $Folder = Split-Path -Path $CsvPath -Parent
        if ($Folder -and -not (Test-Path -LiteralPath $Folder)) { New-Item -Path $Folder -ItemType Directory -Force -ErrorAction Stop | Out-Null }
        $Results | Select-Object * -ExcludeProperty PatchDetails | Export-Csv -LiteralPath $CsvPath -NoTypeInformation -Encoding UTF8
    }
    $Results
}





# GCH Tanium | Fleet and CVE applicability (Windows PowerShell 5.1)
# COPY ALL THREE FUNCTIONS into Tanium.psm1 ABOVE Export-ModuleMember.
# IMPORTANT: The internal Invoke-GCHTaniumFleetSensorPages helper is REQUIRED.
# Only the two Get-GCHTanium... commands need Export-ModuleMember entries.
# Then run ONE command: Get-GCHTaniumFleetCVEApplicability -CVE 'CVE-2026-142748' -Open

function Invoke-GCHTaniumFleetSensorPages {
    <#
    .SYNOPSIS
        Internal read-only paginated Tanium Gateway endpoint sensor collector.
    .DESCRIPTION
        Enumerates all endpoints VISIBLE TO THE TOKEN/PERSONA. Does not use a
        named computer group. Throws on any incomplete page or GraphQL failure.
        Run only inside Tanium.psm1 so the cached module connection is available.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)]
        [ValidateSet('Operating System','OS Platform','Applicable Patches','Patch - Coverage Status Details','Patch - Scan Age')]
        [string[]]$SensorName,
        [ValidateRange(1,100)][int]$PageSize = 25
    )

    $Conn = $script:GCHTaniumConnection
    if ($null -eq $Conn -or [string]::IsNullOrWhiteSpace([string]$Conn.Token)) {
        throw 'No cached Tanium connection. Run Connect-GCHTanium first.'
    }
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

    $Uri = ([string]$Conn.ApiUrl).TrimEnd('/') + '/plugin/products/gateway/graphql'
    $Headers = @{ session = [string]$Conn.Token; Accept = 'application/json' }
    $SensorArgs = @($SensorName | ForEach-Object { '{name:"' + $_ + '"}' }) -join ','
    $Cursor = $null
    $Page = 0
    $Ids = @{}
    do {
        $Page++
        if ($Page -gt 10000) { throw 'Pagination safety limit exceeded.' }
        $After = if ($null -eq $Cursor) { '' } else { ', after: ' + (ConvertTo-Json -InputObject ([string]$Cursor) -Compress) }
        $Query = 'query { endpoints(first: ' + $PageSize + $After + ') { edges { node { id name eidLastSeen sensorReadings(sensors: [' + $SensorArgs + '], includeHiddenColumns: false) { columns { name values sensor { name } } } } } pageInfo { hasNextPage endCursor } } }'
        $Body = @{ query = $Query } | ConvertTo-Json -Compress -Depth 5
        $Params = @{
            Uri = $Uri; Method = 'Post'; Headers = $Headers;
            Body = $Body; ContentType = 'application/json';
            UseBasicParsing = $true; TimeoutSec = 180; ErrorAction = 'Stop'
        }
        if ($Conn.ProxyUrl) { $Params.Proxy = [string]$Conn.ProxyUrl }
        if ($Conn.ProxyCredential) { $Params.ProxyCredential = $Conn.ProxyCredential }

        Write-Verbose ("Tanium fleet page {0}; sensors: {1}" -f $Page, ($SensorName -join ', '))
        try {
            $WebResponse = Invoke-WebRequest @Params
            $Response = $WebResponse.Content | ConvertFrom-Json -ErrorAction Stop
        }
        catch {
            throw ("Tanium fleet collection failed at page {0}: {1}. No complete fleet result is available." -f $Page, $_.Exception.Message)
        }
        if ($null -ne $Response.errors -and @($Response.errors).Count -gt 0) {
            $Messages = @($Response.errors | ForEach-Object { [string]$_.message }) -join '; '
            throw ("Tanium Gateway rejected fleet page {0}: {1}" -f $Page, $Messages)
        }
        if ($null -eq $Response.data -or $null -eq $Response.data.endpoints -or $null -eq $Response.data.endpoints.pageInfo) {
            throw "Missing endpoint/pageInfo data on fleet page $Page; refusing an incomplete fleet inventory."
        }
        foreach ($Edge in @($Response.data.endpoints.edges)) {
            if ($null -eq $Edge -or $null -eq $Edge.node) { continue }
            $Node = $Edge.node
            $Id = [string]$Node.id
            if ([string]::IsNullOrWhiteSpace($Id)) { throw "Endpoint without ID on page $Page" }
            if ($Ids.ContainsKey($Id)) { throw "Duplicate EndpointId '$Id' in Gateway enumeration; check paging." }
            $Ids[$Id] = $true
            $SensorMap = @{}
            foreach ($Column in @($Node.sensorReadings.columns)) {
                if ($null -eq $Column -or $null -eq $Column.sensor) { continue }
                $Name = [string]$Column.sensor.name
                if (-not $SensorMap.ContainsKey($Name)) { $SensorMap[$Name] = @() }
                $SensorMap[$Name] += [PSCustomObject]@{ Name = [string]$Column.name; Values = @($Column.values) }
            }
            [PSCustomObject]@{
                EndpointId = $Id; ComputerName = [string]$Node.name
                LastSeen = $Node.eidLastSeen; Sensors = $SensorMap
            }
        }
        $Info = $Response.data.endpoints.pageInfo
        $More = [bool]$Info.hasNextPage
        $Next = [string]$Info.endCursor
        if ($More -and ([string]::IsNullOrWhiteSpace($Next) -or $Next -eq $Cursor)) {
            throw "Endpoint pagination stalled on page $Page."
        }
        $Cursor = $Next
    } while ($More)
}

function Get-GCHTaniumVisibleServerFleet {
    <#
    .SYNOPSIS
        Lists all server-like endpoints visible to the Tanium API persona.
    .DESCRIPTION
        Queries Gateway endpoints directly (no computer-group name required),
        collects Operating System and OS Platform, and returns one object per
        endpoint. Windows Server is included; Linux is included with server role
        unverified; unknown-OS endpoints are retained so gaps are visible.
        Windows desktops and other recognised clients are excluded unless
        -IncludeNonServers is supplied. Visibility is limited by token permissions.
        If Gateway denies enumeration, the function fails rather than reporting
        a misleading partial fleet.
    .PARAMETER IncludeNonServers
        Also include known workstation and non-server endpoints.
    .PARAMETER CsvPath
        Optional CSV output location.
    .PARAMETER NamesPath
        Optional server-name TXT output location.
    .EXAMPLE
        $Fleet = @(Get-GCHTaniumVisibleServerFleet -Verbose)
        $Fleet | Out-GridView
    .EXAMPLE
        Get-GCHTaniumVisibleServerFleet -CsvPath 'C:\Temp\GCH-Fleet.csv' -NamesPath 'C:\Temp\GCH-Servers.txt'
    #>
    [CmdletBinding()]
    param(
        [switch]$IncludeNonServers,
        [ValidateRange(1,100)][int]$PageSize = 25,
        [string]$CsvPath,
        [string]$NamesPath
    )

    if (-not (Get-Command Invoke-GCHTaniumFleetSensorPages -CommandType Function -ErrorAction SilentlyContinue)) {
        throw 'Missing internal Invoke-GCHTaniumFleetSensorPages. Copy ALL THREE functions from GCH-Tanium-FleetAndCVE.ps1 into Tanium.psm1 and re-import.'
    }
    # Materialise before emitting: a late API failure must not output partial fleet.
    $Readings = @(Invoke-GCHTaniumFleetSensorPages -SensorName @('Operating System','OS Platform') -PageSize $PageSize -Verbose:($VerbosePreference -eq 'Continue'))
    $CollectedAt = [DateTimeOffset]::UtcNow
    $Fleet = @(
        foreach ($Item in $Readings) {
            $OS = 'Unknown'; $Platform = 'Unknown'
            $OSColumns = @($Item.Sensors['Operating System'])
            $OSValues = @($OSColumns | ForEach-Object { $_.Values } | Where-Object { $null -ne $_ -and [string]$_ -ne '' })
            if ($OSValues.Count -eq 1) { $OS = [string]$OSValues[0] }
            $PlatformColumns = @($Item.Sensors['OS Platform'])
            $PlatformValues = @($PlatformColumns | ForEach-Object { $_.Values } | Where-Object { $null -ne $_ -and [string]$_ -ne '' })
            if ($PlatformValues.Count -eq 1) { $Platform = [string]$PlatformValues[0] }
            $Classification = 'Unknown OS / role unverified'
            if ($OS -match '(?i)Windows Server|Microsoft Server Operating System') {
                $Classification = 'Windows Server'
            }
            elseif ($Platform -match '(?i)^Linux$' -or $OS -match '(?i)Debian|Ubuntu|Red Hat|RHEL|Rocky|AlmaLinux|SUSE|Oracle Linux|CentOS') {
                $Classification = 'Linux - role unverified'
            }
            elseif ($OS -match '(?i)Windows (10|11|7|8|XP)|Windows Enterprise|Windows Pro' -or $Platform -match '(?i)macOS|Mac OS|ChromeOS') {
                $Classification = 'Non-server'
            }
            elseif ($Platform -match '(?i)^Windows$') {
                $Classification = 'Windows - role unverified'
            }
            if ($Classification -eq 'Non-server' -and -not $IncludeNonServers) { continue }
            [PSCustomObject]@{
                ComputerName = $Item.ComputerName
                EndpointId = $Item.EndpointId
                OperatingSystem = $OS
                OSPlatform = $Platform
                Classification = $Classification
                LastSeen = $Item.LastSeen
                EvidenceStatus = if ($OS -eq 'Unknown' -or $Platform -eq 'Unknown') { 'Partial / Unknown OS' } else { 'Collected' }
                VisibilityScope = 'All endpoints visible to API persona; server role inferred from OS'
                CollectedAtUtc = $CollectedAt
            }
        }
    )
    $Fleet = @($Fleet | Sort-Object ComputerName)
    if ($CsvPath) {
        $Folder = Split-Path -Path $CsvPath -Parent
        if ($Folder -and -not (Test-Path -LiteralPath $Folder)) { New-Item -Path $Folder -ItemType Directory -Force -ErrorAction Stop | Out-Null }
        $Fleet | Export-Csv -LiteralPath $CsvPath -NoTypeInformation -Encoding UTF8
    }
    if ($NamesPath) {
        $Folder = Split-Path -Path $NamesPath -Parent
        if ($Folder -and -not (Test-Path -LiteralPath $Folder)) { New-Item -Path $Folder -ItemType Directory -Force -ErrorAction Stop | Out-Null }
        $Fleet | Where-Object ComputerName | Select-Object -ExpandProperty ComputerName -Unique | Set-Content -LiteralPath $NamesPath -Encoding UTF8
    }
    Write-Verbose ("Gateway-visible endpoints: {0}; returned server-like/unclassified: {1}" -f $Readings.Count, $Fleet.Count)
    $Fleet
}

function Get-GCHTaniumFleetCVEApplicability {
    <#
    .SYNOPSIS
        Checks whether a specified CVE is reported applicable across visible servers.
    .DESCRIPTION
        Queries the registered 'Applicable Patches' sensor for every Gateway-visible
        endpoint and correlates by EndpointId with operating-system inventory.
        Returns ONE ROW PER SERVER, with matching KBs and patch titles aggregated.
        'Not Reported' and 'No Patches Reported' are NOT proof of installation,
        non-applicability, or CVE remediation. A scan-health problem flags
        the result as unverified. No endpoint actions are performed.
    .PARAMETER CVE
        CVE identifier, for example CVE-2026-142748.
    .PARAMETER Fleet
        Optional previously collected output of Get-GCHTaniumVisibleServerFleet.
        If omitted the function collects fresh OS inventory first.
    .PARAMETER IncludeNonServers
        Include desktop endpoints when gathering fleet automatically.
    .PARAMETER Open
        Open the final CVE assessment in Out-GridView after collecting it.
    .EXAMPLE
        $Results = @(Get-GCHTaniumFleetCVEApplicability -CVE 'CVE-2026-142748' -Verbose)
        $Results | Group-Object ApplicabilityStatus | Select-Object Name,Count
    .EXAMPLE
        Get-GCHTaniumFleetCVEApplicability -CVE 'CVE-2026-142748' -Fleet $Fleet | Out-GridView
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)]
        [ValidatePattern('^(?i:CVE)-\d{4}-\d{4,}$')]
        [string]$CVE,
        [object[]]$Fleet,
        [switch]$IncludeNonServers,
        [ValidateRange(1,100)][int]$PageSize = 20,
        [string]$CsvPath,
        [switch]$Open
    )
    if (-not (Get-Command Invoke-GCHTaniumFleetSensorPages -CommandType Function -ErrorAction SilentlyContinue)) {
        throw 'Missing internal Invoke-GCHTaniumFleetSensorPages. Copy ALL THREE functions from GCH-Tanium-FleetAndCVE.ps1 into Tanium.psm1 and re-import.'
    }
    $CVE = $CVE.ToUpperInvariant()
    $HasFleet = $PSBoundParameters.ContainsKey('Fleet')
    if (-not $HasFleet) {
        $Fleet = @(Get-GCHTaniumVisibleServerFleet -IncludeNonServers:$IncludeNonServers -PageSize $PageSize -ErrorAction Stop)
    }
    if (@($Fleet).Count -eq 0) { throw 'Fleet is empty. Supply valid -Fleet evidence or check Gateway endpoint visibility.' }
    $ById = @{}
    foreach ($Server in $Fleet) {
        $Id = [string]$Server.EndpointId
        if ($Id -and -not $ById.ContainsKey($Id)) { $ById[$Id] = $Server }
    }
    if ($ById.Count -eq 0) { throw 'Fleet has no EndpointId values; cannot safely correlate.' }

    # Collect entire response BEFORE reporting; a failed page never looks compliant.
    $Readings = @(Invoke-GCHTaniumFleetSensorPages -SensorName @('Applicable Patches','Patch - Coverage Status Details','Patch - Scan Age') -PageSize $PageSize -Verbose:($VerbosePreference -eq 'Continue'))
    $ByEvidence = @{}
    foreach ($Reading in $Readings) { $ByEvidence[[string]$Reading.EndpointId] = $Reading }
    $MatchCVE = '(?i)(?<![A-Za-z0-9])' + [regex]::Escape($CVE) + '(?![0-9])'
    $CollectedAt = [DateTimeOffset]::UtcNow

    $Results = @(
        foreach ($Id in $ById.Keys) {
            $Server = $ById[$Id]
            $Item = $ByEvidence[$Id]
            $MatchedPatches = New-Object 'System.Collections.Generic.List[object]'
            $Status = 'Unknown - No endpoint evidence'
            $Note = 'Endpoint missing from current applicability collection.'
            $ScanCoverage = 'Unknown'; $ScanAge = 'Unknown'
            $AllRows = 0; $NoPatchesMarker = $false
            if ($null -ne $Item) {
                $CoverageColumn = @($Item.Sensors['Patch - Coverage Status Details'] | Where-Object { $_.Name -eq 'Status' } | Select-Object -First 1)
                if ($CoverageColumn.Count -gt 0 -and @($CoverageColumn[0].Values).Count -gt 0) {
                    $ScanCoverage = [string]$CoverageColumn[0].Values[0]
                }
                $AgeColumn = @($Item.Sensors['Patch - Scan Age'] | Where-Object { $_.Name -eq 'Days Since Successful Scan' } | Select-Object -First 1)
                if ($AgeColumn.Count -gt 0 -and @($AgeColumn[0].Values).Count -gt 0) {
                    $ScanAge = [string]$AgeColumn[0].Values[0]
                }
                $Cols = @($Item.Sensors['Applicable Patches'])
                $ColumnMap = @{}; $Lengths = @()
                foreach ($Col in $Cols) {
                    if ($ColumnMap.ContainsKey([string]$Col.Name)) { continue }
                    $ColumnMap[[string]$Col.Name] = @($Col.Values)
                    $Lengths += @($Col.Values).Count
                }
                $Distinct = @($Lengths | Sort-Object -Unique)
                if ($ColumnMap.Count -eq 0 -or $Distinct.Count -ne 1 -or [int]$Distinct[0] -eq 0) {
                    $Status = 'Unknown - Missing / unaligned Patch data'
                    $Note = 'Applicable Patches sensor returned no usable aligned rows.'
                }
                else {
                    $AllRows = [int]$Distinct[0]
                    for ($i=0; $i -lt $AllRows; $i++) {
                        $Title = [string]$ColumnMap['Title'][$i]
                        if ($Title -eq 'No Patches Required') { $NoPatchesMarker = $true; continue }
                        $CVEs = [string]$ColumnMap['CVE IDs'][$i]
                        if ($CVEs -match $MatchCVE) {
                            $MatchedPatches.Add([PSCustomObject]@{
                                Title=$Title; KBArticles=[string]$ColumnMap['KB Articles'][$i]
                                InstallStatus=[string]$ColumnMap['Install Status'][$i]
                                Severity=[string]$ColumnMap['Severity'][$i]
                                Product=[string]$ColumnMap['Product'][$i]
                            })
                        }
                    }
                    if ($MatchedPatches.Count -gt 0) {
                        $Status = 'Required (Reported Applicable)'
                        $Note = 'Matched current Applicable Patches sensor data; not an independent installed-state verification.'
                    }
                    elseif ($NoPatchesMarker) {
                        $Status = 'Not Reported (No Patches Required marker)'
                        $Note = 'No required patches reported; does not prove this CVE is remediated.'
                    }
                    else {
                        $Status = 'Not Reported (Unverified)'
                        $Note = 'CVE absent from currently reported applicable patches; not evidence of installed or not applicable.'
                    }
                }
            }
            $ScanIssue = $ScanCoverage -match '(?i)Needs Attention|Error|Missing|Unknown' -or $ScanAge -match '(?i)No scan results|More than 30|Unknown'
            if ($ScanIssue) {
                $Note += ' Scan/coverage evidence needs review before interpreting negative results.'
            }
            [PSCustomObject]@{
                ComputerName = $Server.ComputerName; EndpointId = $Id
                OperatingSystem = $Server.OperatingSystem; OSPlatform = $Server.OSPlatform
                Classification = $Server.Classification; CVE = $CVE
                ApplicabilityStatus = $Status; IsReportedRequired = ($MatchedPatches.Count -gt 0)
                MatchingPatchCount = $MatchedPatches.Count
                KBArticles = ((@($MatchedPatches | ForEach-Object { $_.KBArticles } | Where-Object { $_ }) | Sort-Object -Unique) -join '; ')
                PatchTitles = ((@($MatchedPatches | ForEach-Object { $_.Title } | Where-Object { $_ }) | Sort-Object -Unique) -join '; ')
                InstallStatuses = ((@($MatchedPatches | ForEach-Object { $_.InstallStatus } | Where-Object { $_ }) | Sort-Object -Unique) -join '; ')
                PatchDetails = @($MatchedPatches.ToArray())
                ScanCoverage = $ScanCoverage; ScanAge = $ScanAge
                EvidenceConfidence = if ($ScanIssue) { 'Scan review required' } elseif ($MatchedPatches.Count -gt 0) { 'Applicable patch reported' } else { 'Unverified negative' }
                EvidenceNote = $Note; LastSeen = $Server.LastSeen; CollectedAtUtc = $CollectedAt
            }
        }
    )
    $Results = @($Results | Sort-Object ComputerName)
    if ($CsvPath) {
        $Folder = Split-Path -Path $CsvPath -Parent
        if ($Folder -and -not (Test-Path -LiteralPath $Folder)) { New-Item -Path $Folder -ItemType Directory -Force -ErrorAction Stop | Out-Null }
        $Results | Select-Object * -ExcludeProperty PatchDetails | Export-Csv -LiteralPath $CsvPath -NoTypeInformation -Encoding UTF8
    }
    if ($Open) {
        $Results | Select-Object ComputerName,OperatingSystem,CVE,ApplicabilityStatus,KBArticles,MatchingPatchCount,ScanCoverage,ScanAge,EvidenceConfidence,EvidenceNote | Out-GridView -Title ('GCH | ' + $CVE + ' Fleet Applicability')
    }
    $Results
}




# GCH Tanium | Fleet and CVE applicability (Windows PowerShell 5.1)
# COPY ALL THREE FUNCTIONS into Tanium.psm1 ABOVE Export-ModuleMember.
# IMPORTANT: The internal Invoke-GCHTaniumFleetSensorPages helper is REQUIRED.
# Only the two Get-GCHTanium... commands need Export-ModuleMember entries.
# Progress defaults to stage/page messages and every 25 processed servers.
# Override with -ProgressEvery 1 or suppress with -NoProgress.
# Then run ONE command: Get-GCHTaniumFleetCVEApplicability -CVE 'CVE-2026-142748' -Open

function Invoke-GCHTaniumFleetSensorPages {
    <#
    .SYNOPSIS
        Internal read-only paginated Tanium Gateway endpoint sensor collector.
    .DESCRIPTION
        Enumerates all endpoints VISIBLE TO THE TOKEN/PERSONA. Does not use a
        named computer group. Throws on any incomplete page or GraphQL failure.
        Run only inside Tanium.psm1 so the cached module connection is available.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)]
        [ValidateSet('Operating System','OS Platform','Applicable Patches','Patch - Coverage Status Details','Patch - Scan Age')]
        [string[]]$SensorName,
        [ValidateRange(1,100)][int]$PageSize = 25,
        [switch]$NoProgress
    )

    $Conn = $script:GCHTaniumConnection
    if ($null -eq $Conn -or [string]::IsNullOrWhiteSpace([string]$Conn.Token)) {
        throw 'No cached Tanium connection. Run Connect-GCHTanium first.'
    }
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

    $Uri = ([string]$Conn.ApiUrl).TrimEnd('/') + '/plugin/products/gateway/graphql'
    $Headers = @{ session = [string]$Conn.Token; Accept = 'application/json' }
    $SensorArgs = @($SensorName | ForEach-Object { '{name:"' + $_ + '"}' }) -join ','
    $Cursor = $null
    $Page = 0
    $Ids = @{}
    do {
        $Page++
        if ($Page -gt 10000) { throw 'Pagination safety limit exceeded.' }
        $After = if ($null -eq $Cursor) { '' } else { ', after: ' + (ConvertTo-Json -InputObject ([string]$Cursor) -Compress) }
        $Query = 'query { endpoints(first: ' + $PageSize + $After + ') { edges { node { id name eidLastSeen sensorReadings(sensors: [' + $SensorArgs + '], includeHiddenColumns: false) { columns { name values sensor { name } } } } } pageInfo { hasNextPage endCursor } } }'
        $Body = @{ query = $Query } | ConvertTo-Json -Compress -Depth 5
        $Params = @{
            Uri = $Uri; Method = 'Post'; Headers = $Headers;
            Body = $Body; ContentType = 'application/json';
            UseBasicParsing = $true; TimeoutSec = 180; ErrorAction = 'Stop'
        }
        if ($Conn.ProxyUrl) { $Params.Proxy = [string]$Conn.ProxyUrl }
        if ($Conn.ProxyCredential) { $Params.ProxyCredential = $Conn.ProxyCredential }

        Write-Verbose ("Tanium fleet page {0}; sensors: {1}" -f $Page, ($SensorName -join ', '))
        if (-not $NoProgress) {
            Write-Host ("  Collecting Gateway page {0} (up to {1} endpoints/page)..." -f $Page, $PageSize) -ForegroundColor DarkCyan
        }
        try {
            $WebResponse = Invoke-WebRequest @Params
            $Response = $WebResponse.Content | ConvertFrom-Json -ErrorAction Stop
        }
        catch {
            throw ("Tanium fleet collection failed at page {0}: {1}. No complete fleet result is available." -f $Page, $_.Exception.Message)
        }
        if ($null -ne $Response.errors -and @($Response.errors).Count -gt 0) {
            $Messages = @($Response.errors | ForEach-Object { [string]$_.message }) -join '; '
            throw ("Tanium Gateway rejected fleet page {0}: {1}" -f $Page, $Messages)
        }
        if ($null -eq $Response.data -or $null -eq $Response.data.endpoints -or $null -eq $Response.data.endpoints.pageInfo) {
            throw "Missing endpoint/pageInfo data on fleet page $Page; refusing an incomplete fleet inventory."
        }
        foreach ($Edge in @($Response.data.endpoints.edges)) {
            if ($null -eq $Edge -or $null -eq $Edge.node) { continue }
            $Node = $Edge.node
            $Id = [string]$Node.id
            if ([string]::IsNullOrWhiteSpace($Id)) { throw "Endpoint without ID on page $Page" }
            if ($Ids.ContainsKey($Id)) { throw "Duplicate EndpointId '$Id' in Gateway enumeration; check paging." }
            $Ids[$Id] = $true
            $SensorMap = @{}
            foreach ($Column in @($Node.sensorReadings.columns)) {
                if ($null -eq $Column -or $null -eq $Column.sensor) { continue }
                $Name = [string]$Column.sensor.name
                if (-not $SensorMap.ContainsKey($Name)) { $SensorMap[$Name] = @() }
                $SensorMap[$Name] += [PSCustomObject]@{ Name = [string]$Column.name; Values = @($Column.values) }
            }
            [PSCustomObject]@{
                EndpointId = $Id; ComputerName = [string]$Node.name
                LastSeen = $Node.eidLastSeen; Sensors = $SensorMap
            }
        }
        if (-not $NoProgress) {
            Write-Host ("  Page {0} received; {1} distinct endpoints collected." -f $Page, $Ids.Count) -ForegroundColor DarkGray
        }
        $Info = $Response.data.endpoints.pageInfo
        $More = [bool]$Info.hasNextPage
        $Next = [string]$Info.endCursor
        if ($More -and ([string]::IsNullOrWhiteSpace($Next) -or $Next -eq $Cursor)) {
            throw "Endpoint pagination stalled on page $Page."
        }
        $Cursor = $Next
    } while ($More)
}

function Get-GCHTaniumVisibleServerFleet {
    <#
    .SYNOPSIS
        Lists all server-like endpoints visible to the Tanium API persona.
    .DESCRIPTION
        Queries Gateway endpoints directly (no computer-group name required),
        collects Operating System and OS Platform, and returns one object per
        endpoint. Windows Server is included; Linux is included with server role
        unverified; unknown-OS endpoints are retained so gaps are visible.
        Windows desktops and other recognised clients are excluded unless
        -IncludeNonServers is supplied. Visibility is limited by token permissions.
        If Gateway denies enumeration, the function fails rather than reporting
        a misleading partial fleet.
    .PARAMETER IncludeNonServers
        Also include known workstation and non-server endpoints.
    .PARAMETER CsvPath
        Optional CSV output location.
    .PARAMETER NamesPath
        Optional server-name TXT output location.
    .EXAMPLE
        $Fleet = @(Get-GCHTaniumVisibleServerFleet -Verbose)
        $Fleet | Out-GridView
    .EXAMPLE
        Get-GCHTaniumVisibleServerFleet -CsvPath 'C:\Temp\GCH-Fleet.csv' -NamesPath 'C:\Temp\GCH-Servers.txt'
    #>
    [CmdletBinding()]
    param(
        [switch]$IncludeNonServers,
        [ValidateRange(1,100)][int]$PageSize = 25,
        [string]$CsvPath,
        [string]$NamesPath,
        [switch]$NoProgress,
        [ValidateRange(1,10000)][int]$ProgressEvery = 25
    )

    if (-not (Get-Command Invoke-GCHTaniumFleetSensorPages -CommandType Function -ErrorAction SilentlyContinue)) {
        throw 'Missing internal Invoke-GCHTaniumFleetSensorPages. Copy ALL THREE functions from GCH-Tanium-FleetAndCVE.ps1 into Tanium.psm1 and re-import.'
    }
    # Materialise before emitting: a late API failure must not output partial fleet.
    if (-not $NoProgress) {
        Write-Host ''
        Write-Host 'GCH Infrastructure | Tanium Server Fleet' -ForegroundColor Cyan
        Write-Host ('-' * 78) -ForegroundColor DarkGray
        Write-Host 'Stage 1/2: Collecting endpoint OS inventory...' -ForegroundColor Cyan
    }
    $Readings = @(Invoke-GCHTaniumFleetSensorPages -SensorName @('Operating System','OS Platform') -PageSize $PageSize -NoProgress:$NoProgress -Verbose:($VerbosePreference -eq 'Continue'))
    if (-not $NoProgress) {
        Write-Host ("Stage 2/2: Classifying {0} endpoints..." -f $Readings.Count) -ForegroundColor Cyan
    }
    $Current = 0
    $CollectedAt = [DateTimeOffset]::UtcNow
    $Fleet = @(
        foreach ($Item in $Readings) {
            $Current++
            if (-not $NoProgress -and ($Current -eq 1 -or $Current % $ProgressEvery -eq 0 -or $Current -eq $Readings.Count)) {
                Write-Host ("  Classifying {0}/{1}: {2}" -f $Current, $Readings.Count, $Item.ComputerName) -ForegroundColor DarkGray
            }
            $OS = 'Unknown'; $Platform = 'Unknown'
            $OSColumns = @($Item.Sensors['Operating System'])
            $OSValues = @($OSColumns | ForEach-Object { $_.Values } | Where-Object { $null -ne $_ -and [string]$_ -ne '' })
            if ($OSValues.Count -eq 1) { $OS = [string]$OSValues[0] }
            $PlatformColumns = @($Item.Sensors['OS Platform'])
            $PlatformValues = @($PlatformColumns | ForEach-Object { $_.Values } | Where-Object { $null -ne $_ -and [string]$_ -ne '' })
            if ($PlatformValues.Count -eq 1) { $Platform = [string]$PlatformValues[0] }
            $Classification = 'Unknown OS / role unverified'
            if ($OS -match '(?i)Windows Server|Microsoft Server Operating System') {
                $Classification = 'Windows Server'
            }
            elseif ($Platform -match '(?i)^Linux$' -or $OS -match '(?i)Debian|Ubuntu|Red Hat|RHEL|Rocky|AlmaLinux|SUSE|Oracle Linux|CentOS') {
                $Classification = 'Linux - role unverified'
            }
            elseif ($OS -match '(?i)Windows (10|11|7|8|XP)|Windows Enterprise|Windows Pro' -or $Platform -match '(?i)macOS|Mac OS|ChromeOS') {
                $Classification = 'Non-server'
            }
            elseif ($Platform -match '(?i)^Windows$') {
                $Classification = 'Windows - role unverified'
            }
            if ($Classification -eq 'Non-server' -and -not $IncludeNonServers) { continue }
            [PSCustomObject]@{
                ComputerName = $Item.ComputerName
                EndpointId = $Item.EndpointId
                OperatingSystem = $OS
                OSPlatform = $Platform
                Classification = $Classification
                LastSeen = $Item.LastSeen
                EvidenceStatus = if ($OS -eq 'Unknown' -or $Platform -eq 'Unknown') { 'Partial / Unknown OS' } else { 'Collected' }
                VisibilityScope = 'All endpoints visible to API persona; server role inferred from OS'
                CollectedAtUtc = $CollectedAt
            }
        }
    )
    $Fleet = @($Fleet | Sort-Object ComputerName)
    if ($CsvPath) {
        $Folder = Split-Path -Path $CsvPath -Parent
        if ($Folder -and -not (Test-Path -LiteralPath $Folder)) { New-Item -Path $Folder -ItemType Directory -Force -ErrorAction Stop | Out-Null }
        $Fleet | Export-Csv -LiteralPath $CsvPath -NoTypeInformation -Encoding UTF8
    }
    if ($NamesPath) {
        $Folder = Split-Path -Path $NamesPath -Parent
        if ($Folder -and -not (Test-Path -LiteralPath $Folder)) { New-Item -Path $Folder -ItemType Directory -Force -ErrorAction Stop | Out-Null }
        $Fleet | Where-Object ComputerName | Select-Object -ExpandProperty ComputerName -Unique | Set-Content -LiteralPath $NamesPath -Encoding UTF8
    }
    Write-Verbose ("Gateway-visible endpoints: {0}; returned server-like/unclassified: {1}" -f $Readings.Count, $Fleet.Count)
    if (-not $NoProgress) {
        Write-Host ("Fleet completed: {0} endpoint(s) considered, {1} server-like/unclassified returned." -f $Readings.Count, $Fleet.Count) -ForegroundColor Green
    }
    $Fleet
}

function Get-GCHTaniumFleetCVEApplicability {
    <#
    .SYNOPSIS
        Checks whether a specified CVE is reported applicable across visible servers.
    .DESCRIPTION
        Queries the registered 'Applicable Patches' sensor for every Gateway-visible
        endpoint and correlates by EndpointId with operating-system inventory.
        Returns ONE ROW PER SERVER, with matching KBs and patch titles aggregated.
        'Not Reported' and 'No Patches Reported' are NOT proof of installation,
        non-applicability, or CVE remediation. A scan-health problem flags
        the result as unverified. No endpoint actions are performed.
    .PARAMETER CVE
        CVE identifier, for example CVE-2026-142748.
    .PARAMETER Fleet
        Optional previously collected output of Get-GCHTaniumVisibleServerFleet.
        If omitted the function collects fresh OS inventory first.
    .PARAMETER IncludeNonServers
        Include desktop endpoints when gathering fleet automatically.
    .PARAMETER Open
        Open the final CVE assessment in Out-GridView after collecting it.
    .EXAMPLE
        $Results = @(Get-GCHTaniumFleetCVEApplicability -CVE 'CVE-2026-142748' -Verbose)
        $Results | Group-Object ApplicabilityStatus | Select-Object Name,Count
    .EXAMPLE
        Get-GCHTaniumFleetCVEApplicability -CVE 'CVE-2026-142748' -Fleet $Fleet | Out-GridView
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)]
        [ValidatePattern('^(?i:CVE)-\d{4}-\d{4,}$')]
        [string]$CVE,
        [object[]]$Fleet,
        [switch]$IncludeNonServers,
        [ValidateRange(1,100)][int]$PageSize = 20,
        [string]$CsvPath,
        [switch]$Open,
        [switch]$NoProgress,
        [ValidateRange(1,10000)][int]$ProgressEvery = 25
    )
    if (-not (Get-Command Invoke-GCHTaniumFleetSensorPages -CommandType Function -ErrorAction SilentlyContinue)) {
        throw 'Missing internal Invoke-GCHTaniumFleetSensorPages. Copy ALL THREE functions from GCH-Tanium-FleetAndCVE.ps1 into Tanium.psm1 and re-import.'
    }
    $CVE = $CVE.ToUpperInvariant()
    if (-not $NoProgress) {
        Write-Host ''
        Write-Host 'GCH Infrastructure | Fleet CVE Applicability' -ForegroundColor Cyan
        Write-Host ('-' * 78) -ForegroundColor DarkGray
        Write-Host ("CVE: {0}" -f $CVE) -ForegroundColor Cyan
    }
    $HasFleet = $PSBoundParameters.ContainsKey('Fleet')
    if (-not $HasFleet) {
        if (-not $NoProgress) { Write-Host 'Stage 1/3: Discovering server fleet...' -ForegroundColor Cyan }
        $Fleet = @(Get-GCHTaniumVisibleServerFleet -IncludeNonServers:$IncludeNonServers -PageSize $PageSize -NoProgress:$NoProgress -ProgressEvery $ProgressEvery -ErrorAction Stop)
    }
    if (@($Fleet).Count -eq 0) { throw 'Fleet is empty. Supply valid -Fleet evidence or check Gateway endpoint visibility.' }
    $ById = @{}
    foreach ($Server in $Fleet) {
        $Id = [string]$Server.EndpointId
        if ($Id -and -not $ById.ContainsKey($Id)) { $ById[$Id] = $Server }
    }
    if ($ById.Count -eq 0) { throw 'Fleet has no EndpointId values; cannot safely correlate.' }

    # Collect entire response BEFORE reporting; a failed page never looks compliant.
    if (-not $NoProgress) {
        Write-Host ("Stage 2/3: Collecting patch and scan evidence for {0} scoped endpoints..." -f $ById.Count) -ForegroundColor Cyan
    }
    $Readings = @(Invoke-GCHTaniumFleetSensorPages -SensorName @('Applicable Patches','Patch - Coverage Status Details','Patch - Scan Age') -PageSize $PageSize -NoProgress:$NoProgress -Verbose:($VerbosePreference -eq 'Continue'))
    $ByEvidence = @{}
    foreach ($Reading in $Readings) { $ByEvidence[[string]$Reading.EndpointId] = $Reading }
    $MatchCVE = '(?i)(?<![A-Za-z0-9])' + [regex]::Escape($CVE) + '(?![0-9])'
    $CollectedAt = [DateTimeOffset]::UtcNow
    if (-not $NoProgress) {
        Write-Host ("Stage 3/3: Correlating and assessing {0} servers..." -f $ById.Count) -ForegroundColor Cyan
    }
    $Processed = 0
    $Results = @(
        foreach ($Id in $ById.Keys) {
            $Processed++
            $Server = $ById[$Id]
            if (-not $NoProgress -and ($Processed -eq 1 -or $Processed % $ProgressEvery -eq 0 -or $Processed -eq $ById.Count)) {
                Write-Host ("  Assessed {0}/{1}: {2}" -f $Processed, $ById.Count, $Server.ComputerName) -ForegroundColor DarkGray
            }
            $Item = $ByEvidence[$Id]
            $MatchedPatches = New-Object 'System.Collections.Generic.List[object]'
            $Status = 'Unknown - No endpoint evidence'
            $Note = 'Endpoint missing from current applicability collection.'
            $ScanCoverage = 'Unknown'; $ScanAge = 'Unknown'
            $AllRows = 0; $NoPatchesMarker = $false
            if ($null -ne $Item) {
                $CoverageColumn = @($Item.Sensors['Patch - Coverage Status Details'] | Where-Object { $_.Name -eq 'Status' } | Select-Object -First 1)
                if ($CoverageColumn.Count -gt 0 -and @($CoverageColumn[0].Values).Count -gt 0) {
                    $ScanCoverage = [string]$CoverageColumn[0].Values[0]
                }
                $AgeColumn = @($Item.Sensors['Patch - Scan Age'] | Where-Object { $_.Name -eq 'Days Since Successful Scan' } | Select-Object -First 1)
                if ($AgeColumn.Count -gt 0 -and @($AgeColumn[0].Values).Count -gt 0) {
                    $ScanAge = [string]$AgeColumn[0].Values[0]
                }
                $Cols = @($Item.Sensors['Applicable Patches'])
                $ColumnMap = @{}; $Lengths = @()
                foreach ($Col in $Cols) {
                    if ($ColumnMap.ContainsKey([string]$Col.Name)) { continue }
                    $ColumnMap[[string]$Col.Name] = @($Col.Values)
                    $Lengths += @($Col.Values).Count
                }
                $Distinct = @($Lengths | Sort-Object -Unique)
                if ($ColumnMap.Count -eq 0 -or $Distinct.Count -ne 1 -or [int]$Distinct[0] -eq 0) {
                    $Status = 'Unknown - Missing / unaligned Patch data'
                    $Note = 'Applicable Patches sensor returned no usable aligned rows.'
                }
                else {
                    $AllRows = [int]$Distinct[0]
                    for ($i=0; $i -lt $AllRows; $i++) {
                        $Title = [string]$ColumnMap['Title'][$i]
                        if ($Title -eq 'No Patches Required') { $NoPatchesMarker = $true; continue }
                        $CVEs = [string]$ColumnMap['CVE IDs'][$i]
                        if ($CVEs -match $MatchCVE) {
                            $MatchedPatches.Add([PSCustomObject]@{
                                Title=$Title; KBArticles=[string]$ColumnMap['KB Articles'][$i]
                                InstallStatus=[string]$ColumnMap['Install Status'][$i]
                                Severity=[string]$ColumnMap['Severity'][$i]
                                Product=[string]$ColumnMap['Product'][$i]
                            })
                        }
                    }
                    if ($MatchedPatches.Count -gt 0) {
                        $Status = 'Required (Reported Applicable)'
                        $Note = 'Matched current Applicable Patches sensor data; not an independent installed-state verification.'
                    }
                    elseif ($NoPatchesMarker) {
                        $Status = 'Not Reported (No Patches Required marker)'
                        $Note = 'No required patches reported; does not prove this CVE is remediated.'
                    }
                    else {
                        $Status = 'Not Reported (Unverified)'
                        $Note = 'CVE absent from currently reported applicable patches; not evidence of installed or not applicable.'
                    }
                }
            }
            $ScanIssue = $ScanCoverage -match '(?i)Needs Attention|Error|Missing|Unknown' -or $ScanAge -match '(?i)No scan results|More than 30|Unknown'
            if ($ScanIssue) {
                $Note += ' Scan/coverage evidence needs review before interpreting negative results.'
            }
            [PSCustomObject]@{
                ComputerName = $Server.ComputerName; EndpointId = $Id
                OperatingSystem = $Server.OperatingSystem; OSPlatform = $Server.OSPlatform
                Classification = $Server.Classification; CVE = $CVE
                ApplicabilityStatus = $Status; IsReportedRequired = ($MatchedPatches.Count -gt 0)
                MatchingPatchCount = $MatchedPatches.Count
                KBArticles = ((@($MatchedPatches | ForEach-Object { $_.KBArticles } | Where-Object { $_ }) | Sort-Object -Unique) -join '; ')
                PatchTitles = ((@($MatchedPatches | ForEach-Object { $_.Title } | Where-Object { $_ }) | Sort-Object -Unique) -join '; ')
                InstallStatuses = ((@($MatchedPatches | ForEach-Object { $_.InstallStatus } | Where-Object { $_ }) | Sort-Object -Unique) -join '; ')
                PatchDetails = @($MatchedPatches.ToArray())
                ScanCoverage = $ScanCoverage; ScanAge = $ScanAge
                EvidenceConfidence = if ($ScanIssue) { 'Scan review required' } elseif ($MatchedPatches.Count -gt 0) { 'Applicable patch reported' } else { 'Unverified negative' }
                EvidenceNote = $Note; LastSeen = $Server.LastSeen; CollectedAtUtc = $CollectedAt
            }
        }
    )
    $Results = @($Results | Sort-Object ComputerName)
    if (-not $NoProgress) {
        $RequiredCount = @($Results | Where-Object IsReportedRequired).Count
        $UnknownCount = @($Results | Where-Object { $_.ApplicabilityStatus -match '^Unknown' }).Count
        Write-Host ("CVE assessment completed: {0} servers, {1} reported required, {2} unknown." -f $Results.Count, $RequiredCount, $UnknownCount) -ForegroundColor Green
    }
    if ($CsvPath) {
        $Folder = Split-Path -Path $CsvPath -Parent
        if ($Folder -and -not (Test-Path -LiteralPath $Folder)) { New-Item -Path $Folder -ItemType Directory -Force -ErrorAction Stop | Out-Null }
        $Results | Select-Object * -ExcludeProperty PatchDetails | Export-Csv -LiteralPath $CsvPath -NoTypeInformation -Encoding UTF8
    }
    if ($Open) {
        $Results | Select-Object ComputerName,OperatingSystem,CVE,ApplicabilityStatus,KBArticles,MatchingPatchCount,ScanCoverage,ScanAge,EvidenceConfidence,EvidenceNote | Out-GridView -Title ('GCH | ' + $CVE + ' Fleet Applicability')
    }
    $Results
}





function Get-GCHTaniumMenu {
    <#
    .SYNOPSIS
        Displays available GCH Tanium infrastructure commands.

.EXAMPLE
        Get-GCHTaniumMenu
    #>

[CmdletBinding()]
    param()

Write-Host ""
    Write-Host "GCH Infrastructure | Tanium Tools" -ForegroundColor Cyan
    Write-Host ("-" * 78) -ForegroundColor DarkGray

Write-Host ('{0,-42} {1}' -f "Connect-GCHTanium",
        "Authenticate to Tanium Cloud API")

Write-Host ('{0,-42} {1}' -f "Get-GCHTaniumConnection",
        "Display current connection status")

Write-Host ('{0,-42} {1}' -f "Disconnect-GCHTanium",
        "Clear cached authentication")

Write-Host ('{0,-42} {1}' -f "Invoke-GCHTaniumApi",
        "Execute authenticated read-only API GET")

Write-Host ('{0,-44} {1}' -f "Invoke-GCHTaniumPrePatchAudit",
        "Collect and generate full Pre-Patch audit")

Write-Host ('{0,-42} {1}' -f "Import-GCHTaniumAuditSnapshot",
        " Loads a previously saved Tanium audit snapshot.")

Write-Host ('{0,-42} {1}' -f "Get-GCHTaniumMaintenanceWindow",
        "Retrieve Patch maintenance-window definitions")

Write-Host ('{0,-42} {1}' -f "Get-GCHTaniumWindowEnforcement",
        "Map maintenance windows to computer groups")

Write-Host ('{0,-42} {1}' -f "Get-GCHTaniumComputerGroupMember",
        "Retrieve server membership for computer groups")

Write-Host ('{0,-42} {1}' -f "Get-GCHTaniumPatchMode",
        "Classify servers by AutoPatch/ManualPatch group")

Write-Host ('{0,-42} {1}' -f "Get-GCHTaniumPatchDeployment",
        "Retrieve Patch deployment configuration")

Write-Host ('{0,-42} {1}' -f "Get-GCHTaniumPatchDeploymentAssignment",
        "Correlate server patch modes with deployments")

Write-Host ('{0,-42} {1}' -f "Get-GCHTaniumAgentHealth",
        "Retrieve endpoint check-in health")

Write-Host ('{0,-44} {1}' -f "Get-GCHTaniumSensorInventory",
        "Discover available Tanium sensors")

Write-Host ('{0,-44} {1}' -f "Get-GCHTaniumSensorReading",
        "Retrieve endpoint sensor values")

Write-Host ('{0,-42} {1}' -f "Get-GCHTaniumPatchReadiness",
        "Assess deployment and agent check-in readiness")

Write-Host ('{0,-42} {1}' -f "Get-GCHTaniumPatchApiDiscovery",
        "Discover Gateway patch and endpoint fields")

Write-Host ('{0,-44} {1}' -f "Get-GCHTaniumEndpointPatchHealth",
        "Assess reboot and endpoint check-in health")

Write-Host ('{0,-44} {1}' -f "Get-GCHTaniumPatchScanHealth",
        "Diagnose Patch scan health and errors")

Write-Host ('{0,-44} {1}' -f "Get-GCHTaniumPatchDeliveryEvidence",
        "Inspect patch downloads and installation results")

Write-Host ('{0,-44} {1}' -f "Get-GCHTaniumPatchDeploymentHealth",
        "Diagnose patch deployments and errors")

Write-Host ('{0,-44} {1}' -f "Get-GCHTaniumEndpointHealthAssessment",
        "Consolidate endpoint Patch health and diagnosis")

Write-Host ('{0,-44} {1}' -f "Get-GCHTaniumEndpointOSInventory",
        "Collects endpoint OS inventory")

Write-Host ('{0,-44} {1}' -f "Get-GCHTaniumFleetPatchInventory",
        "Collects endpoint-level applicable patches and available installation history")

Write-Host ('{0,-44} {1}' -f "Find-GCHTaniumFleetPatch",
        "Search fleet patches by KB or CVE")

Write-Host ('{0,-44} {1}' -f "Get-GCHTaniumServerFleet", 
        'Inventory servers across Tanium computer groups')

Write-Host ('{0,-44} {1}' -f 'Get-GCHTaniumVisibleServerFleet', 
        'Inventory all Gateway-visible servers')

Write-Host ('{0,-44} {1}' -f 'Get-GCHTaniumFleetCVEApplicability', 
        'Check CVE applicability across server fleet')

Write-Host ('{0,-42} {1}' -f "Export-GCHTaniumPrePatchHtmlReport",
        "Generate combined pre-patch readiness dashboard")

Write-Host ('{0,-42} {1}' -f "Export-GCHTaniumPatchHtmlReport",
        "Generate maintenance-window HTML report")

Write-Host ('{0,-42} {1}' -f "Export-GCHTaniumAuditSnapshot",
        "Saves a point-in-time GCH Tanium audit dataset")

Write-Host ('{0,-42} {1}' -f "Start-GCHTaniumEndpointHealthReport",
        "Collect, diagnose and open Patch dashboard")


        Write-Host ""
Write-Host "GCH Infrastructure | CVE & Fleet Compliance" -ForegroundColor Cyan
Write-Host ("-" * 78) -ForegroundColor DarkGray

Write-Host ('{0,-44} {1}' -f 'Get-GCHTaniumVisibleServerFleet', 'List all Tanium-visible servers')
Write-Host ('{0,-44} {1}' -f 'Get-GCHTaniumFleetCVEApplicability', 'Check fleet-wide CVE applicability')

Write-Host ""
Write-Host "Examples:" -ForegroundColor Cyan
Write-Host "  Get-GCHTaniumVisibleServerFleet | Out-GridView"
Write-Host "  Get-GCHTaniumFleetCVEApplicability -CVE 'CVE-2026-142748' -Open"

Write-Host ""
}





# Re-export original functions plus the new discovery function.
Export-ModuleMember -Function @(
    'Connect-GCHTanium',
    'Get-GCHTaniumConnection',
    'Disconnect-GCHTanium',
    'Invoke-GCHTaniumApi',
    'Invoke-GCHTaniumPrePatchAudit',
    'Import-GCHTaniumAuditSnapshot',
    'Get-GCHTaniumMaintenanceWindow',
    'Get-GCHTaniumWindowEnforcement',
    'Get-GCHTaniumMenu',    
    'Get-GCHTaniumComputerGroupMember',
    'Get-GCHTaniumPatchMode',
    'Get-GCHTaniumPatchDeployment',
    'Get-GCHTaniumAgentHealth',
    'Get-GCHTaniumPatchApiDiscovery',
    'Get-GCHTaniumPatchDeploymentAssignment',
    'Get-GCHTaniumPatchReadiness',
    'Get-GCHTaniumSensorInventory',
    'Get-GCHTaniumSensorReading',
    'Get-GCHTaniumEndpointPatchHealth',
    'Get-GCHTaniumPatchScanHealth',
    'Get-GCHTaniumPatchDeliveryEvidence',
    'Get-GCHTaniumPatchDeploymentHealth',
    'Get-GCHTaniumEndpointHealthAssessment',
    'Get-GCHTaniumEndpointOSInventory',
    'Get-GCHTaniumFleetPatchInventory',
    'Get-GCHTaniumServerFleet',
    'Find-GCHTaniumFleetPatch',
    'Get-GCHTaniumVisibleServerFleet',
    'Get-GCHTaniumFleetCVEApplicability',
    'Get-GCHTaniumFleetCVEApplicability',
    'Export-GCHTaniumPatchHtmlReport',
    'Export-GCHTaniumPrePatchHtmlReport',
    'Export-GCHTaniumAuditSnapshot',
    'Start-GCHTaniumEndpointHealthReport'
)
