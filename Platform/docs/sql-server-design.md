# GCHInfrastructure database design

P4.0 review draft against platform-p3.1 (dea981d). This document specifies future behavior. There are no deployment assets, connections or engine test results in P4.0.

## Decision summary

Use one central GCHInfrastructure database, the infra schema and one provider behind the four [P3 commands](storage.md). SQL Server 2019 is the minimum host. Prefer 2022 or 2025. Start at database compatibility 150 across all three. Preserve the existing observation and run wire versions. Approve the stricter snapshot policy separately before enforcing it anywhere.

| Decision | Review record |
| --- | --- |
| Engine and edition floor | [ADR-0003](architecture-decisions/ADR-0003-central-sql-host.md) |
| Global IDs, complete replay and closed snapshots | [ADR-0004](architecture-decisions/ADR-0004-snapshot-identity.md) |
| Exact typed values | [ADR-0005](architecture-decisions/ADR-0005-exact-measurements.md) |

## Compatibility and P5 matrix

Each row uses identical versioned artifacts and fixtures. Run each combination from Windows PowerShell 5.1 and PowerShell 7 (initially 7.6.11, with DateKind String support). Test writes from each host read and replayed by the other.

| Host | Initial required P5 test | Additional compatibility test | Deployment position |
| --- | --- | --- | --- |
| SQL Server 2019 (15.x) | 150, also its native level | No higher level on this engine | Minimum, Standard feature ceiling for all builds |
| SQL Server 2022 (16.x) | 150 | Native 160 on an isolated copy | Preferred |
| SQL Server 2025 (17.x) | 150 | Native 170 on an isolated copy | Preferred |

The [Microsoft compatibility matrix](https://learn.microsoft.com/en-us/sql/t-sql/statements/alter-database-transact-sql-compatibility-level?view=sql-server-ver17) distinguishes engine versions from database settings. Explicitly provision and verify 150 for this database alone. Fail closed on an unexpected target or level. Never adjust existing application database levels or server defaults. A monitored SQL instance may be older than 2019. Its collector compatibility, permissions and transport need separate qualification and impose no schema branch on the central host.

Use the [2019 Standard feature set](https://learn.microsoft.com/en-us/sql/sql-server/editions-and-components-of-sql-server-2019?view=sql-server-ver15). Avoid dependencies on Enterprise-only operations, newer JSON types, SQL Server 2022 time functions or newer optimizer features. Standardize on parameterized procedures, rowstore and explicit types. Level 150 still permits engine, patch, resource and plan differences. Compare actual plans, estimates, blocking, memory grants and elapsed times on each engine. Treat native-level runs as evaluation only. Keep 150 until separately approved. A native-level failure blocks that promotion and requires triage against the baseline.

Use Developer Edition for isolated personal tests only. Developer features can mask edition dependencies. Prefer [Standard Developer on 2025](https://learn.microsoft.com/en-us/sql/sql-server/editions-and-components-of-sql-server-2025?view=sql-server-ver17) and require actual Standard validation on intended deployments before claiming edition parity. Record build, edition and compatibility separately. Release qualification applies only to tested combinations.

## Relational model

~~~mermaid
erDiagram
    CollectionRuns ||--o{ Observations : contains
    CollectionRuns {
        bigint RunKey PK
        varchar RunId UK
        varchar Source
        varchar SourceInstance
    }
    Observations {
        bigint ObservationKey PK
        varchar ObservationId UK
        bigint RunKey FK
        varchar SourceAssetId
        varchar Name
    }
    SchemaMigrations {
        int MigrationVersion PK
        binary ContentSha256
    }
~~~

One observation belongs to exactly one run. Runs may record zero outcomes. SchemaMigrations tracks deployment independently. Source and instance are stored once on the parent. No canonical asset, host, lookup or incident table is implied.

**Notation.** All columns are required unless marked nullable. Token means varchar(128) with explicit Latin1_General_100_BIN2 collation. Apply the same binary collation to all contract strings and staging comparisons. Enforce 1-128 ASCII characters, first alphanumeric, remainder alphanumeric or dot, underscore, colon or hyphen. Validate original Unicode input before narrowing. Reject padding, invalid characters, truncation and lossy code-page conversion. Check byte lengths as well as binary equality because SQL comparisons can pad spaces. Preserve case, punctuation and leading zeroes. Never parse IDs or derive identity from hostnames. Enumerations use exact spelling and length.

UTC means datetime2(0) holding a whole Gregorian UTC second. Validate the original invariant yyyy-MM-ddTHH:mm:ssZ string before binding. Reject offsets, fractions and bad dates before coercion. Restore the UTC designation on read without local conversion. Keep measurement and collection times independent. Only the run's own end must follow or equal its start.

### infra.CollectionRuns

Mapping from [run contract](../contracts/v1/collection-run.md) and [schema](../contracts/v1/collection-run.schema.json).

| Contract field | Column | SQL type | Rules |
| --- | --- | --- | --- |
| internal | RunKey | bigint identity | Clustered primary key, never exposed |
| runId | RunId | token | Unique globally across sources and instances |
| schemaVersion | SchemaVersion | varchar(32) | Exactly 1.0.0-draft.1 |
| source | Source | token | Collector family |
| sourceInstance | SourceInstance | token | Installation within family |
| collectorVersion | CollectorVersion | token | Producer version |
| scope | Scope | token | Selected population |
| startedAtUtc | StartedAtUtc | UTC | Start |
| completedAtUtc | CompletedAtUtc | UTC | End |
| durationSeconds | DurationSeconds | int | Nonnegative, elapsed whole seconds |
| expectedCount | ExpectedCount | int nullable | Unknown if null, zero is known |
| observedCount | ObservedCount | int | Recorded target outcomes |
| successfulCount | SuccessfulCount | int | Targets successfully collected |
| failedCount | FailedCount | int | Explicit failed targets |
| status | Status | varchar(8) | ok, partial, failed |
| completeness | Completeness | varchar(12) | complete, incomplete, unknown |
| reason | Reason | varchar(16) nullable | timeout, accessDenied, collectionFailed, noData or null |

Enforce these row checks using explicit null branches so SQL UNKNOWN cannot bypass them.

- Counts are nonnegative through 2147483647 where present. Use widened arithmetic for sums and DATEDIFF_BIG seconds for duration. Observed equals successful plus failed and cannot exceed known expected. The publisher separately reconciles distinct targets.
- Null expected gives unknown coverage. Known expected equal to successful gives complete, otherwise incomplete. No failures and no known gap gives ok. Otherwise positive successes give partial and zero successes give failed. Reason is null exactly for ok. A known zero population with zero outcomes is complete and ok.
- Count targets once, including timeouts. Absent outcomes contribute only to gaps. Patch failure may be successfully measured. Mixed metric outcomes cannot determine target success without a collector policy. Never infer retirement.

### infra.Observations

Mapping from [observation contract](../contracts/v1/README.md) and [schema](../contracts/v1/observation.schema.json).

| Contract field | Column or derivation | SQL type | Rules |
| --- | --- | --- | --- |
| internal | ObservationKey | bigint identity | Clustered primary key |
| observationId | ObservationId | token | Unique globally in the observation namespace |
| runId | RunKey to CollectionRuns.RunId | bigint FK | Required, no cascading updates or deletes |
| source | Parent Source | token | Require submitted match before projection |
| sourceInstance | Parent SourceInstance | token | Require submitted match before projection |
| schemaVersion | SchemaVersion | varchar(32) | Exactly 1.0.0-draft.2 |
| sourceAssetId | SourceAssetId | token | Opaque within source and instance |
| observedAtUtc | ObservedAtUtc | UTC nullable | Unknown stays null |
| collectedAtUtc | CollectedAtUtc | UTC | Required even on failure |
| name | Name | token | Metric name |
| unit | Unit | token | Preserve none when supplied |
| status | Status | varchar(16) | ok, unavailable, error, notApplicable |
| quality | Quality | varchar(12) nullable | good, suspect or estimated on success |
| reason | Reason | varchar(16) nullable | noData, timeout, accessDenied, unsupported or collectionFailed |
| value discriminator | ValueKind | varchar(8) | number, boolean, text, missing |
| value numeric | Coefficient | decimal(29,0) nullable | Signed exact significand |
| value numeric | NumericScale | tinyint nullable | 0 through 28 |
| value projection | NumericValue | decimal(38,9) nullable | Derived exact subset only |
| value Boolean | BooleanValue | bit nullable | Preserve false |
| value text | TextValue | nvarchar(512) nullable | Up to 256 Unicode scalar values |

Proposed snapshot uniqueness is (RunKey, SourceAssetId, Name). Source and instance are fixed by RunKey. Check status, kind and payload together. For ok, require quality, null reason and exactly one nonmissing payload branch. For all other statuses require missing, null quality, a controlled reason and every payload column null. Return a required null value property on non-success. Omit reason on successful observations. Always return the run reason property, possibly null.

For text, require 1-1024 bytes of UTF-16 storage with valid paired surrogates, 1-256 scalar values and no U+0000-001F or U+007F-009F. Use the full validator plus strict encoding checks for scalar semantics and SQL checks for byte bounds and branch shape. Preserve trailing spaces, combining sequences and numeric-looking strings exactly. Compare byte length and binary content. For Boolean require the original native type before bit binding. All unrelated payload fields must be null.

### infra.SchemaMigrations

| Column | SQL type | Rules |
| --- | --- | --- |
| MigrationVersion | int | Positive, ordered clustered primary key, one per committed migration |
| MigrationName | varchar(128) | Unique immutable ASCII label |
| ContentSha256 | binary(32) | Digest of the ordered immutable migration package including procedure and type definitions |
| AppliedAtUtc | datetime2(7) | Database UTC audit time |
| AppliedBy | nvarchar(256) | Original authenticated deployment identity |
| ReleaseId | varchar(128) | Immutable repository release identifier |

This ledger versions infrastructure independently of wire schema versions. No telemetry foreign keys. No failed or pending rows. Capture failed attempts in protected deployment logs.

## Exact values

Apply the accepted P3 numeric boundary first. Integer and Decimal inputs must fit System.Decimal exactly. Single and Double use invariant G7 and G15 respectively and must round-trip through Decimal to the original value. Reject unsupported precision, nonfinite inputs and overflow before binding. Never normalize via floating JSON or infer a type from text.

For number, require both exact fields. Value equals coefficient times ten to the negative scale. Limit absolute coefficient to 79228162514264337593543950335. Strip factors of ten while scale is positive. Zero is (0,0). Reject noncanonical combinations. Generate the projection only at normalized scale 0-9, where all 29 integer digits still fit. Require null projection above 9. Derive the projection on the server by inserting the decimal point in invariant signed digits with needed zero padding and converting only after range and scale checks. Check against that derivation. Never use a successful cast alone as evidence of exactness. SQL conversions can [round excess fractional digits](https://learn.microsoft.com/en-us/sql/t-sql/data-types/decimal-and-numeric-transact-sql?view=sql-server-ver17).

| Input | Canonical pair or branch | Projection |
| --- | --- | --- |
| 42.500 | (425, 1) | 42.500000000 |
| -0.00 | (0, 0) | 0.000000000 |
| 79228162514264337593543950335 | (79228162514264337593543950335, 0) | Exact, nine fractional zeros |
| -79228162514264337593543950335 | (-79228162514264337593543950335, 0) | Exact |
| 0.0000000000000000000000000001 | (1, 28) | Null |
| -7.9228162514264337593543950335 | (-79228162514264337593543950335, 28) | Null |
| false, "0", unavailable | boolean, text, missing respectively | Null |

Read the pair directly and reconstruct Decimal from sign, magnitude and scale. The projection never participates in replay. Numeric equality uses the pair. Sorting by the pair lexically is incorrect. Restrict native ranges and aggregates to compatible metrics and units with proven full projection coverage. Report numeric and projected counts. If they differ, use bounded exact client arithmetic or explicitly decline the aggregate. Never treat null as zero or silently omit precision. Even fully projected sums can overflow. Test bounds and reject overflow. No aggregates are required for current retrieval.

P5 vectors include both extrema, smallest positive and negative step, maximal scaled coefficient, scales 9 and 10, equivalent scales, signed zero, out-of-range integers, lossy floating inputs, string "001", Boolean false, supplementary Unicode at the 256-scalar boundary, trailing spaces, invalid controls, nulls and conflicting typed replays. Compare native values across both clients and all providers. Test malformed projections and direct constraint violations separately.

## Alignment and historical evidence

The [accepted implementation](../src/Storage.psm1) uses case-sensitive global IDs, full record comparison and a staged union of target IDs. Memory isolates copies. JSON validates on reopen, checks integrity and replaces one snapshot under a single-writer assumption. SQL should reproduce the public results while using database transactions for durability and concurrency.

| Situation | P3 today | Proposed common policy after approval |
| --- | --- | --- |
| New valid complete set | Insert | Insert, then close at commit |
| Identical full set, different order or numeric CLR width | Skip | Skip |
| Reused ID with different evidence | Reject batch | Reject batch |
| Same run with only some previously saved observations | Can skip based on union | Reject incomplete replay |
| New metric for an existing target in a published run | Can append | Reject addition |
| Different observation IDs for one run, asset and name | Can retain both | Reject duplicate slot even with equal values |
| Same ID, same contents twice within submission | Count duplicate as skipped | Preserve before checking distinct slots |
| Failed or partial run with matching recorded outcomes | Accept | Accept and close |

1. Obtain independent approval of ADR-0004 and version the publication policy separately from wire records. Freeze shared fixtures for both current behavior and proposed changes. Include missing entire runs, zero outcomes, omitted rows, substitutions, extra targets, tied completion times and intra-batch conflicts. Replay completeness is per submitted run. Separate runs from an earlier multi-run submission need not all be replayed.
2. Inventory existing snapshots read-only using the accepted reader. Preserve originals and verified backups. Flag duplicate slots and ambiguous values by source, instance, asset, run and metric. Retain access via the original reader and Explorer, including equal-valued duplicates. Never select a winner, rename evidence, rewrite IDs or silently skip records.
3. Separate historical loading from new-write policy before changing Memory or JSON. Today JSON reuses the merge logic on reopen. Blindly tightening it could strand archives. Keep compatible history readable, block incompatible imports as a whole with a diagnostic and defer exceptions to explicit review. Do not infer former publication boundaries from final snapshots.
4. Align Memory and JSON together behind the same approved policy and pass shared tests before enabling SQL writes. Import only validated unambiguous complete sets with original IDs. Compare all fields, counts and Explorer results against originals before cutover. Keep rollback copies. If unresolved, leave the affected store on the accepted reader and postpone cutover.

## Procedure and provider boundary

These are interface descriptions only. All procedures are under infra. Use explicitly sized, named parameters and typed result columns. Bind DBNull for nullable values. Validate filter inputs before conversion and preserve literal values. No string-built SQL or caller-controlled object names.

| Procedure | Inputs | Return and public mapping |
| --- | --- | --- |
| GetSchemaVersion | None | Ordered migration versions, names, digests and release IDs. Verify exact supported manifest, database identity, engine and level when New-GCHDataStore opens an explicitly configured SQL store. Never provision on open. |
| PublishCollection | Runs and Observations, two versioned read-only table-valued parameters | One outcome row for Publish-GCHCollection, after commit or semantic rejection |
| GetObservations | Optional Source, SourceInstance, SourceAssetId, Name, RunId, Status, CollectionStatus, ObservedFromUtc, ObservedToUtc, CollectedFromUtc, CollectedToUtc | Get-GCHObservation returns one contract object per matched measurement, including parent provenance |
| GetCollectionRuns | Optional Source, SourceInstance, RunId, Status, Completeness, StartedFromUtc, StartedToUtc, CompletedFromUtc, CompletedToUtc | Get-GCHCollectionRun returns one contract object per matched run including zero-target runs |

Filter types mirror column types. Observation Status filters the measurement and CollectionStatus the parent. Combine parameters with AND. Omitted bounds are open, From inclusive and To exclusive. Exclude unknown observed times whenever either observed bound is present. Use exact case-sensitive matches, no wildcards. Empty yields no objects. No implicit top limit, latest selection or ordering. Hydrate fresh PSCustomObjects and run the full validators before returning any results. Keep internal keys and SQL client types private. Fail on invalid stored data, unsupported versions or partial reads. Console output stays off the success stream.

### Publication protocol

- Require a nonempty Runs array and an Observations array, possibly empty. Validate every ordinary record with [Assert-CollectionRun](../src/CollectionRun.psm1) and [Assert-Observation](../src/Observation.psm1), including exact versions, closed field sets, calendar semantics and native values. Use the current JSON validation boundary for JSON inputs. Every observation must match its submitted run, source and instance exactly.
- Each input type carries a submission ordinal plus the corresponding table's contract fields, without internal keys. Observations include public runId, source and sourceInstance, type discriminator and authoritative payload fields. Omitted success reason maps to null only after validation. No client projection. Preserve duplicate IDs for accounting. Validate before narrowing, including timestamp resolution, length and numeric precision. The procedure independently checks staged shapes, token rules, typed branches, provenance and target populations. Constraints enforce stored invariants. Direct procedure callers cannot recover information already lost to a client conversion.
- Normalize and stage both sets. Identify duplicates by ordinal, compare all fields with null-safe typed equality and count distinct targets per submitted run against observedCount. A complete target count cannot prove metric completeness on first publish. Do not infer target failures from unavailable row counts. For larger inputs consider indexed temporary staging after measurement because [TVP columns have no statistics](https://learn.microsoft.com/en-us/sql/relational-databases/tables/use-table-valued-parameters-database-engine?view=sql-server-ver17).
- Start one transaction with automatic abort on runtime errors and a bounded transaction-owned exclusive application lock shared by all publishers in this database. Serialize writers initially, including absence checks. Acquire before reading saved IDs. Check lock return codes, recheck schema compatibility and use a consistent key order. Coordinate deployments with the same exclusion boundary. No direct runtime table writes.
- Compare existing run metadata and both directions of the distinct submitted and stored observation sets by ID and full content. Detect global observation ID reuse across runs. Compare target and metric slots within new sets. Equal values with different observation IDs do not constitute identical replay. SQL nulls compare equal only to null. Ignore field order and presentation formatting. Never rely solely on hashes.
- Reject the entire batch on any error, including mixtures of new and conflicting runs. Otherwise insert only new parents, resolve RunKey by public ID and insert children. Verify inserted counts, commit once and only then return success. Unique keys and FK constraints remain a final defense. Never publish a run header separately or expose an in-progress status.
- On exceptions roll back any active transaction and propagate a sanitized terminating error. Deadlock victims may retry the identical full request with bounded backoff. On connection loss around commit report uncertain outcome and reconcile by exact replay. Never fabricate zero inserts or generate fresh retry IDs. No dirty reads.

**Outcome contract.** Return Submitted, Inserted, Skipped, Conflicting, Invalid and Outcome. Submitted counts both original arrays. Count each incoming record once for classification. Invalid covers contract, provenance and population violations. Conflicting covers valid reused IDs with changed content, duplicate slots and new evidence against closed runs. For omissions charge a conflict to the submitted run in place of a skip. Count an exact duplicate as Skipped. Prefer invalid over conflict over skip on the same row. Rejected has zero Inserted, even if valid new candidates remain, so diagnostic counts need not sum to Submitted. Published indicates committed new rows. Unchanged means every record skipped. Preserve P3's terminating errors for malformed envelopes and operational failures. Freeze exact counts for combined failures before adapter implementation.

### Reads and Explorer

[Explorer](../src/Explorer.psm1) reads runs then observations separately. Two independent reads can straddle a commit. Propose a consistent read view per SQL handle, matching P3 reopen semantics. Capture a committed RunKey high-water mark under the matching shared publication lock at open. Allocate all keys after exclusive lock acquisition, prohibit reseeding, out-of-band writes and mutation, and pass the internal upper bound to both query procedures. Never use an unconstrained identity maximum with parallel writers. Advance the publishing handle after a successful write and reopen to refresh other handles. Serialize use of each handle. Revisit this approach before retention deletes or concurrent writers, with a transaction-scoped snapshot as an alternative.

Return all ties at latest completion per source and instance, absent observations unchanged, null observed time, original quality, controlled reasons and exact typed values. The Explorer computes latest, signals, ambiguity, reliability and history itself. Preserve the case-sensitive identity triple and both collection and observation timestamps. Two default collections should still yield 204 observations, six runs and seven unavailable measurements. Collection failure is independent of ingestion failure.

## Indexes and capacity

Start with clustered surrogate primary keys for narrow row locators, unique nonclustered public IDs and the unique snapshot key. The snapshot key begins with RunKey and supports run joins, target checks and replay. Add CollectionRuns (Source, SourceInstance, CompletedAtUtc descending, RunKey) including Status and Completeness for latest and source history. Add Observations (SourceAssetId, Name, ObservedAtUtc, RunKey) for specific metric histories, always joining the parent for source scope. Add a narrow CollectedAtUtc, RunKey index for collection windows if supported by plans. Avoid duplicating text payloads in covering indexes. Measure status, start-time and global completion filters before adding indexes. Test case-sensitive token selectivity, ties, null dates, uneven source volumes and write amplification.

Illustrative independent scopes over 600 synthetic guests, including 480 Windows guests. One run per scheduled scope. Assume full attendance and fixed metric counts, including explicit unavailable outcomes.

| Scope | Targets | Metrics per target | Cadence | Runs/day | Observations/day |
| --- | ---: | ---: | --- | ---: | ---: |
| VMware CPU | 600 | 1 | 5 min | 288 | 172,800 |
| VMware inventory | 600 | 3 | 6 hours | 4 | 7,200 |
| Windows inventory and readiness | 480 | 4 | 1 hour | 24 | 46,080 |
| Tanium inventory and patch | 600 | 3 | 4 hours | 6 | 10,800 |
| Total | | | | 322 | 236,880 |

90 days gives 28,980 runs and 21,319,200 observations before retries, backfills or growth. Identical replay adds no rows. At an illustrative 300-600 bytes per observation including indexes, allow roughly 6.4-12.8 GB decimal before free space, logs, temporary staging, backups and restore space. Measure actual row widths, peak batch latency, reads and log growth. The generator's 100-guest limit stays unchanged.

Mixed scopes matter. A newer CPU-only run can leave inventory absent under today's per-instance latest rule. Keep that behavior visible. Review a separate scope-aware presentation policy before automating mixed schedules. Do not silently backfill older values. Full-history export embeds everything and is impractical at this scale. Plan bounded time and source queries, run-specific drill-down and consistent pagination with a stable tie breaker. Any restricted report must label its window and totals. Consider rollups or archives only after retention and precision review. No partitioning or warehouse is proposed.

## Security, deployment and recovery

- Require an explicit environment classification, approved server and database allowlist, expected instance identity, compatibility level, supported manifest, connection and command timeouts and Windows integrated authentication. Keep endpoint values and identity provisioning out of Git. No implicit local instance, SQL password, embedded secret or fallback to another database. Use synthetic data exclusively during personal development.
- Set encryption explicitly on both clients and require certificate chain and server-name validation. Disable TrustServerCertificate. Fail on an untrusted, expired or mismatched certificate. Plan trusted certificate provisioning even for isolated tests. Verify negotiated transport and authentication on each engine. See [Microsoft client encryption guidance](https://learn.microsoft.com/en-us/sql/connect/ado-net/encryption-and-certificate-validation). Select and pin a supported client for each runtime after dependency review. Do not rely on driver defaults or assume identical .NET APIs.
- Separate Windows groups for provisioning, deployment, ingestion and reporting. A DBA provisions the approved database, principals and backup policy. The deployer has scoped schema and ledger privileges only during controlled changes. Ingestion gets connect, schema-version check, publish execution and required EXECUTE and REFERENCES on the two table types. Reporting gets connect, version and read procedures only. Use common ownership or reviewed module signing for internal access. No runtime direct table grants, DDL, role administration, db_owner or sysadmin. Acquire read watermarks only through authorized procedures. Test both positive and denied operations.
- Bootstrap the ledger in the first migration. Use a checked-in ordered manifest with deterministic UTF-8 package bytes, fixed file order, normalized line endings and per-version SHA-256. Include procedure and type changes in new immutable versions. Keep review snapshots separate from the single migration execution path. Compare applied history with a contiguous manifest prefix and check actual object definitions, constraints and permissions for drift. Stop on missing, changed, extra or partially applied versions. Repeat of a verified version is a no-op.
- Acquire exclusive deployment control, verify target and backup, quiesce clients, apply one transactional version with its ledger row, verify postconditions and release. On error roll back, log safely and stop. Version incompatible TVP types and procedures together. Plan nontransactional provisioning separately. Prefer a forward repair migration or restore from a tested backup. Never rewrite applied history. Prevent older clients from using unsupported schemas.
- Agree recovery point and recovery time objectives with the owner before deployment. Choose recovery model and full, differential and, where applicable, log backup cadence accordingly. Protect backup access and encryption keys, keep an independent copy and rehearse restore to an isolated compatible host. Verify manifest, consistency, counts, replay and Explorer after restore. Do not assume a newer-engine backup can restore onto an older host merely because both use 150.
- The initial 90-day detail horizon is a sizing target. No automatic deletion. Before any purge approve holds, late-arrival treatment, archive format, restore verification and replay protection for expired IDs. Proposed eligibility uses whole runs completed strictly before the UTC cutoff. Preserve all associated observations and metadata together. Coordinate with outstanding readers and backups. Never expire migration history.

## Proposed layout and acceptance gates

Future paths under Platform only. No directories or executable SQL are introduced in this milestone.

| Proposed path | Responsibility |
| --- | --- |
| sql/schema/ and sql/migrations/ | Reviewable target definitions, ordered immutable packages and checksums |
| sql/procedures/ and sql/types/ | Procedure and TVP sources packaged into versioned migrations |
| src/Storage.psm1 and src/providers/SqlServer.psm1 | Existing facade and private adapter, typed client binding and result decoding |
| tests/storage/ and tests/sql/offline/ | Shared provider vectors and offline command tests |
| tests/sql/integration/ | Explicitly gated real-engine tests outside the default offline run |

| Stage | Work and evidence required before advancing |
| --- | --- |
| P4.0 | Review this mapping, three proposed ADRs, scope and risks. Approve alignment separately. No implementation. |
| P4.1 | Freeze publication policy and preservation tests. Designate owners for alignment. Author schema, constraints, indexes, migration ledger, manifest and deployment checks. Offline review of dependency order, digests, drift handling and 2019 syntax. Defer execution to P5. |
| P4.2 | Define versioned batch types and four procedures. Review null-safe comparisons, duplicate counting, locking, timeout and rollback paths, grants and result schemas. Use deterministic expected-result fixtures. |
| P4.3 | Implement adapter behind existing commands after policy alignment. Mock client creation, typed parameters, validation before I/O, conversion, result shape, authorization failure, retry boundaries, stale schema and disposal on both PowerShell hosts. Re-run Memory, JSON and Explorer tests. No engine access. |
| P5 | With separate approval, run each matrix cell in an isolated disposable database. Capture artifacts and compare results. No production rollout from mock evidence. |

**P5 execution checklist**

1. Require explicit opt-in and approved non-production configuration before any connection. Missing authorization or configuration fails a requested run. Verify actual engine, build, edition, target identity and level before writes. Use synthetic fixtures, scoped accounts and run-owned resources only.
2. Exercise clean deployment, upgrade from each supported manifest, repeated deployment, deliberate drift, failed migration and recovery. Verify denied grants, TLS failures, direct constraints, transaction rollback and database reopen.
3. Run [observation cases](../tests/Cases.ps1), [run and scenario checks](../tests/Demo.Tests.ps1), [shared storage tests](../tests/Storage.Tests.ps1) and [Explorer expectations](../tests/Explorer.Tests.ps1) adapted to the SQL fixture. Include empty results, status filters, UTC bounds, malformed provenance, target mismatches, unknown coverage, same-hostname separation, tied latest runs, typed replay, complete historical comparison, 10 and 100 guests. Test archived ambiguous history separately from new-write rejection.
4. Race identical and conflicting publishers and a reader crossing a commit. Verify at most one insertion, no orphan or partial records, stable read boundaries, bounded timeout behavior and exact replay after lost acknowledgement. Benchmark mixed schedules using repeated bounded synthetic batches and capture plans and capacity metrics.
5. Record client and PowerShell versions, migration digests, matrix cell, test counts, failures, restore evidence and cleanup. Remove only run-owned resources. Block release on missing required coverage, data mismatch or unresolved integrity failures.

## Open review items

- Approve closure and the precedence of diagnostic counters. Decide how incompatible historical archives remain accessible long term and whether future sampling needs its own contract.
- Validate the high-water mark under recovery and retention. Decide whether serialized publication meets measured concurrency needs. Qualify exact projection costs and index selection before tuning.
- Confirm client and Windows identity support, trust provisioning, edition and build availability, native-level test environments, recovery objectives, report window policy and archive obligations. No host, performance target or production release is certified here.
