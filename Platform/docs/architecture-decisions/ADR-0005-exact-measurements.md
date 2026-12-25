# ADR-0005 - Preserve exact typed measurement values

Status is proposed for P4.0 review.

## Context

P3 normalizes supported numbers to System.Decimal. A single fixed-scale SQL decimal would need 29 whole digits and 28 fractional places to cover the union of legitimate inputs. SQL Server supports at most 38 digits of [decimal precision](https://learn.microsoft.com/en-us/sql/t-sql/data-types/decimal-and-numeric-transact-sql?view=sql-server-ver17). Floating point changes equality. Canonical text alone complicates validation, numeric sorting and aggregation.

## Decision

Use a type discriminator and disjoint Boolean, Unicode and numeric payloads. Represent numbers as a canonical signed integer coefficient with a base-ten scale. This pair is authoritative. Keep an optional exact decimal(38,9) query projection for common metrics. Do not persist redundant formatted text. Reconstruct invariant G29 when the P3 representation is needed.

## Consequences

Replay ignores insignificant scale and signed zero. One exact comparison needs two fields. A missing projection can indicate an exact high-scale number. Aggregates must report coverage or fall back to exact arithmetic. The [measurement rules](../sql-server-design.md#exact-values) define validation and boundary tests.
