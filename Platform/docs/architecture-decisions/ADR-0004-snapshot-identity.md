# ADR-0004 - Close snapshots at atomic publication

Status is proposed for P4.0 review. This would tighten [P3 publication](../storage.md) in a separately approved change.

## Context

P3 uses global IDs and reconciles the union of new and saved targets. It can append another observation for an existing target. A historical report can consequently change without a new collection. The Explorer deliberately exposes ambiguity.

## Decision

Keep runId globally unique within the repository and observationId globally unique in its own namespace. Treat both as opaque ordinal tokens. A run fixes source and sourceInstance. Within it, sourceAssetId and name identify one snapshot measurement. Hostnames have no key role.

Publish a complete submitted set atomically, including partial and failed collections. Close at commit. Accept exact full replay and reject additions, changed fields, substitutions and omissions on replay. Corrections use new evidence under new IDs. A future multi-sample contract needs an explicit sample dimension and versioned migration before adoption.

## Consequences

New writers must retain complete retry batches. Without a metric manifest the first submission cannot prove every intended metric exists. Retain ambiguous historical data unchanged and readable. Block incompatible imports pending review. See the [alignment plan](../sql-server-design.md#alignment-and-historical-evidence). No change to existing readers, writers or persisted formats is authorized here.
