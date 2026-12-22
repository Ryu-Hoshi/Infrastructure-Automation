# P3 storage interface

Import Platform/src/Storage.psm1 once per session. See the [historical demo](../README.md#p3-storage-demonstration). The four commands keep the provider choice in initialization. Publish names the whole batch operation because one decision covers both kinds of record.

## Handles and publication

- `New-GCHDataStore -Provider Memory` (default) creates an isolated empty store. Keep the returned handle in the same session and module instance. Reimporting with Force discards access to existing handles.
- `New-GCHDataStore -Provider Json -Path ./Platform/data/history.gch.json` creates missing directories and an empty snapshot or validates and opens the existing file. Use a local Windows disk and a dedicated path. Use Platform/data or the ignored .gch.json suffix for generated stores. Fixtures stay tracked.
- `Publish-GCHCollection -Store $store -Collection $demo` accepts the P2 object. Runs must be a nonempty array and Observations an array. Only these two arrays persist. Use ordinary PSCustomObject data records with scalar properties. Malformed batch envelopes, invalid handles, query errors and file errors throw.

The publisher calls Assert-CollectionRun and Assert-Observation, including calendar and outcome checks. Every submitted observation needs a submitted run with matching runId, source and sourceInstance. Distinct sourceAssetId counts per run must agree with observedCount across staged and saved records. The caller supplies complete collections. The contracts have no metric manifest, so storage cannot detect an omitted individual metric or infer target success from mixed metric outcomes. A partial or failed collection is valid evidence. Missing data implies no retirement.

Run IDs and observation IDs occupy separate ordinal, case-sensitive namespaces. Source asset IDs are opaque within source and source instance. There is no identity mapping. Compare validated fields by name and value, ignoring property order and numeric CLR width. Preserve exact strings including case. A new ID inserts, identical content skips and different content under the same ID rejects the entire batch. The same rules apply within one submission. Additional distinct metric IDs must still respect the run population.

Publish returns one object. Submitted counts both arrays. Inserted counts committed records. Skipped counts identical matches, Conflicting counts reused IDs with different evidence and Invalid counts rejected records including unresolved references. Population checks follow record validation. Outcome is Published, Unchanged or Rejected. On rejection Inserted is zero and otherwise valid new records remain uncommitted. No automatic repair or overwrite occurs.

## Queries

Both commands emit independent copies, one per match, in unspecified order. Combine filters with AND. Exact matches are case sensitive. Use `@(...).Count` for zero or more results.

| Command | Exact filters | UTC range prefixes |
| --- | --- | --- |
| Get-GCHObservation | Source, SourceInstance, SourceAssetId, Name, RunId, Status, CollectionStatus | Observed, Collected |
| Get-GCHCollectionRun | Source, SourceInstance, RunId, Status, Completeness | Started, Completed |

Observation Status refers to the measurement. CollectionStatus selects the linked run status. Append FromUtc for an inclusive lower bound and ToUtc for an exclusive upper bound. Each is optional. Use whole-second Gregorian UTC strings. Null observedAtUtc matches only when neither observed boundary is supplied. Collection-time filters still apply.

```powershell
Get-GCHObservation $store -Source vmware -SourceInstance lab-vmware-01 -SourceAssetId vm-1001 -Name cpu.utilization -ObservedFromUtc '2026-01-01T00:00:00Z' -ObservedToUtc '2026-01-02T00:00:00Z'
Get-GCHCollectionRun $store -Status partial -CompletedFromUtc '2026-01-02T00:00:00Z'
```

## Numeric and file format rules

Both providers normalize numeric measurements to System.Decimal. Decimal values and integers in its range are exact. Single and Double use invariant G7 and G15 respectively and must convert through Decimal and back to the original floating value. Unsupported range or precision rejects the batch. Signed zero and decimal scale have no separate identity. Boolean, text (including numeric-looking strings), numbers and null remain distinct. Pass native contract objects before any lossy JSON conversion.

The gch-1 UTF-8 JSON envelope contains format, payload and sha256. Payload is a JSON string containing Runs and Observations arrays. Numeric measurement values use a single decimal property containing invariant G29 text to avoid JSON parser rounding. Other scalar values keep their JSON types. The checksum covers the exact UTF-8 payload string using uppercase hyphenated SHA-256 bytes. Reopening verifies the checksum, decodes measurements and repeats ingestion checks. Corruption raises an error. The checksum detects accidental changes and provides no authentication. Use only trusted synthetic snapshots.

Publication stages copies, writes a sibling .gch-tmp file, checks the opened file digest and uses File.Replace for updates or File.Move for creation. A failed replacement leaves the previous snapshot available. Queries read the handle's snapshot. Reopen to see another session's changes. A stale digest blocks writes but concurrent writers can race between checking and replacing. Use one writer at a time. Whole-history rewrites, no crash recovery journal and no power-loss durability guarantee limit this provider to small local demonstrations.
