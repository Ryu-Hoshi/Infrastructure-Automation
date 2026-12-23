# Infrastructure Intelligence Platform roadmap

This roadmap is incremental. Each phase should be independently testable and
must preserve the standalone behavior of existing operational modules.

## Approval status

P0 through P3.1 passed independent acceptance. Later work requires separate approval.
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

Before P4, decide whether runId must remain globally unique or be scoped by
source and sourceInstance. Specify the implications for observation references,
replay, migrations and database keys. P3.1 preserves the accepted global key.

## P4 — SQL provider and database assets

Implement the SQL Server provider, version-controlled schema definitions,
migrations, and parameterized stored procedures. Use Pester mocks or injected
command dependencies to test SQL command construction, parameter handling,
error handling, and dependency behavior without establishing connections.

**Acceptance:** SQL-specific unit tests run without SQL Server; migrations
record their version and integrity information; errors are surfaced rather
than silently converted to success. Mock tests are not SQL compatibility
evidence.

## P5 — Approved SQL integration gate

Add opt-in database integration tests for migrations, stored procedures,
transactions, and provider conformance. Run only against an isolated,
explicitly approved non-production database.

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
