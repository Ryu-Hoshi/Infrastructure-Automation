# Architecture and storage boundaries

[ADR-0001](architecture-decisions/ADR-0001-database-independent-development.md) governs persistence. The [roadmap](roadmap.md) is the development backlog with acceptance criteria for each milestone.

Future collectors provide source records to adapters. Normalization produces versioned observations. Validate at ingress and again when loading persisted data. Analysis consumes validated observations and presentation renders analysis results. Neither needs a provider implementation. Keep source identifiers separate until P6 resolution. Existing SRC commands retain their own entry points and outputs.

## Mandatory validation boundary

Every future adapter, import, replay, storage write and reload must run full validation before handing data downstream. Use ConvertFrom-ObservationJson for JSON and Assert-Observation for normalized objects. Reject invalid records before persistence or analysis. Schema-only checks omit calendar semantics. Keep run metadata in a separate contract and reuse the observation provenance conventions.

## Open decisions

Review draft promotion, reason vocabulary, unit definitions, clock skew policy, run lifecycle and canonical identity rules. SQL release and integration environment remain open. ADR-0001 establishes the provider boundary and integration gate.

## Provider plan

P3 shares one [storage interface](storage.md) across Memory and JSON. [ADR-0002](architecture-decisions/ADR-0002-local-snapshots.md) records the batch boundary. The future SQL adapter must implement the same commands, ordinal comparisons, exact measurement semantics, half-open queries and ingestion outcomes. Use a database transaction with uniqueness constraints for the complete publication and run the shared provider suite against an isolated database at the P5 gate.

Future connectors could advertise supported scopes and measurements. A future MCP interface could expose discovery and analysis over authorized validated queries. Both would require separate design and access review. P3 contains neither integration.

P4 will version SQL schema snapshots, ordered forward migrations and parameterized procedures together. Record applied versions and checksums, reject drift and test recovery on failure. Mock commands offline to check parameter types, values, timeouts and error propagation. Keep database types inside the adapter.

## P5 integration gate

No SQL release is certified. Proposed baseline for review is SQL Server 2022 at compatibility level 160. Confirm target edition, build and compatibility level before integration. Defer installation until required and separately approved.

Require explicit opt-in and an approved isolated non-production target. Fail a requested run before any connection if approval or target configuration is absent. Verify database identity before writes. Use scoped credentials supplied outside Git, disposable databases and synthetic fixtures. Test clean deployment, upgrades from supported versions, migration replay and drift rejection, procedure results, UTC and value round trips, constraints, transaction rollback and provider conformance. Clean up only run-owned resources. Record engine build, migration versions and results. Require passing real integration evidence before production deployment.
