#Requires -Version 5.1
#Requires -Modules VMware.VimAutomation.Core
<#
.SYNOPSIS
 GCH VMware reporting entry point. Imports all GCH VMware component modules.
.DESCRIPTION
 Keeps all authentication explicit. Reports are read-only and operate on existing
 PowerCLI connections. Individual site baselines remain independent for comparisons.
 Place this file next to all four collector modules and GCHVMwareDashboard.psm1.
#>

$script:GCHWindowsPerformanceModulePath = '\\nas-gcuh\Tech2\- Albert\PowerShell\Modules\Performance\GCH-Performance.psm1'
$script:GCHReportRoot = Join-Path $PSScriptRoot 'History'
$script:GCHSites = [ordered]@{
    GCUH   = 'its-vcsgchvp01.qh.health.qld.gov.au'
    ROBINA = 'its-vcsrobvp01.qh.health.qld.gov.au'
}

# Import into the caller's session so individual functions remain available.
# No automatic connections, credential loading, or PowerCLI configuration changes.
foreach ($filename in @(
    'VMWareTools.psm1',
    'GCHVMwareHealth.psm1',
    'GCHVMwareHealthExtensions.psm1',
    'GCHVMwareUnified.psm1',
    'GCHVMwareDashboard.psm1'
)) {
    $modulePath = Join-Path $PSScriptRoot $filename
    if (-not (Test-Path -LiteralPath $modulePath -PathType Leaf)) {
        throw "Required GCH VMware module missing: $modulePath"
    }
    Import-Module -Name $modulePath -Global -ErrorAction Stop
}

function Get-GCHReportingConnection {
    [CmdletBinding()]
    param([Parameter(Mandatory)][ValidateSet('GCUH','ROBINA')][string]$Site)
    $fqdn = $script:GCHSites[$Site]
    $connections = @(
        @($global:DefaultVIServers) + @($global:DefaultVIServer) |
            Where-Object { $_ -and $_.IsConnected -and $_.Name -ieq $fqdn } |
            Select-Object -Unique
    )
    if ($connections.Count -lt 1) {
        throw "No active connection for $Site ($fqdn). Authenticate using Connect-VIServer before generating reports."
    }
    $connections[0]
}

function Export-GCHCombinedHealthHtmlReport {
    <# .SYNOPSIS Creates a self-contained multi-site health dashboard. #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object[]]$SiteResults,
        [Parameter(Mandatory)][string]$Path,
        [switch]$Open,
        [switch]$PassThru
    )
    $hosts=@(); $datastores=@(); $clusters=@(); $resilience=@(); $findings=@(); $changes=@(); $history=@()
    $siteStatus=@()
    foreach ($siteResult in $SiteResults) {
        $siteStatus += [pscustomobject]@{
            Site=$siteResult.Site; Status=$siteResult.Status; Message=$siteResult.Message
            CollectedAt=$siteResult.CollectedAt; HasComparison=$siteResult.HasComparison
        }
        if ($siteResult.Status -notin @('Collected','Partial') -or -not $siteResult.Health) { continue }
        $hosts += @($siteResult.Health.Hosts | Where-Object { $null -ne $_ })
        $datastores += @($siteResult.Health.Datastores | Where-Object { $null -ne $_ })
        $clusters += @($siteResult.Health.Clusters | Where-Object { $null -ne $_ })
        $resilience += @($siteResult.Resilience | Where-Object { $null -ne $_ })
        $findings += @($siteResult.Health.Findings | Where-Object { $null -ne $_ })
        $changes += @($siteResult.Changes | Where-Object { $null -ne $_ })
        $history += @($siteResult.History | Where-Object { $null -ne $_ })
    }
    foreach ($failed in @($siteStatus | Where-Object { $_.Status -ne 'Collected' })) {
        $findings += [pscustomobject]@{Site=$failed.Site;Severity='Unknown';Type='Collection';Name=$failed.Site;Finding=$failed.Message;CollectionError=$failed.Message}
    }
    $payload = [ordered]@{
        generated=(Get-Date).ToString('o')
        sites=@($siteStatus); hosts=@($hosts); datastores=@($datastores)
        clusters=@($clusters); resilience=@($resilience)
        findings=@($findings); changes=@($changes); history=@($history)
    }
    $json = (ConvertTo-Json -InputObject $payload -Depth 15 -Compress)
    $json = $json.Replace('<','\u003c').Replace('>','\u003e').Replace('&','\u0026')
    $html = @'
<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>GCH VMware — Multi-Site Infrastructure Health</title>
<style>
:root{font:14px Segoe UI,Arial,sans-serif;color:#21334b;background:#f1f5f9}*{box-sizing:border-box}
body{margin:0;padding:22px}main{max-width:1800px;margin:auto}header{display:flex;flex-wrap:wrap;justify-content:space-between;gap:12px;align-items:center}
h1{margin:0;color:#163757;font-size:25px}h2{margin:0 0 12px;font-size:18px;color:#163757}.sub{color:#64748b;font-size:12px;margin:5px 0}
button,select,input{font:inherit}select,input{padding:10px;border:1px solid #c9d6e4;border-radius:8px;background:white;color:#25354c}
button{cursor:pointer}nav{display:flex;gap:7px;flex-wrap:wrap;margin:18px 0}nav button{border:1px solid #cbd8e8;background:white;color:#254265;padding:10px 13px;border-radius:7px}nav button.active{background:#163757;color:white}
.cards{display:grid;grid-template-columns:repeat(auto-fit,minmax(150px,1fr));gap:10px;margin:18px 0}.card{background:white;border:1px solid #dce5ef;border-radius:9px;padding:15px;text-align:left;cursor:pointer}.card:hover{outline:2px solid #3779b8}.card span{display:block;color:#64748b;font-size:12px}.card strong{display:block;font-size:25px;color:#163757;margin-top:5px}
section{background:#fff;border:1px solid #dce5ef;border-radius:10px;padding:18px;margin-bottom:16px}.toolbar{display:flex;flex-wrap:wrap;gap:10px;align-items:center;margin-bottom:13px}
.scroll{overflow:auto}table{border-collapse:collapse;width:100%;font-size:12px}th,td{padding:10px;border-bottom:1px solid #e3ebf4;text-align:left;white-space:nowrap}th{color:white;background:#163757;cursor:pointer;position:sticky;top:0}th:hover{background:#2a5b86}td.wrap{white-space:normal;min-width:180px}tr:hover td{background:#f6f9fd}
.pill{border-radius:20px;padding:3px 8px;font-weight:600;font-size:11px}.Healthy,.Collected{color:#146838;background:#def4e5}.Warning{color:#815400;background:#fff0cc}.Critical,.Failed{color:#a22727;background:#ffe1e1}.Partial{color:#815400;background:#fff0cc}.Unknown,.Unavailable{color:#475569;background:#e5eaf2}
.note{border-left:4px solid #8ca8c5;background:#f5f8fc;padding:12px;margin:12px 0;color:#405672}footer{text-align:center;color:#7b8999;font-size:12px;padding:10px}
@media print{body{padding:5px}nav,.toolbar{display:none}section{break-inside:avoid}}
</style></head><body><main><header><div><h1>GCH VMware Infrastructure Health</h1><p class="sub" id="meta"></p></div><div><label for="site">Datacentre </label><select id="site"><option value="ALL">All sites</option><option value="GCUH">GCUH</option><option value="ROBINA">ROBINA</option></select></div></header>
<div id="siteStatus" class="note"></div><div id="cards" class="cards"></div><nav id="tabs" aria-label="Report sections"></nav>
<section><h2 id="title"></h2><p class="sub" id="description"></p><div class="toolbar"><input id="search" type="search" placeholder="Search results..." aria-label="Search current table"><span class="sub" id="count"></span><button id="reset" type="button">Clear search</button></div><div class="scroll"><table><thead id="thead"></thead><tbody id="tbody"></tbody></table></div><p id="empty" class="sub"></p></section>
<footer>Offline, read-only engineering snapshot. N−1 values are screening estimates, not validated failover guarantees. Missing objects may reflect collection gaps.</footer>
<script>
const REPORT=__GCH_DATA__;
(function(){'use strict';
const defs={
 Findings:[['Site','Site'],['Severity','Severity'],['Type','Type'],['Name','Object'],['Finding','Finding'],['CollectionError','Collection error']],
 Hosts:[['Site','Site'],['HostName','Host'],['Cluster','Cluster'],['HealthStatus','Health'],['ConnectionState','Connection'],['MaintenanceMode','Maintenance'],['CPUUsagePercent','CPU %'],['MemoryUsagePercent','RAM %'],['VMCount','VMs'],['ESXiVersion','ESXi version'],['Finding','Finding']],
 Datastores:[['Site','Site'],['DatastoreName','Datastore'],['DatastoreType','Type'],['HealthStatus','Health'],['Accessible','Accessible'],['CapacityGB','Capacity GB'],['FreeGB','Free GB'],['UsedPercent','Used %'],['Finding','Finding']],
 Clusters:[['Site','Site'],['ClusterName','Cluster'],['HealthStatus','Health'],['HostCount','Hosts'],['DisconnectedHostCount','Disconnected'],['HAEnabled','HA'],['DRSEnabled','DRS'],['Finding','Finding']],
 Resilience:[['Site','Site'],['ClusterName','Cluster'],['HealthStatus','Health'],['HAEnabled','HA'],['AdmissionControlEnabled','Admission control'],['AdmissionControlPolicy','Policy'],['CurrentFailoverLevel','Failover level'],['ConnectedHostCount','Connected hosts'],['ApproxNMinus1CPUHeadroomGHz','N−1 CPU GHz'],['ApproxNMinus1RAMHeadroomGB','N−1 RAM GB'],['Finding','Finding']],
 Changes:[['Site','Site'],['Type','Type'],['Name','Object'],['Change','Change'],['Property','Property'],['Before','Previous'],['After','Current'],['ReferenceDate','Prior capture']],
 History:[['Site','Site'],['CollectedAt','Collected'],['HostCount','Hosts'],['DatastoreCount','Datastores'],['ClusterCount','Clusters'],['CriticalCount','Critical'],['WarningCount','Warnings'],['UnknownCount','Unknown'],['TotalDatastoreFreeGB','Free GB'],['CollectionIssueCount','Collection issues']],
 Sites:[['Site','Site'],['Status','Collection status'],['CollectedAt','Collected at'],['Message','Details']]
};
const labels=Object.keys(defs),tabDescriptions={Resilience:'HA/admission-control configuration and approximate N−1 screening. Not a proof of restart capacity.',Changes:'Changes require at least two valid snapshots for the same site.',History:'One row per collected baseline. Trends build as snapshots accumulate.',Sites:'Site collection results; unavailable sites are not counted as healthy.'};
let tab='Findings',site='ALL',search='',sortKey='',asc=true;
const $=id=>document.getElementById(id);
const cell=(tag,value,cls)=>{const e=document.createElement(tag);e.textContent=value==null||value===''?'—':String(value);if(cls)e.className=cls;return e};
function dataset(key){let items=(key==='Sites'?REPORT.sites:REPORT[key.toLowerCase()]||[]);return items.filter(o=>site==='ALL'||o.Site===site)}
function showTab(next){tab=next;search='';sortKey='';$('search').value='';render()}
function renderCards(){const cards=$('cards');cards.replaceChildren();const entries=[['Hosts',dataset('Hosts').length,'Hosts'],['Datastores',dataset('Datastores').length,'Datastores'],['Clusters',dataset('Clusters').length,'Clusters'],['Findings',dataset('Findings').length,'Findings'],['Resilience',dataset('Resilience').length,'Resilience'],['Changes',dataset('Changes').length,'Changes'],['History',dataset('History').length,'History']];entries.forEach(([label,count,to])=>{const b=cell('button','','card');b.replaceChildren(cell('span',label),cell('strong',count));b.onclick=()=>showTab(to);cards.appendChild(b)})}
function renderStatus(){const s=dataset('Sites');const failed=s.filter(x=>x.Status!=='Collected');$('siteStatus').textContent=s.length===0?'No sites requested':s.map(x=>x.Site+': '+x.Status+(x.Message?' — '+x.Message:'')).join(' | ');$('siteStatus').style.borderLeftColor=failed.length?'#bf5d40':'#71a98a'}
function render(){renderCards();renderStatus();$('meta').textContent='Generated: '+REPORT.generated+' | Scope: '+(site==='ALL'?'GCUH + ROBINA':site);$('tabs').replaceChildren();labels.forEach(x=>{const b=cell('button',x,tab===x?'active':'');b.onclick=()=>showTab(x);$('tabs').appendChild(b)});$('title').textContent=tab;$('description').textContent=tabDescriptions[tab]||'Collected infrastructure properties and health findings.';
 let data=dataset(tab).slice();if(search)data=data.filter(x=>JSON.stringify(x).toLowerCase().includes(search));if(sortKey)data.sort((a,b)=>{const av=a[sortKey],bv=b[sortKey];if(av==null)return bv==null?0:1;if(bv==null)return -1;let c=typeof av==='number'&&typeof bv==='number'?av-bv:String(av).localeCompare(String(bv),undefined,{numeric:true,sensitivity:'base'});return asc?c:-c});
 $('thead').replaceChildren();$('tbody').replaceChildren();const tr=document.createElement('tr');defs[tab].forEach(([key,label])=>{const th=cell('th',label);th.tabIndex=0;th.onclick=()=>{if(sortKey===key)asc=!asc;else{sortKey=key;asc=true}render()};th.onkeydown=e=>{if(e.key==='Enter'||e.key===' '){e.preventDefault();th.click()}};tr.appendChild(th)});$('thead').appendChild(tr);
 data.forEach(row=>{const tr=document.createElement('tr');defs[tab].forEach(([key])=>{const value=row[key];const td=document.createElement('td');if(['Severity','HealthStatus','Status'].includes(key)){const s=String(value||'Unknown');td.appendChild(cell('span',s,'pill '+(['Healthy','Warning','Critical','Unknown','Collected','Partial','Failed','Unavailable'].includes(s)?s:'Unknown')))}else{td.textContent=value===null||value===undefined||value===''?'—':String(value);if(['Finding','CollectionError','Message'].includes(key))td.className='wrap'}tr.appendChild(td)});$('tbody').appendChild(tr)});
 $('count').textContent=data.length+' / '+dataset(tab).length+' rows';$('empty').textContent=data.length?'':'No records in this view.'}
 $('site').addEventListener('change',e=>{site=e.target.value;render()});$('search').addEventListener('input',e=>{search=e.target.value.toLowerCase().trim();render()});$('reset').onclick=()=>{search='';$('search').value='';render()};render();
})();
</script></main></body></html>
'@
    $html=$html.Replace('__GCH_DATA__',$json)
    $fullPath=$ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
    if ([IO.Path]::GetExtension($fullPath) -ine '.html') { throw 'Combined report must use an .html path.' }
    $parent=Split-Path -Parent $fullPath
    if (-not (Test-Path -LiteralPath $parent -PathType Container)) {
        New-Item -ItemType Directory -Path $parent -Force -ErrorAction Stop | Out-Null
    }
    [IO.File]::WriteAllText($fullPath,$html,(New-Object System.Text.UTF8Encoding($false)))
    if ($Open) { Start-Process -FilePath $fullPath -ErrorAction Stop }
    if ($PassThru) { Get-Item -LiteralPath $fullPath }
}

function Invoke-GCHVMwareHealthReport {
    <#
    .SYNOPSIS
        Collects VMware health, resilience, history and change data, with HTML output.
    .DESCRIPTION
        ALL reports on both sites without mixing their baseline comparisons.
        Requires active PowerCLI sessions for each site; does not authenticate.
        Fails only unavailable sites; stores a combined collection status report.
        Does not send email. Future extension point for approved SMTP relay.
    .EXAMPLE
        Invoke-GCHVMwareHealthReport -VIServer ALL
    .EXAMPLE
        Invoke-GCHVMwareHealthReport -VIServer GCUH -NoOpen
    #>
    [CmdletBinding()]
    param(
        [ValidateSet('GCUH','ROBINA','ALL')][string]$VIServer='ALL',
        [string]$HistoryRoot=$script:GCHReportRoot,
        [switch]$NoOpen,
        [ValidateRange(1,100)][int]$CPUWarningPercent=80,
        [ValidateRange(1,100)][int]$MemoryWarningPercent=85,
        [ValidateRange(1,99)][int]$FreeWarningPercent=20,
        [ValidateRange(1,99)][int]$FreeCriticalPercent=10
    )
    if ($FreeCriticalPercent -ge $FreeWarningPercent) {
        throw '-FreeCriticalPercent must be less than -FreeWarningPercent.'
    }
    $dirs=@{}
    foreach ($d in @('Baselines','Changes','Reports','Logs')) {
        $path=Join-Path $HistoryRoot $d
        if (-not (Test-Path -LiteralPath $path -PathType Container)) {
            New-Item -Path $path -ItemType Directory -Force -ErrorAction Stop | Out-Null
        }
        $dirs[$d]=$path
    }
    $sites = if ($VIServer -eq 'ALL') { @('GCUH','ROBINA') } else { @($VIServer) }
    $runTime=(Get-Date).ToString('yyyyMMdd_HHmmss_fff')
    $results=@()
    foreach ($site in $sites) {
        Write-Host "Collecting $site VMware health..." -ForegroundColor Cyan
        $result=[pscustomobject]@{
            Site=$site; Status='Unavailable'; Message=''; CollectedAt=$null
            Health=$null; Resilience=@(); Changes=@(); History=@()
            HasComparison=$false; BaselineFile=$null; PreviousBaseline=$null; ChangeFile=$null
        }
        try {
            $null=Get-GCHReportingConnection -Site $site -ErrorAction Stop
            $health=Get-GCHVMwareHealthOverview -VIServer $site `
                -CPUWarningPercent $CPUWarningPercent -MemoryWarningPercent $MemoryWarningPercent `
                -FreeWarningPercent $FreeWarningPercent -FreeCriticalPercent $FreeCriticalPercent -ErrorAction Stop
            $resilience=@(Get-GCHClusterResilience -VIServer $site -ErrorAction Stop)
            $result.Health=$health
            $result.Resilience=$resilience
            $result.CollectedAt=$health.CollectedAt
            $issues=@($health.CollectionIssues | Where-Object { $_ })
            $recordErrors=@(@($health.Hosts)+@($health.Datastores)+@($health.Clusters)+$resilience | Where-Object { $_ -and $_.CollectionError })
            # Do not save incomplete snapshots as trusted comparison baselines.
            $inventoryEmpty=(@($health.Hosts).Count -eq 0 -and @($health.Datastores).Count -eq 0 -and @($health.Clusters).Count -eq 0)
            $incomplete=($issues.Count -gt 0 -or $recordErrors.Count -gt 0 -or $inventoryEmpty)
            if ($incomplete) {
                $result.Status='Partial'
                $result.Message='Incomplete data: baseline not saved; inspect collection errors or empty inventory.'
                Write-Warning "$site collection is partial; history baseline skipped."
            }
            else {
                $previous=Get-ChildItem -LiteralPath $dirs.Baselines -Filter "GCHHealth_${site}_*.json" -File -ErrorAction Stop |
                    Sort-Object Name -Descending | Select-Object -First 1
                $baseline=Save-GCHHealthBaseline -InputObject $health -Resilience $resilience -Directory $dirs.Baselines -ErrorAction Stop
                $result.BaselineFile=$baseline.FullName
                if ($previous) {
                    $result.PreviousBaseline=$previous.FullName
                    $result.HasComparison=$true
                    $result.Changes=@(Compare-GCHHealthBaseline -ReferencePath $previous.FullName -DifferencePath $baseline.FullName -ErrorAction Stop)
                    if ($result.Changes.Count -gt 0) {
                        $csv=Join-Path $dirs.Changes "GCHChanges_${site}_${runTime}.csv"
                        $result.Changes | Export-Csv -LiteralPath $csv -NoTypeInformation -Encoding UTF8 -ErrorAction Stop
                        $result.ChangeFile=$csv
                    }
                }
                $result.Status='Collected'
                $result.Message='Complete collection'
            }
            $result.History=@(Get-GCHHealthHistory -Site $site -Directory $dirs.Baselines -ErrorAction Stop)
        }
        catch {
            # Keep successful sites even if another site is disconnected or a collector fails.
            $result.Status='Failed'
            $result.Message=$_.Exception.Message
            Write-Warning "$site : $($result.Message)"
        }
        $results+= $result
    }
    $htmlPath=Join-Path $dirs.Reports "GCHHealth_${VIServer}_${runTime}.html"
    $export=@{ SiteResults=$results; Path=$htmlPath; PassThru=$true; ErrorAction='Stop' }
    if (-not $NoOpen) { $export.Open=$true }
    $report=Export-GCHCombinedHealthHtmlReport @export
    foreach ($item in $results) {
        [pscustomobject]@{
            Site=$item.Site; Status=$item.Status; Message=$item.Message
            HostCount=if($item.Health){@($item.Health.Hosts).Count}else{0}
            DatastoreCount=if($item.Health){@($item.Health.Datastores).Count}else{0}
            ClusterCount=if($item.Health){@($item.Health.Clusters).Count}else{0}
            ResilienceCount=@($item.Resilience | Where-Object { $_ }).Count
            FindingsCount=if($item.Health){@($item.Health.Findings).Count}else{0}
            ChangeCount=@($item.Changes | Where-Object { $_ }).Count
            ComparedToPrevious=$item.HasComparison
            BaselineFile=$item.BaselineFile; PreviousBaseline=$item.PreviousBaseline
            ChangeFile=$item.ChangeFile; HtmlReport=$report.FullName
        }
    }
}



function Invoke-GCHVMwareReport {
    <#
    .SYNOPSIS
        Collect and display the unified GCH VMware Operations Centre report.
    .DESCRIPTION
        Uses existing authenticated PowerCLI sessions; never prompts, changes
        PowerCLI configuration or attempts authentication. Collects one or both
        sites once, optionally saves per-site inventory history, and exports a
        standalone interactive HTML dashboard under History\Reports.
        Existing Invoke-GCHVMwareHealthReport remains available unchanged.
    .PARAMETER VIServer
        GCUH, ROBINA or ALL (default).
    .PARAMETER IncludeDisks
        Include VM virtual disk details in collection.
    .PARAMETER Save
        Write dated JSON to History\Data\GCUH and History\Data\ROBINA.
    .PARAMETER NoOpen
        Generate the HTML report without opening a browser.
    .PARAMETER Path
        Optional custom HTML destination.
    .PARAMETER HistoryRoot
        Central historical storage root; defaults to module's History directory.
    .PARAMETER SkipResilience
        Skip optional cluster resilience collection.
    .EXAMPLE
        Invoke-GCHVMwareReport -VIServer ALL -Save
    .EXAMPLE
        Invoke-GCHVMwareReport -VIServer GCUH -NoOpen -IncludeDisks
    .EXAMPLE
        $result = Invoke-GCHVMwareReport -VIServer ROBINA -Save -Verbose
        $result.Inventory.VMs | Out-GridView
    #>
    [CmdletBinding()]
    param(
        [ValidateSet('GCUH','ROBINA','ALL')][string]$VIServer = 'ALL',
        [switch]$IncludeDisks,
        [switch]$Save,
        [switch]$NoOpen,
        [switch]$SkipResilience,
        [string]$Path,
        [string]$HistoryRoot = $script:GCHReportRoot
    )
    $inventoryParams = @{
        VIServer=$VIServer; IncludeDisks=[bool]$IncludeDisks
        SkipResilience=[bool]$SkipResilience; Save=[bool]$Save
        HistoryRoot=$HistoryRoot; ErrorAction='Stop'
    }
    Write-Verbose "Unified VMware collection starting for $VIServer"
    $inventory = Get-GCHUnifiedInventory @inventoryParams
    if ($null -eq $inventory) { throw 'Unified collection returned no inventory object.' }
    $reportParams = @{ InputObject=$inventory; PassThru=$true; ErrorAction='Stop' }
    if ($Path) { $reportParams.Path = $Path }
    else {
        $reports = Join-Path $HistoryRoot 'Reports'
        $stamp = Get-Date -Format 'yyyyMMdd_HHmmss_fff'
        $reportParams.Path = Join-Path $reports "GCHVMwareOperations_${VIServer}_${stamp}.html"
    }
    if (-not $NoOpen) { $reportParams.Open = $true }
    $reportFile = Export-GCHVMwareDashboard @reportParams
    [pscustomobject]@{
        PSTypeName='GCH.VMware.ReportRun'
        Scope=$VIServer; CollectedAt=$inventory.CollectedAt
        HtmlReport=$reportFile.FullName
        SiteResults=@($inventory.SiteResults | Select-Object Site, Status, Message, VMCollectionComplete, HealthCollectionComplete)
        SavedFiles=@($inventory.SavedFiles | ForEach-Object { $_.FullName })
        Inventory=$inventory
    }
}







function Connect-GCHVMware {
    <#
    .SYNOPSIS
        Validates and establishes GCH vCenter connections.

    .DESCRIPTION
        Checks for existing connections to GCUH and ROBINA.

        Reuses active connections and prompts for credentials
        only when a connection is missing.

        Returns connected VIServer objects for use by
        other VMware PowerCLI functions.

    .EXAMPLE
        Connect-GCHVMware

    .EXAMPLE
        Connect-GCHVMware -Site GCUH

    .EXAMPLE
        $VIServer = Connect-GCHVMware -Site ROBINA

    .EXAMPLE
        $VIServers = Connect-GCHVMware -Site All

    .EXAMPLE
        Connect-GCHVMware -NoPrompt
    #>

    [CmdletBinding()]
    param (
        [ValidateSet('GCUH','ROBINA','All')]
        [string]$Site = 'All',

        [PSCredential]$Credential,

        [switch]$NoPrompt
    )

    $Sites = [ordered]@{
        GCUH   = 'its-vcsgchvp01.qh.health.qld.gov.au'
        ROBINA = 'its-vcsrobvp01.qh.health.qld.gov.au'
    }

    if (-not (Get-Command Connect-VIServer `
        -ErrorAction SilentlyContinue)) {

        Import-Module VMware.VimAutomation.Core `
            -ErrorAction Stop
    }

    Write-Host ''

    Write-Host `
        'GCH Infrastructure | vCenter Connections' `
        -ForegroundColor Cyan

    Write-Host ('-' * 78) -ForegroundColor DarkGray

    $SelectedSites = @($Sites.Keys)

    if ($Site -ne 'All') {
        $SelectedSites = @($Site)
    }

    $ConnectedServers = @()

    foreach ($SiteName in $SelectedSites) {

        $ServerName = $Sites[$SiteName]
        $ShortName = ($ServerName -split '\.')[0]

        # Check existing PowerCLI connections.

        $ExistingConnections = @(
        $script:GCHActiveConnections
        $global:DefaultVIServers
        $global:DefaultVIServer
)

        $Connection = $ExistingConnections |
            Where-Object {
                $null -ne $_ -and
                $_.IsConnected -and
                $_.Name -in @(
                    $ServerName,
                    $ShortName
                )
            } |
            Select-Object -First 1

        if ($Connection) {

            Write-Host (
                '{0,-12} {1,-48} {2}' -f
                $SiteName,
                $ServerName,
                'Connected'
            ) -ForegroundColor Green

            $ConnectedServers += $Connection

            continue
        }

        Write-Host (
            '{0,-12} {1,-48} {2}' -f
            $SiteName,
            $ServerName,
            'Not connected'
        ) -ForegroundColor Yellow

        if ($NoPrompt -and -not $Credential) {

            Write-Host `
                '             Connection skipped.' `
                -ForegroundColor DarkGray

            continue
        }

        # Check connectivity before prompting for credentials.

        Write-Host `
            '             Checking vCenter connectivity...' `
            -ForegroundColor Gray

        $Reachable = Test-NetConnection `
            -ComputerName $ServerName `
            -Port 443 `
            -InformationLevel Quiet `
            -WarningAction SilentlyContinue

        if (-not $Reachable) {

            Write-Warning (
                "Cannot reach $ServerName on TCP 443."
            )

            continue
        }

        try {

            $SiteCredential = $Credential

            if (-not $SiteCredential) {

                $SiteCredential = Get-Credential `
                    -Message "Enter credentials for $SiteName vCenter"
            }

            if (-not $SiteCredential) {

                Write-Warning (
                    "Credential prompt cancelled for $SiteName."
                )

                continue
            }

            Write-Host (
                "             Connecting to $SiteName..."
            ) -ForegroundColor Cyan

            $Connection = Connect-VIServer `
                -Server $ServerName `
                -Credential $SiteCredential `
                -ErrorAction Stop

            if ($Connection.IsConnected) {

                $ConnectedServers += $Connection

                Write-Host (
                    '{0,-12} {1,-48} {2}' -f
                    $SiteName,
                    $ServerName,
                    'Connected'
                ) -ForegroundColor Green
            }
        }
        catch {

            Write-Warning (
                "Connection failed for {0}: {1}" -f
                $SiteName,
                $_.Exception.Message
            )
        }
        finally {

            $SiteCredential = $null
        }
    }

    Write-Host ('-' * 78) -ForegroundColor DarkGray

    $Colour = 'Green'

    if ($ConnectedServers.Count -lt $SelectedSites.Count) {
        $Colour = 'Yellow'
    }

    Write-Host (
        'vCenters connected: {0} of {1}' -f
        $ConnectedServers.Count,
        $SelectedSites.Count
    ) -ForegroundColor $Colour

    if ($ConnectedServers.Count -eq 0) {

        Write-Warning 'No active GCH vCenter connections.'
    }

    Write-Host ''

    # Return connection objects to the calling session.

    $ConnectedServers
}






function Invoke-GCHVMPerformanceMonitor {
    <#
    .SYNOPSIS
        Executes the GCH VMware performance monitoring workflow.

    .DESCRIPTION
        Establishes or reuses vCenter connections, collects
        performance statistics, analyses resource consumption,
        detects sustained thresholds and generates an HTML report.

        No guest OS access or VMware configuration changes
        are required.

    .EXAMPLE
        Invoke-GCHVMPerformanceMonitor -Open

    .EXAMPLE
        Invoke-GCHVMPerformanceMonitor -Top 5 -Open

    .EXAMPLE
        Invoke-GCHVMPerformanceMonitor `
            -VMName 'gc-vd-emrdev02' -PassThru -Open

    .EXAMPLE
        Invoke-GCHVMPerformanceMonitor `
            -Historical -Hours 12 -Top 20 -Open

    .EXAMPLE
        Invoke-GCHVMPerformanceMonitor -NoPrompt -Open
    #>

    [CmdletBinding()]
    param (
        [object[]]$VIServer,

        [string[]]$VMName,

        [ValidateRange(0,100000)]
        [int]$Top = 20,

        [switch]$Realtime,

        [switch]$Historical,

        [ValidateRange(1,60)]
        [int]$MonitoringMinutes = 20,

        [ValidateRange(1,8760)]
        [int]$Hours = 12,

        [ValidateSet(300,1800,7200,86400)]
        [int]$IntervalSecs = 300,

        [ValidateRange(1,100)]
        [int]$BatchSize = 5,

        [ValidateRange(0.01,100000)]
        [double]$CPUThresholdGHz = 20,

        [ValidateRange(1,100)]
        [double]$CPUThresholdPercent = 75,

        [ValidateRange(1,100)]
        [double]$MemoryThresholdPercent = 85,

        [ValidateRange(1,100000000)]
        [double]$IOPSThreshold = 5000,

        [ValidateRange(1,1440)]
        [int]$SustainedMinutes = 15,

        [ValidateRange(1,1440)]
        [int]$IOPSSustainedMinutes,

        [string]$ReportPath,

        [switch]$NoPrompt,

        [switch]$Open,

        [switch]$PassThru
    )

    $ErrorActionPreference = 'Stop'

    $TotalTimer = [System.Diagnostics.Stopwatch]::StartNew()

    $ProgressId = 71
    $TotalStages = 9

    $ExplicitServer = $PSBoundParameters.ContainsKey('VIServer')

    if ($Realtime -and $Historical) {
        throw 'Specify Realtime or Historical, not both.'
    }

    if (-not $PSBoundParameters.ContainsKey(
        'IOPSSustainedMinutes'
    )) {
        $IOPSSustainedMinutes = $SustainedMinutes
    }

    $Mode = 'Real-time'

    if ($Historical) {
        $Mode = 'Historical'
    }

    $MaxSamples = [int][math]::Ceiling(
        ($MonitoringMinutes * 60) / 20
    )

    $CollectionIssues = New-Object `
        'System.Collections.Generic.List[string]'

    # =============================================
    # Internal helper functions
    # =============================================

    function Invoke-MonitorStage {

        param (
            [int]$Number,
            [string]$Description,
            [scriptblock]$Action
        )

        Write-Progress `
            -Id $ProgressId `
            -Activity 'GCH VMware Performance Monitor' `
            -Status "Step $Number of $TotalStages - $Description" `
            -PercentComplete (
                (($Number - 1) / $TotalStages) * 100
            )

        Write-Host ''

        Write-Host (
            '[{0:D2}/{1:D2}] {2}' -f
            $Number, $TotalStages, $Description
        ) -ForegroundColor Cyan

        $Timer = [System.Diagnostics.Stopwatch]::StartNew()

        try {

            & $Action

            $Timer.Stop()

            Write-Host (
                '        Completed in {0:N2} seconds' -f
                $Timer.Elapsed.TotalSeconds
            ) -ForegroundColor Green
        }
        catch {

            $Timer.Stop()

            Write-Host (
                '        Failed after {0:N2} seconds' -f
                $Timer.Elapsed.TotalSeconds
            ) -ForegroundColor Red

            throw
        }
    }

    function Get-MonitorVMKey {

        param ($VMObject)

        $Id = $VMObject.VMId `
            -replace '^VirtualMachine-', ''

        '{0}|{1}' -f $VMObject.vCenter, $Id
    }

    # =============================================
    # Report path
    # =============================================

    if ([string]::IsNullOrWhiteSpace($ReportPath)) {

        $Timestamp = Get-Date -Format 'yyyy-MM-dd_HHmmss'

        $ReportFolder = Join-Path `
            -Path $env:TEMP `
            -ChildPath 'GCH\VMware\Performance'

        $ReportPath = Join-Path `
            -Path $ReportFolder `
            -ChildPath "GCH-Performance-$Timestamp.html"
    }

    # =============================================
    # Console heading
    # =============================================

    Write-Host ''

    Write-Host `
        'GCH Infrastructure | VMware Performance Monitor' `
        -ForegroundColor Cyan

    Write-Host ('-' * 78) -ForegroundColor DarkGray

    Write-Host ('{0,-32} {1}' -f 'Mode', $Mode)

    if ($Historical) {

        Write-Host (
            '{0,-32} {1} hours' -f
            'Monitoring window', $Hours
        )

        Write-Host (
            '{0,-32} {1} seconds' -f
            'Requested interval', $IntervalSecs
        )
    }
    else {

        Write-Host (
            '{0,-32} {1} minutes' -f
            'Monitoring window', $MonitoringMinutes
        )

        Write-Host (
            '{0,-32} {1}' -f
            'Requested samples', $MaxSamples
        )
    }

    if ($VMName) {

        $Selection = $VMName -join ', '
    }
    elseif ($Top -eq 0) {

        $Selection = 'All powered-on VMs'
    }
    else {

        $Selection = "Top $Top CPU consumers per vCenter"
    }

    Write-Host ('{0,-32} {1}' -f 'Selection', $Selection)

    Write-Host (
        '{0,-32} {1} GHz' -f
        'CPU threshold', $CPUThresholdGHz
    )

    Write-Host (
        '{0,-32} {1}%' -f
        'CPU utilisation threshold', $CPUThresholdPercent
    )

    Write-Host (
        '{0,-32} {1}%' -f
        'Memory threshold', $MemoryThresholdPercent
    )

    Write-Host (
        '{0,-32} {1}' -f
        'IOPS threshold', $IOPSThreshold
    )

    Write-Host (
        '{0,-32} {1} minutes' -f
        'Sustained duration', $SustainedMinutes
    )

    Write-Host (
        '{0,-32} {1} minutes' -f
        'IOPS sustained duration', $IOPSSustainedMinutes
    )

    try {

        # =============================================
        # STAGE 1 - Connections and dependencies
        # =============================================

        $ConnectedServers = @(
            Invoke-MonitorStage `
                -Number 1 `
                -Description 'Validate vCenter connections' `
                -Action {

                $RequiredFunctions = @(
                    'Connect-GCHVMware'
                    'Get-GCHVMTopConsumers'
                    'Get-GCHVMPerformance'
                    'Get-GCHVMPerformanceSummary'
                    'Get-GCHVMCPUReady'
                    'Get-GCHVMStoragePerformance'
                    'Find-GCHVMPerformanceThreshold'
                    'Get-GCHVMPerformanceAssessment'
                    'Export-GCHVMPerformanceReport'
                )

                foreach ($Name in $RequiredFunctions) {

                    if (-not (
                        Get-Command -Name $Name `
                            -ErrorAction SilentlyContinue
                    )) {
                        throw "Required function missing: $Name"
                    }
                }

                if ($ExplicitServer) {

                    Write-Host `
                        '        Checking supplied connections...' `
                        -ForegroundColor Gray

                    $ValidServers = @(
                        $VIServer |
                            Where-Object {
                                $null -ne $_ -and
                                $_.IsConnected
                            } |
                            Sort-Object Name -Unique
                    )

                    foreach ($VC in $VIServer) {

                        if ($null -ne $VC -and
                            -not $VC.IsConnected) {

                            $Message = (
                                "Disconnected vCenter: " +
                                $VC.Name
                            )

                            [void]$CollectionIssues.Add($Message)

                            Write-Warning $Message
                        }
                    }

                    if ($ValidServers.Count -eq 0) {

                        throw (
                            'Supplied VIServer is empty or disconnected. ' +
                            'Omit VIServer to discover connections automatically.'
                        )
                    }
                }
                else {

                    Write-Host `
                        '        Checking GCH vCenter connections...' `
                        -ForegroundColor Gray

                    $ValidServers = @(
                        Connect-GCHVMware `
                            -Site All `
                            -NoPrompt:$NoPrompt |
                            Where-Object {
                                $null -ne $_ -and
                                $_.IsConnected
                            } |
                            Sort-Object Name -Unique
                    )

                    if ($ValidServers.Count -lt 2) {

                        $Message = (
                            'Not all GCH vCenters are connected. ' +
                            'Continuing with available connections.'
                        )

                        [void]$CollectionIssues.Add($Message)

                        Write-Warning $Message
                    }
                }

                if ($ValidServers.Count -eq 0) {

                    throw (
                        'No active vCenter connections. ' +
                        'Run Connect-GCHVMware first.'
                    )
                }

                foreach ($VC in $ValidServers) {

                    Write-Host (
                        "        Connected: $($VC.Name)"
                    ) -ForegroundColor Green
                }

                $ValidServers
            }
        )

        $script:GCHActiveConnections = @(
            @($script:GCHActiveConnections) +
            @($ConnectedServers) |
                Where-Object {
                    $null -ne $_ -and $_.IsConnected
                } |
                Sort-Object Name -Unique
        )

        # =============================================
        # STAGE 2 - Collect inventory
        # =============================================

        $Inventory = @(
            Invoke-MonitorStage `
                -Number 2 `
                -Description 'Collect VM inventory' `
                -Action {

                foreach ($VC in $ConnectedServers) {

                    Write-Host (
                        "        Discovering VMs: $($VC.Name)"
                    ) -ForegroundColor Gray

                    try {

                        $SiteInventory = @(
                            Get-GCHVMTopConsumers `
                                -VIServer $VC `
                                -Top 0
                        )

                        Write-Host (
                            '        Powered-on VMs: {0}' -f
                            $SiteInventory.Count
                        ) -ForegroundColor Gray

                        if ($SiteInventory.Count -eq 0) {

                            $Message = (
                                "No inventory returned: $($VC.Name)"
                            )

                            [void]$CollectionIssues.Add($Message)

                            Write-Warning $Message
                        }

                        $SiteInventory
                    }
                    catch {

                        $Message = (
                            "Inventory failed for $($VC.Name): " +
                            $_.Exception.Message
                        )

                        [void]$CollectionIssues.Add($Message)

                        Write-Warning $Message
                    }
                }
            }
        )

        if ($Inventory.Count -eq 0) {
            throw 'No VM inventory data was collected.'
        }

        # Select monitoring scope.

        $SelectedVMs = @(
            foreach ($VC in $ConnectedServers) {

                $SiteVMs = @(
                    $Inventory |
                        Where-Object vCenter -eq $VC.Name
                )

                if ($VMName) {

                    $SiteVMs |
                        Where-Object {
                            $_.VMName -in $VMName
                        }
                }
                elseif ($Top -eq 0) {

                    $SiteVMs
                }
                else {

                    $SiteVMs |
                        Where-Object {
                            $null -ne $_.CPUUsageMHz -and
                            $_.CPUUsageMHz -ge 0
                        } |
                        Sort-Object CPUUsageMHz -Descending |
                        Select-Object -First $Top
                }
            }
        )

        if ($SelectedVMs.Count -eq 0) {
            throw 'No VMs matched the requested monitoring scope.'
        }

        if ($VMName) {

            foreach ($RequestedName in $VMName) {

                if ($RequestedName -notin $SelectedVMs.VMName) {

                    $Message = (
                        "VM not found or powered off: $RequestedName"
                    )

                    [void]$CollectionIssues.Add($Message)

                    Write-Warning $Message
                }
            }
        }

        Write-Host (
            '        Total inventory: {0}' -f $Inventory.Count
        ) -ForegroundColor Gray

        Write-Host (
            '        Selected for monitoring: {0}' -f
            $SelectedVMs.Count
        ) -ForegroundColor Gray

        # =============================================
        # STAGE 3 - Performance collection
        # =============================================

        $CollectionFinish = Get-Date

        $Performance = @(
            Invoke-MonitorStage `
                -Number 3 `
                -Description 'Collect performance statistics' `
                -Action {

                foreach ($VC in $ConnectedServers) {

                    $SiteVMs = @(
                        $SelectedVMs |
                            Where-Object vCenter -eq $VC.Name
                    )

                    if ($SiteVMs.Count -eq 0) {
                        continue
                    }

                    Write-Host (
                        '        Querying {0} VMs on {1}' -f
                        $SiteVMs.Count, $VC.Name
                    ) -ForegroundColor Gray

                    $Params = @{
                        VIServer    = $VC
                        VMName      = @(
                            $SiteVMs.VMName |
                                Sort-Object -Unique
                        )
                        Category    = 'All'
                        BatchSize   = $BatchSize
                        ErrorAction = 'Stop'
                    }

                    if ($Historical) {

                        $Params.Start = (
                            $CollectionFinish.AddHours(-$Hours)
                        )

                        $Params.Finish = $CollectionFinish
                        $Params.IntervalSecs = $IntervalSecs
                    }
                    else {

                        $Params.Realtime = $true
                        $Params.MaxSamples = $MaxSamples
                    }

                    try {

                        $SitePerformance = @(
                            Get-GCHVMPerformance @Params
                        )

                        $SelectedKeys = @{}

                        foreach ($VM in $SiteVMs) {

                            $Key = Get-MonitorVMKey $VM
                            $SelectedKeys[$Key] = $true
                        }

                        $SitePerformance = @(
                            $SitePerformance |
                                Where-Object {
                                    $Key = Get-MonitorVMKey $_
                                    $SelectedKeys.ContainsKey($Key)
                                }
                        )

                        Write-Host (
                            '        Samples returned: {0:N0}' -f
                            $SitePerformance.Count
                        ) -ForegroundColor Gray

                        if ($SitePerformance.Count -eq 0) {

                            $Message = (
                                "No samples returned: $($VC.Name)"
                            )

                            [void]$CollectionIssues.Add($Message)

                            Write-Warning $Message
                        }

                        $SitePerformance
                    }
                    catch {

                        $Message = (
                            "Collection failed for $($VC.Name): " +
                            $_.Exception.Message
                        )

                        [void]$CollectionIssues.Add($Message)

                        Write-Warning $Message
                    }
                }
            }
        )

        if ($Performance.Count -eq 0) {
            throw 'No performance samples were collected.'
        }

        # Identify missing VM datasets.

        $CollectedKeys = @{}

        foreach ($Sample in $Performance) {

            $Key = Get-MonitorVMKey $Sample
            $CollectedKeys[$Key] = $true
        }

        $MissingVMs = @(
            $SelectedVMs |
                Where-Object {

                    $Key = Get-MonitorVMKey $_

                    -not $CollectedKeys.ContainsKey($Key)
                }
        )

        foreach ($VM in $MissingVMs) {

            $Message = (
                "No performance data for $($VM.VMName) " +
                "on $($VM.vCenter)"
            )

            [void]$CollectionIssues.Add($Message)

            Write-Warning $Message
        }

        # =============================================
        # STAGE 4 - Performance summaries
        # =============================================

        $Summary = @(
            Invoke-MonitorStage `
                -Number 4 `
                -Description 'Calculate performance summaries' `
                -Action {

                $Performance |
                    Get-GCHVMPerformanceSummary
            }
        )

        Write-Host (
            '        Summary records: {0:N0}' -f
            $Summary.Count
        ) -ForegroundColor Gray

        # =============================================
        # STAGE 5 - CPU Ready
        # =============================================

        $CPUReady = @(
            Invoke-MonitorStage `
                -Number 5 `
                -Description 'Calculate CPU Ready statistics' `
                -Action {

                $Performance |
                    Get-GCHVMCPUReady `
                        -VMInventory $Inventory
            }
        )

        Write-Host (
            '        CPU Ready records: {0:N0}' -f
            $CPUReady.Count
        ) -ForegroundColor Gray

        # =============================================
        # STAGE 6 - Storage analysis
        # =============================================

        $Storage = @(
            Invoke-MonitorStage `
                -Number 6 `
                -Description 'Analyse storage IOPS and latency' `
                -Action {

                $Performance |
                    Get-GCHVMStoragePerformance
            }
        )

        $ValidStorage = @(
            $Storage |
                Where-Object {
                    $null -ne $_.TotalIOPS -and
                    $_.CollectionStatus -in @(
                        'Complete',
                        'ObservedDisksComplete'
                    )
                }
        )

        Write-Host (
            '        Storage records: {0:N0}' -f
            $Storage.Count
        ) -ForegroundColor Gray

        Write-Host (
            '        Valid IOPS records: {0:N0}' -f
            $ValidStorage.Count
        ) -ForegroundColor Gray

        if ($ValidStorage.Count -eq 0) {

            Write-Warning (
                'No valid IOPS data available. ' +
                'Check monitoring coverage in the report.'
            )
        }

        # =============================================
        # STAGE 7 - Threshold assessment
        # =============================================

        $Assessment = @(
            Invoke-MonitorStage `
                -Number 7 `
                -Description 'Assess sustained thresholds' `
                -Action {

                Get-GCHVMPerformanceAssessment `
                    -Performance $Performance `
                    -StoragePerformance $Storage `
                    -CPUThresholdGHz $CPUThresholdGHz `
                    -CPUThresholdPercent $CPUThresholdPercent `
                    -MemoryThresholdPercent $MemoryThresholdPercent `
                    -IOPSThreshold $IOPSThreshold `
                    -SustainedMinutes $SustainedMinutes `
                    -IOPSSustainedMinutes $IOPSSustainedMinutes
            }
        )

        # Report missing VM datasets explicitly.

        $Rules = @(
            @{
                Metric = 'CPUUsageGHz'
                Threshold = $CPUThresholdGHz
                Unit = 'GHz'
                Duration = $SustainedMinutes
            }
            @{
                Metric = 'CPUUsagePercent'
                Threshold = $CPUThresholdPercent
                Unit = '%'
                Duration = $SustainedMinutes
            }
            @{
                Metric = 'MemoryUsagePercent'
                Threshold = $MemoryThresholdPercent
                Unit = '%'
                Duration = $SustainedMinutes
            }
            @{
                Metric = 'TotalIOPS'
                Threshold = $IOPSThreshold
                Unit = 'IOPS'
                Duration = $IOPSSustainedMinutes
            }
        )

        foreach ($VM in $MissingVMs) {

            foreach ($Rule in $Rules) {

                $Assessment += [pscustomobject]@{

                    VMName = $VM.VMName
                    VMId = $VM.VMId
                    vCenter = $VM.vCenter

                    Metric = $Rule.Metric
                    Threshold = $Rule.Threshold
                    Unit = $Rule.Unit

                    Samples = 0
                    Minimum = $null
                    Average = $null
                    Maximum = $null

                    SamplesExceeded = 0
                    SamplesExceededPercent = $null

                    FirstSample = $null
                    LastSample = $null

                    ContinuousCoverageMinutes = 0
                    RequiredDurationMinutes = $Rule.Duration

                    FindingsCount = 0
                    LongestBreachMinutes = $null

                    AssessmentStatus = 'NoData'
                    Findings = @()
                }
            }
        }

        $Findings = @(
            $Assessment |
                Where-Object AssessmentStatus -eq 'FindingsDetected' |
                ForEach-Object {
                    $_.Findings
                }
        )

        $MonitoringGaps = @(
            $Assessment |
                Where-Object {
                    $_.AssessmentStatus -in @(
                        'NoData',
                        'InsufficientData'
                    )
                }
        )

        Write-Host (
            '        Threshold findings: {0}' -f
            $Findings.Count
        ) -ForegroundColor Gray

        Write-Host (
            '        Monitoring gaps: {0}' -f
            $MonitoringGaps.Count
        ) -ForegroundColor Gray

        # =============================================
        # STAGE 8 - Generate HTML dashboard
        # =============================================

        $Report = Invoke-MonitorStage `
            -Number 8 `
            -Description 'Generate HTML dashboard' `
            -Action {

            Export-GCHVMPerformanceReport `
                -Inventory $Inventory `
                -Summary $Summary `
                -CPUReady $CPUReady `
                -StoragePerformance $Storage `
                -Assessment $Assessment `
                -Title "GCH Infrastructure | $Mode VM Performance" `
                -Path $ReportPath
        }

        # =============================================
        # STAGE 9 - Open dashboard
        # =============================================

        $BrowserOpened = $false

        if ($Open) {

            try {

                Invoke-MonitorStage `
                    -Number 9 `
                    -Description 'Open dashboard' `
                    -Action {

                    Invoke-Item -LiteralPath $Report.ReportPath

                } | Out-Null

                $BrowserOpened = $true
            }
            catch {

                Write-Warning (
                    'Report generated, but browser opening failed.'
                )
            }
        }
        else {

            Write-Host ''

            Write-Host `
                '[09/09] Browser opening skipped' `
                -ForegroundColor DarkGray
        }

        # =============================================
        # Final execution summary
        # =============================================

        $TotalTimer.Stop()

        $ExecutionStatus = 'Success'
        $StatusColour = 'Green'

        if ($CollectionIssues.Count -gt 0 -or
            $MonitoringGaps.Count -gt 0) {

            $ExecutionStatus = 'PartialCoverage'
            $StatusColour = 'Yellow'
        }

        $VMsWithFindings = @(
            $Findings |
                Group-Object vCenter, VMId
        ).Count

        Write-Host ''
        Write-Host ('-' * 78) -ForegroundColor DarkGray

        Write-Host (
            "Performance monitoring completed: $ExecutionStatus"
        ) -ForegroundColor $StatusColour

        Write-Host ''

        $ConsoleSummary = [ordered]@{
            'vCenters connected' = $ConnectedServers.Count
            'Powered-on VM inventory' = $Inventory.Count
            'VMs selected' = $SelectedVMs.Count
            'VMs collected' = $CollectedKeys.Count
            'Missing VMs' = $MissingVMs.Count
            'Performance samples' = $Performance.Count
            'VMs requiring review' = $VMsWithFindings
            'Threshold findings' = $Findings.Count
            'Monitoring gaps' = $MonitoringGaps.Count
            'Collection issues' = $CollectionIssues.Count
            'Total execution time' = (
                '{0:N2} seconds' -f
                $TotalTimer.Elapsed.TotalSeconds
            )
        }

        foreach ($Entry in $ConsoleSummary.GetEnumerator()) {

            Write-Host (
                '{0,-32} {1}' -f
                $Entry.Key, $Entry.Value
            )
        }

        if ($CollectionIssues.Count -gt 0) {

            Write-Host ''

            Write-Host 'Collection issues:' `
                -ForegroundColor Yellow

            foreach ($Issue in $CollectionIssues) {

                Write-Host "  - $Issue" `
                    -ForegroundColor Yellow
            }
        }

        Write-Host ''

        Write-Host 'Report location:' `
            -ForegroundColor Cyan

        Write-Host $Report.ReportPath `
            -ForegroundColor Gray

        Write-Host ''

        # =============================================
        # Return reusable monitoring result
        # =============================================

        $Result = [ordered]@{

            Status = $ExecutionStatus
            Mode = $Mode
            Generated = Get-Date

            vCenters = @($ConnectedServers.Name)

            InventoryVMs = $Inventory.Count
            SelectedVMs = $SelectedVMs.Count
            CollectedVMs = $CollectedKeys.Count
            MissingVMs = $MissingVMs.Count

            PerformanceSamples = $Performance.Count
            SummaryRecords = $Summary.Count
            CPUReadyRecords = $CPUReady.Count
            StorageRecords = $Storage.Count
            ValidIOPSRecords = $ValidStorage.Count

            AssessmentRecords = $Assessment.Count
            VMsWithFindings = $VMsWithFindings
            ThresholdFindings = $Findings.Count
            MonitoringGaps = $MonitoringGaps.Count

            CollectionIssueCount = $CollectionIssues.Count

            CollectionIssues = @(
                $CollectionIssues.ToArray()
            )

            ExecutionSeconds = [math]::Round(
                $TotalTimer.Elapsed.TotalSeconds,2
            )

            ReportPath = $Report.ReportPath
            BrowserOpened = $BrowserOpened
        }

        if ($PassThru) {

            $Result['Inventory'] = $Inventory
            $Result['SelectedInventory'] = $SelectedVMs
            $Result['Performance'] = $Performance
            $Result['Summary'] = $Summary
            $Result['CPUReady'] = $CPUReady
            $Result['Storage'] = $Storage
            $Result['Assessment'] = $Assessment
            $Result['Findings'] = $Findings
            $Result['MissingInventory'] = $MissingVMs
            $Result['MonitoringGapDetails'] = $MonitoringGaps
        }

        [pscustomobject]$Result
    }
    finally {

        $TotalTimer.Stop()

        Write-Progress `
            -Id $ProgressId `
            -Activity 'GCH VMware Performance Monitor' `
            -Completed
    }
}



function Export-GCHVMPerformanceReport {
    <#
    .SYNOPSIS
        Exports an interactive VMware performance dashboard.

    .DESCRIPTION
        Generates a standalone HTML report using previously
        collected VMware performance objects.

        Supports filtering, sorting, summary cards and
        monitoring coverage reporting.

        Does not query vCenter or modify virtual machines.

    .EXAMPLE
        Export-GCHVMPerformanceReport `
            -Inventory $VMInventory `
            -Summary $Summary `
            -CPUReady $CPUReady `
            -StoragePerformance $RealtimeStorage `
            -Assessment $RealtimeAssessment `
            -Path 'C:\Temp\VMwarePerformance.html' `
            -Open
    #>

    [CmdletBinding()]
    param (
        [object[]]$Inventory = @(),

        [object[]]$Summary = @(),

        [object[]]$CPUReady = @(),

        [object[]]$StoragePerformance = @(),

        [object[]]$Assessment = @(),

        [Parameter(Mandatory)]
        [string]$Path,

        [string]$Title = 'GCH Infrastructure | VMware Performance',

        [switch]$Open
    )

    # ---------------------------------------------
    # Helper: HTML encode values
    # ---------------------------------------------

    function ConvertTo-ReportText {

        param ($Value)

        if ($null -eq $Value -or
            [string]::IsNullOrWhiteSpace([string]$Value)) {

            return '-'
        }

        return [System.Net.WebUtility]::HtmlEncode(
            [string]$Value
        )
    }

    # ---------------------------------------------
    # Helper: Generate HTML tables
    # ---------------------------------------------

    function New-PerformanceTable {

        param (
            [string]$Id,
            [string]$Heading,
            [object[]]$Rows,
            [string[]]$Columns
        )

        $Builder = New-Object System.Text.StringBuilder

        $SafeHeading = ConvertTo-ReportText $Heading

        [void]$Builder.AppendLine(
            "<details class='section' id='$Id' open>"
        )

        [void]$Builder.AppendLine(
            "<summary>$SafeHeading ($($Rows.Count))</summary>"
        )

        if ($Rows.Count -eq 0) {

            [void]$Builder.AppendLine(
                "<p class='empty'>No records available.</p>"
            )

            [void]$Builder.AppendLine('</details>')

            return $Builder.ToString()
        }

        [void]$Builder.AppendLine(
            "<div class='table-wrap'><table>"
        )

        [void]$Builder.AppendLine('<thead><tr>')

        foreach ($Column in $Columns) {

            $Header = ConvertTo-ReportText $Column

            [void]$Builder.AppendLine(
                "<th onclick='sortTable(this)'>$Header</th>"
            )
        }

        [void]$Builder.AppendLine('</tr></thead><tbody>')

        foreach ($Row in $Rows) {

            $Site = ConvertTo-ReportText $Row.vCenter

            $RowClass = ''

            if ($Row.AssessmentStatus -eq 'FindingsDetected' -or
                $Row.Status -eq 'ReviewRequired') {

                $RowClass = 'finding'
            }
            elseif ($Row.AssessmentStatus -in @(
                'NoData','InsufficientData'
            )) {

                $RowClass = 'gap'
            }

            [void]$Builder.AppendLine(
                "<tr data-site='$Site' class='$RowClass'>"
            )

            foreach ($Column in $Columns) {

                $Value = $Row.$Column

                $CellClass = ''

                if ($Column -in @(
                    'AssessmentStatus',
                    'Classification',
                    'CollectionStatus',
                    'Severity',
                    'Status'
                )) {

                    switch ($Value) {
                        'Success'           { $CellClass = 'good' }
                        'Normal'            { $CellClass = 'good' }
                        'NoSustainedBreach' { $CellClass = 'good' }
                        'FindingsDetected'  { $CellClass = 'warning' }
                        'ReviewRequired'    { $CellClass = 'warning' }
                        'Elevated'          { $CellClass = 'warning' }
                        'High'              { $CellClass = 'critical' }
                        'NoData'            { $CellClass = 'unknown' }
                        'InsufficientData'  { $CellClass = 'unknown' }
                    }
                }

                $SortValue = $Value

                if ($Value -is [datetime]) {

                    $SortValue = $Value.ToString('o')
                    $Value = $Value.ToString('yyyy-MM-dd HH:mm:ss')
                }
                elseif (
                    $Value -is [double] -or
                    $Value -is [decimal] -or
                    $Value -is [single]
                ) {

                    $SortValue = $Value.ToString(
                        [cultureinfo]::InvariantCulture
                    )

                    $Value = [math]::Round($Value,2)
                }

                $SafeSort = ConvertTo-ReportText $SortValue
                $SafeValue = ConvertTo-ReportText $Value

                [void]$Builder.AppendLine(
                    "<td class='$CellClass' data-sort='$SafeSort'>$SafeValue</td>"
                )
            }

            [void]$Builder.AppendLine('</tr>')
        }

        [void]$Builder.AppendLine(
            '</tbody></table></div></details>'
        )

        return $Builder.ToString()
    }

    # ---------------------------------------------
    # Historical CPU summary
    # ---------------------------------------------

    $HistoricalCPU = @(
        $Summary |
            Where-Object {
                $_.MetricId -eq 'cpu.usagemhz.average' -and
                $_.IsAggregate
            } |
            Sort-Object AverageGHz -Descending
    )

    # ---------------------------------------------
    # Historical memory summary
    # ---------------------------------------------

    $HistoricalMemory = @(
        $Summary |
            Where-Object {
                $_.MetricId -eq 'mem.usage.average' -and
                $_.IsAggregate
            } |
            Sort-Object Average -Descending
    )

    # ---------------------------------------------
    # CPU Ready summary
    # ---------------------------------------------

    $ReadySummary = @(
        $CPUReady |
            Where-Object CollectionStatus -eq 'Success' |
            Group-Object vCenter, VMId, IntervalSecs |
            ForEach-Object {

                $Stats = $_.Group |
                    Measure-Object CPUReadyPercent `
                        -Minimum -Maximum -Average

                $Classification = 'Normal'

                if ($Stats.Average -ge 10) {
                    $Classification = 'High'
                }
                elseif ($Stats.Average -ge 5) {
                    $Classification = 'Elevated'
                }

                [pscustomobject]@{
                    VMName = $_.Group[0].VMName
                    vCenter = $_.Group[0].vCenter
                    vCPU = $_.Group[0].vCPU
                    Samples = $Stats.Count
                    IntervalSecs = $_.Group[0].IntervalSecs

                    AverageReadyPercent = [math]::Round(
                        $Stats.Average,2
                    )

                    MaximumReadyPercent = [math]::Round(
                        $Stats.Maximum,2
                    )

                    SamplesAbove5Percent = @(
                        $_.Group |
                            Where-Object CPUReadyPercent -ge 5
                    ).Count

                    SamplesAbove10Percent = @(
                        $_.Group |
                            Where-Object CPUReadyPercent -ge 10
                    ).Count

                    Classification = $Classification
                }
            } |
            Sort-Object AverageReadyPercent -Descending
    )

    # ---------------------------------------------
    # Storage summary
    # ---------------------------------------------

    $StorageSummary = @(
        $StoragePerformance |
            Group-Object vCenter, VMId, IntervalSecs |
            ForEach-Object {

                $Rows = @($_.Group)

                $Valid = @(
                    $Rows |
                        Where-Object {
                            $null -ne $_.TotalIOPS -and
                            $_.CollectionStatus -in @(
                                'Complete',
                                'ObservedDisksComplete'
                            )
                        }
                )

                $AverageIOPS = $null
                $PeakIOPS = $null

                if ($Valid.Count -gt 0) {

                    $Stats = $Valid |
                        Measure-Object TotalIOPS `
                            -Average -Maximum

                    $AverageIOPS = [math]::Round(
                        $Stats.Average,2
                    )

                    $PeakIOPS = $Stats.Maximum
                }

                $ReadLatency = @(
                    $Rows |
                        Where-Object {
                            $null -ne $_.MaxReadLatencyMs
                        }
                )

                $WriteLatency = @(
                    $Rows |
                        Where-Object {
                            $null -ne $_.MaxWriteLatencyMs
                        }
                )

                $PeakRead = $null
                $PeakWrite = $null

                if ($ReadLatency.Count -gt 0) {

                    $PeakRead = (
                        $ReadLatency |
                            Measure-Object `
                                MaxReadLatencyMs -Maximum
                    ).Maximum
                }

                if ($WriteLatency.Count -gt 0) {

                    $PeakWrite = (
                        $WriteLatency |
                            Measure-Object `
                                MaxWriteLatencyMs -Maximum
                    ).Maximum
                }

                $Ordered = @(
                    $Rows | Sort-Object Timestamp
                )

                [pscustomobject]@{
                    VMName = $Rows[0].VMName
                    vCenter = $Rows[0].vCenter
                    Samples = $Rows.Count
                    ValidIOPSSamples = $Valid.Count
                    IntervalSecs = $Rows[0].IntervalSecs

                    AverageIOPS = $AverageIOPS
                    PeakIOPS = $PeakIOPS

                    PeakReadLatencyMs = $PeakRead
                    PeakWriteLatencyMs = $PeakWrite

                    IOPSSource = (
                        $Rows.IOPSSource |
                            Sort-Object -Unique
                    ) -join ', '

                    FirstSample = $Ordered[0].Timestamp
                    LastSample = $Ordered[-1].Timestamp
                }
            } |
            Sort-Object AverageIOPS -Descending
    )

    # ---------------------------------------------
    # Threshold findings and monitoring gaps
    # ---------------------------------------------

    $Findings = @(
        $Assessment |
            Where-Object AssessmentStatus -eq 'FindingsDetected' |
            ForEach-Object {
                $_.Findings
            } |
            Sort-Object DurationMinutes -Descending
    )

    $MonitoringGaps = @(
        $Assessment |
            Where-Object {
                $_.AssessmentStatus -in @(
                    'NoData',
                    'InsufficientData'
                )
            }
    )

    $VMsWithFindings = @(
        $Findings |
            Group-Object vCenter, VMId
    ).Count

    $VMsAssessed = @(
        $Assessment |
            Group-Object vCenter, VMId
    ).Count

    $ElevatedReady = @(
        $ReadySummary |
            Where-Object AverageReadyPercent -ge 5 |
            Group-Object vCenter, VMId
    ).Count

    $StorageVMs = @(
        $StorageSummary |
            Where-Object ValidIOPSSamples -gt 0 |
            Group-Object vCenter, VMName
    ).Count

    # ---------------------------------------------
    # vCenter filter options
    # ---------------------------------------------

    $AllSites = @(
        @($Inventory) +
        @($Summary) +
        @($Assessment) +
        @($CPUReady) +
        @($StoragePerformance)
    )

    $Sites = @(
        $AllSites |
            ForEach-Object { $_.vCenter } |
            Where-Object { $_ } |
            Sort-Object -Unique
    )

    $SiteOptions = foreach ($Site in $Sites) {

        $SafeSite = ConvertTo-ReportText $Site

        "<option value='$SafeSite'>$SafeSite</option>"
    }

    $SiteOptions = $SiteOptions -join "`n"

    # ---------------------------------------------
    # Dashboard cards
    # ---------------------------------------------

    $Cards = @(
        @{
            Label = 'Powered-on VM Inventory'
            Value = $Inventory.Count
            Target = 'inventory'
            Class = 'neutral'
        }

        @{
            Label = 'VMs Assessed'
            Value = $VMsAssessed
            Target = 'assessment'
            Class = 'neutral'
        }

        @{
            Label = 'VMs Requiring Review'
            Value = $VMsWithFindings
            Target = 'findings'
            Class = 'warn'
        }

        @{
            Label = 'Threshold Findings'
            Value = $Findings.Count
            Target = 'findings'
            Class = 'warn'
        }

        @{
            Label = 'Elevated CPU Ready'
            Value = $ElevatedReady
            Target = 'ready'
            Class = 'warn'
        }

        @{
            Label = 'Storage VMs Collected'
            Value = $StorageVMs
            Target = 'storage'
            Class = 'neutral'
        }

        @{
            Label = 'Monitoring Gaps'
            Value = $MonitoringGaps.Count
            Target = 'gaps'
            Class = 'neutral'
        }
    )

    $CardHTML = foreach ($Card in $Cards) {

        @"
<button class="metric-card $($Card.Class)"
        onclick="showSection('$($Card.Target)')">
    <span class="metric-label">$($Card.Label)</span>
    <span class="metric-value">$($Card.Value)</span>
</button>
"@
    }

    $CardHTML = $CardHTML -join "`n"

    # ---------------------------------------------
    # Generate report tables
    # ---------------------------------------------

    $Tables = @()

    $Tables += New-PerformanceTable `
        -Id 'findings' `
        -Heading 'Sustained Performance Findings' `
        -Rows $Findings `
        -Columns @(
            'VMName','vCenter','Metric','Threshold',
            'AverageValue','PeakValue',
            'DurationMinutes','FirstSample','LastSample',
            'Severity','Status'
        )

    $Tables += New-PerformanceTable `
        -Id 'cpu' `
        -Heading 'Historical CPU Consumers' `
        -Rows $HistoricalCPU `
        -Columns @(
            'VMName','vCenter','AverageGHz',
            'MaximumGHz','P95GHz','Samples',
            'IntervalSecs','FirstSample','LastSample'
        )

    $Tables += New-PerformanceTable `
        -Id 'memory' `
        -Heading 'Historical Memory Performance' `
        -Rows $HistoricalMemory `
        -Columns @(
            'VMName','vCenter','Minimum','Average',
            'Maximum','P95','Unit','Samples',
            'IntervalSecs','FirstSample','LastSample'
        )

    $Tables += New-PerformanceTable `
        -Id 'ready' `
        -Heading 'CPU Scheduling Contention' `
        -Rows $ReadySummary `
        -Columns @(
            'VMName','vCenter','vCPU','Samples',
            'IntervalSecs','AverageReadyPercent',
            'MaximumReadyPercent','SamplesAbove5Percent',
            'SamplesAbove10Percent','Classification'
        )

    $Tables += New-PerformanceTable `
        -Id 'storage' `
        -Heading 'Storage IOPS and Latency' `
        -Rows $StorageSummary `
        -Columns @(
            'VMName','vCenter','AverageIOPS',
            'PeakIOPS','PeakReadLatencyMs',
            'PeakWriteLatencyMs','Samples',
            'ValidIOPSSamples','IntervalSecs',
            'IOPSSource','FirstSample','LastSample'
        )

    $Tables += New-PerformanceTable `
        -Id 'assessment' `
        -Heading 'Performance Assessment' `
        -Rows $Assessment `
        -Columns @(
            'VMName','vCenter','Metric','Unit',
            'Threshold','Samples','Average','Maximum',
            'SamplesExceeded','ContinuousCoverageMinutes',
            'RequiredDurationMinutes','FindingsCount',
            'AssessmentStatus'
        )

    $Tables += New-PerformanceTable `
        -Id 'gaps' `
        -Heading 'Monitoring Coverage and Missing Data' `
        -Rows $MonitoringGaps `
        -Columns @(
            'VMName','vCenter','Metric','Samples',
            'ContinuousCoverageMinutes',
            'RequiredDurationMinutes','AssessmentStatus'
        )

    $Tables += New-PerformanceTable `
        -Id 'inventory' `
        -Heading 'Current VM Resource Inventory' `
        -Rows $Inventory `
        -Columns @(
            'VMName','vCenter','Cluster','VMHost',
            'vCPU','MemoryGB','CPUUsageGHz',
            'GuestMemoryMB','HostMemoryMB',
            'MemoryActivePercent','BalloonedMB',
            'SwappedMB','CollectionTime','CollectionStatus'
        )

    $TableHTML = $Tables -join "`n"

    # ---------------------------------------------
    # CSS
    # ---------------------------------------------

    $CSS = @'
* { box-sizing: border-box; }

body {
    margin: 0;
    background: #eef2f6;
    color: #223142;
    font-family: "Segoe UI", Arial, sans-serif;
    font-size: 13px;
}

header {
    background: #17354b;
    color: white;
    padding: 25px 32px;
}

header h1 {
    font-size: 25px;
    font-weight: 500;
    margin: 0 0 8px 0;
}

header p {
    margin: 0;
    color: #b8d1e3;
}

.container {
    max-width: 1900px;
    margin: auto;
    padding: 24px;
}

.cards {
    display: grid;
    grid-template-columns: repeat(auto-fit,minmax(185px,1fr));
    gap: 14px;
    margin-bottom: 22px;
}

.metric-card {
    text-align: left;
    background: white;
    border: 1px solid #dbe3ec;
    border-left: 4px solid #487ea5;
    border-radius: 7px;
    padding: 18px;
    cursor: pointer;
    box-shadow: 0 2px 4px #00000008;
}

.metric-card:hover {
    background: #f6faff;
    border-color: #487ea5;
}

.metric-card.warn {
    border-left-color: #d99b32;
}

.metric-label {
    display: block;
    color: #536577;
    font-size: 12px;
    margin-bottom: 10px;
}

.metric-value {
    display: block;
    font-size: 30px;
    color: #17354b;
    font-weight: 600;
}

.toolbar {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 10px;
    padding: 15px;
    background: white;
    border: 1px solid #dbe3ec;
    border-radius: 6px;
    margin-bottom: 20px;
}

input, select, .toolbar button {
    border: 1px solid #cbd5e1;
    border-radius: 4px;
    padding: 9px 12px;
    font: inherit;
    background: white;
}

input {
    min-width: 250px;
    flex: 1;
}

.toolbar button {
    cursor: pointer;
}

.toolbar button:hover {
    background: #e8f0f7;
}

.section {
    background: white;
    border: 1px solid #dbe3ec;
    border-radius: 6px;
    margin-bottom: 18px;
    overflow: hidden;
    scroll-margin-top: 15px;
}

summary {
    background: #e2eaf2;
    color: #17354b;
    font-size: 15px;
    font-weight: 600;
    padding: 15px;
    cursor: pointer;
}

.table-wrap {
    overflow-x: auto;
    max-height: 600px;
}

table {
    width: 100%;
    border-collapse: collapse;
    white-space: nowrap;
}

th {
    position: sticky;
    top: 0;
    background: #34546c;
    color: white;
    font-weight: 500;
    padding: 10px 12px;
    text-align: left;
    cursor: pointer;
    user-select: none;
}

th:hover {
    background: #487ea5;
}

td {
    border-bottom: 1px solid #e7edf3;
    padding: 9px 12px;
}

tbody tr:nth-child(even) {
    background: #f7f9fc;
}

tbody tr:hover {
    background: #e8f1fa;
}

tbody tr.finding {
    background: #fff8e9;
}

.good {
    color: #247345;
    font-weight: 600;
}

.warning {
    color: #a46c10;
    font-weight: 600;
}

.critical {
    color: #b42318;
    font-weight: 600;
}

.unknown {
    color: #687585;
}

.empty, .note {
    color: #64748b;
    padding: 15px;
}

.note {
    background: white;
    border: 1px solid #dbe3ec;
    border-radius: 6px;
    line-height: 1.6;
    margin-bottom: 20px;
}

footer {
    text-align: center;
    color: #64748b;
    padding: 20px;
}

@media print {
    .toolbar { display: none; }
    .table-wrap { max-height: none; }
}
'@

    # ---------------------------------------------
    # JavaScript - offline sorting and filtering
    # ---------------------------------------------

    $JavaScript = @'
function filterTables() {

    var search = document.getElementById(
        "search"
    ).value.toLowerCase();

    var site = document.getElementById(
        "siteFilter"
    ).value;

    document.querySelectorAll("tbody tr").forEach(function(row) {

        var matchesSearch =
            row.textContent.toLowerCase().indexOf(search) !== -1;

        var matchesSite =
            site === "" || row.dataset.site === site;

        row.style.display =
            matchesSearch && matchesSite ? "" : "none";
    });
}

function sortTable(header) {

    var table = header.closest("table");
    var body = table.tBodies[0];
    var index = header.cellIndex;

    var direction =
        header.dataset.direction === "asc" ? "desc" : "asc";

    table.querySelectorAll("th").forEach(function(th) {
        th.dataset.direction = "";
        th.textContent = th.textContent.replace(/[ ↑↓]+$/, "");
    });

    header.dataset.direction = direction;

    var rows = Array.from(body.rows);

    rows.sort(function(a,b) {

        var x = a.cells[index].dataset.sort;
        var y = b.cells[index].dataset.sort;

        if (x === "-" && y === "-") return 0;
        if (x === "-") return 1;
        if (y === "-") return -1;

        var nx = Number(x);
        var ny = Number(y);

        var result;

        if (x !== "" && y !== "" &&
            !isNaN(nx) && !isNaN(ny)) {

            result = nx - ny;
        }
        else {
            result = x.localeCompare(y,undefined,{
                numeric:true,
                sensitivity:"base"
            });
        }

        return direction === "asc" ? result : -result;
    });

    rows.forEach(function(row) {
        body.appendChild(row);
    });

    header.textContent += direction === "asc" ? " ↑" : " ↓";
}

function showSection(id) {

    var section = document.getElementById(id);

    if (section) {
        section.open = true;
        section.scrollIntoView({
            behavior:"smooth",
            block:"start"
        });
    }
}

function setSections(state) {

    document.querySelectorAll("details").forEach(
        function(section) {
            section.open = state;
        }
    );
}

function resetFilters() {

    document.getElementById("search").value = "";
    document.getElementById("siteFilter").value = "";

    filterTables();
}
'@

    # ---------------------------------------------
    # Assemble final HTML
    # ---------------------------------------------

    $SafeTitle = ConvertTo-ReportText $Title

    $Generated = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'

    $HTML = @"
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>$SafeTitle</title>
<style>
$CSS
</style>
</head>

<body>

<header>
    <h1>$SafeTitle</h1>
    <p>Infrastructure Automation | Generated $Generated</p>
</header>

<div class="container">

    <div class="cards">
        $CardHTML
    </div>

    <div class="toolbar">

        <input id="search"
               type="search"
               placeholder="Search VMs, clusters, metrics..."
               oninput="filterTables()">

        <select id="siteFilter" onchange="filterTables()">
            <option value="">All vCenters</option>
            $SiteOptions
        </select>

        <button onclick="resetFilters()">Reset filters</button>
        <button onclick="setSections(true)">Expand all</button>
        <button onclick="setSections(false)">Collapse all</button>

    </div>

    <div class="note">
        Read-only performance assessment.
        Findings identify workloads requiring review,
        not confirmed infrastructure faults.
        Inventory, historical and real-time datasets may
        cover different periods or VM populations.
        Missing data is not evidence of healthy performance.
        Summary cards represent the complete supplied dataset
        and do not change when table filters are applied.
    </div>

    $TableHTML

</div>

<footer>
    GCH Infrastructure Automation |
    VMware Performance Monitoring v1.0
</footer>

<script>
$JavaScript
</script>

</body>
</html>
"@

    # ---------------------------------------------
    # Save report and optionally open browser
    # ---------------------------------------------

    $FullPath = $ExecutionContext.SessionState.Path.
        GetUnresolvedProviderPathFromPSPath($Path)

    $Directory = Split-Path -Path $FullPath -Parent

    if (-not (Test-Path -LiteralPath $Directory)) {

        New-Item -Path $Directory `
            -ItemType Directory `
            -Force `
            -ErrorAction Stop |
            Out-Null
    }

    $HTML |
        Set-Content -LiteralPath $FullPath `
            -Encoding UTF8 `
            -ErrorAction Stop

    Write-Verbose "Report saved to $FullPath"

    if ($Open) {
        Invoke-Item -LiteralPath $FullPath
    }

    [pscustomobject]@{
        ReportPath       = $FullPath
        Generated        = $Generated
        InventoryVMs     = $Inventory.Count
        AssessedVMs      = $VMsAssessed
        VMsWithFindings  = $VMsWithFindings
        ThresholdFindings = $Findings.Count
        StorageVMs       = $StorageVMs
        MonitoringGaps   = $MonitoringGaps.Count
        ReportStatus     = 'Success'
    }
}






function Get-GCHVMPerformanceAssessment {
    <#
    .SYNOPSIS
        Assesses VMware performance and monitoring coverage.

    .DESCRIPTION
        Evaluates CPU, memory and storage performance
        using previously collected performance objects.

        Distinguishes sustained threshold breaches from
        insufficient or unavailable performance data.

        Does not query vCenter or make configuration changes.

    .EXAMPLE
        Get-GCHVMPerformanceAssessment `
            -Performance $Performance `
            -StoragePerformance $StorageResults

    .EXAMPLE
        Get-GCHVMPerformanceAssessment `
            -Performance $RealtimePerformance `
            -StoragePerformance $RealtimeStorage `
            -SustainedMinutes 15
    #>

    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [object[]]$Performance,

        [object[]]$StoragePerformance = @(),

        [ValidateRange(0.01,100000)]
        [double]$CPUThresholdGHz = 20,

        [ValidateRange(1,100)]
        [double]$CPUThresholdPercent = 75,

        [ValidateRange(1,100)]
        [double]$MemoryThresholdPercent = 85,

        [ValidateRange(1,100000000)]
        [double]$IOPSThreshold = 5000,

        [ValidateRange(1,1440)]
        [int]$SustainedMinutes = 15,

        [ValidateRange(1,1440)]
        [int]$IOPSSustainedMinutes
    )

    if (-not $PSBoundParameters.ContainsKey(
        'IOPSSustainedMinutes'
    )) {
        $IOPSSustainedMinutes = $SustainedMinutes
    }

    $Rules = @(
        @{
            Metric    = 'CPUUsageGHz'
            MetricId  = 'cpu.usagemhz.average'
            Threshold = $CPUThresholdGHz
            Divisor   = 1000
            Unit      = 'GHz'
            Duration  = $SustainedMinutes
        }

        @{
            Metric    = 'CPUUsagePercent'
            MetricId  = 'cpu.usage.average'
            Threshold = $CPUThresholdPercent
            Divisor   = 1
            Unit      = '%'
            Duration  = $SustainedMinutes
        }

        @{
            Metric    = 'MemoryUsagePercent'
            MetricId  = 'mem.usage.average'
            Threshold = $MemoryThresholdPercent
            Divisor   = 1
            Unit      = '%'
            Duration  = $SustainedMinutes
        }

        @{
            Metric    = 'TotalIOPS'
            MetricId  = $null
            Threshold = $IOPSThreshold
            Divisor   = 1
            Unit      = 'IOPS'
            Duration  = $IOPSSustainedMinutes
        }
    )

    $AllRows = @($Performance) + @($StoragePerformance)

    $VMGroups = $AllRows |
        Group-Object -Property vCenter, VMId

    foreach ($VMGroup in $VMGroups) {

        $First = $VMGroup.Group[0]

        Write-Verbose "Assessing $($First.VMName)"

        foreach ($Rule in $Rules) {

            $Samples = @()
            $Values = @()
            $Findings = @()

            $Average = $null
            $Maximum = $null
            $Minimum = $null
            $Exceeded = 0
            $CoverageMinutes = 0
            $Status = 'NoData'
            $LongestBreach = $null
            $FirstSample = $null
            $LastSample = $null

            # Select the appropriate performance samples.

            if ($Rule.Metric -eq 'TotalIOPS') {

                $Samples = @(
                    $VMGroup.Group |
                        Where-Object {
                            $null -ne $_.TotalIOPS -and
                            $_.TotalIOPS -ge 0 -and
                            $_.CollectionStatus -in @(
                                'Complete',
                                'ObservedDisksComplete'
                            )
                        }
                )
            }
            else {

                $Samples = @(
                    $VMGroup.Group |
                        Where-Object {
                            $_.MetricId -eq $Rule.MetricId -and
                            $_.IsAggregate -and
                            $null -ne $_.Value -and
                            $_.Value -ge 0
                        }
                )
            }

            # Remove invalid and duplicate samples.

            $Samples = @(
                $Samples |
                    Where-Object {
                        $_.IntervalSecs -gt 0 -and
                        $null -ne $_.TimestampUtc
                    } |
                    Sort-Object IntervalSecs,
                                TimestampUtc -Unique
            )

            if ($Samples.Count -gt 0) {

                $OrderedSamples = @(
                    $Samples | Sort-Object TimestampUtc
                )

                $FirstSample = $OrderedSamples[0].Timestamp
                $LastSample = $OrderedSamples[-1].Timestamp

                # Convert values into reporting units.

                if ($Rule.Metric -eq 'TotalIOPS') {

                    $Values = @(
                        $Samples.TotalIOPS
                    )
                }
                else {

                    $Values = @(
                        $Samples.Value |
                            ForEach-Object {
                                $_ / $Rule.Divisor
                            }
                    )
                }

                # Calculate basic statistics.

                $Stats = $Values |
                    Measure-Object `
                        -Minimum `
                        -Maximum `
                        -Average

                $Minimum = [math]::Round(
                    $Stats.Minimum,2
                )

                $Average = [math]::Round(
                    $Stats.Average,2
                )

                $Maximum = [math]::Round(
                    $Stats.Maximum,2
                )

                $Exceeded = @(
                    $Values |
                        Where-Object {
                            $_ -ge $Rule.Threshold
                        }
                ).Count

                # Calculate the longest continuous
                # monitoring period.

                $IntervalGroups = $Samples |
                    Group-Object IntervalSecs

                foreach ($IntervalGroup in $IntervalGroups) {

                    $Previous = $null
                    $RunSeconds = 0

                    $Ordered = $IntervalGroup.Group |
                        Sort-Object TimestampUtc

                    foreach ($Sample in $Ordered) {

                        $Gap = $true

                        if ($Previous) {

                            $Seconds = (
                                $Sample.TimestampUtc -
                                $Previous.TimestampUtc
                            ).TotalSeconds

                            $Gap = [math]::Abs(
                                $Seconds -
                                $Sample.IntervalSecs
                            ) -gt 2
                        }

                        if ($Gap) {
                            $RunSeconds = 0
                        }

                        $RunSeconds += $Sample.IntervalSecs

                        $CoverageMinutes = [math]::Max(
                            $CoverageMinutes,
                            ($RunSeconds / 60)
                        )

                        $Previous = $Sample
                    }
                }

                # Run the existing detection function.

                $Findings = @(
                    $Samples |
                        Find-GCHVMPerformanceThreshold `
                            -Metric $Rule.Metric `
                            -Threshold $Rule.Threshold `
                            -SustainedMinutes $Rule.Duration
                )

                # Determine assessment status.

                $Status = 'NoSustainedBreach'

                if ($CoverageMinutes -lt $Rule.Duration) {

                    $Status = 'InsufficientData'
                }

                if ($Findings.Count -gt 0) {

                    $Status = 'FindingsDetected'

                    $LongestBreach = (
                        $Findings |
                            Measure-Object `
                                DurationMinutes -Maximum
                    ).Maximum
                }
            }

            $ExceededPercent = $null

            if ($Samples.Count -gt 0) {

                $ExceededPercent = [math]::Round(
                    ($Exceeded / $Samples.Count) * 100,
                    2
                )
            }

            [pscustomobject]@{

                VMName = $First.VMName
                VMId = $First.VMId
                vCenter = $First.vCenter

                Metric = $Rule.Metric
                Unit = $Rule.Unit
                Threshold = $Rule.Threshold

                Samples = $Samples.Count

                Minimum = $Minimum
                Average = $Average
                Maximum = $Maximum

                SamplesExceeded = $Exceeded
                SamplesExceededPercent = $ExceededPercent

                FirstSample = $FirstSample
                LastSample = $LastSample

                ContinuousCoverageMinutes = [math]::Round(
                    $CoverageMinutes,2
                )

                RequiredDurationMinutes = $Rule.Duration

                FindingsCount = $Findings.Count
                LongestBreachMinutes = $LongestBreach

                AssessmentStatus = $Status

                Findings = $Findings
            }
        }
    }
}




function Get-GCHVMCPUReady {
    <#
    .SYNOPSIS
        Calculates normalised VMware CPU Ready percentages.

    .DESCRIPTION
        Combines collected performance statistics with
        current VM inventory information.

        Returns estimated average CPU Ready per vCPU.
        Does not query vCenter.

    .EXAMPLE
        $Performance |
            Get-GCHVMCPUReady -VMInventory $VMInventory
    #>

    [CmdletBinding()]
    param (
        [Parameter(Mandatory, ValueFromPipeline)]
        [object[]]$InputObject,

        [Parameter(Mandatory)]
        [object[]]$VMInventory
    )

    begin {

        $InventoryMap = @{}

        foreach ($VM in $VMInventory) {

            # Normalise the VM identifier because Get-View
            # and Get-VM return slightly different formats.

            $Id = $VM.VMId -replace '^VirtualMachine-', ''

            $Key = '{0}|{1}' -f $VM.vCenter, $Id

            $InventoryMap[$Key] = $VM
        }
    }

    process {

        foreach ($Item in $InputObject) {

            if ($Item.MetricId -ne 'cpu.ready.summation' `
                -or -not $Item.IsAggregate) {
                continue
            }

            $Id = $Item.VMId -replace '^VirtualMachine-', ''

            $Key = '{0}|{1}' -f $Item.vCenter, $Id

            $VM = $InventoryMap[$Key]

            $ReadyPercent = $null
            $AggregateReadyPercent = $null
            $NumCPU = $null
            $Status = 'MissingInventory'
            $Classification = 'Unknown'

            if ($VM) {

                $NumCPU = $VM.vCPU

                $Status = 'InvalidSample'

                if ($NumCPU -gt 0 -and
                    $Item.IntervalSecs -gt 0 -and
                    $null -ne $Item.Value -and
                    $Item.Value -ge 0) {

                    $AggregateReadyPercent = (
                        $Item.Value /
                        ($Item.IntervalSecs * 1000)
                    ) * 100

                    $ReadyPercent = (
                        $AggregateReadyPercent / $NumCPU
                    )

                    $Status = 'Success'

                    $Classification = 'Normal'

                    if ($ReadyPercent -ge 10) {
                        $Classification = 'High'
                    }
                    elseif ($ReadyPercent -ge 5) {
                        $Classification = 'Elevated'
                    }
                }
            }

            [pscustomobject]@{

                VMName       = $Item.VMName
                VMId         = $Item.VMId
                vCenter      = $Item.vCenter

                Timestamp    = $Item.Timestamp
                TimestampUtc = $Item.TimestampUtc
                IntervalSecs = $Item.IntervalSecs

                vCPU         = $NumCPU
                CPUReadyMs   = $Item.Value

                AggregateReadyPercent = $AggregateReadyPercent
                CPUReadyPercent       = $ReadyPercent

                Classification   = $Classification
                CollectionStatus = $Status
            }
        }
    }
}





function Find-GCHVMPerformanceThreshold {
    <#
    .SYNOPSIS
        Detects sustained VMware performance thresholds.

    .DESCRIPTION
        Analyses consecutive performance samples.
        Missing samples break the detection sequence.

        Accepts raw VMware performance objects or
        processed VM storage performance objects.

        Does not query vCenter or perform remediation.

    .EXAMPLE
        $Performance |
            Find-GCHVMPerformanceThreshold `
                -Metric CPUUsageGHz -Threshold 20
    #>

    [CmdletBinding()]
    param (
        [Parameter(Mandatory, ValueFromPipeline)]
        [object[]]$InputObject,

        [ValidateSet(
            'CPUUsageGHz',
            'CPUUsagePercent',
            'MemoryUsagePercent',
            'TotalIOPS'
        )]
        [string]$Metric = 'CPUUsageGHz',

        [Parameter(Mandatory)]
        [ValidateRange(0.01,100000000)]
        [double]$Threshold,

        [ValidateRange(1,1440)]
        [int]$SustainedMinutes = 15
    )

    begin {
        $Data = New-Object System.Collections.ArrayList

        $MetricMap = @{
            CPUUsageGHz       = 'cpu.usagemhz.average'
            CPUUsagePercent   = 'cpu.usage.average'
            MemoryUsagePercent = 'mem.usage.average'
        }

        $CreateFinding = {

            param ($Sequence)

            if ($Sequence.Count -eq 0) {
                return
            }

            $First = $Sequence[0]
            $Last = $Sequence[-1]

            $Duration = (
                $Sequence.Count * $First.IntervalSecs
            ) / 60

            if ($Duration -lt $SustainedMinutes) {
                return
            }

            $Stats = $Sequence |
                Measure-Object Value `
                    -Minimum -Maximum -Average

            [pscustomobject]@{
                VMName             = $First.VMName
                VMId               = $First.VMId
                vCenter            = $First.vCenter

                DetectionMethod    = 'SustainedThreshold'
                Metric             = $Metric
                Threshold          = $Threshold

                AverageValue       = [math]::Round(
                    $Stats.Average, 2
                )

                PeakValue          = [math]::Round(
                    $Stats.Maximum, 2
                )

                MinimumValue       = [math]::Round(
                    $Stats.Minimum, 2
                )

                FirstSample        = $First.Timestamp
                LastSample         = $Last.Timestamp

                ConsecutiveSamples = $Sequence.Count
                IntervalSecs       = $First.IntervalSecs
                DurationMinutes    = $Duration

                Severity           = 'Warning'
                Status             = 'ReviewRequired'
            }
        }
    }

    process {

        foreach ($Item in $InputObject) {

            $Value = $null

            if ($Metric -eq 'TotalIOPS') {

                if ($Item.CollectionStatus -in @(
                    'Complete','ObservedDisksComplete'
                )) {
                    $Value = $Item.TotalIOPS
                }
            }
            else {

                if ($Item.MetricId -ne $MetricMap[$Metric] `
                    -or -not $Item.IsAggregate) {
                    continue
                }

                $Value = $Item.Value

                if ($Metric -eq 'CPUUsageGHz' `
                    -and $null -ne $Value) {

                    $Value = $Value / 1000
                }
            }

            if ($null -eq $Value -or
                $Value -lt 0 -or
                $Item.IntervalSecs -le 0) {

                continue
            }

            [void]$Data.Add(
                [pscustomobject]@{
                    VMName       = $Item.VMName
                    VMId         = $Item.VMId
                    vCenter      = $Item.vCenter
                    Timestamp    = $Item.Timestamp
                    TimestampUtc = $Item.TimestampUtc
                    IntervalSecs = $Item.IntervalSecs
                    Value        = $Value
                }
            )
        }
    }

    end {

        $Groups = $Data |
            Group-Object vCenter, VMId, IntervalSecs

        foreach ($Group in $Groups) {

            $Ordered = @(
                $Group.Group |
                    Sort-Object TimestampUtc -Unique
            )

            $Sequence = New-Object `
                System.Collections.ArrayList

            $Previous = $null

            foreach ($Sample in $Ordered) {

                $HasGap = $false

                if ($Previous) {

                    $GapSeconds = (
                        $Sample.TimestampUtc -
                        $Previous.TimestampUtc
                    ).TotalSeconds

                    # Allow small timestamp variations,
                    # but break on missing samples.

                    if ([math]::Abs(
                        $GapSeconds -
                        $Sample.IntervalSecs
                    ) -gt 2) {

                        $HasGap = $true
                    }
                }

                if ($HasGap -or
                    $Sample.Value -lt $Threshold) {

                    & $CreateFinding $Sequence
                    $Sequence.Clear()
                }

                if ($Sample.Value -ge $Threshold) {
                    [void]$Sequence.Add($Sample)
                }

                $Previous = $Sample
            }

            # Include a breach still continuing
            # at the end of the collection.

            & $CreateFinding $Sequence
        }
    }
}





function Get-GCHVMStoragePerformance {
    <#
    .SYNOPSIS
        Calculates VM-level storage performance.

    .DESCRIPTION
        Processes existing VMware performance samples.
        Prefers aggregate disk IOPS counters and falls
        back to individual virtual disk statistics.

        Does not query vCenter.

    .EXAMPLE
        $Performance | Get-GCHVMStoragePerformance
    #>

    [CmdletBinding()]
    param (
        [Parameter(Mandatory, ValueFromPipeline)]
        [object[]]$InputObject
    )

    begin {
        $Data = New-Object System.Collections.ArrayList
    }

    process {
        foreach ($Item in $InputObject) {

            if ($Item.MetricId -match '^(disk|virtualDisk)\.' `
                -and $null -ne $Item.Value `
                -and $Item.Value -ge 0) {

                [void]$Data.Add($Item)
            }
        }
    }

    end {

        $Groups = $Data | Group-Object -Property `
            vCenter, VMId, IntervalSecs, TimestampUtc

        foreach ($Group in $Groups) {

            $First = $Group.Group[0]
            $Rows = $Group.Group

            $ReadIOPS = $null
            $WriteIOPS = $null
            $TotalIOPS = $null
            $ReadLatency = $null
            $WriteLatency = $null
            $ThroughputKBps = $null
            $Source = 'Unavailable'
            $Status = 'Missing'

            # Prefer aggregate VM IOPS.

            $AggregateRead = $Rows |
                Where-Object {
                    $_.MetricId -eq
                        'disk.numberReadAveraged.average' `
                    -and $_.IsAggregate
                } | Select-Object -First 1

            $AggregateWrite = $Rows |
                Where-Object {
                    $_.MetricId -eq
                        'disk.numberWriteAveraged.average' `
                    -and $_.IsAggregate
                } | Select-Object -First 1

            if ($AggregateRead -and $AggregateWrite) {

                $ReadIOPS = $AggregateRead.Value
                $WriteIOPS = $AggregateWrite.Value
                $Source = 'Aggregate'
                $Status = 'Complete'
            }
            else {

                # Fall back to individual virtual disks.

                $DiskReads = @(
                    $Rows | Where-Object {
                        $_.MetricId -eq
                            'virtualDisk.numberReadAveraged.average' `
                        -and -not $_.IsAggregate
                    } | Sort-Object Instance -Unique
                )

                $DiskWrites = @(
                    $Rows | Where-Object {
                        $_.MetricId -eq
                            'virtualDisk.numberWriteAveraged.average' `
                        -and -not $_.IsAggregate
                    } | Sort-Object Instance -Unique
                )

                if ($DiskReads.Count -gt 0) {
                    $ReadIOPS = (
                        $DiskReads |
                        Measure-Object Value -Sum
                    ).Sum
                }

                if ($DiskWrites.Count -gt 0) {
                    $WriteIOPS = (
                        $DiskWrites |
                        Measure-Object Value -Sum
                    ).Sum
                }

                if ($DiskReads.Count -gt 0 -or
                    $DiskWrites.Count -gt 0) {

                    $Source = 'VirtualDisk'
                    $Status = 'Partial'
                }

                $ReadInstances = @(
                    $DiskReads.Instance | Sort-Object
                )

                $WriteInstances = @(
                    $DiskWrites.Instance | Sort-Object
                )

                if ($ReadInstances.Count -gt 0 -and
                    $WriteInstances.Count -gt 0) {

                    $Difference = @(
                        Compare-Object `
                            $ReadInstances $WriteInstances
                    )

                    if ($Difference.Count -eq 0) {
                        $Status = 'ObservedDisksComplete'
                    }
                }
            }

            if ($Status -in @(
                'Complete','ObservedDisksComplete'
            )) {
                $TotalIOPS = $ReadIOPS + $WriteIOPS
            }

            # Maximum average latency across observed disks.

            $ReadLatencyRows = @(
                $Rows | Where-Object {
                    $_.MetricId -eq
                        'virtualDisk.totalReadLatency.average'
                }
            )

            $WriteLatencyRows = @(
                $Rows | Where-Object {
                    $_.MetricId -eq
                        'virtualDisk.totalWriteLatency.average'
                }
            )

            if ($ReadLatencyRows.Count -gt 0) {
                $ReadLatency = (
                    $ReadLatencyRows |
                    Measure-Object Value -Maximum
                ).Maximum
            }

            if ($WriteLatencyRows.Count -gt 0) {
                $WriteLatency = (
                    $WriteLatencyRows |
                    Measure-Object Value -Maximum
                ).Maximum
            }

            $Throughput = $Rows |
                Where-Object {
                    $_.MetricId -eq 'disk.usage.average' `
                    -and $_.IsAggregate
                } | Select-Object -First 1

            if ($Throughput) {
                $ThroughputKBps = $Throughput.Value
            }

            [pscustomobject]@{
                VMName            = $First.VMName
                VMId              = $First.VMId
                vCenter           = $First.vCenter
                Timestamp         = $First.Timestamp
                TimestampUtc      = $First.TimestampUtc
                IntervalSecs      = $First.IntervalSecs

                ReadIOPS          = $ReadIOPS
                WriteIOPS         = $WriteIOPS
                TotalIOPS         = $TotalIOPS
                MaxReadLatencyMs  = $ReadLatency
                MaxWriteLatencyMs = $WriteLatency
                ThroughputKBps    = $ThroughputKBps

                IOPSSource        = $Source
                CollectionStatus  = $Status
            }
        }
    }
}






function Get-GCHVMPerformanceSummary {
    <#
    .SYNOPSIS
        Summarises collected VMware performance statistics.

    .DESCRIPTION
        Calculates minimum, average, maximum and P95
        for each VM, metric, instance and interval.

        Does not query vCenter.

    .EXAMPLE
        $Performance |
            Get-GCHVMPerformanceSummary |
            Out-GridView
    #>

    [CmdletBinding()]
    param (
        [Parameter(
            Mandatory,
            ValueFromPipeline
        )]
        [object[]]$InputObject
    )

    begin {
        $Data = New-Object System.Collections.ArrayList
    }

    process {
        foreach ($Item in $InputObject) {
            if ($null -ne $Item.Value) {
                [void]$Data.Add($Item)
            }
        }
    }

    end {

        $Groups = $Data |
            Group-Object -Property `
                vCenter,
                VMId,
                MetricId,
                Instance,
                IntervalSecs

        foreach ($Group in $Groups) {

            $First = $Group.Group[0]

            $Values = @(
                $Group.Group.Value |
                Sort-Object
            )

            if ($Values.Count -eq 0) {
                continue
            }

            $Stats = $Values |
                Measure-Object `
                    -Minimum `
                    -Maximum `
                    -Average

            $P95Index = [int](
                [math]::Ceiling(
                    $Values.Count * 0.95
                ) - 1
            )

            $P95 = $Values[$P95Index]

            $OrderedSamples = @(
                $Group.Group |
                    Sort-Object Timestamp
            )

            $AverageGHz = $null
            $MaximumGHz = $null
            $P95GHz = $null

            if ($First.MetricId -eq
                'cpu.usagemhz.average') {

                $AverageGHz = [math]::Round(
                    $Stats.Average / 1000, 2
                )

                $MaximumGHz = [math]::Round(
                    $Stats.Maximum / 1000, 2
                )

                $P95GHz = [math]::Round(
                    $P95 / 1000, 2
                )
            }

            [pscustomobject]@{
                VMName       = $First.VMName
                VMId         = $First.VMId
                vCenter      = $First.vCenter

                Category     = $First.Category
                MetricId     = $First.MetricId
                Instance     = $First.Instance
                IsAggregate  = $First.IsAggregate

                Samples      = $Values.Count
                IntervalSecs = $First.IntervalSecs

                Minimum      = [math]::Round(
                    $Stats.Minimum,2
                )

                Average      = [math]::Round(
                    $Stats.Average,2
                )

                Maximum      = [math]::Round(
                    $Stats.Maximum,2
                )

                P95          = [math]::Round(
                    $P95,2
                )

                Unit         = $First.Unit

                AverageGHz   = $AverageGHz
                MaximumGHz   = $MaximumGHz
                P95GHz       = $P95GHz

                FirstSample  = $OrderedSamples[0].Timestamp
                LastSample   = $OrderedSamples[-1].Timestamp
            }
        }
    }
}



function Get-GCHVMPerformance {
    <#
    .SYNOPSIS
        Collects VMware virtual machine performance statistics.

    .DESCRIPTION
        Retrieves real-time or historical CPU, memory,
        storage and network performance statistics.

        Returns reusable PowerShell objects.
        No guest connectivity or configuration changes
        are required.

    .EXAMPLE
        Get-GCHVMPerformance -VIServer $VIServer `
            -VMName 'its-rdsgchvp02'

    .EXAMPLE
        Get-GCHVMPerformance -VIServer $VIServer `
            -VMName 'its-rdsgchvp02' -Realtime

    .EXAMPLE
        Get-GCHVMPerformance -VIServer $VIServer `
            -VMName 'gu-vp-gchqs01' -Category Storage `
            -Realtime -IncludeInstances
    #>

    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [object]$VIServer,

        [Parameter(Mandatory)]
        [string[]]$VMName,

        [ValidateSet('CPU','Memory','Storage','Network','All')]
        [string[]]$Category = 'CPU',

        [ValidateRange(1,8760)]
        [int]$Hours = 12,

        [datetime]$Start,

        [datetime]$Finish = (Get-Date),

        [ValidateSet(300,1800,7200,86400)]
        [int]$IntervalSecs = 300,

        [switch]$Realtime,

        [ValidateRange(1,180)]
        [int]$MaxSamples = 30,

        [ValidateRange(1,100)]
        [int]$BatchSize = 10,

        [switch]$IncludeInstances
    )

    if (-not $VIServer.IsConnected) {
        throw 'An active vCenter connection is required.'
    }

    if (-not $PSBoundParameters.ContainsKey('Start')) {
        $Start = $Finish.AddHours(-$Hours)
    }

    if (-not $Realtime -and $Start -ge $Finish) {
        throw 'Start must be earlier than Finish.'
    }

    $MetricMap = @{
        CPU = @(
            'cpu.usage.average'
            'cpu.usagemhz.average'
            'cpu.demand.average'
            'cpu.ready.summation'
            'cpu.costop.summation'
            'cpu.readiness.average'
        )

        Memory = @(
            'mem.usage.average'
            'mem.active.average'
            'mem.consumed.average'
            'mem.granted.average'
            'mem.vmmemctl.average'
            'mem.swapped.average'
        )

        Storage = @(
            'virtualDisk.numberReadAveraged.average'
            'virtualDisk.numberWriteAveraged.average'
            'virtualDisk.totalReadLatency.average'
            'virtualDisk.totalWriteLatency.average'
            'virtualDisk.read.average'
            'virtualDisk.write.average'
            'disk.usage.average'
            'disk.numberReadAveraged.average'
            'disk.numberWriteAveraged.average'
        )

        Network = @(
            'net.usage.average'
            'net.received.average'
            'net.transmitted.average'
        )
    }

    if ($Category -contains 'All') {
        $Category = @(
            'CPU','Memory','Storage','Network'
        )
    }

    $RequestedMetrics = @(
        foreach ($Item in $Category) {
            $MetricMap[$Item]
        }
    )

    $RequestedMetrics = @(
        $RequestedMetrics | Sort-Object -Unique
    )

    $VMs = @(
        Get-VM -Name $VMName `
            -Server $VIServer `
            -ErrorAction Stop |
        Where-Object PowerState -eq 'PoweredOn' |
        Sort-Object Id -Unique
    )

    if ($VMs.Count -eq 0) {
        Write-Warning 'No powered-on VMs were found.'
        return
    }

    # Discover the requested historical interval.

    $SelectedInterval = $null

    if (-not $Realtime) {

        $SelectedInterval = Get-StatInterval `
            -Server $VIServer `
            -ErrorAction Stop |
        Where-Object {
            $_.SamplingPeriodSecs -eq $IntervalSecs
        } |
        Select-Object -First 1

        if (-not $SelectedInterval) {
            throw "Statistics interval $IntervalSecs unavailable."
        }
    }

    # Group VMs by their available performance counters.
    # This prevents unsupported counters from affecting
    # an entire collection batch.

    $MetricGroups = @{}

    foreach ($VM in $VMs) {

        Write-Verbose "Discovering metrics for $($VM.Name)"

        $DiscoveryParams = @{
            Entity      = $VM
            Server      = $VIServer
            ErrorAction = 'Stop'
        }

        if ($Realtime) {
            $DiscoveryParams.Realtime = $true
        }
        else {
            $DiscoveryParams.Interval = $SelectedInterval
            $DiscoveryParams.Start = $Start
            $DiscoveryParams.Finish = $Finish
        }

        try {
            $AvailableMetrics = @(
                Get-StatType @DiscoveryParams
            )
        }
        catch {
            Write-Warning (
                "Metric discovery failed for {0}: {1}" -f
                $VM.Name, $_.Exception.Message
            )
            continue
        }

        $SupportedMetrics = @(
            $RequestedMetrics |
            Where-Object { $_ -in $AvailableMetrics } |
            Sort-Object -Unique
        )

        $MissingMetrics = @(
            $RequestedMetrics |
            Where-Object { $_ -notin $AvailableMetrics }
        )

        if ($MissingMetrics.Count -gt 0) {
            Write-Verbose (
                "{0}: unavailable metrics: {1}" -f
                $VM.Name, ($MissingMetrics -join ', ')
            )
        }

        if ($SupportedMetrics.Count -eq 0) {
            Write-Warning "No supported metrics for $($VM.Name)"
            continue
        }

        $Key = $SupportedMetrics -join '|'

        if (-not $MetricGroups.ContainsKey($Key)) {

            $MetricGroups[$Key] = @{
                Metrics = $SupportedMetrics
                VMs     = New-Object System.Collections.ArrayList
            }
        }

        [void]$MetricGroups[$Key].VMs.Add($VM)
    }

    # Query VMs in configurable batches.

    foreach ($Group in $MetricGroups.Values) {

        $GroupVMs = @($Group.VMs)

        for ($i = 0; $i -lt $GroupVMs.Count; $i += $BatchSize) {

            $Last = [math]::Min(
                $i + $BatchSize - 1,
                $GroupVMs.Count - 1
            )

            $Batch = @($GroupVMs[$i..$Last])

            Write-Verbose (
                "Collecting {0} VMs and {1} metrics" -f
                $Batch.Count, $Group.Metrics.Count
            )

            $StatParams = @{
                Entity      = $Batch
                Stat        = $Group.Metrics
                Server      = $VIServer
                ErrorAction = 'Stop'
            }

            if ($Realtime) {
                $StatParams.Realtime = $true
                $StatParams.MaxSamples = $MaxSamples
            }
            else {
                $StatParams.Start = $Start
                $StatParams.Finish = $Finish
                $StatParams.IntervalSecs = $IntervalSecs
            }

            try {
                $Stats = @(Get-Stat @StatParams)
            }
            catch {
                Write-Warning (
                    "Performance collection failed for {0}: {1}" -f
                    ($Batch.Name -join ', '),
                    $_.Exception.Message
                )
                continue
            }

            foreach ($Stat in $Stats) {

                # Retain individual virtual disk instances
                # because they may need to be aggregated.

                $IsVirtualDisk = (
                    $Stat.MetricId -like 'virtualDisk.*'
                )

                if (-not $IncludeInstances -and
                    -not $IsVirtualDisk -and
                    -not [string]::IsNullOrEmpty(
                        $Stat.Instance
                    )) {
                    continue
                }

                if ($null -eq $Stat.Value -or
                    $Stat.Value -lt 0) {
                    continue
                }

                $MetricCategory = (
                    $Stat.MetricId -split '\.'
                )[0]

                if ($MetricCategory -eq 'virtualDisk') {
                    $MetricCategory = 'Storage'
                }

                if ($MetricCategory -eq 'disk') {
                    $MetricCategory = 'Storage'
                }

                $ValueGHz = $null

                if ($Stat.MetricId -eq
                    'cpu.usagemhz.average') {

                    $ValueGHz = [math]::Round(
                        $Stat.Value / 1000, 3
                    )
                }

                $IsAggregate = [string]::IsNullOrEmpty(
                    $Stat.Instance
                )

                [pscustomobject]@{
                    VMName       = $Stat.Entity.Name
                    VMId         = $Stat.Entity.Id
                    vCenter      = $VIServer.Name

                    Timestamp    = $Stat.Timestamp
                    TimestampUtc = $Stat.Timestamp.ToUniversalTime()
                    IntervalSecs = $Stat.IntervalSecs

                    Category     = $MetricCategory
                    MetricId     = $Stat.MetricId
                    Instance     = $Stat.Instance
                    IsAggregate  = $IsAggregate

                    Value        = $Stat.Value
                    Unit         = $Stat.Unit
                    ValueGHz     = $ValueGHz

                    CollectionTime = Get-Date
                }
            }
        }
    }
}




function Get-GCHVMTopConsumers {
    <#
    .SYNOPSIS
        Identifies the largest VMware resource consumers.

    .DESCRIPTION
        Collects VM QuickStats from one or more connected
        vCenters and returns resource consumption objects.
        No guest operating system access is required.

    .EXAMPLE
        Get-GCHVMTopConsumers -VIServer $VIServer -Top 20

    .EXAMPLE
        Get-GCHVMTopConsumers -VIServer $VIServer -Metric Memory

    .EXAMPLE
        Get-GCHVMTopConsumers -VIServer $VIServer -Top 0
    #>

    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [object[]]$VIServer,

        [ValidateSet('CPU','Memory','HostMemory','Balloon','Swap')]
        [string]$Metric = 'CPU',

        [ValidateRange(0,100000)]
        [int]$Top = 20
    )

    $Results = foreach ($VC in $VIServer) {

        if (-not $VC.IsConnected) {
            Write-Warning "Not connected to $($VC.Name)"
            continue
        }

        Write-Verbose "Collecting VM statistics from $($VC.Name)"

        $HostMap = @{}
        $ClusterMap = @{}

        $VMHosts = Get-View -ViewType HostSystem `
            -Property Name,Parent `
            -Server $VC -ErrorAction Stop

        foreach ($VMHost in $VMHosts) {
            $HostMap[$VMHost.MoRef.Value] = $VMHost
        }

        $Clusters = Get-View -ViewType ClusterComputeResource `
            -Property Name `
            -Server $VC -ErrorAction Stop

        foreach ($Cluster in $Clusters) {
            $ClusterMap[$Cluster.MoRef.Value] = $Cluster.Name
        }

        $Properties = @(
            'Name'
            'Config.Hardware.NumCPU'
            'Config.Hardware.MemoryMB'
            'Config.InstanceUuid'
            'Config.Template'
            'Runtime.PowerState'
            'Runtime.Host'
            'Summary.QuickStats'
            'Guest.HostName'
            'Guest.IpAddress'
            'Guest.GuestFullName'
            'Guest.ToolsRunningStatus'
        )

        $VMs = Get-View `
            -ViewType VirtualMachine `
            -Property $Properties `
            -Filter @{'Runtime.PowerState' = '^poweredOn$'} `
            -Server $VC `
            -ErrorAction Stop

        $CollectionTime = Get-Date

        foreach ($VM in $VMs) {

            if ($VM.Config.Template) {
                continue
            }

            $Stats = $VM.Summary.QuickStats

            $CPUUsageGHz = $null
            $CPUPerVcpuMHz = $null
            $MemoryActivePercent = $null
            $VMHostName = $null
            $ClusterName = $null
            $MemoryGB = $null

            $NumCPU = $VM.Config.Hardware.NumCPU
            $MemoryMB = $VM.Config.Hardware.MemoryMB

            if ($MemoryMB -gt 0) {
                $MemoryGB = [math]::Round($MemoryMB / 1024,2)
            }

            if ($null -ne $Stats.OverallCpuUsage -and
                $Stats.OverallCpuUsage -ge 0) {

                $CPUUsageGHz = [math]::Round(
                    $Stats.OverallCpuUsage / 1000,2
                )

                if ($NumCPU -gt 0) {
                    $CPUPerVcpuMHz = [math]::Round(
                        $Stats.OverallCpuUsage / $NumCPU,2
                    )
                }
            }

            if ($MemoryMB -gt 0 -and
                $null -ne $Stats.GuestMemoryUsage -and
                $Stats.GuestMemoryUsage -ge 0) {

                $MemoryActivePercent = [math]::Round(
                    ($Stats.GuestMemoryUsage / $MemoryMB) * 100,2
                )
            }

            if ($VM.Runtime.Host) {

                $HostObject = $HostMap[$VM.Runtime.Host.Value]

                if ($HostObject) {

                    $VMHostName = $HostObject.Name

                    if ($HostObject.Parent) {
                        $ClusterName = $ClusterMap[
                            $HostObject.Parent.Value
                        ]
                    }
                }
            }

            $CollectionStatus = 'Success'

            if ($null -eq $CPUUsageGHz -or
                $null -eq $MemoryActivePercent) {

                $CollectionStatus = 'Partial'
            }

            [pscustomobject]@{

                VMName              = $VM.Name
                VMId                = $VM.MoRef.Value
                InstanceUUID        = $VM.Config.InstanceUuid

                vCenter             = $VC.Name
                Cluster             = $ClusterName
                VMHost              = $VMHostName

                GuestHostName       = $VM.Guest.HostName
                GuestOS             = $VM.Guest.GuestFullName
                GuestIPAddress      = $VM.Guest.IpAddress
                VMwareToolsStatus   = $VM.Guest.ToolsRunningStatus

                PowerState          = $VM.Runtime.PowerState
                vCPU                = $NumCPU
                MemoryGB            = $MemoryGB

                CPUUsageMHz         = $Stats.OverallCpuUsage
                CPUUsageGHz         = $CPUUsageGHz
                CPUPerVcpuMHz       = $CPUPerVcpuMHz

                GuestMemoryMB       = $Stats.GuestMemoryUsage
                HostMemoryMB        = $Stats.HostMemoryUsage
                MemoryActivePercent = $MemoryActivePercent
                BalloonedMB         = $Stats.BalloonedMemory
                SwappedMB           = $Stats.SwappedMemory

                CollectionTime      = $CollectionTime
                CollectionStatus    = $CollectionStatus
            }
        }
    }

    $SortProperty = switch ($Metric) {
        'CPU'        { 'CPUUsageGHz' }
        'Memory'     { 'GuestMemoryMB' }
        'HostMemory' { 'HostMemoryMB' }
        'Balloon'    { 'BalloonedMB' }
        'Swap'       { 'SwappedMB' }
    }

    $SortedResults = @(
        $Results | Sort-Object -Property $SortProperty -Descending
    )

    if ($Top -gt 0) {
        $SortedResults |
            Where-Object {
                $null -ne $_.$SortProperty -and
                $_.$SortProperty -ge 0
            } |
            Select-Object -First $Top
    }
    else {
        $SortedResults
    }
}




function Get-GCHVMAlarm {
    <#
    .SYNOPSIS
        Retrieves triggered VMware alarms across GCH vCenters.

    .DESCRIPTION
        Collects active red and yellow alarm states, resolves
        alarm definitions and affected infrastructure objects,
        and classifies potential investigation requirements.

        Supports severity, site, entity, acknowledgement,
        alarm name and age filtering.

        Read-only. Does not acknowledge, clear, reset,
        disable or modify alarms.

    .EXAMPLE
        Get-GCHVMAlarm

    .EXAMPLE
        Get-GCHVMAlarm -Site GCUH -Severity Critical

    .EXAMPLE
        Get-GCHVMAlarm -Site All -EntityType VirtualMachine

    .EXAMPLE
        Get-GCHVMAlarm -PerformanceOnly -UnacknowledgedOnly

    .EXAMPLE
        Get-GCHVMAlarm -VIServer $VC -PassThru
    #>

    [CmdletBinding()]
    param (
        [ValidateSet('All','GCUH','ROBINA')]
        [string]$Site = 'All',

        [object[]]$VIServer,

        [ValidateSet('All','Critical','Warning')]
        [string]$Severity = 'All',

        [ValidateSet(
            'All',
            'VirtualMachine',
            'HostSystem',
            'ClusterComputeResource',
            'Datastore',
            'Datacenter',
            'Network'
        )]
        [string[]]$EntityType = @('All'),

        [string[]]$EntityName,

        [string[]]$AlarmName,

        [ValidateRange(0,876000)]
        [double]$MinimumAgeHours = 0,

        [switch]$UnacknowledgedOnly,

        [switch]$AcknowledgedOnly,

        [switch]$PerformanceOnly,

        [switch]$NoPrompt,

        [switch]$PassThru
    )

    if ($AcknowledgedOnly -and $UnacknowledgedOnly) {
        throw 'Specify only one acknowledgement filter.'
    }

    if ($VIServer -and $Site -ne 'All') {
        throw 'Specify VIServer or Site, not both.'
    }

    $Timer = [System.Diagnostics.Stopwatch]::StartNew()
    $CollectionUtc = [datetime]::UtcNow

    $Results = New-Object `
        'System.Collections.Generic.List[object]'

    $Issues = New-Object `
        'System.Collections.Generic.List[object]'

    $SiteResults = New-Object `
        'System.Collections.Generic.List[object]'

    # =============================================
    # Internal helpers
    # =============================================

    function Get-AlarmSiteName {

        param ([string]$Name)

        switch -Regex ($Name) {

            'vcsgch' { return 'GCUH' }

            'vcsrob' { return 'ROBINA' }

            default  { return 'Unknown' }
        }
    }

    function Test-AlarmNameFilter {

        param (
            [string]$Value,
            [string[]]$Patterns
        )

        if (-not $Patterns) {
            return $true
        }

        foreach ($Pattern in $Patterns) {

            if ($Value -like $Pattern) {
                return $true
            }
        }

        return $false
    }

    function Get-AlarmClassification {

        param ([string]$Name)

        $Category = 'Other'
        $PerformanceRelated = $false
        $InvestigationType = 'GeneralReview'

        switch -Regex ($Name) {

            'consolidat|snapshot' {

                $Category = 'Snapshot'
                $InvestigationType = 'SnapshotReview'
                break
            }

            'hardware|temperature|fan failure|power supply|sensor' {

                $Category = 'Hardware'
                $InvestigationType = 'HardwareReview'
                break
            }

            'cpu|processor' {

                $Category = 'CPU'
                $PerformanceRelated = $true
                $InvestigationType = 'CPUPerformance'
                break
            }

            'memory|balloon|swapping' {

                $Category = 'Memory'
                $PerformanceRelated = $true
                $InvestigationType = 'MemoryPerformance'
                break
            }

            'capacity|free space|disk space|datastore usage' {

                $Category = 'Capacity'
                $InvestigationType = 'CapacityReview'
                break
            }

            'latency|iops|throughput|congestion' {

                $Category = 'StoragePerformance'

                if ($Name -match 'network|packet|nic') {
                    $Category = 'NetworkPerformance'
                }
                elseif ($Name -notmatch 'disk|storage|datastore|vsan|iops') {
                    $Category = 'PerformanceOther'
                }

                $PerformanceRelated = $true
                $InvestigationType = 'PerformanceReview'
                break
            }

            'packet drop|packet loss|network utilization|network utilisation' {

                $Category = 'NetworkPerformance'
                $PerformanceRelated = $true
                $InvestigationType = 'NetworkPerformance'
                break
            }

            'vsan|storage|datastore|disk' {

                $Category = 'Storage'
                $InvestigationType = 'StorageReview'
                break
            }

            'vmware tools|guest heartbeat' {

                $Category = 'GuestAvailability'
                $InvestigationType = 'GuestAvailabilityReview'
                break
            }

            'disconnect|not responding|availability|failover|vSphere HA' {

                $Category = 'Availability'
                $InvestigationType = 'AvailabilityReview'
                break
            }

            'network|uplink|switch' {

                $Category = 'Network'
                $InvestigationType = 'NetworkReview'
                break
            }

            'certificate|license|licence|configuration' {

                $Category = 'Configuration'
                $InvestigationType = 'ConfigurationReview'
                break
            }
        }

        [pscustomobject]@{
            Category           = $Category
            PerformanceRelated = $PerformanceRelated
            InvestigationType  = $InvestigationType
        }
    }

    function Add-AlarmIssue {

        param (
            [string]$ServerName,
            [string]$Stage,
            [string]$ObjectId,
            [string]$Message
        )

        [void]$Issues.Add(
            [pscustomobject]@{
                vCenter      = $ServerName
                Stage        = $Stage
                ObjectId     = $ObjectId
                Message      = $Message
                TimestampUtc = [datetime]::UtcNow
            }
        )
    }

    # =============================================
    # Console heading
    # =============================================

    Write-Host ''

    Write-Host `
        'GCH Infrastructure | VMware Alarm Collection' `
        -ForegroundColor Cyan

    Write-Host ('-' * 78) `
        -ForegroundColor DarkGray

    Write-Host (
        '{0,-32} {1}' -f
        'Severity filter', $Severity
    )

    Write-Host (
        '{0,-32} {1}' -f
        'Entity filter', ($EntityType -join ', ')
    )

    Write-Host (
        '{0,-32} {1}' -f
        'Performance alarms only', $PerformanceOnly.IsPresent
    )

    # =============================================
    # Establish vCenter connections
    # =============================================

    $Connections = @()

    if ($VIServer) {

        $Connections = @($VIServer)
    }
    else {

        try {

            $Connections = @(
                Connect-GCHVMware `
                    -Site $Site `
                    -NoPrompt:$NoPrompt
            )
        }
        catch {

            Add-AlarmIssue `
                -ServerName $Site `
                -Stage Connection `
                -Message $_.Exception.Message
        }
    }

    $Connections = @(
        $Connections |
            Where-Object {
                $_ -and $_.IsConnected
            } |
            Sort-Object Name -Unique
    )

    $RequestedSites = if (-not $VIServer) {

        if ($Site -eq 'All') {
            @('GCUH','ROBINA')
        }
        else {
            @($Site)
        }
    }
    else {
        @()
    }

    foreach ($RequestedSite in $RequestedSites) {

        $ConnectedSites = @(
            $Connections |
                ForEach-Object {
                    Get-AlarmSiteName $_.Name
                }
        )

        if ($RequestedSite -notin $ConnectedSites) {

            Add-AlarmIssue `
                -ServerName $RequestedSite `
                -Stage Connection `
                -Message 'Requested vCenter is not connected.'

            [void]$SiteResults.Add(
                [pscustomobject]@{
                    Site             = $RequestedSite
                    vCenter          = $null
                    CollectionStatus = 'NotConnected'
                    Critical         = $null
                    Warning          = $null
                    Total            = $null
                    Returned         = 0
                }
            )
        }
    }

    # =============================================
    # Collect alarms from each vCenter
    # =============================================

    foreach ($Connection in $Connections) {

        $ServerName = $Connection.Name

        $SiteName = Get-AlarmSiteName $ServerName

        $SiteIssueStart = $Issues.Count
        $SiteResultStart = $Results.Count

        $AlarmCache = @{}
        $EntityCache = @{}
        $SeenStates = @{}

        Write-Host ''
        Write-Host "$SiteName | $ServerName" `
            -ForegroundColor Cyan

        try {

            $SI = Get-View `
                -Id ServiceInstance `
                -Server $Connection `
                -ErrorAction Stop

            $InstanceUuid = $SI.Content.About.InstanceUuid

            if ([string]::IsNullOrWhiteSpace(
                [string]$InstanceUuid
            )) {
                $InstanceUuid = $ServerName
            }

            $Root = Get-View `
                -Id $SI.Content.RootFolder `
                -Property TriggeredAlarmState `
                -Server $Connection `
                -ErrorAction Stop

            $States = @(
                $Root.TriggeredAlarmState |
                    Where-Object {
                        $_ -and
                        $_.OverallStatus -in @('red','yellow')
                    }
            )
        }
        catch {

            Add-AlarmIssue `
                -ServerName $ServerName `
                -Stage AlarmCollection `
                -Message $_.Exception.Message

            Write-Warning (
                "Alarm collection failed: " +
                $_.Exception.Message
            )

            [void]$SiteResults.Add(
                [pscustomobject]@{
                    Site             = $SiteName
                    vCenter          = $ServerName
                    CollectionStatus = 'Failed'
                    Critical         = $null
                    Warning          = $null
                    Total            = $null
                    Returned         = 0
                }
            )

            continue
        }

        # Counts represent all visible red/yellow states,
        # before applying the caller's filters.

        $CriticalCount = @(
            $States |
                Where-Object OverallStatus -eq 'red'
        ).Count

        $WarningCount = @(
            $States |
                Where-Object OverallStatus -eq 'yellow'
        ).Count

        Write-Host (
            '  Critical alarms: {0}' -f $CriticalCount
        )

        Write-Host (
            '  Warning alarms:  {0}' -f $WarningCount
        )

        foreach ($State in $States) {

            $CurrentSeverity = if (
                $State.OverallStatus -eq 'red'
            ) {
                'Critical'
            }
            else {
                'Warning'
            }

            if ($Severity -ne 'All' -and
                $CurrentSeverity -ne $Severity) {
                continue
            }

            if ('All' -notin $EntityType -and
                $State.Entity.Type -notin $EntityType) {
                continue
            }

            $Acknowledged = $State.Acknowledged

            if ($UnacknowledgedOnly -and
                $Acknowledged -ne $false) {
                continue
            }

            if ($AcknowledgedOnly -and
                $Acknowledged -ne $true) {
                continue
            }

            $TriggeredUtc = $State.Time.ToUniversalTime()

            $AgeHours = (
                $CollectionUtc - $TriggeredUtc
            ).TotalHours

            $AgeHours = [math]::Max(0,$AgeHours)

            if ($AgeHours -lt $MinimumAgeHours) {
                continue
            }

            $AlarmId = $State.Alarm.Value

            $EntityId = '{0}-{1}' -f `
                $State.Entity.Type,
                $State.Entity.Value

            # Identifies the same alarm/entity combination
            # independently of friendly names.

            $AlarmIdentity = '{0}|{1}|{2}' -f `
                $InstanceUuid,
                $EntityId,
                $AlarmId

            if ($SeenStates.ContainsKey($AlarmIdentity)) {
                continue
            }

            $SeenStates[$AlarmIdentity] = $true

            # =====================================
            # Resolve alarm definition
            # =====================================

            if (-not $AlarmCache.ContainsKey($AlarmId)) {

                try {

                    $AlarmCache[$AlarmId] = Get-View `
                        -Id $State.Alarm `
                        -Property Info `
                        -Server $Connection `
                        -ErrorAction Stop
                }
                catch {

                    $AlarmCache[$AlarmId] = $null

                    Add-AlarmIssue `
                        -ServerName $ServerName `
                        -Stage AlarmDefinition `
                        -ObjectId $AlarmId `
                        -Message $_.Exception.Message
                }
            }

            # =====================================
            # Resolve affected entity
            # =====================================

            if (-not $EntityCache.ContainsKey($EntityId)) {

                try {

                    $EntityCache[$EntityId] = Get-View `
                        -Id $State.Entity `
                        -Property Name `
                        -Server $Connection `
                        -ErrorAction Stop
                }
                catch {

                    $EntityCache[$EntityId] = $null

                    Add-AlarmIssue `
                        -ServerName $ServerName `
                        -Stage EntityResolution `
                        -ObjectId $EntityId `
                        -Message $_.Exception.Message
                }
            }

            $Alarm = $AlarmCache[$AlarmId]

            $Entity = $EntityCache[$EntityId]

            $ResolvedAlarmName = 'Unresolved alarm'
            $ResolvedEntityName = $EntityId
            $Description = $null

            if ($Alarm) {

                $ResolvedAlarmName = $Alarm.Info.Name
                $Description = $Alarm.Info.Description
            }

            if ($Entity) {

                $ResolvedEntityName = $Entity.Name
            }

            if (-not (
                Test-AlarmNameFilter `
                    -Value $ResolvedAlarmName `
                    -Patterns $AlarmName
            )) {
                continue
            }

            if (-not (
                Test-AlarmNameFilter `
                    -Value $ResolvedEntityName `
                    -Patterns $EntityName
            )) {
                continue
            }

            # =====================================
            # Preliminary alarm classification
            # =====================================

            $Classification = Get-AlarmClassification `
                $ResolvedAlarmName

            if ($PerformanceOnly -and
                -not $Classification.PerformanceRelated) {
                continue
            }

            $ResolutionStatus = 'Complete'

            if (-not $Alarm -or -not $Entity) {
                $ResolutionStatus = 'Partial'
            }

            $GuestCandidate = (
                $State.Entity.Type -eq 'VirtualMachine' -and
                $Classification.PerformanceRelated
            )

            $AcknowledgedUtc = $null
            $AcknowledgedBy = $null

            if ($Acknowledged -eq $true) {

                $AcknowledgedBy = $State.AcknowledgedByUser

                if ($State.AcknowledgedTime -and
                    $State.AcknowledgedTime.Year -gt 1900) {

                    $AcknowledgedUtc = (
                        $State.AcknowledgedTime.ToUniversalTime()
                    )
                }
            }

            $Record = [pscustomobject]@{

                PSTypeName = 'GCH.VMware.Alarm'

                Source = 'vCenter'

                Site    = $SiteName
                vCenter = $ServerName

                vCenterInstanceUuid = $InstanceUuid

                EntityName = $ResolvedEntityName
                EntityType = [string]$State.Entity.Type
                EntityId   = $EntityId

                EntityMoRef = $State.Entity.Value

                AlarmName   = $ResolvedAlarmName
                AlarmId     = $AlarmId
                Description = $Description

                AlarmIdentity = $AlarmIdentity
                AlarmStateKey = $State.Key

                Severity    = $CurrentSeverity
                AlarmStatus = [string]$State.OverallStatus

                Category = $Classification.Category

                PerformanceRelated = (
                    $Classification.PerformanceRelated
                )

                InvestigationType = (
                    $Classification.InvestigationType
                )

                GuestInvestigationCandidate = $GuestCandidate

                TriggeredUtc = $TriggeredUtc

                CollectedUtc = $CollectionUtc

                AgeMinutes = [math]::Round(
                    $AgeHours * 60, 2
                )

                AgeHours = [math]::Round(
                    $AgeHours, 2
                )

                Acknowledged    = $Acknowledged
                AcknowledgedBy  = $AcknowledgedBy
                AcknowledgedUtc = $AcknowledgedUtc

                EventKey = $State.EventKey

                ResolutionStatus = $ResolutionStatus
            }

            [void]$Results.Add($Record)
        }

        $SiteStatus = 'Success'

        if ($Issues.Count -gt $SiteIssueStart) {
            $SiteStatus = 'Partial'
        }

        $ReturnedCount = (
            $Results.Count - $SiteResultStart
        )

        [void]$SiteResults.Add(
            [pscustomobject]@{
                Site             = $SiteName
                vCenter          = $ServerName
                CollectionStatus = $SiteStatus
                Critical         = $CriticalCount
                Warning          = $WarningCount
                Total            = $States.Count
                Returned         = $ReturnedCount
            }
        )

        Write-Host (
            '  Alarms returned: {0}' -f $ReturnedCount
        )

        Write-Host (
            '  Collection:      {0}' -f $SiteStatus
        )
    }

    # =============================================
    # Sort and summarise results
    # =============================================

    $SortedResults = @(
        $Results.ToArray() |
            Sort-Object `
                @{Expression={
                    if ($_.Severity -eq 'Critical') {
                        0
                    }
                    else {
                        1
                    }
                }},
                @{Expression='TriggeredUtc';Descending=$true}
    )

    $Critical = @(
        $SortedResults |
            Where-Object Severity -eq 'Critical'
    )

    $Warnings = @(
        $SortedResults |
            Where-Object Severity -eq 'Warning'
    )

    $PerformanceAlarms = @(
        $SortedResults |
            Where-Object PerformanceRelated -eq $true
    )

    $GuestCandidates = @(
        $SortedResults |
            Where-Object GuestInvestigationCandidate -eq $true
    )

    $SuccessfulSites = @(
        $SiteResults.ToArray() |
            Where-Object {
                $_.CollectionStatus -in @('Success','Partial')
            }
    )

    $Status = 'Success'

    if ($SuccessfulSites.Count -eq 0) {
        $Status = 'Failed'
    }
    elseif ($Issues.Count -gt 0) {
        $Status = 'Partial'
    }

    $Timer.Stop()

    # =============================================
    # Console summary
    # =============================================

    Write-Host ''
    Write-Host ('-' * 78) -ForegroundColor DarkGray

    $Summary = [ordered]@{
        'Collection status' = $Status
        'vCenters connected' = $Connections.Count
        'vCenters collected' = $SuccessfulSites.Count
        'Alarms returned' = $SortedResults.Count
        'Critical alarms' = $Critical.Count
        'Warning alarms' = $Warnings.Count
        'Performance alarms' = $PerformanceAlarms.Count
        'Guest candidate alarms' = $GuestCandidates.Count
        'Collection issues' = $Issues.Count
        'Execution time' = (
            '{0:N2} seconds' -f
            $Timer.Elapsed.TotalSeconds
        )
    }

    foreach ($Item in $Summary.GetEnumerator()) {

        Write-Host (
            '{0,-32} {1}' -f
            $Item.Key,
            $Item.Value
        )
    }

    if ($Status -ne 'Success') {

        Write-Warning (
            'Alarm collection is incomplete. ' +
            'Use -PassThru to inspect collection issues.'
        )
    }

    Write-Host ('-' * 78) -ForegroundColor DarkGray
    Write-Host ''

    # =============================================
    # Return results
    # =============================================

    if ($PassThru) {

        [pscustomobject]@{

            PSTypeName = 'GCH.VMware.AlarmCollection'

            Status = $Status

            CollectionUtc = $CollectionUtc

            Site = $Site

            vCentersConnected = $Connections.Count

            vCentersCollected = $SuccessfulSites.Count

            AlarmCount = $SortedResults.Count

            CriticalCount = $Critical.Count

            WarningCount = $Warnings.Count

            PerformanceAlarmCount = $PerformanceAlarms.Count

            GuestCandidateCount = $GuestCandidates.Count

            CollectionIssueCount = $Issues.Count

            ExecutionSeconds = [math]::Round(
                $Timer.Elapsed.TotalSeconds, 2
            )

            Filters = [pscustomobject]@{
                Severity = $Severity
                EntityType = $EntityType
                EntityName = $EntityName
                AlarmName = $AlarmName
                MinimumAgeHours = $MinimumAgeHours
                PerformanceOnly = $PerformanceOnly.IsPresent
                AcknowledgedOnly = $AcknowledgedOnly.IsPresent
                UnacknowledgedOnly = $UnacknowledgedOnly.IsPresent
            }

            Alarms = $SortedResults

            CriticalAlarms = $Critical

            WarningAlarms = $Warnings

            PerformanceAlarms = $PerformanceAlarms

            GuestCandidates = $GuestCandidates

            SiteSummary = $SiteResults.ToArray()

            CollectionIssues = $Issues.ToArray()
        }
    }
    else {

        $SortedResults
    }
}





function Get-GCHVMAlarmHistory {
    <#
    .SYNOPSIS
        Retrieves historical VMware VM alarms and related events.

    .DESCRIPTION
        Collects historical alarm transitions and associated
        VMware infrastructure events for selected virtual machines.

        Supports VM names or alarm objects returned by
        Get-GCHVMAlarm.

        Preserves alarm identifiers, event identifiers,
        previous and new alarm states, and timestamps.

        Read-only. Does not modify or acknowledge alarms.

    .EXAMPLE
        Get-GCHVMAlarmHistory `
            -Site GCUH `
            -VMName 'SERVER01' `
            -Hours 24

    .EXAMPLE
        Get-GCHVMAlarmHistory `
            -Site GCUH `
            -VMName 'SERVER01' `
            -Hours 168 `
            -IncludeRelatedEvents `
            -PassThru

    .EXAMPLE
        $Candidate |
            Get-GCHVMAlarmHistory `
                -Hours 24 `
                -PassThru
    #>

    [CmdletBinding(DefaultParameterSetName='VMName')]
    param (
        [Parameter(
            Mandatory,
            ParameterSetName='VMName'
        )]
        [string[]]$VMName,

        [Parameter(
            Mandatory,
            ValueFromPipeline,
            ParameterSetName='Alarm'
        )]
        [object]$InputObject,

        [ValidateSet('All','GCUH','ROBINA')]
        [string]$Site = 'All',

        [object[]]$VIServer,

        [ValidateRange(1,720)]
        [int]$Hours = 24,

        [datetime]$Start,

        [datetime]$Finish,

        [string[]]$AlarmName,

        [switch]$IncludeRelatedEvents,

        [switch]$NoPrompt,

        [switch]$PassThru
    )

    begin {

        $Timer = [System.Diagnostics.Stopwatch]::StartNew()

        $InputAlarms = New-Object `
            'System.Collections.Generic.List[object]'

        $History = New-Object `
            'System.Collections.Generic.List[object]'

        $RelatedEvents = New-Object `
            'System.Collections.Generic.List[object]'

        $RawEvents = New-Object `
            'System.Collections.Generic.List[object]'

        $Issues = New-Object `
            'System.Collections.Generic.List[object]'

        $Targets = New-Object `
            'System.Collections.Generic.List[object]'

        $TargetSummary = New-Object `
            'System.Collections.Generic.List[object]'

        if (-not $PSBoundParameters.ContainsKey('Finish')) {
            $Finish = Get-Date
        }

        if (-not $PSBoundParameters.ContainsKey('Start')) {
            $Start = $Finish.AddHours(-$Hours)
        }

        if ($Start -ge $Finish) {
            throw 'Start must be earlier than Finish.'
        }

        if (($Finish - $Start).TotalDays -gt 30) {
            throw 'Limit individual history queries to 30 days.'
        }

        if ($VIServer -and $Site -ne 'All') {
            throw 'Specify VIServer or Site, not both.'
        }

        # =============================================
        # Internal helpers
        # =============================================

        function Get-HistoryProperty {

            param (
                $Object,
                [string]$Name
            )

            if ($null -eq $Object) {
                return $null
            }

            $Property = $Object.PSObject.Properties[$Name]

            if ($Property) {
                return $Property.Value
            }

            return $null
        }

        function Add-HistoryIssue {

            param (
                [string]$ServerName,
                [string]$TargetName,
                [string]$Stage,
                [string]$Message
            )

            [void]$Issues.Add(
                [pscustomobject]@{
                    vCenter      = $ServerName
                    VMName       = $TargetName
                    Stage        = $Stage
                    Message      = $Message
                    TimestampUtc = [datetime]::UtcNow
                }
            )
        }

        function Convert-HistoryTimestamp {

            param ([datetime]$Timestamp)

            # Preserve ambiguous timestamps rather than
            # silently assume a timezone.

            if ($Timestamp.Kind -eq
                [DateTimeKind]::Unspecified) {

                return $null
            }

            return $Timestamp.ToUniversalTime()
        }

        function Get-HistoryEventCategory {

            param ([string]$EventType)

            switch -Regex ($EventType) {

                '^Alarm' {
                    return 'Alarm'
                }

                'Snapshot|Consolidat' {
                    return 'Snapshot'
                }

                'Migrat|Relocat|VMotion' {
                    return 'Migration'
                }

                'Reconfig|ConfigChanged' {
                    return 'Configuration'
                }

                'Power|Reset|Restart|Suspend' {
                    return 'Power'
                }

                'Tools|Heartbeat' {
                    return 'GuestAvailability'
                }

                'HA|Failover' {
                    return 'Availability'
                }

                'Disk|Datastore|Storage' {
                    return 'Storage'
                }

                'Network|Nic' {
                    return 'Network'
                }

                default {
                    return 'Other'
                }
            }
        }
    }

    process {

        if ($PSCmdlet.ParameterSetName -eq 'Alarm') {

            [void]$InputAlarms.Add($InputObject)
        }
    }

    end {

        Write-Host ''

        Write-Host `
            'GCH Infrastructure | VMware Alarm History' `
            -ForegroundColor Cyan

        Write-Host ('-' * 78) `
            -ForegroundColor DarkGray

        Write-Host (
            '{0,-32} {1}' -f 'Start', $Start
        )

        Write-Host (
            '{0,-32} {1}' -f 'Finish', $Finish
        )

        Write-Host (
            '{0,-32} {1}' -f
            'Include related events',
            $IncludeRelatedEvents.IsPresent
        )

        # =============================================
        # Establish connections
        # =============================================

        if ($VIServer) {

            $Connections = @($VIServer)
        }
        else {

            $Connections = @(
                Connect-GCHVMware `
                    -Site $Site `
                    -NoPrompt:$NoPrompt
            )
        }

        $Connections = @(
            $Connections |
                Where-Object {
                    $_ -and $_.IsConnected
                } |
                Sort-Object Name -Unique
        )

        if ($Connections.Count -eq 0) {
            throw 'No connected vCenters are available.'
        }

        # =============================================
        # Resolve investigation targets
        # =============================================

        if ($PSCmdlet.ParameterSetName -eq 'Alarm') {

            foreach ($Alarm in $InputAlarms) {

                if (
                    (Get-HistoryProperty $Alarm 'EntityType') `
                        -ne 'VirtualMachine'
                ) {

                    Add-HistoryIssue `
                        -ServerName $Alarm.vCenter `
                        -TargetName $Alarm.EntityName `
                        -Stage TargetResolution `
                        -Message 'Alarm is not associated with a VM.'

                    continue
                }

                $Connection = $Connections |
                    Where-Object Name -eq $Alarm.vCenter |
                    Select-Object -First 1

                if (-not $Connection) {

                    Add-HistoryIssue `
                        -ServerName $Alarm.vCenter `
                        -TargetName $Alarm.EntityName `
                        -Stage Connection `
                        -Message 'Required vCenter is not connected.'

                    continue
                }

                try {

                    $VM = Get-VM `
                        -Id $Alarm.EntityId `
                        -Server $Connection `
                        -ErrorAction Stop

                    [void]$Targets.Add(
                        [pscustomobject]@{
                            VM         = $VM
                            Connection = $Connection
                        }
                    )
                }
                catch {

                    Add-HistoryIssue `
                        -ServerName $Alarm.vCenter `
                        -TargetName $Alarm.EntityName `
                        -Stage TargetResolution `
                        -Message $_.Exception.Message
                }
            }
        }
        else {

            foreach ($Name in $VMName) {

                $Found = $false

                foreach ($Connection in $Connections) {

                    try {

                        $VMs = @(
                            Get-VM `
                                -Name $Name `
                                -Server $Connection `
                                -ErrorAction Stop |
                                Where-Object Name -eq $Name
                        )

                        foreach ($VM in $VMs) {

                            $Found = $true

                            [void]$Targets.Add(
                                [pscustomobject]@{
                                    VM = $VM
                                    Connection = $Connection
                                }
                            )
                        }
                    }
                    catch {

                        # A requested VM might reside
                        # on the other connected site.

                        Write-Verbose (
                            "$Name on $($Connection.Name): " +
                            $_.Exception.Message
                        )
                    }
                }

                if (-not $Found) {

                    Add-HistoryIssue `
                        -TargetName $Name `
                        -Stage TargetResolution `
                        -Message 'VM not found on accessible vCenters.'
                }
            }
        }

        # =============================================
        # Collect historical events
        # =============================================

        $SeenTargets = @{}

        foreach ($Target in $Targets) {

            $VM = $Target.VM
            $Connection = $Target.Connection

            $TargetKey = '{0}|{1}' -f `
                $Connection.Name,
                $VM.Id

            if ($SeenTargets.ContainsKey($TargetKey)) {
                continue
            }

            $SeenTargets[$TargetKey] = $true

            Write-Host ''
            Write-Host (
                '{0} | {1}' -f
                $VM.Name,
                $Connection.Name
            ) -ForegroundColor Cyan

            $HistoryStart = $History.Count
            $RelatedStart = $RelatedEvents.Count

            $Status = 'Success'
            $EventCount = 0
            $AmbiguousTimestamps = 0

            try {

                $Events = @(
                    Get-VIEvent `
                        -Entity $VM `
                        -Start $Start `
                        -Finish $Finish `
                        -Server $Connection `
                        -ErrorAction Stop
                )

                $EventCount = $Events.Count
            }
            catch {

                Add-HistoryIssue `
                    -ServerName $Connection.Name `
                    -TargetName $VM.Name `
                    -Stage EventCollection `
                    -Message $_.Exception.Message

                [void]$TargetSummary.Add(
                    [pscustomobject]@{
                        VMName = $VM.Name
                        VMId = $VM.Id
                        vCenter = $Connection.Name
                        CollectionStatus = 'Failed'
                        EventsCollected = $null
                        AlarmEvents = $null
                        RelatedEvents = $null
                        AmbiguousTimestamps = $null
                    }
                )

                Write-Warning $_.Exception.Message

                continue
            }

            foreach ($Event in $Events) {

                $EventType = $Event.GetType().Name

                $Category = Get-HistoryEventCategory `
                    $EventType

                $EventTime = $Event.CreatedTime

                $EventUtc = Convert-HistoryTimestamp `
                    $EventTime

                $TimestampStatus = 'Known'

                if ($null -eq $EventUtc) {

                    $TimestampStatus = 'TimezoneUnspecified'
                    $AmbiguousTimestamps++
                }

                if ($PassThru) {

                    [void]$RawEvents.Add(
                        [pscustomobject]@{
                            VMName = $VM.Name
                            VMId = $VM.Id
                            vCenter = $Connection.Name
                            Event = $Event
                        }
                    )
                }

                if ($Category -eq 'Alarm') {

                    $AlarmArgument = Get-HistoryProperty `
                        $Event 'Alarm'

                    $ResolvedAlarmName = Get-HistoryProperty `
                        $AlarmArgument 'Name'

                    $AlarmReference = Get-HistoryProperty `
                        $AlarmArgument 'Alarm'

                    $ResolvedAlarmId = Get-HistoryProperty `
                        $AlarmReference 'Value'

                    $PreviousStatus = Get-HistoryProperty `
                        $Event 'From'

                    $NewStatus = Get-HistoryProperty `
                        $Event 'To'

                    # Source is the affected entity for a
                    # status change; Entity may instead be
                    # the alarm's registration location.

                    $SourceArgument = Get-HistoryProperty `
                        $Event 'Source'

                    $SourceReference = Get-HistoryProperty `
                        $SourceArgument 'Entity'

                    $SourceId = Get-HistoryProperty `
                        $SourceReference 'Value'

                    if (
                        $SourceId -and
                        $SourceId -ne $VM.ExtensionData.MoRef.Value
                    ) {
                        continue
                    }

                    $MatchesFilter = $true

                    if ($AlarmName) {

                        $MatchesFilter = $false

                        foreach ($Pattern in $AlarmName) {

                            if ($ResolvedAlarmName -like $Pattern) {
                                $MatchesFilter = $true
                                break
                            }
                        }
                    }

                    if (-not $MatchesFilter) {
                        continue
                    }

                    $Transition = 'OtherAlarmEvent'

                    if ($EventType -eq
                        'AlarmStatusChangedEvent') {

                        $Transition = '{0} -> {1}' -f `
                            $PreviousStatus,
                            $NewStatus
                    }
                    elseif ($EventType -eq
                        'AlarmAcknowledgedEvent') {

                        $Transition = 'Acknowledged'
                    }
                    elseif ($EventType -eq
                        'AlarmClearedEvent') {

                        $Transition = 'Cleared'
                    }

                    $Record = [pscustomobject]@{

                        PSTypeName = 'GCH.VMware.AlarmHistory'

                        Source = 'vCenter'
                        vCenter = $Connection.Name

                        VMName = $VM.Name
                        VMId = $VM.Id

                        AlarmName = $ResolvedAlarmName
                        AlarmId = $ResolvedAlarmId

                        EventType = $EventType
                        EventKey = $Event.Key
                        ChainId = $Event.ChainId

                        PreviousStatus = $PreviousStatus
                        NewStatus = $NewStatus
                        Transition = $Transition

                        EventTime = $EventTime
                        EventTimeUtc = $EventUtc

                        TimestampKind = (
                            [string]$EventTime.Kind
                        )

                        TimestampStatus = $TimestampStatus

                        UserName = $Event.UserName

                        Message = $Event.FullFormattedMessage
                    }

                    [void]$History.Add($Record)
                }
                elseif ($IncludeRelatedEvents) {

                    [void]$RelatedEvents.Add(
                        [pscustomobject]@{

                            PSTypeName = 'GCH.VMware.RelatedEvent'

                            vCenter = $Connection.Name

                            VMName = $VM.Name
                            VMId = $VM.Id

                            Category = $Category
                            EventType = $EventType

                            EventKey = $Event.Key
                            ChainId = $Event.ChainId

                            EventTime = $EventTime
                            EventTimeUtc = $EventUtc

                            TimestampKind = (
                                [string]$EventTime.Kind
                            )

                            TimestampStatus = $TimestampStatus

                            UserName = $Event.UserName

                            Message = $Event.FullFormattedMessage
                        }
                    )
                }
            }

            if ($AmbiguousTimestamps -gt 0) {

                $Status = 'SuccessWithWarnings'

                Add-HistoryIssue `
                    -ServerName $Connection.Name `
                    -TargetName $VM.Name `
                    -Stage TimestampValidation `
                    -Message (
                        "$AmbiguousTimestamps events have " +
                        'unspecified timestamp timezone.'
                    )
            }

            $AlarmCount = $History.Count - $HistoryStart

            $RelatedCount = (
                $RelatedEvents.Count - $RelatedStart
            )

            [void]$TargetSummary.Add(
                [pscustomobject]@{
                    VMName = $VM.Name
                    VMId = $VM.Id
                    vCenter = $Connection.Name

                    CollectionStatus = $Status

                    EventsCollected = $EventCount
                    AlarmEvents = $AlarmCount
                    RelatedEvents = $RelatedCount

                    AmbiguousTimestamps = $AmbiguousTimestamps
                }
            )

            Write-Host (
                '  Events collected: {0}' -f $EventCount
            )

            Write-Host (
                '  Alarm events:     {0}' -f $AlarmCount
            )

            Write-Host (
                '  Related events:   {0}' -f $RelatedCount
            )

            Write-Host (
                '  Collection:       {0}' -f $Status
            )
        }

        # =============================================
        # Summarise alarm transitions
        # =============================================

        $AlarmHistory = @(
            $History.ToArray() |
                Sort-Object EventTime -Descending
        )

        $CriticalTransitions = @(
            $AlarmHistory |
                Where-Object {
                    $_.NewStatus -eq 'red' -and
                    $_.PreviousStatus -ne 'red'
                }
        )

        $WarningTransitions = @(
            $AlarmHistory |
                Where-Object {
                    $_.NewStatus -eq 'yellow' -and
                    $_.PreviousStatus -ne 'yellow'
                }
        )

        $NormalTransitions = @(
            $AlarmHistory |
                Where-Object {
                    $_.NewStatus -eq 'green' -and
                    $_.PreviousStatus -in @('red','yellow')
                }
        )

        $SuccessfulTargets = @(
            $TargetSummary.ToArray() |
                Where-Object {
                    $_.CollectionStatus -in @(
                        'Success'
                        'SuccessWithWarnings'
                    )
                }
        )

        $CollectionStatus = 'Success'

        if ($SuccessfulTargets.Count -eq 0) {
            $CollectionStatus = 'Failed'
        }
        elseif ($Issues.Count -gt 0) {
            $CollectionStatus = 'Partial'
        }

        $Timer.Stop()

        Write-Host ''
        Write-Host ('-' * 78) -ForegroundColor DarkGray

        $Summary = [ordered]@{
            'Collection status' = $CollectionStatus
            'VMs collected' = $SuccessfulTargets.Count
            'Historical alarm events' = $AlarmHistory.Count
            'Critical transitions' = $CriticalTransitions.Count
            'Warning transitions' = $WarningTransitions.Count
            'Return to green transitions' = $NormalTransitions.Count
            'Related events' = $RelatedEvents.Count
            'Collection issues' = $Issues.Count
            'Execution time' = (
                '{0:N2} seconds' -f
                $Timer.Elapsed.TotalSeconds
            )
        }

        foreach ($Item in $Summary.GetEnumerator()) {

            Write-Host (
                '{0,-32} {1}' -f
                $Item.Key,
                $Item.Value
            )
        }

        if ($CollectionStatus -ne 'Success') {

            Write-Warning (
                'History collection contains limitations. ' +
                'Use -PassThru to inspect collection issues.'
            )
        }

        Write-Host ('-' * 78) -ForegroundColor DarkGray

        if ($PassThru) {

            [pscustomobject]@{

                PSTypeName = 'GCH.VMware.AlarmHistoryCollection'

                Status = $CollectionStatus

                Start = $Start
                Finish = $Finish

                CollectionUtc = [datetime]::UtcNow

                VMCount = $SuccessfulTargets.Count

                AlarmEventCount = $AlarmHistory.Count

                CriticalTransitionCount = (
                    $CriticalTransitions.Count
                )

                WarningTransitionCount = (
                    $WarningTransitions.Count
                )

                ReturnToGreenCount = (
                    $NormalTransitions.Count
                )

                RelatedEventCount = $RelatedEvents.Count

                CollectionIssueCount = $Issues.Count

                ExecutionSeconds = [math]::Round(
                    $Timer.Elapsed.TotalSeconds,2
                )

                AlarmHistory = $AlarmHistory

                CriticalTransitions = $CriticalTransitions

                WarningTransitions = $WarningTransitions

                ReturnToGreenTransitions = $NormalTransitions

                RelatedEvents = @(
                    $RelatedEvents.ToArray() |
                        Sort-Object EventTime -Descending
                )

                RawEvents = $RawEvents.ToArray()

                TargetSummary = $TargetSummary.ToArray()

                CollectionIssues = $Issues.ToArray()
            }
        }
        else {

            $AlarmHistory
        }
    }
}



function Import-GCHWindowsPerformanceDependency {
    <#
    .SYNOPSIS
        Loads the Windows Performance module when required.

    .DESCRIPTION
        Checks whether the Windows Performance module is
        already loaded and imports it into global scope
        when necessary.

        Does not reload or remove an existing module.

    .EXAMPLE
        Import-GCHWindowsPerformanceDependency
    #>

    [CmdletBinding()]
    param (
        [string]$Path = $script:GCHWindowsPerformanceModulePath
    )

    $Timer = [System.Diagnostics.Stopwatch]::StartNew()

    $Status = 'Unavailable'
    $ErrorMessage = $null
    $Module = $null
    $PreviouslyLoaded = $false

    try {

        $Module = Get-Module -Name 'GCH-Performance' |
            Select-Object -First 1

        if ($Module) {

            $PreviouslyLoaded = $true

            Write-Verbose 'Windows Performance module already loaded.'
        }
        else {

            if (-not (
                Test-Path -LiteralPath $Path -PathType Leaf
            )) {
                throw "Windows Performance module not found: $Path"
            }

            $Module = Import-Module `
                -Name $Path `
                -Global `
                -PassThru `
                -ErrorAction Stop |
                Where-Object Name -eq 'GCH-Performance' |
                Select-Object -First 1
        }

        if (-not $Module) {
            throw 'Windows Performance module could not be resolved.'
        }

        $RequiredCommands = @(
            'Invoke-GCHWindowsPerformanceMonitor'
            'Export-GCHWindowsPerformanceReport'
        )

        foreach ($Command in $RequiredCommands) {

            if (-not $Module.ExportedCommands.ContainsKey($Command)) {

                throw "Required Windows function unavailable: $Command"
            }
        }

        $Status = if ($PreviouslyLoaded) {
            'AlreadyLoaded'
        }
        else {
            'Imported'
        }
    }
    catch {

        $ErrorMessage = $_.Exception.Message

        Write-Warning $ErrorMessage
    }

    $Timer.Stop()

    [pscustomobject]@{
        ModuleName       = 'GCH-Performance'
        ModulePath       = if ($Module) {
            $Module.Path
        }
        else {
            $Path
        }

        Status           = $Status
        Available        = $Status -in 'Imported','AlreadyLoaded'
        PreviouslyLoaded = $PreviouslyLoaded

        ExecutionSeconds = [math]::Round(
            $Timer.Elapsed.TotalSeconds, 2
        )

        Error            = $ErrorMessage
    }
}





function Get-GCHVMSnapshot {
    <#
    .SYNOPSIS
        Collects VMware snapshot inventory across GCH vCenters.

    .DESCRIPTION
        Retrieves snapshot metadata directly from VMware
        inventory views, including snapshot age, tree depth,
        power state and consolidation requirements.

        Optionally retrieves snapshot size information.

        Read-only. Does not create, remove, revert or
        consolidate snapshots.

    .EXAMPLE
        Get-GCHVMSnapshot

    .EXAMPLE
        Get-GCHVMSnapshot -Site GCUH -IncludeSize

    .EXAMPLE
        Get-GCHVMSnapshot -MinimumAgeDays 3 |
            Out-GridView

    .EXAMPLE
        Get-GCHVMSnapshot -Site All -IncludeSize -PassThru
    #>

    [CmdletBinding()]
    param (
        [ValidateSet('All','GCUH','ROBINA')]
        [string]$Site = 'All',

        [object[]]$VIServer,

        [string[]]$VMName,

        [ValidateRange(0,36500)]
        [double]$MinimumAgeDays = 0,

        [switch]$IncludeSize,

        [switch]$NoPrompt,

        [switch]$PassThru
    )

    if ($VIServer -and $Site -ne 'All') {
        throw 'Specify VIServer or Site, not both.'
    }

    $Timer = [System.Diagnostics.Stopwatch]::StartNew()
    $CollectionUtc = [datetime]::UtcNow

    $Results = New-Object `
        'System.Collections.Generic.List[object]'

    $Issues = New-Object `
        'System.Collections.Generic.List[object]'

    $SiteSummary = New-Object `
        'System.Collections.Generic.List[object]'

    $Consolidation = New-Object `
        'System.Collections.Generic.List[object]'

    # =============================================
    # Internal helpers
    # =============================================

    function Get-SnapshotSiteName {
        param ([string]$Name)

        switch -Regex ($Name) {
            'vcsgch' { return 'GCUH' }
            'vcsrob' { return 'ROBINA' }
            default  { return 'Unknown' }
        }
    }

    function Add-SnapshotIssue {
        param (
            [string]$ServerName,
            [string]$VM,
            [string]$Stage,
            [string]$Message
        )

        [void]$Issues.Add(
            [pscustomobject]@{
                vCenter      = $ServerName
                VMName       = $VM
                Stage        = $Stage
                Message      = $Message
                TimestampUtc = [datetime]::UtcNow
            }
        )
    }

    function Convert-SnapshotTimeUtc {
        param ([datetime]$Time)

        if ($Time.Kind -eq
            [DateTimeKind]::Unspecified) {

            return $null
        }

        return $Time.ToUniversalTime()
    }

    function Get-SnapshotReference {
        param ([string]$Text)

        $References = @(
            [regex]::Matches(
                $Text,
                '(?i)\b(?:QH-)?(?:RITM|CHG|INC|REQ|TASK|SCTASK)\d+\b'
            ) |
            ForEach-Object {
                $_.Value.ToUpperInvariant()
            } |
            Sort-Object -Unique
        )

        return ($References -join ', ')
    }

    function Get-SnapshotCategory {
        param ([string]$Text)

        switch -Regex ($Text) {

            'rubrik|backup|veeam' {
                return 'PossibleBackup'
            }

            'patch|CVE-\d{4}|windows update' {
                return 'Patching'
            }

            'upgrade|java|application update' {
                return 'ApplicationMaintenance'
            }

            'RITM\d+|CHG\d+|REQ\d+' {
                return 'ChangeRelated'
            }

            default {
                return 'Unclassified'
            }
        }
    }

    function Expand-SnapshotTree {
        param (
            $Nodes,
            [int]$Depth = 1,
            [string]$ParentId
        )

        foreach ($Node in $Nodes) {

            if (-not $Node) {
                continue
            }

            [pscustomobject]@{
                Node             = $Node
                Depth            = $Depth
                ParentSnapshotId = $ParentId
            }

            if ($Node.ChildSnapshotList) {

                Expand-SnapshotTree `
                    -Nodes $Node.ChildSnapshotList `
                    -Depth ($Depth + 1) `
                    -ParentId $Node.Snapshot.Value
            }
        }
    }

    # =============================================
    # Connect to vCenters
    # =============================================

    Write-Host ''

    Write-Host `
        'GCH Infrastructure | VMware Snapshot Collection' `
        -ForegroundColor Cyan

    Write-Host ('-' * 78) `
        -ForegroundColor DarkGray

    Write-Host (
        '{0,-32} {1}' -f
        'Include snapshot sizes', $IncludeSize.IsPresent
    )

    Write-Host (
        '{0,-32} {1}' -f
        'Minimum snapshot age', $MinimumAgeDays
    )

    if ($VIServer) {
        $RequestedConnections = @($VIServer)
    }
    else {
        $RequestedConnections = @(
            Connect-GCHVMware `
                -Site $Site `
                -NoPrompt:$NoPrompt
        )
    }

    $Connections = @(
        $RequestedConnections |
            Where-Object {
                $_ -and $_.IsConnected
            } |
            Sort-Object Name -Unique
    )

    if ($VIServer) {

        foreach ($Connection in $RequestedConnections) {

            if (-not $Connection -or
                -not $Connection.IsConnected) {

                Add-SnapshotIssue `
                    -ServerName $Connection.Name `
                    -Stage Connection `
                    -Message 'Supplied vCenter is not connected.'
            }
        }
    }
    else {

        $RequestedSites = if ($Site -eq 'All') {
            @('GCUH','ROBINA')
        }
        else {
            @($Site)
        }

        $ConnectedSites = @(
            $Connections |
                ForEach-Object {
                    Get-SnapshotSiteName $_.Name
                }
        )

        foreach ($RequestedSite in $RequestedSites) {

            if ($RequestedSite -notin $ConnectedSites) {

                Add-SnapshotIssue `
                    -ServerName $RequestedSite `
                    -Stage Connection `
                    -Message 'Requested vCenter is unavailable.'

                [void]$SiteSummary.Add(
                    [pscustomobject]@{
                        Site                  = $RequestedSite
                        vCenter               = $null
                        Status                = 'NotConnected'
                        VMsScanned            = $null
                        VMsWithSnapshots      = $null
                        SnapshotsDiscovered   = $null
                        SnapshotsReturned     = 0
                        ConsolidationRequired = $null
                    }
                )
            }
        }
    }

    # =============================================
    # Collect each vCenter
    # =============================================

    foreach ($VC in $Connections) {

        $SiteName = Get-SnapshotSiteName $VC.Name

        $InitialIssueCount = $Issues.Count
        $InitialResultCount = $Results.Count

        $VMsWithSnapshots = 0
        $SnapshotsDiscovered = 0
        $ConsolidationCount = 0

        Write-Host ''
        Write-Host "$SiteName | $($VC.Name)" `
            -ForegroundColor Cyan

        try {

            $SI = Get-View `
                -Id ServiceInstance `
                -Server $VC `
                -ErrorAction Stop

            $InstanceUuid = $SI.Content.About.InstanceUuid

            if (-not $InstanceUuid) {
                $InstanceUuid = $VC.Name
            }

            $Views = @(
                Get-View `
                    -Server $VC `
                    -ViewType VirtualMachine `
                    -Property Name,
                              Snapshot,
                              Runtime.PowerState,
                              Runtime.ConsolidationNeeded `
                    -ErrorAction Stop
            )

            if ($VMName) {

                $Views = @(
                    foreach ($View in $Views) {

                        foreach ($Pattern in $VMName) {

                            if ($View.Name -like $Pattern) {
                                $View
                                break
                            }
                        }
                    }
                )
            }
        }
        catch {

            Add-SnapshotIssue `
                -ServerName $VC.Name `
                -Stage Inventory `
                -Message $_.Exception.Message

            Write-Warning $_.Exception.Message

            [void]$SiteSummary.Add(
                [pscustomobject]@{
                    Site                  = $SiteName
                    vCenter               = $VC.Name
                    Status                = 'Failed'
                    VMsScanned            = $null
                    VMsWithSnapshots      = $null
                    SnapshotsDiscovered   = $null
                    SnapshotsReturned     = 0
                    ConsolidationRequired = $null
                }
            )

            continue
        }

        foreach ($View in $Views) {

            $VMId = "VirtualMachine-$($View.MoRef.Value)"

            $Tree = @(
                Expand-SnapshotTree `
                    -Nodes $View.Snapshot.RootSnapshotList
            )

            if ($View.Runtime.ConsolidationNeeded) {

                $ConsolidationCount++

                [void]$Consolidation.Add(
                    [pscustomobject]@{
                        Site          = $SiteName
                        vCenter       = $VC.Name
                        VMName        = $View.Name
                        VMId          = $VMId
                        PowerState    = [string]$View.Runtime.PowerState
                        SnapshotCount = $Tree.Count

                        RecommendedAction = (
                            'Review disk consolidation status, ' +
                            'backup activity and datastore capacity.'
                        )
                    }
                )
            }

            if ($Tree.Count -eq 0) {
                continue
            }

            $VMsWithSnapshots++
            $SnapshotsDiscovered += $Tree.Count

            $SizeCache = @{}
            $SizeQueryFailed = $false
            $SizeWarning = $false

            # =====================================
            # Optional size collection
            # =====================================

            if ($IncludeSize) {

                try {

                    $VM = Get-VM `
                        -Id $VMId `
                        -Server $VC `
                        -ErrorAction Stop

                    $SizeWarnings = @()

                    $Detailed = @(
                        Get-Snapshot `
                            -VM $VM `
                            -Server $VC `
                            -WarningVariable SizeWarnings `
                            -ErrorAction Stop
                    )

                    if ($SizeWarnings.Count -gt 0) {

                        $SizeWarning = $true

                        Add-SnapshotIssue `
                            -ServerName $VC.Name `
                            -VM $View.Name `
                            -Stage SnapshotSize `
                            -Message ($SizeWarnings -join '; ')
                    }

                    foreach ($Detail in $Detailed) {

                        $SizeCache[$Detail.Id] = $Detail.SizeGB
                    }
                }
                catch {

                    $SizeQueryFailed = $true

                    Add-SnapshotIssue `
                        -ServerName $VC.Name `
                        -VM $View.Name `
                        -Stage SnapshotSize `
                        -Message $_.Exception.Message
                }
            }

            # =====================================
            # Process each snapshot
            # =====================================

            foreach ($Entry in $Tree) {

                $Node = $Entry.Node

                $CreatedUtc = Convert-SnapshotTimeUtc `
                    $Node.CreateTime

                $AgeHours = $null
                $AgeDays = $null
                $AgeStatus = 'Known'

                if ($null -eq $CreatedUtc) {

                    $AgeStatus = 'TimezoneUnspecified'
                }
                elseif ($CreatedUtc -gt $CollectionUtc) {

                    $AgeStatus = 'FutureTimestamp'
                }
                else {

                    $AgeHours = (
                        $CollectionUtc - $CreatedUtc
                    ).TotalHours

                    $AgeDays = $AgeHours / 24
                }

                if ($AgeStatus -ne 'Known') {

                    Add-SnapshotIssue `
                        -ServerName $VC.Name `
                        -VM $View.Name `
                        -Stage TimestampValidation `
                        -Message (
                            "$($Node.Name): $AgeStatus"
                        )
                }

                if ($MinimumAgeDays -gt 0 -and
                    $null -ne $AgeDays -and
                    $AgeDays -lt $MinimumAgeDays) {

                    continue
                }

                $SnapshotId = $Node.Snapshot.Value

                $PowerCLIId = (
                    "VirtualMachineSnapshot-$SnapshotId"
                )

                $SizeGB = $null
                $SizeMB = $null
                $SizeStatus = 'NotRequested'

                if ($IncludeSize) {

                    if ($SizeQueryFailed) {

                        $SizeStatus = 'QueryFailed'
                    }
                    elseif ($SizeWarning) {

                        $SizeStatus = 'Unverified'
                    }
                    elseif (
                        $SizeCache.ContainsKey($PowerCLIId) -and
                        $null -ne $SizeCache[$PowerCLIId] -and
                        $SizeCache[$PowerCLIId] -gt 0
                    ) {

                        $SizeGB = [double]$SizeCache[$PowerCLIId]

                        $SizeMB = [math]::Round(
                            $SizeGB * 1024, 2
                        )

                        $SizeStatus = 'Reported'
                    }
                    else {

                        $SizeStatus = 'UnavailableOrZero'
                    }
                }

                $Text = '{0} {1}' -f `
                    $Node.Name,
                    $Node.Description

                $Record = [pscustomobject]@{

                    PSTypeName = 'GCH.VMware.Snapshot'

                    Site    = $SiteName
                    vCenter = $VC.Name

                    vCenterInstanceUuid = $InstanceUuid

                    VMName = $View.Name
                    VMId   = $VMId

                    SnapshotName = $Node.Name
                    SnapshotId   = $SnapshotId

                    SnapshotIdentity = '{0}|{1}|{2}' -f `
                        $InstanceUuid,
                        $VMId,
                        $SnapshotId

                    Description = $Node.Description

                    Reference = Get-SnapshotReference $Text
                    Category  = Get-SnapshotCategory $Text

                    CreatedRaw = $Node.CreateTime
                    CreatedUtc = $CreatedUtc

                    CreatedLocal = if ($null -ne $CreatedUtc) {
                        $CreatedUtc.ToLocalTime()
                    }
                    else {
                        $null
                    }

                    TimestampKind = [string]$Node.CreateTime.Kind

                    AgeHours = if ($null -ne $AgeHours) {
                        [math]::Round($AgeHours,2)
                    }
                    else {
                        $null
                    }

                    AgeDays = if ($null -ne $AgeDays) {
                        [math]::Round($AgeDays,4)
                    }
                    else {
                        $null
                    }

                    AgeStatus = $AgeStatus

                    SizeGB = $SizeGB
                    SizeMB = $SizeMB

                    SizeStatus = $SizeStatus

                    ChainDepth = $Entry.Depth

                    ParentSnapshotId = $Entry.ParentSnapshotId

                    SnapshotCount = $Tree.Count

                    IsCurrent = (
                        $SnapshotId -eq
                        $View.Snapshot.CurrentSnapshot.Value
                    )

                    SnapshotPowerState = [string]$Node.State

                    VMPowerState = [string]$View.Runtime.PowerState

                    Quiesced = $Node.Quiesced

                    ConsolidationNeeded = (
                        $View.Runtime.ConsolidationNeeded
                    )

                    CreatedBy = $null
                    CreatorStatus = 'NotRequested'

                    CollectedUtc = $CollectionUtc
                }

                [void]$Results.Add($Record)
            }
        }

        $Status = 'Success'

        if ($Issues.Count -gt $InitialIssueCount) {
            $Status = 'Partial'
        }

        [void]$SiteSummary.Add(
            [pscustomobject]@{
                Site                  = $SiteName
                vCenter               = $VC.Name
                Status                = $Status
                VMsScanned            = $Views.Count
                VMsWithSnapshots      = $VMsWithSnapshots
                SnapshotsDiscovered   = $SnapshotsDiscovered
                SnapshotsReturned     = (
                    $Results.Count - $InitialResultCount
                )
                ConsolidationRequired = $ConsolidationCount
            }
        )

        Write-Host "  VMs scanned:           $($Views.Count)"
        Write-Host "  VMs with snapshots:    $VMsWithSnapshots"
        Write-Host "  Snapshots discovered:  $SnapshotsDiscovered"
        Write-Host "  Consolidation needed:  $ConsolidationCount"
        Write-Host "  Collection status:     $Status"
    }

    # =============================================
    # Consolidate results
    # =============================================

    $Snapshots = @(
        $Results.ToArray() |
            Sort-Object `
                @{Expression={
                    if ($null -eq $_.AgeDays) {
                        -1
                    }
                    else {
                        $_.AgeDays
                    }
                };Descending=$true}
    )

    $OlderThan72Hours = @(
        $Snapshots |
            Where-Object {
                $null -ne $_.AgeHours -and
                $_.AgeHours -ge 72
            }
    )

    $KnownSizes = @(
        $Snapshots |
            Where-Object SizeStatus -eq 'Reported'
    )

    $TotalSizeGB = $null

    if ($KnownSizes.Count -gt 0) {

        $TotalSizeGB = [math]::Round(
            ($KnownSizes |
                Measure-Object SizeGB -Sum).Sum,
            2
        )
    }

    $SuccessfulSites = @(
        $SiteSummary.ToArray() |
            Where-Object {
                $_.Status -in 'Success','Partial'
            }
    )

    $Status = 'Success'

    if ($SuccessfulSites.Count -eq 0) {

        $Status = 'Failed'
    }
    elseif ($Issues.Count -gt 0) {

        $Status = 'Partial'
    }

    $Timer.Stop()

    Write-Host ''
    Write-Host ('-' * 78) -ForegroundColor DarkGray

    $Summary = [ordered]@{
        'Collection status'     = $Status
        'vCenters connected'    = $Connections.Count
        'vCenters collected'    = $SuccessfulSites.Count
        'Snapshots returned'    = $Snapshots.Count
        'Snapshots >= 72 hours' = $OlderThan72Hours.Count
        'VMs needing consolidation' = $Consolidation.Count
        'Known snapshot sizes'  = $KnownSizes.Count
        'Reported size GB'      = $TotalSizeGB
        'Collection issues'     = $Issues.Count
        'Execution time'        = (
            '{0:N2} seconds' -f $Timer.Elapsed.TotalSeconds
        )
    }

    foreach ($Item in $Summary.GetEnumerator()) {

        Write-Host (
            '{0,-32} {1}' -f
            $Item.Key,
            $Item.Value
        )
    }

    Write-Host ('-' * 78) -ForegroundColor DarkGray

    if ($Status -ne 'Success') {
        Write-Warning 'Review collection issues using -PassThru.'
    }

    if ($PassThru) {

        [pscustomobject]@{

            PSTypeName = 'GCH.VMware.SnapshotCollection'

            Status        = $Status
            CollectionUtc = $CollectionUtc

            vCentersConnected = $Connections.Count
            vCentersCollected = $SuccessfulSites.Count

            SnapshotCount = $Snapshots.Count

            OlderThan72HoursCount = $OlderThan72Hours.Count

            ConsolidationRequiredCount = $Consolidation.Count

            KnownSizeCount = $KnownSizes.Count

            ReportedTotalSizeGB = $TotalSizeGB

            CollectionIssueCount = $Issues.Count

            ExecutionSeconds = [math]::Round(
                $Timer.Elapsed.TotalSeconds,2
            )

            Snapshots = $Snapshots

            OlderThan72Hours = $OlderThan72Hours

            ConsolidationRequired = $Consolidation.ToArray()

            SiteSummary = $SiteSummary.ToArray()

            CollectionIssues = $Issues.ToArray()
        }
    }
    else {

        $Snapshots
    }
}




function Get-GCHVMSnapshotCreator {
    <#
    .SYNOPSIS
        Identifies probable VMware snapshot creators.

    .DESCRIPTION
        Correlates snapshot creation timestamps with
        historical vCenter snapshot creation events.

        Preserves the original snapshot properties and
        adds creator attribution evidence.

        Attribution is conservative. Timestamp matches
        are reported as Probable, not Confirmed.

        Read-only.

    .EXAMPLE
        $Collection.Snapshots |
            Get-GCHVMSnapshotCreator

    .EXAMPLE
        $Collection.Snapshots |
            Get-GCHVMSnapshotCreator -PassThru

    .EXAMPLE
        $Collection.Snapshots |
            Get-GCHVMSnapshotCreator `
                -VIServer $VCs `
                -MatchToleranceSeconds 60 `
                -PassThru
    #>

    [CmdletBinding()]
    param (
        [Parameter(
            Mandatory,
            ValueFromPipeline
        )]
        [object[]]$InputObject,

        [object[]]$VIServer,

        [ValidateRange(1,60)]
        [int]$SearchWindowMinutes = 5,

        [ValidateRange(1,3600)]
        [int]$MatchToleranceSeconds = 60,

        [switch]$NoPrompt,

        [switch]$PassThru
    )

    begin {

        $InputRecords = New-Object `
            'System.Collections.Generic.List[object]'

        $Results = New-Object `
            'System.Collections.Generic.List[object]'

        $Issues = New-Object `
            'System.Collections.Generic.List[object]'

        $Timer = [System.Diagnostics.Stopwatch]::StartNew()

        $CollectionUtc = [datetime]::UtcNow

        if ($MatchToleranceSeconds -gt
            ($SearchWindowMinutes * 60)) {

            throw (
                'Match tolerance cannot exceed ' +
                'the search window.'
            )
        }
    }

    process {

        foreach ($Record in $InputObject) {

            if ($null -ne $Record) {
                [void]$InputRecords.Add($Record)
            }
        }
    }

    end {

        # =========================================
        # Connect to vCenters
        # =========================================

        Write-Host ''

        Write-Host `
            'GCH Infrastructure | Snapshot Creator Attribution' `
            -ForegroundColor Cyan

        Write-Host ('-' * 78) `
            -ForegroundColor DarkGray

        Write-Host (
            '{0,-32} {1}' -f
            'Snapshots received',
            $InputRecords.Count
        )

        Write-Host (
            '{0,-32} {1} minutes' -f
            'Search window (+/-)',
            $SearchWindowMinutes
        )

        Write-Host (
            '{0,-32} {1} seconds' -f
            'Matching tolerance',
            $MatchToleranceSeconds
        )

        if ($VIServer) {

            $Connections = @(
                $VIServer |
                    Where-Object IsConnected
            )
        }
        else {

            $Connections = @(
                Connect-GCHVMware `
                    -Site All `
                    -NoPrompt:$NoPrompt |
                Where-Object IsConnected
            )
        }

        $ConnectionCache = @{}

        foreach ($Connection in $Connections) {

            $ConnectionCache[$Connection.Name] = `
                $Connection
        }

        $VMCache = @{}
        $EventCache = @{}

        # =========================================
        # Process snapshots
        # =========================================

        $Index = 0

        foreach ($Snapshot in $InputRecords) {

            $Index++

            Write-Progress `
                -Activity 'Snapshot creator attribution' `
                -Status (
                    "[$Index/$($InputRecords.Count)] " +
                    "$($Snapshot.VMName)"
                ) `
                -PercentComplete (
                    $Index / $InputRecords.Count * 100
                )

            $Record = [ordered]@{}

            foreach ($Property in
                $Snapshot.PSObject.Properties) {

                $Record[$Property.Name] = $Property.Value
            }

            $Record['CreatedBy'] = $null
            $Record['CreatorStatus'] = 'NotFound'
            $Record['CreatorEventUtc'] = $null
            $Record['CreatorEventKey'] = $null
            $Record['CreatorTaskKey'] = $null
            $Record['CreatorChainId'] = $null
            $Record['CreatorDifferenceSeconds'] = $null
            $Record['CreatorMatchingEvents'] = 0
            $Record['CreatorCandidateEvents'] = @()
            $Record['CreatorError'] = $null

            try {

                # =================================
                # Validate snapshot timestamp
                # =================================

                if (
                    $Snapshot.AgeStatus -ne 'Known' -or
                    $null -eq $Snapshot.CreatedUtc -or
                    $Snapshot.CreatedUtc.Kind -ne
                        [DateTimeKind]::Utc
                ) {

                    $Record['CreatorStatus'] = `
                        'TimestampUnavailable'

                    [void]$Results.Add(
                        [pscustomobject]$Record
                    )

                    continue
                }

                # =================================
                # Validate vCenter connection
                # =================================

                if (-not $ConnectionCache.ContainsKey(
                    $Snapshot.vCenter
                )) {

                    $Record['CreatorStatus'] = `
                        'ConnectionUnavailable'

                    throw 'vCenter connection unavailable.'
                }

                $VC = $ConnectionCache[
                    $Snapshot.vCenter
                ]

                $VMKey = '{0}|{1}' -f `
                    $VC.Name,
                    $Snapshot.VMId

                # =================================
                # Cache VM objects
                # =================================

                if (-not $VMCache.ContainsKey($VMKey)) {

                    $VMCache[$VMKey] = Get-VM `
                        -Id $Snapshot.VMId `
                        -Server $VC `
                        -ErrorAction Stop
                }

                $VM = $VMCache[$VMKey]

                # =================================
                # Determine event search window
                # =================================

                $StartUtc = $Snapshot.CreatedUtc.AddMinutes(
                    -$SearchWindowMinutes
                )

                $FinishUtc = $Snapshot.CreatedUtc.AddMinutes(
                    $SearchWindowMinutes
                )

                if ($FinishUtc -gt [datetime]::UtcNow) {
                    $FinishUtc = [datetime]::UtcNow
                }

                $EventCacheKey = '{0}|{1}|{2}' -f `
                    $VMKey,
                    $StartUtc.Ticks,
                    $FinishUtc.Ticks

                # =================================
                # Retrieve snapshot creation events
                # =================================

                if (-not $EventCache.ContainsKey(
                    $EventCacheKey
                )) {

                    $EventCache[$EventCacheKey] = @(
                        Get-VIEvent `
                            -Entity $VM `
                            -Start $StartUtc.ToLocalTime() `
                            -Finish $FinishUtc.ToLocalTime() `
                            -Server $VC `
                            -ErrorAction Stop |
                        Where-Object {
                            $_.Info.DescriptionId -eq
                                'VirtualMachine.createSnapshot'
                        }
                    )
                }

                $Events = @(
                    $EventCache[$EventCacheKey]
                )

                $UnknownTimestampCount = 0

                # =================================
                # Build attribution candidates
                # =================================

                $Candidates = @(
                    foreach ($Event in $Events) {

                        # Validate the task's target VM
                        if (
                            -not $Event.Info.Entity -or
                            $Event.Info.Entity.Value -ne
                                $VM.ExtensionData.MoRef.Value
                        ) {
                            continue
                        }

                        if ($Event.CreatedTime.Kind -eq
                            [DateTimeKind]::Unspecified) {

                            $UnknownTimestampCount++
                            continue
                        }

                        $EventUtc = `
                            $Event.CreatedTime.ToUniversalTime()

                        $Difference = [math]::Abs(
                            (
                                $EventUtc -
                                $Snapshot.CreatedUtc
                            ).TotalSeconds
                        )

                        if ($Difference -gt
                            $MatchToleranceSeconds) {
                            continue
                        }

                        [pscustomobject]@{

                            UserName = $Event.UserName

                            EventUtc = $EventUtc

                            DifferenceSeconds = $Difference

                            EventKey = $Event.Key

                            TaskKey = $Event.Info.Key

                            ChainId = $Event.ChainId
                        }
                    }
                )

                # Remove duplicate task records
                $Candidates = @(
                    $Candidates |
                        Sort-Object DifferenceSeconds |
                        Group-Object TaskKey |
                        ForEach-Object {
                            $_.Group |
                                Select-Object -First 1
                        }
                )

                $Record['CreatorCandidateEvents'] = `
                    $Candidates

                $Record['CreatorMatchingEvents'] = `
                    $Candidates.Count

                # =================================
                # Determine attribution confidence
                # =================================

                if ($UnknownTimestampCount -gt 0) {

                    $Record['CreatorStatus'] = `
                        'TimestampUncertain'
                }
                elseif ($Candidates.Count -eq 0) {

                    $Record['CreatorStatus'] = 'NotFound'
                }
                elseif ($Candidates.Count -gt 1) {

                    $Record['CreatorStatus'] = 'Ambiguous'
                }
                else {

                    $Best = $Candidates[0]

                    $Record['CreatorEventUtc'] = `
                        $Best.EventUtc

                    $Record['CreatorEventKey'] = `
                        $Best.EventKey

                    $Record['CreatorTaskKey'] = `
                        $Best.TaskKey

                    $Record['CreatorChainId'] = `
                        $Best.ChainId

                    $Record['CreatorDifferenceSeconds'] = `
                        [math]::Round(
                            $Best.DifferenceSeconds, 3
                        )

                    if ([string]::IsNullOrWhiteSpace(
                        $Best.UserName
                    )) {

                        $Record['CreatorStatus'] = `
                            'UsernameUnavailable'
                    }
                    else {

                        $Record['CreatedBy'] = `
                            $Best.UserName

                        $Record['CreatorStatus'] = `
                            'Probable'
                    }
                }
            }
            catch {

                if ($Record['CreatorStatus'] -ne
                    'ConnectionUnavailable') {

                    $Record['CreatorStatus'] = `
                        'QueryFailed'
                }

                $Record['CreatorError'] = `
                    $_.Exception.Message

                [void]$Issues.Add(
                    [pscustomobject]@{
                        Site = $Snapshot.Site
                        vCenter = $Snapshot.vCenter
                        VMName = $Snapshot.VMName
                        SnapshotId = $Snapshot.SnapshotId
                        Stage = 'CreatorAttribution'
                        Message = $_.Exception.Message
                    }
                )
            }

            [void]$Results.Add(
                [pscustomobject]$Record
            )
        }

        Write-Progress `
            -Activity 'Snapshot creator attribution' `
            -Completed

        # =========================================
        # Detect shared creation event matches
        # =========================================

        $SharedEvents = @(
            $Results.ToArray() |
                Where-Object {
                    $_.CreatorStatus -eq 'Probable' -and
                    $null -ne $_.CreatorEventKey
                } |
                Group-Object {
                    '{0}|{1}' -f
                        $_.vCenterInstanceUuid,
                        $_.CreatorEventKey
                } |
                Where-Object Count -gt 1
        )

        foreach ($Group in $SharedEvents) {

            foreach ($Record in $Group.Group) {

                $Record.CreatedBy = $null

                $Record.CreatorStatus = `
                    'SharedEventAmbiguous'
            }
        }

        # =========================================
        # Consolidate attribution results
        # =========================================

        $Snapshots = $Results.ToArray()

        $Attributed = @(
            $Snapshots |
                Where-Object CreatorStatus -eq 'Probable'
        )

        $Unattributed = @(
            $Snapshots |
                Where-Object CreatorStatus -ne 'Probable'
        )

        $CoveragePercent = if ($Snapshots.Count -gt 0) {

            [math]::Round(
                $Attributed.Count /
                $Snapshots.Count * 100, 2
            )
        }
        else {
            $null
        }

        $Status = if ($Snapshots.Count -eq 0) {

            'NoSnapshots'
        }
        elseif ($Attributed.Count -eq $Snapshots.Count) {

            'Success'
        }
        elseif ($Issues.Count -eq $Snapshots.Count) {

            'Failed'
        }
        else {

            'PartialCoverage'
        }

        $Timer.Stop()

        Write-Host ''

        Write-Host ('-' * 78) `
            -ForegroundColor DarkGray

        $Summary = [ordered]@{

            'Attribution status' = $Status

            'Snapshots assessed' = $Snapshots.Count

            'Probable creators' = $Attributed.Count

            'Unattributed snapshots' = $Unattributed.Count

            'Attribution coverage' = if (
                $null -ne $CoveragePercent
            ) {
                "$CoveragePercent%"
            }
            else {
                'N/A'
            }

            'Collection issues' = $Issues.Count

            'Execution time' = (
                '{0:N2} seconds' -f
                $Timer.Elapsed.TotalSeconds
            )
        }

        foreach ($Item in $Summary.GetEnumerator()) {

            Write-Host (
                '{0,-32} {1}' -f
                $Item.Key,
                $Item.Value
            )
        }

        Write-Host ('-' * 78) `
            -ForegroundColor DarkGray

        if ($PassThru) {

            [pscustomobject]@{

                PSTypeName = `
                    'GCH.VMware.SnapshotCreatorCollection'

                Status = $Status

                CollectionUtc = $CollectionUtc

                SnapshotCount = $Snapshots.Count

                AttributedCount = $Attributed.Count

                UnattributedCount = $Unattributed.Count

                CoveragePercent = $CoveragePercent

                CollectionIssueCount = $Issues.Count

                ExecutionSeconds = [math]::Round(
                    $Timer.Elapsed.TotalSeconds, 2
                )

                Snapshots = $Snapshots

                AttributedSnapshots = $Attributed

                UnattributedSnapshots = $Unattributed

                StatusSummary = @(
                    $Snapshots |
                        Group-Object CreatorStatus |
                        Select-Object Name, Count
                )

                CollectionIssues = $Issues.ToArray()
            }
        }
        else {

            $Snapshots
        }
    }
}





function Get-GCHVMSnapshotAssessment {
    <#
    .SYNOPSIS
        Assesses VMware snapshots against GCH retention policies.

    .DESCRIPTION
        Evaluates previously collected snapshot information
        and provides operational review priorities,
        retention assessments and engineering guidance.

        No vCenter connection is required.

        Preserves original snapshot properties.

        Read-only. Does not remove, revert or consolidate
        snapshots.

    .EXAMPLE
        $FullCreatorCollection.Snapshots |
            Get-GCHVMSnapshotAssessment

    .EXAMPLE
        $FullCreatorCollection.Snapshots |
            Get-GCHVMSnapshotAssessment -PassThru

    .EXAMPLE
        $FullCreatorCollection.Snapshots |
            Get-GCHVMSnapshotAssessment `
                -ConsolidationRequired $FullSnapshotCollection.ConsolidationRequired `
                -LargeSnapshotGB 50 `
                -PassThru
    #>

    [CmdletBinding()]
    param (
        [Parameter(ValueFromPipeline)]
        [AllowEmptyCollection()]
        [object[]]$InputObject,

        [object[]]$ConsolidationRequired = @(),

        [ValidateRange(1,876000)]
        [double]$WarningAgeHours = 24,

        [ValidateRange(1,876000)]
        [double]$HighAgeHours = 72,

        [ValidateRange(1,876000)]
        [double]$UrgentAgeHours = 168,

        [ValidateRange(1,876000)]
        [double]$ApproachingRetentionHours = 24,

        [ValidateRange(0.01,1000000)]
        [double]$LargeSnapshotGB = 50,

        [ValidateRange(2,1000)]
        [int]$SnapshotCountThreshold = 3,

        [ValidateRange(2,1000)]
        [int]$ChainDepthThreshold = 3,

        [switch]$PassThru
    )

    begin {

        $Timer = [System.Diagnostics.Stopwatch]::StartNew()

        $AssessmentUtc = [datetime]::UtcNow

        $Records = New-Object `
            'System.Collections.Generic.List[object]'

        $Results = New-Object `
            'System.Collections.Generic.List[object]'

        if (
            $WarningAgeHours -ge $HighAgeHours -or
            $HighAgeHours -ge $UrgentAgeHours
        ) {

            throw 'Age thresholds must be in ascending order.'
        }

        if ($ApproachingRetentionHours -gt $HighAgeHours) {

            throw 'Approaching retention window exceeds retention limit.'
        }
    }

    process {

        foreach ($Snapshot in $InputObject) {

            if ($null -ne $Snapshot) {
                [void]$Records.Add($Snapshot)
            }
        }
    }

    end {

        Write-Host ''

        Write-Host `
            'GCH Infrastructure | VMware Snapshot Assessment' `
            -ForegroundColor Cyan

        Write-Host ('-' * 78) `
            -ForegroundColor DarkGray

        $Settings = [ordered]@{

            'Snapshots received' = $Records.Count

            'Warning age' = "$WarningAgeHours hours"

            'Retention limit' = "$HighAgeHours hours"

            'Urgent age' = "$UrgentAgeHours hours"

            'Approaching retention' = (
                "$ApproachingRetentionHours hours"
            )

            'Large snapshot threshold' = (
                "$LargeSnapshotGB GB"
            )

            'Snapshot count threshold' = (
                $SnapshotCountThreshold
            )

            'Chain depth threshold' = (
                $ChainDepthThreshold
            )
        }

        foreach ($Setting in $Settings.GetEnumerator()) {

            Write-Host (
                '{0,-32} {1}' -f
                $Setting.Key,
                $Setting.Value
            )
        }

        # =========================================
        # Assess each snapshot
        # =========================================

        foreach ($Snapshot in $Records) {

            $Record = [ordered]@{}

            foreach ($Property in
                $Snapshot.PSObject.Properties) {

                $Record[$Property.Name] = $Property.Value
            }

            $Reasons = New-Object `
                'System.Collections.Generic.List[string]'

            $Actions = New-Object `
                'System.Collections.Generic.List[string]'

            $AgeKnown = (
                $Snapshot.AgeStatus -eq 'Known' -and
                $Snapshot.CreatedUtc -is [datetime] -and
                $Snapshot.CreatedUtc.Kind -eq
                    [DateTimeKind]::Utc -and
                $Snapshot.CreatedUtc -le $AssessmentUtc
            )

            $SizeKnown = (
                $Snapshot.SizeStatus -eq 'Reported' -and
                $null -ne $Snapshot.SizeGB
            )

            $CreatorKnown = (
                $Snapshot.CreatorStatus -in @(
                    'Probable'
                    'Confirmed'
                ) -and
                -not [string]::IsNullOrWhiteSpace(
                    $Snapshot.CreatedBy
                )
            )

            $AgeHours = $null
            $RetentionBreached = $null
            $ApproachingRetention = $null
            $HoursUntilBreach = $null
            $HoursOverdue = $null

            $AgePriority = 'Unknown'
            $RetentionStatus = 'Unknown'

            # =====================================
            # Age and retention assessment
            # =====================================

            if ($AgeKnown) {

                # Recalculate at assessment time without
                # altering the original collected age.

                $AgeHours = (
                    $AssessmentUtc -
                    $Snapshot.CreatedUtc
                ).TotalHours

                $RetentionBreached = (
                    $AgeHours -ge $HighAgeHours
                )

                $HoursUntilBreach = [math]::Max(
                    0,
                    $HighAgeHours - $AgeHours
                )

                $HoursOverdue = [math]::Max(
                    0,
                    $AgeHours - $HighAgeHours
                )

                $ApproachingRetention = (
                    -not $RetentionBreached -and
                    $HoursUntilBreach -le
                        $ApproachingRetentionHours
                )

                if ($AgeHours -ge $UrgentAgeHours) {

                    $AgePriority = 'Urgent'
                }
                elseif ($AgeHours -ge $HighAgeHours) {

                    $AgePriority = 'High'
                }
                elseif ($AgeHours -ge $WarningAgeHours) {

                    $AgePriority = 'Warning'
                }
                else {

                    $AgePriority = 'Informational'
                }

                if ($RetentionBreached) {

                    $RetentionStatus = 'ThresholdReached'

                    [void]$Reasons.Add(
                        'RetentionThresholdReached'
                    )

                    [void]$Actions.Add(
                        'Confirm ongoing rollback requirements, ' +
                        'review backup status and arrange approved ' +
                        'snapshot removal when safe.'
                    )
                }
                elseif ($ApproachingRetention) {

                    $RetentionStatus = 'ApproachingLimit'

                    [void]$Reasons.Add(
                        'ApproachingRetentionLimit'
                    )

                    [void]$Actions.Add(
                        'Arrange snapshot review before the ' +
                        'retention deadline.'
                    )
                }
                else {

                    $RetentionStatus = 'WithinLimit'
                }

                if ($AgePriority -eq 'Urgent') {

                    [void]$Actions.Add(
                        'Escalate for urgent engineering review ' +
                        'or confirm an approved retention exception.'
                    )
                }

                if ($AgePriority -eq 'Warning' -and
                    -not $ApproachingRetention) {

                    [void]$Reasons.Add(
                        'SnapshotAgeWarning'
                    )

                    [void]$Actions.Add(
                        'Confirm maintenance progress and ' +
                        'the planned removal time.'
                    )
                }
            }
            else {

                [void]$Reasons.Add(
                    'SnapshotAgeUnknown'
                )

                [void]$Actions.Add(
                    'Verify snapshot creation timestamp.'
                )
            }

            # =====================================
            # Storage assessment
            # =====================================

            $StorageReview = $null

            if ($SizeKnown) {

                $StorageReview = (
                    $Snapshot.SizeGB -ge $LargeSnapshotGB
                )

                if ($StorageReview) {

                    [void]$Reasons.Add(
                        'LargeReportedSnapshot'
                    )

                    [void]$Actions.Add(
                        'Review reported snapshot size, ' +
                        'datastore capacity and ongoing write activity.'
                    )
                }
            }
            else {

                [void]$Reasons.Add(
                    'SnapshotSizeUnavailable'
                )
            }

            # =====================================
            # Snapshot chain assessment
            # =====================================

            $ChainReview = (
                $Snapshot.SnapshotCount -ge
                    $SnapshotCountThreshold -or
                $Snapshot.ChainDepth -ge
                    $ChainDepthThreshold
            )

            if ($ChainReview) {

                [void]$Reasons.Add(
                    'SnapshotChainReview'
                )

                [void]$Actions.Add(
                    'Review the snapshot tree and dependencies ' +
                    'before arranging removal.'
                )
            }

            # =====================================
            # Creator assessment
            # =====================================

            $OwnershipReview = -not $CreatorKnown

            if ($OwnershipReview) {

                [void]$Reasons.Add(
                    'CreatorNotIdentified'
                )

                [void]$Actions.Add(
                    'Confirm ownership using change records ' +
                    'or application support contacts.'
                )
            }

            $DescriptionMissing = (
                [string]::IsNullOrWhiteSpace(
                    $Snapshot.Description
                )
            )

            if ($DescriptionMissing) {

                [void]$Reasons.Add(
                    'DescriptionMissing'
                )
            }

            # =====================================
            # Consolidation assessment
            # =====================================

            $ConsolidationReview = (
                $Snapshot.ConsolidationNeeded -eq $true
            )

            $ReviewPriority = $AgePriority

            if ($ConsolidationReview) {

                $ReviewPriority = 'Urgent'

                [void]$Reasons.Add(
                    'DiskConsolidationRequired'
                )

                [void]$Actions.Add(
                    'Investigate disk consolidation status, ' +
                    'backup activity and datastore capacity.'
                )
            }

            # =====================================
            # Final engineering guidance
            # =====================================

            if ($Actions.Count -eq 0) {

                [void]$Actions.Add(
                    'Continue normal monitoring and confirm ' +
                    'removal after maintenance validation.'
                )
            }

            $ReviewRequired = (
                $ReviewPriority -ne 'Informational' -or
                $StorageReview -eq $true -or
                $ChainReview -or
                $OwnershipReview -or
                -not $SizeKnown
            )

            $PriorityRank = switch ($ReviewPriority) {

                'Urgent'        { 5 }
                'High'          { 4 }
                'Unknown'       { 3 }
                'Warning'       { 2 }
                'Informational' { 1 }

                default         { 0 }
            }

            # =====================================
            # Preserve source data and add assessment
            # =====================================

            $Record['AssessmentUtc'] = $AssessmentUtc

            $Record['AssessmentAgeHours'] = if ($AgeKnown) {

                [math]::Round($AgeHours,2)
            }
            else {
                $null
            }

            $Record['AssessmentAgeDays'] = if ($AgeKnown) {

                [math]::Round($AgeHours / 24,4)
            }
            else {
                $null
            }

            $Record['AgePriority'] = $AgePriority

            $Record['ReviewPriority'] = $ReviewPriority

            $Record['PriorityRank'] = $PriorityRank

            $Record['ReviewRequired'] = $ReviewRequired

            $Record['RetentionLimitHours'] = $HighAgeHours

            $Record['RetentionStatus'] = $RetentionStatus

            $Record['RetentionBreached'] = $RetentionBreached

            $Record['ApproachingRetention'] = (
                $ApproachingRetention
            )

            $Record['HoursUntilBreach'] = if ($AgeKnown) {

                [math]::Round($HoursUntilBreach,2)
            }
            else {
                $null
            }

            $Record['HoursOverdue'] = if ($AgeKnown) {

                [math]::Round($HoursOverdue,2)
            }
            else {
                $null
            }

            $Record['PotentialBackupImpact'] = (
                $RetentionBreached
            )

            $Record['StorageReviewRequired'] = (
                $StorageReview
            )

            $Record['ChainReviewRequired'] = (
                $ChainReview
            )

            $Record['OwnershipReviewRequired'] = (
                $OwnershipReview
            )

            $Record['DescriptionMissing'] = (
                $DescriptionMissing
            )

            $Record['ConsolidationReviewRequired'] = (
                $ConsolidationReview
            )

            $Record['ExceptionStatus'] = 'NotEvaluated'

            $Record['ReviewReasons'] = $Reasons.ToArray()

            $Record['RecommendedActions'] = (
                $Actions.ToArray()
            )

            $Record['RecommendedAction'] = (
                $Actions.ToArray() -join ' '
            )

            [void]$Results.Add(
                [pscustomobject]$Record
            )
        }

        # =========================================
        # Consolidation requirements
        # =========================================

        $ConsolidationAssessments = @(
            foreach ($VM in $ConsolidationRequired) {

                if ($null -eq $VM) {
                    continue
                }

                [pscustomobject]@{

                    Site = $VM.Site
                    vCenter = $VM.vCenter

                    VMName = $VM.VMName
                    VMId = $VM.VMId

                    PowerState = $VM.PowerState

                    SnapshotCount = $VM.SnapshotCount

                    ReviewPriority = 'Urgent'

                    ReviewRequired = $true

                    Finding = 'DiskConsolidationRequired'

                    AssessmentUtc = $AssessmentUtc

                    RecommendedAction = (
                        'Confirm VM ownership and operational ' +
                        'status. Review disk consolidation, ' +
                        'backup activity and datastore capacity ' +
                        'before undertaking approved action.'
                    )
                }
            }
        )

        # =========================================
        # Summarise assessment results
        # =========================================

        $Snapshots = @(
            $Results.ToArray() |
                Sort-Object `
                    @{Expression='PriorityRank';Descending=$true},
                    @{Expression='AssessmentAgeHours';Descending=$true}
        )

        $Urgent = @(
            $Snapshots |
                Where-Object ReviewPriority -eq 'Urgent'
        )

        $High = @(
            $Snapshots |
                Where-Object ReviewPriority -eq 'High'
        )

        $Warning = @(
            $Snapshots |
                Where-Object ReviewPriority -eq 'Warning'
        )

        $Informational = @(
            $Snapshots |
                Where-Object ReviewPriority -eq 'Informational'
        )

        $Unknown = @(
            $Snapshots |
                Where-Object ReviewPriority -eq 'Unknown'
        )

        $Overdue = @(
            $Snapshots |
                Where-Object RetentionBreached -eq $true
        )

        $Approaching = @(
            $Snapshots |
                Where-Object ApproachingRetention -eq $true
        )

        $StorageReviewSnapshots = @(
            $Snapshots |
                Where-Object StorageReviewRequired -eq $true
        )

        $ChainReviewSnapshots = @(
            $Snapshots |
                Where-Object ChainReviewRequired -eq $true
        )

        $OwnershipReviewSnapshots = @(
            $Snapshots |
                Where-Object OwnershipReviewRequired -eq $true
        )

        $ReviewSnapshots = @(
            $Snapshots |
                Where-Object ReviewRequired -eq $true
        )

        $KnownSizes = @(
            $Snapshots |
                Where-Object {
                    $_.SizeStatus -eq 'Reported' -and
                    $null -ne $_.SizeGB
                }
        )

        $KnownOverdueSizes = @(
            $Overdue |
                Where-Object {
                    $_.SizeStatus -eq 'Reported' -and
                    $null -ne $_.SizeGB
                }
        )

        $TotalSizeGB = $null
        $OverdueSizeGB = $null

        if ($KnownSizes.Count -gt 0) {

            $TotalSizeGB = [math]::Round(
                ($KnownSizes |
                    Measure-Object SizeGB -Sum).Sum,
                2
            )
        }
        elseif ($Snapshots.Count -eq 0) {

            $TotalSizeGB = 0
        }

        if ($KnownOverdueSizes.Count -gt 0) {

            $OverdueSizeGB = [math]::Round(
                ($KnownOverdueSizes |
                    Measure-Object SizeGB -Sum).Sum,
                2
            )
        }
        elseif ($Overdue.Count -eq 0) {

            $OverdueSizeGB = 0
        }

        $Timer.Stop()

        Write-Host ''

        Write-Host ('-' * 78) `
            -ForegroundColor DarkGray

        $Summary = [ordered]@{

            'Snapshots assessed' = $Snapshots.Count

            'Informational' = $Informational.Count

            'Warning' = $Warning.Count

            'High' = $High.Count

            'Urgent' = $Urgent.Count

            'Unknown priority' = $Unknown.Count

            'Snapshots requiring review' = $ReviewSnapshots.Count

            'Retention threshold reached' = $Overdue.Count

            'Approaching retention limit' = $Approaching.Count

            'Large snapshots' = $StorageReviewSnapshots.Count

            'Snapshot chain reviews' = $ChainReviewSnapshots.Count

            'Ownership reviews' = $OwnershipReviewSnapshots.Count

            'VM consolidation reviews' = (
                $ConsolidationAssessments.Count
            )

            'Reported total size GB' = $TotalSizeGB

            'Reported overdue size GB' = $OverdueSizeGB

            'Execution time' = (
                '{0:N2} seconds' -f
                $Timer.Elapsed.TotalSeconds
            )
        }

        foreach ($Item in $Summary.GetEnumerator()) {

            Write-Host (
                '{0,-32} {1}' -f
                $Item.Key,
                $Item.Value
            )
        }

        Write-Host ('-' * 78) `
            -ForegroundColor DarkGray

        if ($PassThru) {

            [pscustomobject]@{

                PSTypeName = 'GCH.VMware.SnapshotAssessment'

                Status = 'Completed'

                AssessmentUtc = $AssessmentUtc

                SnapshotCount = $Snapshots.Count

                InformationalCount = $Informational.Count
                WarningCount = $Warning.Count
                HighCount = $High.Count
                UrgentCount = $Urgent.Count
                UnknownCount = $Unknown.Count

                ReviewRequiredCount = $ReviewSnapshots.Count

                RetentionBreachedCount = $Overdue.Count

                ApproachingRetentionCount = $Approaching.Count

                StorageReviewCount = $StorageReviewSnapshots.Count

                ChainReviewCount = $ChainReviewSnapshots.Count

                OwnershipReviewCount = $OwnershipReviewSnapshots.Count

                ConsolidationRequiredCount = (
                    $ConsolidationAssessments.Count
                )

                KnownSizeCount = $KnownSizes.Count

                KnownOverdueSizeCount = (
                    $KnownOverdueSizes.Count
                )

                ReportedTotalSizeGB = $TotalSizeGB

                ReportedOverdueSizeGB = $OverdueSizeGB

                ExecutionSeconds = [math]::Round(
                    $Timer.Elapsed.TotalSeconds,2
                )

                Policy = [pscustomobject]@{

                    WarningAgeHours = $WarningAgeHours
                    HighAgeHours = $HighAgeHours
                    UrgentAgeHours = $UrgentAgeHours

                    RetentionLimitHours = $HighAgeHours

                    ApproachingRetentionHours = (
                        $ApproachingRetentionHours
                    )

                    LargeSnapshotGB = $LargeSnapshotGB

                    SnapshotCountThreshold = (
                        $SnapshotCountThreshold
                    )

                    ChainDepthThreshold = (
                        $ChainDepthThreshold
                    )
                }

                Snapshots = $Snapshots

                InformationalSnapshots = $Informational

                WarningSnapshots = $Warning

                HighSnapshots = $High

                UrgentSnapshots = $Urgent

                UnknownSnapshots = $Unknown

                ReviewRequiredSnapshots = $ReviewSnapshots

                OverdueSnapshots = $Overdue

                ApproachingRetentionSnapshots = $Approaching

                StorageReviewSnapshots = $StorageReviewSnapshots

                ChainReviewSnapshots = $ChainReviewSnapshots

                OwnershipReviewSnapshots = $OwnershipReviewSnapshots

                ConsolidationRequired = $ConsolidationAssessments
            }
        }
        else {

            $Snapshots
        }
    }
}




function Export-GCHVMSnapshotReport {
    <#
    .SYNOPSIS
        Exports an offline interactive VMware snapshot dashboard.
    .DESCRIPTION
        Uses existing inventory, creator and assessment objects. No vCenter calls or email.
    .EXAMPLE
        Export-GCHVMSnapshotReport -Inventory $FullSnapshotCollection -Creator $FullCreatorCollection -Assessment $SnapshotAssessment -Open
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [object]$Inventory,
        [Parameter(Mandatory)] [object]$Creator,
        [Parameter(Mandatory)] [object]$Assessment,
        [string]$Path = (Join-Path $env:TEMP ('GCH-VMware-Snapshots-{0}.html' -f (Get-Date -Format 'yyyyMMdd-HHmmss-fff'))),
        [switch]$Open,
        [switch]$Force
    )
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $rows = @($Assessment.Snapshots | Where-Object { $null -ne $_ })
    $inv = @($Inventory.Snapshots | Where-Object { $null -ne $_ })
    $cre = @($Creator.Snapshots | Where-Object { $null -ne $_ })
    # Require identical identities, not just counts. Refuse a mixed collection.
    $ids = @($inv | ForEach-Object { $_.SnapshotIdentity } | Sort-Object)
    foreach ($set in @(@{Rows=$cre}, @{Rows=$rows})) {
        $other = @($set.Rows | ForEach-Object { $_.SnapshotIdentity } | Sort-Object)
        if ($ids.Count -ne $other.Count -or ($ids -join "`n") -cne ($other -join "`n")) { throw 'Inventory, creator and assessment snapshot identities do not match.' }
    }
    if (@($ids | Where-Object { [string]::IsNullOrWhiteSpace($_) }).Count -or @($ids | Sort-Object -Unique).Count -ne $ids.Count) { throw 'Missing or duplicate snapshot identities.' }
    $con = @($Inventory.ConsolidationRequired | Where-Object { $null -ne $_ })
    $assCon = @($Assessment.ConsolidationRequired | Where-Object { $null -ne $_ })
    $conIds = @($con | ForEach-Object { "$($_.vCenter)|$($_.VMId)" } | Sort-Object)
    $assConIds = @($assCon | ForEach-Object { "$($_.vCenter)|$($_.VMId)" } | Sort-Object)
    if (($conIds -join "`n") -cne ($assConIds -join "`n")) { throw 'Consolidation assessment differs from inventory. Re-run assessment with -ConsolidationRequired $Inventory.ConsolidationRequired.' }
    $data = [ordered]@{
        inventoryStatus = $Inventory.Status; creatorStatus = $Creator.Status; assessmentStatus = $Assessment.Status
        collected = if ($Inventory.CollectionUtc) { $Inventory.CollectionUtc.ToString('o') } else { $null }
        assessed = if ($Assessment.AssessmentUtc) { $Assessment.AssessmentUtc.ToString('o') } else { $null }
        generated = [datetime]::UtcNow.ToString('o'); host = $env:COMPUTERNAME
        policy = $Assessment.Policy
        sites = @($Inventory.SiteSummary | Where-Object { $null -ne $_ })
        issues = @($Inventory.CollectionIssues | Where-Object { $null -ne $_ }) + @($Creator.CollectionIssues | Where-Object { $null -ne $_ })
        timings = @(@{name='Inventory and sizes'; seconds=$Inventory.ExecutionSeconds}, @{name='Creator attribution';seconds=$Creator.ExecutionSeconds}, @{name='Assessment';seconds=$Assessment.ExecutionSeconds})
        rows = @($rows | Select-Object Site,vCenter,VMName,VMId,SnapshotName,SnapshotId,SnapshotIdentity,Description,Reference,Category,CreatedBy,CreatorStatus,CreatorEventKey,CreatorTaskKey,CreatorDifferenceSeconds,CreatorMatchingEvents,CreatorError,CreatorCandidateEvents,CreatedUtc,CreatedLocal,AgeStatus,AgeHours,AssessmentAgeHours,AssessmentAgeDays,SizeGB,SizeMB,SizeStatus,SnapshotCount,ChainDepth,ParentSnapshotId,IsCurrent,VMPowerState,SnapshotPowerState,Quiesced,ConsolidationNeeded,AgePriority,ReviewPriority,ReviewRequired,RetentionBreached,RetentionStatus,ApproachingRetention,HoursUntilBreach,HoursOverdue,StorageReviewRequired,ChainReviewRequired,OwnershipReviewRequired,DescriptionMissing,ExceptionStatus,ReviewReasons,RecommendedAction)
        consolidation = $assCon
    }
    # JSON is base64 encoded to prevent HTML/script injection from VM names or descriptions.
    $payload = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(($data | ConvertTo-Json -Depth 12 -Compress)))
    $html = @'
<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>GCH | VMware Snapshot Operations</title>
<style>
:root{--navy:#15354a;--teal:#28758e;--muted:#586a78;--line:#dbe4eb;--bg:#f3f6f9;--red:#a92530}*{box-sizing:border-box}body{margin:0;font:14px/1.5 Segoe UI,Arial,sans-serif;color:#173346;background:var(--bg)}header{background:var(--navy);color:white;padding:25px max(24px,calc((100vw - 1440px)/2));}header h1{margin:0;font-size:26px}header p{margin:4px 0;color:#d5e6ef}main{max-width:1440px;margin:auto;padding:22px}h2{font-size:18px;margin:0 0 12px}h3{font-size:15px;margin:12px 0 6px}.panel{background:white;border:1px solid var(--line);border-radius:9px;padding:18px;margin:16px 0}.cards{display:grid;grid-template-columns:repeat(auto-fit,minmax(170px,1fr));gap:12px}.card{background:white;border:1px solid var(--line);border-top:4px solid var(--teal);border-radius:8px;padding:15px;text-align:left;color:inherit;cursor:pointer;font:inherit}.card strong{font-size:29px;display:block}.card small{color:var(--muted)}.card[aria-pressed=true]{outline:3px solid var(--teal);outline-offset:1px}.card.urgent{border-top-color:var(--red)}.card.high{border-top-color:#cf6b20}.card:hover{background:#f0f8fb}button,select,input{font:inherit;border:1px solid #b8c9d5;border-radius:5px;padding:8px;background:white;color:inherit}button{cursor:pointer}button:focus-visible,input:focus-visible,select:focus-visible,summary:focus-visible{outline:3px solid #28758e;outline-offset:2px}.controls{display:flex;flex-wrap:wrap;gap:10px;align-items:end}.controls label{display:grid;gap:3px}.controls input{min-width:240px}table{width:100%;border-collapse:collapse}th,td{padding:9px 10px;border-bottom:1px solid var(--line);text-align:left;vertical-align:top}th{background:#edf3f7;white-space:nowrap}th button{border:0;background:none;padding:0;font-weight:600}tbody tr:hover{background:#f4f9fc}.scroll{overflow:auto;max-height:580px}thead{position:sticky;top:0;z-index:1}.muted{color:var(--muted)}.urgentText{color:var(--red);font-weight:700}.highText{color:#a24b10;font-weight:700}.warningText{color:#926300;font-weight:700}.notice{border-left:4px solid #c68022;background:#fff7e9;padding:10px 14px;margin:12px 0}.split{display:grid;grid-template-columns:1fr 1fr;gap:16px}.barrow{display:grid;grid-template-columns:130px 1fr 65px;gap:8px;align-items:center;margin:9px 0}.track{height:14px;background:#e8eef3;border-radius:3px;overflow:hidden}.fill{height:100%;background:var(--teal)}.barbutton{padding:0;border:0;background:none;text-align:left;text-decoration:underline}.detail{background:#f1f6f9;padding:14px}.detail dl{display:grid;grid-template-columns:minmax(140px,1fr) 3fr;gap:5px 12px;margin:0}.detail dt{font-weight:600}.detail dd{margin:0;white-space:pre-wrap;overflow-wrap:anywhere}.detail p{white-space:pre-wrap}.footer{font-size:12px;color:var(--muted)}.count{margin:10px 0}.linklike{border:0;background:none;text-decoration:underline;padding:0;color:#176080;text-align:left}.nowrap{white-space:nowrap}@media(max-width:800px){.split{grid-template-columns:1fr}main{padding:12px}.controls input{min-width:170px}}@media print{.controls,button.reset{display:none}.scroll{max-height:none;overflow:visible}.panel{break-inside:avoid}body{background:white}}
[hidden]{display:none!important}.navigation{position:sticky;top:0;z-index:10;background:var(--navy);color:white;display:flex;align-items:center;gap:12px;padding:10px max(22px,calc((100vw - 1440px)/2));box-shadow:0 2px 6px #15354a33}.navigation button{color:var(--navy);font-weight:600}.navigation span{font-weight:600}.viewstats{display:flex;flex-wrap:wrap;gap:12px;margin:12px 0}.viewstats div{background:#edf3f7;padding:10px 16px;border-radius:6px;min-width:130px}.viewstats strong{display:block;font-size:20px}.peek{position:fixed;z-index:30;pointer-events:none;max-width:min(440px,calc(100vw - 24px));max-height:calc(100vh - 24px);overflow:hidden;background:#15354a;color:white;border:1px solid #28758e;border-radius:9px;padding:15px;box-shadow:0 8px 28px #0004;overflow-wrap:anywhere}.peek h3{margin:0 0 8px;color:white}.peek dl{display:grid;grid-template-columns:100px 1fr;gap:4px 10px;margin:0}.peek dt{color:#c2dce8}.peek dd{margin:0;white-space:pre-wrap;display:-webkit-box;-webkit-line-clamp:3;-webkit-box-orient:vertical;overflow:hidden}.peek p{margin:8px 0 0;display:-webkit-box;-webkit-line-clamp:3;-webkit-box-orient:vertical;overflow:hidden}.peek small{color:#c2dce8}.vmpeek{cursor:help}.snapshotrow:focus-within{background:#edf6fa}@media print{.navigation,.peek{display:none!important}}
</style></head><body><header><h1>GCH Infrastructure | VMware Snapshot Operations</h1><p>Retention, storage and engineering review • read-only reporting</p><p id="stamp"></p></header><nav class="navigation" aria-label="Report navigation"><button id="home" type="button" hidden>← Home</button><button id="back" type="button" hidden>← Back</button><span id="viewLabel" aria-live="polite">Overview</span></nav><main>
<div id="notice"></div><div id="overview"><div class="cards" id="cards"></div>
<div class="split"><section class="panel"><h2>Age-based priority</h2><div id="ageChart"></div><p class="muted" id="policy"></p></section><section class="panel"><h2>Site overview</h2><div id="sites"></div><h3>Reported storage</h3><div id="storageChart"></div><p class="muted">Reported sizes are not guaranteed reclaimable datastore capacity.</p></section></div></div>
<section class="panel" id="inventory" hidden><h2 id="tableTitle" tabindex="-1">Snapshot inventory</h2><div id="viewstats" class="viewstats"></div><div class="controls"><label>Search<input id="search" type="search" placeholder="VM, creator, description, reference…"></label><label>Site<select id="site"><option value="">All sites</option></select></label><label>Creator<select id="creator"><option value="">All creators</option></select></label><label>Priority<select id="priority"><option value="">All priorities</option><option>Urgent</option><option>High</option><option>Warning</option><option>Informational</option><option>Unknown</option></select></label><button id="reset" class="reset">Reset filters</button></div><p class="count muted" id="count" aria-live="polite"></p><div class="scroll"><table><thead id="thead"></thead><tbody id="tbody"></tbody></table></div><p class="muted">Hover over the VM column for a quick preview. Select its VM name to expand full evidence. Click column headings to sort.</p></section>
<section class="panel" id="consolidation" hidden><h2 tabindex="-1">Disk consolidation requirements</h2><div id="conTable"></div><p class="muted">Includes VMs with no visible snapshots. Verify ownership, backup status and capacity before any approved action.</p></section>
<section class="panel" id="creators" hidden><h2 tabindex="-1">Creator analysis</h2><p class="muted">Creation accounts are not necessarily current owners. Click an account to filter the inventory.</p><div class="scroll" id="creatorTable"></div></section>
<section class="panel" id="quality" hidden><h2 tabindex="-1">Report information &amp; collection quality</h2><div class="split"><div id="qualityTable"></div><div id="timing"></div></div><h3>Collection issues</h3><div id="issues"></div><p class="footer">GCH VMware Snapshot Report v1.2 • No snapshots modified. Retention exceptions are not evaluated. Potential backup impact is a risk indicator, not evidence of a failed backup.</p></section></main><aside id="peek" class="peek" hidden aria-hidden="true"></aside>
<script id="payload" type="text/plain">__PAYLOAD__</script><script>
'use strict';
const d=JSON.parse(new TextDecoder().decode(Uint8Array.from(atob(document.getElementById('payload').textContent.trim()),c=>c.charCodeAt(0))));
const $=id=>document.getElementById(id), R=d.rows||[], C=d.consolidation||[];
const el=(tag,txt,cls)=>{const x=document.createElement(tag);if(txt!==undefined)x.textContent=String(txt);if(cls)x.className=cls;return x};
const val=x=>x===null||x===undefined||x===''?'Unknown':String(x), num=x=>typeof x==='number'&&Number.isFinite(x), fmt=(x,n=2)=>num(x)?x.toLocaleString('en-AU',{maximumFractionDigits:n,minimumFractionDigits:n}):'Unknown';
const date=x=>{if(!x)return 'Unknown';const m=/^\/Date\((-?\d+)(?:[+-]\d+)?\)\/$/.exec(x);const t=new Date(m?Number(m[1]):x);return Number.isNaN(+t)?String(x):t.toLocaleString('en-AU',{timeZone:'Australia/Brisbane',hour12:false})+' AEST'};
const size=r=>r.SizeStatus==='Reported'&&num(r.SizeGB)?(r.SizeGB<1?fmt(r.SizeGB*1024)+' MB':fmt(r.SizeGB)+' GB'):'Unknown';
const sum=a=>a.filter(r=>r.SizeStatus==='Reported'&&num(r.SizeGB)).reduce((s,r)=>s+r.SizeGB,0);
const known=a=>a.filter(r=>r.SizeStatus==='Reported'&&num(r.SizeGB)).length;
const subtotal=a=>a.length===0?'0.00 GB':known(a)?fmt(sum(a))+' GB'+(known(a)<a.length?' (partial)':''):'Unknown';
const overdue=R.filter(r=>r.RetentionBreached===true), attributed=R.filter(r=>['Probable','Confirmed'].includes(r.CreatorStatus)&&r.CreatedBy);
const filters={all:r=>true,review:r=>r.ReviewRequired===true,urgent:r=>r.ReviewPriority==='Urgent',high:r=>r.ReviewPriority==='High',warning:r=>r.ReviewPriority==='Warning',informational:r=>r.ReviewPriority==='Informational',unknown:r=>r.ReviewPriority==='Unknown',overdue:r=>r.RetentionBreached===true,approaching:r=>r.ApproachingRetention===true,storage:r=>r.StorageReviewRequired===true,chain:r=>r.ChainReviewRequired===true,ownership:r=>r.OwnershipReviewRequired===true};
const labels={all:'All snapshots',review:'Snapshots requiring review',urgent:'Urgent snapshots',high:'High priority snapshots',warning:'Warning snapshots',informational:'Informational snapshots',unknown:'Unknown priority snapshots',overdue:'Retention limit reached',approaching:'Approaching retention',storage:'Large snapshot review',chain:'Chain review',ownership:'Ownership review'};
let mode='all', sortKey='AssessmentAgeHours', desc=true;const open=new Set();
function addCard(label,value,sub,modeKey,cls=''){const b=el('button',undefined,'card '+cls);b.type='button';b.append(el('small',label),el('strong',value),el('small',sub));if(filters[modeKey]){b.dataset.mode=modeKey;b.setAttribute('aria-pressed',String(mode===modeKey));b.onclick=()=>setMode(modeKey)}else{b.onclick=()=>navigate({page:modeKey});} $('cards').append(b)}
let currentView={page:'overview'}, previousViews=[];
function hidePeek(){$('peek').hidden=true}
function navigate(next,remember=true){
 if(remember)previousViews.push({...currentView}); currentView={...next};hidePeek();
 for(const id of ['overview','inventory','consolidation','creators','quality'])$(id).hidden=id!==next.page;
 $('home').hidden=next.page==='overview';$('back').hidden=next.page==='overview'||previousViews.length<2;
 if(next.page==='inventory'){
  mode=next.mode||'all';ageMode=next.age||'';open.clear();sortKey='AssessmentAgeHours';desc=true;
  for(const id of ['search','site','creator','priority'])$(id).value='';$('creator').value=next.creator||'';render();
 }else if(next.page==='overview'){mode='all';ageMode='';}
 $('viewLabel').textContent=next.page==='inventory'?$('tableTitle').textContent:({overview:'Overview',creators:'Creator analysis',consolidation:'Disk consolidation',quality:'Report information & collection quality'}[next.page]);
 window.scrollTo(0,0);if(next.page==='overview')$('cards').querySelector('button')?.focus({preventScroll:true});else $(next.page).querySelector('h2')?.focus({preventScroll:true});
}
function setMode(m){navigate({page:'inventory',mode:m})}
$('home').onclick=()=>{previousViews=[];navigate({page:'overview'},false)};
$('back').onclick=()=>{const prev=previousViews.pop()||{page:'overview'};navigate(prev,false)};
function preview(r,x,y){const p=$('peek');p.replaceChildren(el('h3',val(r.VMName)+' · '+val(r.SnapshotName)));const dl=el('dl');for(const [k,v] of [['Site',r.Site],['Priority',r.ReviewPriority],['Age',fmt(r.AssessmentAgeDays)+' days'],['Size',size(r)],['Created',date(r.CreatedUtc)],['Creator',val(r.CreatedBy)+' ('+val(r.CreatorStatus)+')'],['Description',r.Description||'Not provided'],['Reference',r.Reference],['Retention',r.RetentionStatus],['Hours overdue',fmt(r.HoursOverdue)],['Hours remaining',fmt(r.HoursUntilBreach)],['Consolidation',r.ConsolidationNeeded]])dl.append(el('dt',k),el('dd',val(v)));p.append(dl,el('p',val(r.RecommendedAction)),el('small','Select the VM name for full technical evidence.'));p.hidden=false;movePeek(x,y)}
function movePeek(x,y){const p=$('peek');if(p.hidden)return;const w=p.offsetWidth,h=p.offsetHeight;p.style.left=Math.max(12,Math.min(x+16,innerWidth-w-12))+'px';p.style.top=Math.max(12,Math.min(y+16,innerHeight-h-12))+'px'}
window.addEventListener('scroll',hidePeek,true);window.addEventListener('resize',hidePeek);document.addEventListener('keydown',e=>{if(e.key==='Escape')hidePeek()});
function simpleTable(target,heads,rows){const t=el('table'), h=el('thead'), tr=el('tr');heads.forEach(v=>tr.append(el('th',v)));h.append(tr);t.append(h);const b=el('tbody');rows.forEach(row=>{const rr=el('tr');row.forEach(v=>{const td=el('td');if(v instanceof Node)td.append(v);else td.textContent=val(v);rr.append(td)});b.append(rr)});t.append(b);target.replaceChildren(t);if(!rows.length)target.append(el('p','No records in this section.','muted'))}
function bar(target,label,n,max,action,color){const row=el('div',undefined,'barrow'), name=el(action?'button':'span',label,action?'barbutton':'');if(action)name.onclick=action;const track=el('div',undefined,'track'),fill=el('div',undefined,'fill');fill.style.width=(max?100*n/max:0)+'%';if(color)fill.style.background=color;track.append(fill);row.append(name,track,el('span',String(n)));target.append(row)}
$('stamp').textContent='Inventory: '+date(d.collected)+' | Assessed: '+date(d.assessed);
const flags=[];if(d.inventoryStatus!=='Success')flags.push('Inventory status: '+val(d.inventoryStatus)+'. Counts reflect collected data only.');if(d.creatorStatus!=='Success'&&d.creatorStatus!=='NoSnapshots')flags.push('Creator status: '+val(d.creatorStatus)+'.');if(d.assessmentStatus!=='Completed')flags.push('Assessment status: '+val(d.assessmentStatus)+'.');if(d.collected&&d.assessed&&(new Date(d.assessed)-new Date(d.collected))>3600000)flags.push('Assessment used inventory more than one hour old. Refresh before operational decisions.');if(flags.length)$('notice').append(el('div',flags.join(' '),'notice'));
addCard('All snapshots',R.length,'Collected inventory','all');addCard('Require review',R.filter(filters.review).length,'Any review indicator','review');addCard('Urgent snapshots',R.filter(filters.urgent).length,'Review priority','urgent','urgent');addCard('High priority',R.filter(filters.high).length,'Review priority','high','high');addCard('Warning',R.filter(filters.warning).length,'Review priority','warning');addCard('Informational',R.filter(filters.informational).length,'Review priority','informational');addCard('Unknown priority',R.filter(filters.unknown).length,'Review priority','unknown');addCard('Retention reached',overdue.length,'At or beyond policy','overdue','high');addCard('Approaching deadline',R.filter(filters.approaching).length,'Within configured window','approaching');addCard('Large snapshots',R.filter(filters.storage).length,'Separate storage indicator','storage');addCard('Consolidation',C.length,'VMs, including no snapshots','consolidation','urgent');addCard('Reported overdue size',subtotal(overdue),'Click to review overdue','overdue');addCard('Creator coverage',R.length?fmt(attributed.length/R.length*100,1)+'%':'N/A','Probable or confirmed','creators');addCard('Chain review',R.filter(filters.chain).length,'Count or depth threshold','chain');addCard('Ownership review',R.filter(filters.ownership).length,'Creator unavailable','ownership');addCard('Collection quality',(d.issues||[]).length,'Issues, coverage and timings','quality');
['Informational','Warning','High','Urgent','Unknown'].forEach((p,i)=>bar($('ageChart'),p,R.filter(r=>r.AgePriority===p).length,R.length,()=>navigate({page:'inventory',mode:'all',age:p}),['#28758e','#b78924','#cf6b20','#a92530','#74818b'][i]));let ageMode='';
const pol=d.policy||{};$('policy').textContent=`Warning ≥ ${val(pol.WarningAgeHours)} h • Retention ≥ ${val(pol.HighAgeHours)} h • Urgent ≥ ${val(pol.UrgentAgeHours)} h • Large ≥ ${val(pol.LargeSnapshotGB)} GB`;
simpleTable($('sites'),['Site','Status','VMs scanned','Snapshots'],(d.sites||[]).map(s=>[s.Site,s.Status,s.VMsScanned,s.SnapshotsDiscovered]));
bar($('storageChart'),'Within / unknown',Number(sum(R.filter(r=>r.RetentionBreached!==true)).toFixed(2)),sum(R),null);bar($('storageChart'),'Overdue',Number(sum(overdue).toFixed(2)),sum(R),()=>setMode('overdue'),'#a92530');$('storageChart').append(el('p','Total: '+subtotal(R),'muted'));
const creatorKey=r=>r.CreatedBy||'Unknown';for(const [id,values] of [['site',[...new Set(R.map(r=>r.Site).filter(Boolean))]],['creator',[...new Set(R.map(creatorKey))]]])values.sort().forEach(v=>{const o=el('option',v);o.value=v;$(id).append(o)});
const columns=[['Site','Site'],['VM','VMName'],['Snapshot','SnapshotName'],['Priority','ReviewPriority'],['Age (days)','AssessmentAgeDays'],['Size','SizeGB'],['Probable creator / account','CreatedBy'],['Retention','RetentionStatus'],['Reference','Reference']];
const hdr=el('tr');columns.forEach(([label,key])=>{const th=el('th'),b=el('button',label);b.onclick=()=>{desc=sortKey===key?!desc:['AssessmentAgeDays','SizeGB','ReviewPriority'].includes(key);sortKey=key;render()};b.dataset.key=key;th.append(b);hdr.append(th)});$('thead').append(hdr);
function priorityClass(p){return ['Urgent','High','Warning'].includes(p)?p.toLowerCase()+'Text':''}
function detail(r){const div=el('div',undefined,'detail');div.append(el('h3','Recommended engineering action'),el('p',val(r.RecommendedAction)));const dl=el('dl');const fields=[['Description',r.Description||'Not provided'],['Category',r.Category],['Change / request',r.Reference],['vCenter',r.vCenter],['VM ID',r.VMId],['Snapshot ID',r.SnapshotId],['Created (Brisbane)',date(r.CreatedUtc)],['Age at collection (hours)',fmt(r.AgeHours)],['Age at assessment (hours)',fmt(r.AssessmentAgeHours)],['Age priority',r.AgePriority],['Review priority',r.ReviewPriority],['Hours until retention limit',fmt(r.HoursUntilBreach)],['Hours overdue',fmt(r.HoursOverdue)],['Creator account',r.CreatedBy],['Creator confidence',r.CreatorStatus],['Matching events',r.CreatorMatchingEvents],['Event difference (seconds)',fmt(r.CreatorDifferenceSeconds,3)],['Event key',r.CreatorEventKey],['Task key',r.CreatorTaskKey],['Creator error',r.CreatorError||'None reported'],['Size status',r.SizeStatus],['Snapshot count',r.SnapshotCount],['Chain depth',r.ChainDepth],['Parent snapshot',r.ParentSnapshotId||'None reported'],['Current snapshot',r.IsCurrent],['VM power state',r.VMPowerState],['Snapshot power state',r.SnapshotPowerState],['Quiesced',r.Quiesced],['Consolidation needed',r.ConsolidationNeeded],['Storage review',r.StorageReviewRequired],['Chain review',r.ChainReviewRequired],['Ownership review',r.OwnershipReviewRequired],['Exception status',r.ExceptionStatus],['Review reasons',(r.ReviewReasons||[]).join(', ')||'None']];fields.forEach(([k,v])=>dl.append(el('dt',k),el('dd',val(v))));div.append(dl);return div}
const rank={Urgent:5,High:4,Unknown:3,Warning:2,Informational:1};
function render(){hidePeek();const q=$('search').value.toLowerCase().trim(),site=$('site').value,creator=$('creator').value,p=$('priority').value;const a=R.filter(r=>filters[mode](r)&&(!ageMode||r.AgePriority===ageMode)&&(!site||r.Site===site)&&(!creator||creatorKey(r)===creator)&&(!p||r.ReviewPriority===p)&&(!q||[r.VMName,r.SnapshotName,r.Description,r.CreatedBy,r.Reference,r.Category,r.Site,r.RecommendedAction].some(x=>String(x||'').toLowerCase().includes(q))));a.sort((x,y)=>{const k=sortKey==='AssessmentAgeHours'?'AssessmentAgeHours':sortKey;let u=x[k],v=y[k];if(k==='ReviewPriority'){u=rank[u];v=rank[v]}if(u==null)return v==null?0:1;if(v==null)return -1;return (num(u)&&num(v)?u-v:String(u).localeCompare(String(v)))*(desc?-1:1)});$('tableTitle').textContent=labels[mode]+(ageMode?' — age: '+ageMode:'')+(currentView.creator?' — '+currentView.creator:'');$('count').textContent=`Showing ${a.length} of ${R.length} collected snapshots`;const stats=$('viewstats');stats.replaceChildren();for(const [k,v] of [['Matching snapshots',a.length],['Reported size',subtotal(a)],['Retention reached',a.filter(filters.overdue).length],['Creator identified',a.filter(r=>['Probable','Confirmed'].includes(r.CreatorStatus)&&r.CreatedBy).length]]){const box=el('div');box.append(el('small',k),el('strong',v));stats.append(box)}document.querySelectorAll('.card[data-mode]').forEach(b=>b.setAttribute('aria-pressed',String(b.dataset.mode===mode&&!ageMode)));hdr.querySelectorAll('button').forEach(b=>{const active=b.dataset.key===sortKey||(sortKey==='AssessmentAgeHours'&&b.dataset.key==='AssessmentAgeDays');b.parentElement.setAttribute('aria-sort',active?(desc?'descending':'ascending'):'none');b.textContent=columns.find(c=>c[1]===b.dataset.key)[0]+(active?(desc?' ↓':' ↑'):'')});const body=$('tbody');body.replaceChildren();a.forEach(r=>{const tr=el('tr',undefined,'snapshotrow'),key=r.SnapshotIdentity;columns.forEach(([label,k])=>{const td=el('td');if(k==='VMName'){td.classList.add('vmpeek');td.addEventListener('pointerenter',e=>{if(e.pointerType==='mouse'&&!open.has(key))preview(r,e.clientX,e.clientY)});td.addEventListener('pointermove',e=>movePeek(e.clientX,e.clientY));td.addEventListener('pointerleave',hidePeek);const b=el('button',(open.has(key)?'− ':'+ ')+val(r.VMName),'linklike');b.setAttribute('aria-expanded',String(open.has(key)));b.onclick=()=>{if(open.has(key))open.delete(key);else open.add(key);render();const replacement=[...body.querySelectorAll('button')].find(x=>x.dataset.identity===key);if(replacement)replacement.focus();hidePeek()};b.dataset.identity=key;b.addEventListener('focus',()=>{if(open.has(key))return;const rect=b.getBoundingClientRect();preview(r,rect.right,rect.bottom)});b.addEventListener('blur',hidePeek);td.append(b)}else if(k==='SizeGB')td.textContent=size(r);else if(k==='AssessmentAgeDays')td.textContent=fmt(r[k]);else if(k==='ReviewPriority'){td.textContent=val(r[k]);td.className=priorityClass(r[k])}else if(k==='CreatedBy')td.textContent=val(r[k])+(r.CreatorStatus?' ('+r.CreatorStatus+')':'');else td.textContent=val(r[k]);tr.append(td)});body.append(tr);if(open.has(key)){const rr=el('tr'),td=el('td');td.colSpan=columns.length;td.append(detail(r));rr.append(td);body.append(rr)}});if(!a.length){const tr=el('tr'),td=el('td','No matching snapshots.');td.colSpan=columns.length;tr.append(td);body.append(tr)}}
// Card selection resets chart-only age filter; regular controls combine with card filter.
$('cards').querySelectorAll('[data-mode]').forEach(b=>{b.onclick=()=>{ageMode='';$('search').value='';$('site').value='';$('creator').value='';$('priority').value='';setMode(b.dataset.mode)}});
for(const id of ['search','site','creator','priority'])$(id).addEventListener(id==='search'?'input':'change',render);$('reset').onclick=()=>{sortKey='AssessmentAgeHours';desc=true;open.clear();for(const id of ['search','site','creator','priority'])$(id).value='';$('creator').value=currentView.creator||'';render()};
simpleTable($('conTable'),['Site','VM','Power state','Visible snapshots','Priority','Recommended action'],C.map(r=>[r.Site,r.VMName,r.PowerState,r.SnapshotCount,r.ReviewPriority,r.RecommendedAction]));
const groups=new Map();R.forEach(r=>{const k=creatorKey(r);if(!groups.has(k))groups.set(k,[]);groups.get(k).push(r)});simpleTable($('creatorTable'),['Creator account','Snapshots','Overdue','Reported size'],[...groups].sort((a,b)=>b[1].filter(filters.overdue).length-a[1].filter(filters.overdue).length||b[1].length-a[1].length).map(([k,a])=>{const b=el('button',k,'linklike');b.onclick=()=>navigate({page:'inventory',mode:'all',creator:k});return [b,a.length,a.filter(filters.overdue).length,subtotal(a)]}));
simpleTable($('qualityTable'),['Measure','Result'],[['Inventory status',d.inventoryStatus],['Creator status',d.creatorStatus],['Assessment status',d.assessmentStatus],['Age coverage',R.filter(r=>num(r.AssessmentAgeHours)).length+' / '+R.length],['Size coverage',known(R)+' / '+R.length],['Creator coverage',attributed.length+' / '+R.length],['Collection issues',(d.issues||[]).length],['Generated',date(d.generated)],['Execution server',d.host]]);
const times=d.timings||[], measured=times.filter(t=>num(t.seconds)), total=measured.reduce((s,t)=>s+t.seconds,0);simpleTable($('timing'),['Stage','Seconds'],[...times.map(t=>[t.name,fmt(t.seconds)]),['Measured collection + assessment',measured.length===times.length?fmt(total):'Incomplete'],['HTML preparation (before file write)','__PREP_SECONDS__'],['End-to-end runtime','Returned by exporter / future orchestrator']]);simpleTable($('issues'),['Site / vCenter','VM','Stage','Message'],(d.issues||[]).map(i=>[i.Site||i.vCenter,i.VMName,i.Stage,i.Message]));render();
</script></body></html>
'@
    $html = $html.Replace('__PAYLOAD__',$payload)
    $prepSeconds = [math]::Round($timer.Elapsed.TotalSeconds, 3)
    $html = $html.Replace('__PREP_SECONDS__', $prepSeconds.ToString('0.000',[Globalization.CultureInfo]::InvariantCulture))
    $fullPath = [IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path))
    $parent = Split-Path -Parent $fullPath
    if (-not (Test-Path -LiteralPath $parent -PathType Container)) { New-Item -ItemType Directory -Path $parent -Force -ErrorAction Stop | Out-Null }
    $fileMode = if ($Force) { [IO.FileMode]::Create } else { [IO.FileMode]::CreateNew }
    $stream = [IO.File]::Open($fullPath,$fileMode,[IO.FileAccess]::Write,[IO.FileShare]::None)
    try { $bytes = [Text.Encoding]::UTF8.GetBytes($html); $stream.Write($bytes,0,$bytes.Length) } finally { $stream.Dispose() }
    $timer.Stop()
    $file = Get-Item -LiteralPath $fullPath -ErrorAction Stop
    Write-Host "`nGCH Infrastructure | VMware Snapshot Report" -ForegroundColor Cyan
    Write-Host ('-' * 78) -ForegroundColor DarkGray
    Write-Host ('{0,-32} {1}' -f 'Report path',$fullPath)
    Write-Host ('{0,-32} {1:N3} seconds' -f 'HTML export execution',$timer.Elapsed.TotalSeconds)
    if ($Open) { Invoke-Item -LiteralPath $fullPath -ErrorAction Stop }
    [pscustomobject]@{ Path=$fullPath; File=$file; SnapshotCount=$rows.Count; ReportGenerationSeconds=[math]::Round($timer.Elapsed.TotalSeconds,3); PreparationSeconds=$prepSeconds; ReportSizeBytes=$file.Length }
}




function Get-GCHStoredCredential {
    <#
    .SYNOPSIS
        Retrieves an automation credential from Windows
        Credential Manager.

    .DESCRIPTION
        Retrieves a named generic credential and validates
        that it is a usable PSCredential object.

        Does not prompt for credentials or display passwords.

        Credentials must already exist under the current
        Windows execution identity.

    .EXAMPLE
        $Credential = Get-GCHStoredCredential `
            -Target 'GCH-VMware-GCUH-Reporting'

    .EXAMPLE
        $Result = Get-GCHStoredCredential `
            -Target 'GCH-VMware-GCUH-Reporting' `
            -TestOnly
    #>

    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$Target,

        [switch]$TestOnly
    )

    $Timer = [System.Diagnostics.Stopwatch]::StartNew()

    $Identity = (
        [System.Security.Principal.WindowsIdentity]::
            GetCurrent().Name
    )

    $Status = 'Success'
    $ErrorMessage = $null
    $Credential = $null

    try {

        Import-Module CredentialManager `
            -ErrorAction Stop

        $Credential = Get-StoredCredential `
            -Target $Target `
            -Type Generic `
            -ErrorAction Stop

        if ($null -eq $Credential) {

            $Status = 'NotFound'

            throw "Credential target not found: $Target"
        }

        if ($Credential -isnot [pscredential]) {

            $Status = 'InvalidCredentialType'

            throw 'Retrieved object is not a PSCredential.'
        }

        if (
            [string]::IsNullOrWhiteSpace(
                $Credential.UserName
            ) -or
            $null -eq $Credential.Password -or
            $Credential.Password.Length -eq 0
        ) {

            $Status = 'InvalidCredential'

            throw 'Retrieved credential is incomplete.'
        }
    }
    catch {

        if ($Status -eq 'Success') {
            $Status = 'RetrievalFailed'
        }

        $ErrorMessage = $_.Exception.Message
    }
    finally {

        $Timer.Stop()
    }

    if ($TestOnly) {

        [pscustomobject]@{

            Target = $Target

            CredentialSource = 'WindowsCredentialManager'

            ComputerName = $env:COMPUTERNAME

            ExecutionIdentity = $Identity

            Status = $Status

            Available = ($Status -eq 'Success')

            Username = if ($Status -eq 'Success') {
                $Credential.UserName
            }
            else {
                $null
            }

            IsPSCredential = (
                $Credential -is [pscredential]
            )

            ExecutionSeconds = [math]::Round(
                $Timer.Elapsed.TotalSeconds, 4
            )

            CheckedUtc = [datetime]::UtcNow

            Error = $ErrorMessage
        }

        return
    }

    if ($Status -ne 'Success') {

        throw (
            "Credential retrieval failed for '$Target'. " +
            $ErrorMessage
        )
    }

    return $Credential
}



function Get-VMwareMenu {
    <#
    .SYNOPSIS
        Displays all exported commands from the GCH VMware toolkit.
    .DESCRIPTION
        Dynamically discovers functions exported by the master module and
        its component modules. Shows module ownership and short descriptions.
        Informational only: does not connect to vCenter or execute reports.
    .EXAMPLE
        Get-VMwareMenu
    .EXAMPLE
        Get-VMwareMenu -Filter '*Health*'
    #>
    [CmdletBinding()]
    param(
        [string]$Filter = '*'
    )

    $catalogue = @{
        'Connect-GCHvCenter'              = 'Connect to a selected vCenter using the GCH connection helper.'
        'Connect-GCHAllvCenters'           = 'Connect to both configured vCenters (legacy connection helper).'
        'Save-GCHvCenterCredential'        = 'Store a vCenter credential securely for the current Windows user.'
        'Get-VMInfrastructureReport'       = 'Collect VM inventory, snapshots, VMware Tools and configuration.'
        'Export-GCHVMwareHtmlReport'       = 'Export the detailed VM inventory to interactive HTML.'
        'Get-GCHVMwareReport'              = 'Collect and open the original detailed VM inventory report.'
        'Get-VMHealth'                     = 'Query VM health and configuration information.'
        'Get-VMNetworkBackup'              = 'Back up VM network configuration using VMware guest information.'
        'Get-GCHHostHealth'                = 'Check ESXi connectivity, maintenance, CPU, memory and uptime.'
        'Get-GCHDatastoreHealth'           = 'Check datastore capacity, accessibility and warning thresholds.'
        'Get-GCHClusterHealth'             = 'Inspect cluster health, HA and DRS configuration.'
        'Get-GCHVMwareHealthOverview'      = 'Collect hosts, datastores, clusters and health findings.'
        'Export-GCHVMwareHealthHtmlReport' = 'Export the infrastructure health overview to HTML.'
        'Get-GCHVMwareHealthReport'        = 'Collect and open the single-site health dashboard.'
        'Get-GCHClusterResilience'         = 'Assess HA admission control and approximate N-1 headroom.'
        'Save-GCHHealthBaseline'           = 'Save dated JSON health and resilience snapshots.'
        'Compare-GCHHealthBaseline'        = 'Compare two health baselines for infrastructure changes.'
        'Get-GCHHealthHistory'             = 'List saved historical health baseline summaries.'
        'Get-GCHUnifiedSiteInventory'      = 'Collect unified VM and infrastructure information for one site.'
        'Get-GCHUnifiedInventory'          = 'Collect unified inventory and relationships for GCUH, Robina or both.'
        'Save-GCHUnifiedInventory'         = 'Save unified inventory as historical JSON records.'
        'Export-GCHVMwareDashboard'        = 'Create the unified interactive VMware Operations dashboard.'
        'Export-GCHCombinedHealthHtmlReport' = 'Export the combined multi-site health HTML report.'
        'Invoke-GCHVMwareHealthReport'     = 'Run health checks, resilience, baselines and comparisons.'
        'Invoke-GCHVMwareReport'           = 'Run the unified collector and generate the Operations dashboard.'
        'Get-VMwareMenu'                   = 'Show this command reference.'
        'Get-GCHVMTopConsumers'            = 'Identifies the largest VMware resource consumers.'
        'Get-GCHVMPerformance'             = 'Collects VMware virtual machine performance statistics'
        'Get-GCHVMPerformanceSummary'      = 'Summarises collected VMware performance statistics.'
        'Get-GCHVMStoragePerformance'      = 'Calculates VM-level storage performance.'
        'Find-GCHVMPerformanceThreshold'   = 'Detects sustained VMware performance thresholds.'
        'Get-GCHVMCPUReady'                = 'Calculates normalised VMware CPU Ready percentages.'
        'Get-GCHVMPerformanceAssessment'   = 'Assesses VMware performance and monitoring coverage.'
        'Export-GCHVMPerformanceReport'    = 'Exports an interactive VMware performance dashboard.'
        'Invoke-GCHVMPerformanceMonitor'   = 'Executes the GCH VMware performance monitoring workflow.'
        'Connect-GCHVMware'                = 'Validates and establishes GCH vCenter connections.'
        'Get-GCHVMAlarm'                   = 'Collect and classify triggered VMware alarms'
        'Get-GCHVMAlarmHistory'            = 'Retrieve historical VM alarms and related events'
        'Import-GCHWindowsPerformanceDependency' = 'Loads the Windows Performance module when required.'
        'Get-GCHVMSnapshot'                = 'Collect VM snapshots, age and consolidation status.'
        'Get-GCHVMSnapshotCreator'         = 'Identify probable snapshot creation accounts'
        'Get-GCHVMSnapshotAssessment'      = 'Assess snapshot retention and operational risks'
        'Export-GCHVMSnapshotReport'       = 'Generate interactive snapshot operations dashboard'
        'Get-GCHStoredCredential'          = 'Retrieves an automation credential from Windows Credential Manger'
    }

    $moduleGroups = [ordered]@{
        'GCHVMware'                 = 'MASTER ORCHESTRATION'
        'VMWareTools'               = 'VCENTER CONNECTIONS & VM INVENTORY'
        'GCHVMwareHealth'           = 'HOST, DATASTORE & CLUSTER HEALTH'
        'GCHVMwareHealthExtensions' = 'RESILIENCE, CHANGES & HISTORY'
        'GCHVMwareUnified'          = 'UNIFIED INFRASTRUCTURE COLLECTION'
        'GCHVMwareDashboard'        = 'UNIFIED HTML DASHBOARD'
    }

    Write-Host ''
    Write-Host ('=' * 82) -ForegroundColor DarkCyan
    Write-Host '  GCH VMWARE OPERATIONS TOOLKIT' -ForegroundColor Cyan
    Write-Host '  All exported PowerShell functions - grouped by owning module' -ForegroundColor Gray
    Write-Host ('=' * 82) -ForegroundColor DarkCyan

    $total = 0
    foreach ($moduleName in $moduleGroups.Keys) {
        $module = Get-Module -Name $moduleName | Select-Object -First 1
        if (-not $module) {
            Write-Host ("`n  {0}  [NOT LOADED]" -f $moduleGroups[$moduleName]) -ForegroundColor Yellow
            continue
        }

        $commands = @(
            $module.ExportedCommands.Values |
                Where-Object { $_.CommandType -eq 'Function' -and $_.Name -like $Filter } |
                Sort-Object Name -Unique
        )
        if ($commands.Count -eq 0) { continue }

        Write-Host ("`n  {0}" -f $moduleGroups[$moduleName]) -ForegroundColor Cyan
        Write-Host ("  Module: {0}" -f $moduleName) -ForegroundColor DarkGray

        foreach ($cmd in $commands) {
            $description = $catalogue[$cmd.Name]
            if (-not $description) {
                try {
                    $help = Get-Help -Name ("{0}\{1}" -f $moduleName, $cmd.Name) -ErrorAction Stop
                    $description = (($help.Synopsis | Out-String).Trim() -replace '\s+', ' ')
                } catch { }
            }
            if (-not $description -or $description -eq $cmd.Name) {
                $description = 'No description yet; use Get-Help for details.'
            }
            Write-Host ('  {0}' -f $cmd.Name) -ForegroundColor White
            Write-Host ('    {0}' -f $description) -ForegroundColor Gray
            $total++
        }
    }

    Write-Host ("`n  {0} command(s) listed. Filter: {1}" -f $total, $Filter) -ForegroundColor Green
    Write-Host '  Tip: Get-Help <CommandName> -Full' -ForegroundColor DarkGray
    Write-Host ('=' * 82) -ForegroundColor DarkCyan
    Write-Host ''
}




Export-ModuleMember -Function @(

    # =============================================
    # VMware Menu
    # =============================================

    'Get-VMwareMenu'

    # =============================================
    # VMware Infrastructure and Health Reporting
    # =============================================

    'Invoke-GCHVMwareReport'
    'Invoke-GCHVMwareHealthReport'
    'Export-GCHCombinedHealthHtmlReport'
    'Connect-GCHVMware'
    'Get-GCHVMSnapshot'
    'Get-GCHVMSnapshotCreator'
    'Get-GCHVMSnapshotAssessment'

    # =============================================
    # VMware Performance Collection
    # =============================================

    'Get-GCHVMTopConsumers'
    'Get-GCHVMPerformance'

    # =============================================
    # VMware Performance Analysis
    # =============================================

    'Get-GCHVMPerformanceSummary'
    'Get-GCHVMCPUReady'
    'Get-GCHVMStoragePerformance'
    'Import-GCHWindowsPerformanceDependency'

    # =============================================
    # VMware Performance Detection
    # =============================================

    'Find-GCHVMPerformanceThreshold'
    'Get-GCHVMPerformanceAssessment'
    'Get-GCHVMAlarm'
    'Get-GCHVMAlarmHistory'

    # =============================================
    # VMware Performance Reporting
    # =============================================

    'Export-GCHVMPerformanceReport'
    'Export-GCHVMSnapshotReport'

    # =============================================
    # VMware Performance Orchestration
    # =============================================

    'Invoke-GCHVMPerformanceMonitor'
    'Get-GCHStoredCredential'
)


# =============================================
# Initialise GCH vCenter connections
# =============================================

# =============================================
# Initialise GCH vCenter connections
# =============================================

Set-PowerCLIConfiguration `
    -DefaultVIServerMode Multiple `
    -Scope Session `
    -Confirm:$false |
    Out-Null

$script:GCHActiveConnections = @(
    Connect-GCHVMware -Site All
)
