# ADR-0002 - Publish complete local snapshots

Status is proposed for P3 acceptance.

## Context

P2 emits small synthetic collections. An observation can only be interpreted with its run provenance. Replay should preserve evidence across PowerShell hosts.

## Decision

Validate and stage runs and observations together under separate case-sensitive ID keys. Publish only when every record passes contract, reference and replay checks. Store normalized native values behind an opaque handle. Use a disposable in-memory snapshot or replace a complete local JSON snapshot before updating the handle. See the [interface](../storage.md) for detailed semantics.

## Consequences

Both providers share a validation and query implementation. Local writes need memory and disk proportional to history. JSON assumes one writer and a local filesystem supporting safe replacement. A future SQL transaction must preserve the same observable batch behavior. ADR-0001 continues to govern integration approval.
