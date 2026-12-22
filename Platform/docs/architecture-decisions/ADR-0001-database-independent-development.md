# ADR-0001: Database-independent platform development

- Status: Accepted
- Decision date: 2026-12-21

## Context

The platform must be developable and unit-testable without a local SQL Server
installation. Collection, normalization, analysis, persistence, and
presentation must remain separate concerns. Collection modules must continue
to operate independently, and all persistence options must use the same
versioned data contracts.

## Decision

Define a provider-neutral storage interface with consistent public operations.
The interface and its providers consume the common versioned contracts, not
provider-specific models.

The planned providers are:

1. **Memory** — isolated, disposable storage for fast unit tests.
2. **JSON** — lightweight persistent storage for local development.
3. **SQL Server** — database-backed storage for real integration scenarios.

Keep the storage interface behind the persistence boundary. Collection,
normalization, analysis, and presentation must not depend on a particular
provider. The precise operation names and signatures are to be designed with
the storage-interface implementation task; likely operations include
persisting runs and observations and querying observations by asset, type, or
time.

Pester unit tests must run without SQL Server. Use mocks or injected
dependencies to test SQL command construction, parameter handling, error
propagation, and dependency behavior without opening a database connection.
These tests verify client-side behavior only; they do not establish SQL Server
compatibility or database correctness.

Keep SQL migrations, schema definitions, stored procedures, and database
integration tests under version control. Before production deployment, run
real integration tests against an isolated, explicitly approved
non-production SQL Server database. This gate is mandatory and cannot be
replaced by mocks.

## Consequences

- Contract development, synthetic data generation, and unit tests do not
  require SQL Server.
- The Memory and JSON providers can support early development while the SQL
  provider is implemented independently.
- Provider behavior and public operations need conformance tests against the
  same contract fixtures.
- SQL-specific tests must distinguish mocked unit coverage from real database
  integration coverage.
- Production deployment is blocked until the approved non-production
  integration test gate passes.

## Scope

This decision does not authorize implementation of storage providers or SQL
integration in the current P0/P1 scope. It establishes architecture
constraints and future backlog work only.
