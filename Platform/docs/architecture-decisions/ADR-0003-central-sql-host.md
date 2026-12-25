# ADR-0003 - One central SQL Server database across three engines

Status is proposed for P4.0 review. [ADR-0001](ADR-0001-database-independent-development.md) remains in force.

## Context

The estate has multiple engine generations. A collector's monitored instance and the central repository are independent deployment decisions. The earlier 2022-only proposal at level 160 excludes a required host.

## Decision

Deploy one GCHInfrastructure database per environment on one selected host. Ship one migration chain, one procedure set and one adapter. Target SQL Server 2019 Standard functionality and database compatibility 150 on 2019, 2022 and 2025. Prefer 2022 or 2025. Use Developer editions only for isolated non-production development with synthetic data. Prefer Standard Developer on 2025 to exercise the intended feature set.

Only an approved deployment may configure the new repository. Never change application databases, model, server defaults or monitored instances. A future collector may support older instances independently. No such support follows from the hosting matrix.

## Consequences

Use explicit SQL types, ordinary rowstore indexes, constraints, transactions and table-valued parameters. Avoid newer syntax, edition-exclusive maintenance requirements and engine-specific forks. Test native levels 160 and 170 separately in disposable copies. Promotion needs evidence and approval. Compatibility level does not emulate an older engine, edition, patch level or client stack. See the [design and test matrix](../sql-server-design.md) for release gates.
