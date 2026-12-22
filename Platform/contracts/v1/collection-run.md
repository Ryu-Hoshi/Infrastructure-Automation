# Collection run 1.0.0-draft.1

One run describes one collector invocation against one scope. It versions independently of observation draft.2. The [schema](collection-run.schema.json) requires every property. Assert-CollectionRun validates a PSCustomObject using the pinned schema plus calendar and reconciliation checks. Use Int32 or Int64 for counts and seconds in the range 0 through 2147483647.

- Match observations using runId, source and sourceInstance. collectorVersion identifies the producing software. scope names the target population. The demo uses allGuests for VMware and Tanium and windowsGuests for Windows.
- startedAtUtc and completedAtUtc are whole-second Gregorian UTC strings. durationSeconds equals completion minus start. The demo simulates one second for each parallel source timeline independently of local execution speed.
- expectedCount is the distinct population in scope, or null when unknown. observedCount counts distinct targets with recorded outcomes, including explicit timeouts. It equals successfulCount plus failedCount and cannot exceed a known expectation. Targets with no outcome contribute to the coverage gap only.
- completeness is complete when every expected target succeeded, incomplete for any known shortfall and unknown for a null expectation.
- status is ok when there are no failures or known gaps, partial when there are successes alongside failures or gaps, and failed when those problems leave no successes. reason is null for ok and otherwise one of timeout, accessDenied, collectionFailed or noData.
- A successfully read patch failure counts as a successful collection. In the mock environment all metrics on an unreachable endpoint share one failed outcome. Seven missing metrics across two providers may reflect one simulated outage. Never infer retirement or cross-source identity from missing records.

For example, EndpointUnavailable produces a Windows run with eight expected and observed, seven successes, one failure, partial status, incomplete coverage and timeout as the reason. Replay uses the same run ID for identical inputs. This contract does not define persistent write or deduplication behavior.
