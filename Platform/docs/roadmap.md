# Infrastructure Intelligence Platform roadmap

This roadmap is incremental. Each phase should be independently testable and
must preserve the standalone behavior of existing operational modules.

## Approval status

P0 through P3.1 passed independent acceptance. P4.0 is authorized for design
and documentation only. P4.1 and later stages require separate approval.
The existing contract versions remain unchanged.

## P0 — Foundation decisions

Confirm supported PowerShell and SQL Server versions, migration approach,
data classification, test environment, and repository boundaries. Keep
platform work separate from `SRC`.

**Acceptance:** decisions and defaults are documented; no operational-module
behavior changes. No storage provider is implemented in this phase.

## P1 — Common data contract

Define the versioned observation contract, schema, compatibility policy, and
synthetic fixtures. Keep the contract independent of any storage provider.

**Acceptance:** valid fixtures pass contract validation; malformed or
incompatible records fail clearly; UTC timestamps, provenance, and explicit
quality indicators are represented. Contract and fixture tests run without
SQL Server. No storage provider is implemented in this phase.

## P1.1 — Observation remediation and follow-up backlog

Review draft.2 with shared structural and semantic cases on both hosts.
Confirm native values, explicit missing outcomes, safe reason tokens,
source scope and independent timestamps before approving P2.

Deferred review work, each subject to approval

- Design structured validation results with stable codes, field paths and
  redacted diagnostics. Keep a terminating validation boundary for ingestion.
- Before external ingestion, test duplicate JSON keys, parser differences,
  numeric precision and limits, plus unit and metric consistency.
- Review Pester 5 compatibility and draft promotion after the demonstration.

## P2 — Synthetic generation and mock collection

Use a deterministic shared environment, VMware, Windows and Tanium mock
collectors and a separate collection-run contract. Do not connect to infrastructure.

**Acceptance:** output is reproducible for a given seed, conforms to the
versioned contract, and tests demonstrate no infrastructure access.

Follow-up backlog for review

- Decide replay and duplicate-write semantics before storing deterministic run IDs.
- Revisit partial metric failures within a target, mixed failure reasons and
  the distinction between unknown scope and zero targets before real adapters.
- Review promotion of the draft contracts after the demo. Consider larger
  populations only if laptop measurements justify changing the cap.

## P3 — Storage interface and local providers

The [storage interface](storage.md) defines Memory and JSON publication,
replay, validation and retrieval. Both providers share conformance tests.

**Acceptance:** unit tests use isolated Memory storage; JSON persists and
reloads contract-valid data; both providers exhibit consistent public
behavior. This phase does not require SQL Server.

## P3.1 — Infrastructure Explorer

Deliver an offline HTML dashboard backed by the public P3 queries. Verify
source-specific inventory, historical and latest measurements, unavailable
and ambiguous evidence, and collection investigation on both runtimes.

Follow-up backlog for separate review

- Assess pagination or selective retrieval for larger histories.
- Extend browser checks beyond Chrome.

[ADR-0004](architecture-decisions/ADR-0004-snapshot-identity.md) proposes
retaining the global run key. Review the tighter replay rules before implementation.

## P4 — SQL provider and database assets

### P4.0 — Architecture and database design

Review the [relational model, provider semantics and compatibility matrix](sql-server-design.md).
Approve or revise the proposed ADRs. Keep existing behavior until coordinated
alignment is authorized. No executable database assets or connections.

### P4.1 — Schema and migrations

Version schema definitions, constraints, indexes, migration history and drift
checks. Review preservation of existing evidence before tightening writes.

### P4.2 — Stored procedures

Define typed batch publication, atomic conflict handling, consistent reads,
schema verification and least-privilege permissions.

### P4.3 — PowerShell SQL Server provider

Keep the four public storage commands. Test parameter binding, replay, errors
and hydration with offline mocks on Windows PowerShell 5.1 and PowerShell 7.

**Acceptance:** SQL-specific unit tests run without SQL Server; migrations
record their version and integrity information; errors are surfaced rather
than silently converted to success. Mock tests are not SQL compatibility
evidence.

## P5 — Approved SQL integration gate

Run opt-in migration, procedure, transaction, recovery and provider conformance
tests on isolated approved SQL Server 2019, 2022 and 2025 hosts at level 150.
Use one SQL Server 2019 Standard-compatible implementation. Prefer 2022 and
2025 for deployment. Evaluate native 160 and 170 on isolated copies of the
central database. Leave existing application database settings unchanged.

**Acceptance:** real integration tests pass against the approved target before
any production deployment. A missing or unapproved target fails closed; mock
results alone cannot satisfy this gate.

## P6 — Cross-platform asset identity

Implement scoped identifier normalization and conservative asset resolution.

**Acceptance:** ambiguous identifiers do not silently merge assets; unresolved
cases are surfaced; synthetic edge cases cover identifier reuse and
conflicting sources.

## P7 — Reusable HTML reporting

Build presentation components that consume contract objects without depending
on collection or storage implementations.

**Acceptance:** synthetic reports render consistently, encode untrusted
values, and require no external resources.

## P8 — Independent module adoption

Integrate modules one at a time through optional adapters, only after each
integration is separately approved.

**Acceptance:** modules remain independently usable; existing behavior and
outputs are preserved; adapter tests are isolated from the operational
collection path.
