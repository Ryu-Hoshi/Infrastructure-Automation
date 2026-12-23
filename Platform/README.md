# Infrastructure Intelligence Platform

See the [roadmap and approval status](docs/roadmap.md), [architecture](docs/architecture.md), [engineering standards](docs/standards.md) and [draft observation contract](contracts/v1/README.md).

From the repository root, load one UTF-8 JSON object with full validation.

```powershell
Import-Module ./Platform/src/Observation.psm1
$json = Get-Content ./Platform/fixtures/v1/performance.json -Raw -Encoding UTF8
$record = ConvertFrom-ObservationJson -Json $json
```

## Synthetic demo

From the repository root, import once, then run one command per demonstration.

```powershell
Import-Module ./Platform/src/GCHDemo.psm1
$demo = Invoke-GCHPlatformDemo -AssetCount 10 -Seed 12345
$offline = Invoke-GCHPlatformDemo -Scenario EndpointUnavailable -ReferenceUtc '2026-01-01T00:00:00Z'
$offline.Runs
$offline.Observations | Where-Object status -eq unavailable
```

Cyan headings and the summary use the host stream. The success stream contains one object with topology, Runs and Observations. Use New-GCHSyntheticEnvironment to inspect the fictional machines and Invoke-GCHMockCollection -Environment $environment -Source vmware (or windows or tanium) for individual runs. Simulator indexes are private test inputs to the collectors. Never infer canonical identities from fixture ordering or matching names.

The default reference instant is 2026-01-01T00:00:00Z. Use whole-second UTC with room for one simulated second. The seed (0 through 2147483646) controls CPU readings. Every fifth guest is Linux. Guests rotate through four ESXi hosts across two clusters and two data centres. The laptop limit is 1 to 100 guests. Identical inputs replay identical IDs and values.

| Scenario | Effect |
| --- | --- |
| Healthy | All guests reachable and current |
| HighCPU | First guest reports 98 percent in VMware and Windows |
| PatchFailure | First Windows guest reports failed patching, also visible in Tanium |
| PendingReboot | First guest needs a reboot in both endpoint sources |
| EndpointUnavailable | First endpoint times out in Windows and Tanium while VMware inventory remains available |
| DuplicateHostname | First two guests share a hostname and keep separate IDs. Requires two or more guests |

See the [collection-run contract](contracts/v1/collection-run.md) for count semantics.

### Reading the outage demonstration

With the default seed and ten guests, EndpointUnavailable returns 102 observations.
The following excerpts show how a reachable hypervisor and an unreachable guest
can produce different measurement outcomes.

| Source | Source asset | Metric | Value | Status | Reason |
| --- | --- | --- | --- | --- | --- |
| vmware | vm-1001 | cpu.utilization | 54 percent | ok | absent |
| windows | win-20007 | inventory.hostname | null | unavailable | timeout |
| tanium | endpoint-899989 | patch.state | null | unavailable | timeout |

| Source | Expected | Observed | Successful | Failed | Status | Completeness |
| --- | ---: | ---: | ---: | ---: | --- | --- |
| vmware | 10 | 10 | 10 | 0 | ok | complete |
| windows | 8 | 8 | 7 | 1 | partial | incomplete |
| tanium | 10 | 10 | 9 | 1 | partial | incomplete |

The seven unavailable metrics represent two provider target failures. A timeout
provides no evidence of retirement. Source IDs remain stable across scenarios.
Seeds 0 and 2147483646 share the same initial generator state. Use distinct
interior seeds when comparing CPU sequences.

## P3 storage demonstration

Run from the repository root. Choose an unused path for an empty store.
The [storage interface](docs/storage.md) covers filters, numeric limits and failure handling.

```powershell
Import-Module ./Platform/src/GCHDemo.psm1
Import-Module ./Platform/src/Storage.psm1
$store = New-GCHDataStore -Provider Json -Path ./Platform/data/history.gch.json
$first = Invoke-GCHPlatformDemo
Publish-GCHCollection -Store $store -Collection $first
@(Get-GCHObservation -Store $store).Count       # 102
@(Get-GCHCollectionRun -Store $store).Count     # 3
Publish-GCHCollection $store $first             # 105 skipped
@(Get-GCHObservation $store).Count              # still 102
$next = Invoke-GCHPlatformDemo -ReferenceUtc '2026-01-02T00:00:00Z' -Scenario EndpointUnavailable
Publish-GCHCollection $store $next
@(Get-GCHObservation $store).Count              # 204
```

In a fresh PowerShell session from the same directory, reopen the snapshot.

```powershell
Import-Module ./Platform/src/Storage.psm1
$store = New-GCHDataStore Json ./Platform/data/history.gch.json
@(Get-GCHCollectionRun $store).Count            # 6
@(Get-GCHObservation $store).Count              # 204
Get-GCHObservation $store -CollectionStatus partial -Status unavailable
```

For a disposable session use `$store = New-GCHDataStore Memory`. The publish and query commands stay the same.

## P3.1 Infrastructure Explorer

From the repository root, generate a self-contained dashboard in one command.

```powershell
Import-Module ./Platform/src/Explorer.psm1; Invoke-GCHInfrastructureReportDemo
```

Open `Platform/reports/InfrastructureExplorer.html` locally in a modern browser with JavaScript enabled. The demo uses a fresh Memory store, ten guests, seed 12345, HighCPU on January 1 and EndpointUnavailable on January 2, 2026 UTC. Expect 204 observations, six runs and seven unavailable measurements. Use the source rows to explore inventory, hover an asset ID for a preview and select it for history. Select a collection time to investigate a run. Table headings sort the displayed records.

Both report commands preserve existing files by default. For repeat generation, choose a new `-Path` or explicitly replace the previous report with `-Force`. The source template `Platform/src/Explorer.html` is always protected, including with `-Force`.

```powershell
Invoke-GCHInfrastructureReportDemo -Force
```

```powershell
$result = Invoke-GCHInfrastructureReportDemo -Quiet -AssetCount 100 -CpuThreshold 95 -Path ./Platform/reports/large.html
$result.Path
$result.Summary
```

To report on the existing synthetic JSON example, first check that its file exists. The storage initializer creates an empty store for a missing path.

```powershell
Import-Module ./Platform/src/Storage.psm1
Import-Module ./Platform/src/Explorer.psm1
$path = (Resolve-Path ./Platform/data/history.gch.json -ErrorAction Stop).Path
$store = New-GCHDataStore -Provider Json -Path $path
$model = Get-GCHInfrastructureReportData -Store $store
$model.Sources
Export-GCHInfrastructureHtmlReport -Store $store -Path ./Platform/reports/history.html
# To replace the same report after refreshing the store
Export-GCHInfrastructureHtmlReport -Store $store -Path ./Platform/reports/history.html -Force
```

The [report rules](docs/architecture.md#infrastructure-explorer) explain latest evidence, ambiguity, indicator counts and reliability. All evidence is embedded in the exported file. Keep reports local and use synthetic stores only.

## Offline checks

Run in dedicated processes. RemoteSigned applies to each test process only.

```powershell
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -Command "Invoke-Pester -Script ./Platform/tests -EnableExit"
pwsh.exe -NoProfile -ExecutionPolicy RemoteSigned -Command "Invoke-Pester -Script ./Platform/tests -EnableExit"
pwsh.exe -NoProfile -File ./Platform/tests/Check-Schema.ps1
pwsh.exe -NoProfile -File ./Platform/tests/Check-Demo.ps1
pwsh.exe -NoProfile -File ./Platform/tests/Check-Storage.ps1
```

Both hosts use Pester 3.4.0. The suite uses legacy Should syntax and execution inside Describe. Pester 5 discovery and assertion compatibility are unverified. The independent Test-Json comparison requires PowerShell 7.6 here. Windows PowerShell 5.1 runs the same cases through the full module validator without Test-Json.

No database, credentials, network or operational modules are required.
