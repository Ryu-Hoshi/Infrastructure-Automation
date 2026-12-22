# Engineering standards

- Target Windows PowerShell 5.1. Use approved verbs, explicit parameters, terminating errors for invalid input and explicit module exports. Keep runtime dependencies local. Use ASCII for scripts or UTF-8 with BOM for non-ASCII scripts on 5.1.
- Keep JSON UTF-8 and culture independent. Use fixed IDs, UTC dates and values. Treat future operational identifiers and telemetry as sensitive. Keep real exports, secrets and environment details out of fixtures, logs and Git.
- Run Pester locally with no external services. Cover success, missing fields, wrong types, unsupported versions and boundary cases. Keep schema and validator behavior aligned. Document any semantic checks beyond JSON Schema.
- Review diffs and untracked files before handoff. Update contract documentation, fixtures and tests together. Record architectural changes in a new decision. Preserve accepted decisions and require review before starting another milestone.
