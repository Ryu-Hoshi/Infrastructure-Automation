# Architecture and storage boundaries

[ADR-0001](architecture-decisions/ADR-0001-database-independent-development.md) governs persistence. The [roadmap](roadmap.md) is the development backlog with acceptance criteria for each milestone.

Future collectors provide source records to adapters. Normalization produces versioned observations. Validate at ingress and again when loading persisted data. Analysis consumes validated observations and presentation renders analysis results. Neither needs a provider implementation. Keep source identifiers separate until P6 resolution. Existing SRC commands retain their own entry points and outputs.

## Mandatory validation boundary

Every future adapter, import, replay, storage write and reload must run full validation before handing data downstream. Use ConvertFrom-ObservationJson for JSON and Assert-Observation for normalized objects. Reject invalid records before persistence or analysis. Schema-only checks omit calendar semantics. Keep run metadata in a separate contract and reuse the observation provenance conventions.

## Infrastructure Explorer

Explorer.psm1 consumes only Get-GCHObservation and Get-GCHCollectionRun to build a reusable snapshot with Summary, Sources, Assets, Runs and Observations. Reporting adds fields to query copies. The HTML template uses a base64-encoded UTF-8 JSON payload and renders values as text nodes. Native numeric values drive charts and invariant decimal text preserves displayed precision. This local report requires JavaScript, carries its entire dataset and makes no external requests.

- Identity is the case-sensitive source, instance and asset ID triple. Inventory counts include explicit unavailable outcomes. Hostnames are evidence only.
- History spans earliest run start through latest completion. Latest means every run tied for maximum completion time within its source and instance. No older evidence fills an absence. Tied runs retain their separate evidence and run links.
- Conflicting typed values, statuses or units for one asset, run and metric mark all affected observations ambiguous. History preserves each record. Ambiguous values receive no CPU bar or threshold or patch classification.
- Indicator cards count observations across history and separately show latest counts. High CPU requires an ok numeric percent at or above CpuThreshold (default 90, configurable from 0 through 100). Patch indicators require ok Boolean true for the corresponding Windows flag or an explicit failed or pendingReboot patch.state value. These are illustrative indicators, never diagnoses.
- Successful runs have status ok. Incomplete runs have incomplete coverage. Reliability groups runs by completion second and shows successful targets over observed targets, including recorded failures in the denominator. Expected population gaps remain visible in run details. Unavailable measurements are separate from failed targets.

## Open decisions

Review draft promotion, reason vocabulary, unit definitions, clock skew policy and canonical identity rules. The [P4.0 database design](sql-server-design.md) proposes a run lifecycle, exact value mapping and host matrix. Actual builds, clients and integration environments still require qualification.

## Provider plan

P3 shares one [storage interface](storage.md) across Memory and JSON. [ADR-0002](architecture-decisions/ADR-0002-local-snapshots.md) records the batch boundary. The future SQL adapter must implement the same commands, ordinal comparisons, exact measurement semantics, half-open queries and ingestion outcomes. Use a database transaction with uniqueness constraints for the complete publication and run the shared provider suite against an isolated database at the P5 gate.

Future connectors could advertise supported scopes and measurements. A future MCP interface could expose discovery and analysis over authorized validated queries. Both would require separate design and access review. P3 contains neither integration.

P4.0 proposes one central GCHInfrastructure database with three infra tables. [ADR-0003](architecture-decisions/ADR-0003-central-sql-host.md) sets the hosting baseline. [ADR-0004](architecture-decisions/ADR-0004-snapshot-identity.md) retains global IDs and proposes closing each run at publication. That change needs separate approval and coordinated local-provider alignment, including continued access to historical ambiguity. [ADR-0005](architecture-decisions/ADR-0005-exact-measurements.md) preserves exact Decimal values with a coefficient and scale. Current contracts and provider behavior remain in effect.

Future P4 stages will version SQL schema snapshots, ordered forward migrations and parameterized procedures together. Record applied versions and checksums, reject drift and test recovery on failure. Mock commands offline to check parameter types, values, timeouts and error propagation. Keep database types inside the adapter.

## P5 integration gate

No SQL release is certified. Test SQL Server 2019 (minimum), 2022 and 2025 (preferred hosts) at compatibility level 150 using the 2019 Standard feature set. Evaluate 2022 at 160 and 2025 at 170 separately. The central hosting floor is independent of future monitoring coverage. Never change existing application database levels. Defer installation until separately approved.

Require explicit opt-in and an approved isolated non-production target. Fail a requested run before any connection if approval or target configuration is absent. Verify database identity before writes. Use scoped credentials supplied outside Git, disposable databases and synthetic fixtures. Test clean deployment, upgrades from supported versions, migration replay and drift rejection, procedure results, UTC and value round trips, constraints, transaction rollback and provider conformance. Clean up only run-owned resources. Record engine build, migration versions and results. Require passing real integration evidence before production deployment.
