# Observation 1.0.0-draft.2

This draft supersedes the provisional 1.0.0 label. The v1 folder tracks the current candidate for major version 1. Advance the draft suffix for each wire revision until the initial platform demonstration is validated. No stable release exists. Accept only explicitly tested exact versions. After release keep each published version immutable in its own directory. Breaking changes require a new major, backward-compatible additions a minor and clarifications a patch. Adding fields to a closed record breaks older readers.

One record describes one attempted measurement. See the [schema](observation.schema.json), [success](../../fixtures/v1/performance.json) and [missing measurement](../../fixtures/v1/unavailable.json). All declared fields except reason are required, including nullable fields. Names and tokens are case sensitive.

## Shared provenance

- schemaVersion identifies this exact contract. observationId identifies the record and runId links to a future separate collection-run record.
- source identifies the collector family. sourceInstance identifies the originating installation within that family. sourceAssetId is opaque and local to that pair. The triple does not establish canonical identity across systems.
- collectedAtUtc records when the collector obtained the result. observedAtUtc is the source measurement time or null when unknown. Never copy collection time into an unknown observation time. Use whole-second Gregorian UTC strings like 2026-01-01T00:00:05Z.
- Identifiers, name and unit use 1 to 128 ASCII characters beginning with an alphanumeric. Subsequent characters also allow dot, underscore, colon and hyphen. Use none for unitless measurements.

## Measurement outcome

| status | value | quality | reason |
| --- | --- | --- | --- |
| ok | finite number, Boolean or text | good, suspect or estimated | absent |
| unavailable, error or notApplicable | null | null | required token |

Use noData, timeout, accessDenied, unsupported or collectionFailed as non-sensitive reason tokens. Never include raw exception text. Quality describes confidence in a returned measurement. Preserve zero, false and numeric-looking strings as supplied. Text allows 1 to 256 Unicode code points excluding C0, DEL and C1 controls.

## Validation boundary

ConvertFrom-ObservationJson accepts one JSON object string and returns a fully checked PSCustomObject or throws. Assert-Observation validates a single PSCustomObject and throws a diagnostic. Test-Observation returns a Boolean. Dictionaries, arrays, DateTime fields and raw JSON strings are unsupported object inputs. Use ordinary data properties. Windows PowerShell 5.1 preserves ISO strings directly. PowerShell 7 requires ConvertFrom-Json with DateKind String (tested on 7.6.11). Native numeric CLR types and precision can vary by host.

The schema checks structure, status combinations, token boundaries and timestamp component ranges. Full validation also checks month lengths and leap years with invariant TryParseExact. Schema success alone never authorizes ingestion. No clock ordering rule is assumed.

The adapter pins the reviewed UTF-8 schema by SHA-256 after CRLF normalization. Any change, including formatting, fails module import until reviewed. Compare the changed schema with the adapter, implement new rules, add shared cases and update the digest together. This guard avoids silently accepting unsupported keywords.
