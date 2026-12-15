# 1342: Gate plain selects on audited records behind a logged read function

- Status: accepted
- Date: 2026-12-10
- Summary: Gate plain selects on audited records behind `subject_read`, which logs the read (`reads.gate`)

## Context

NEN 7513 asks for a log of who accessed which client record, when and why, for every access path. `subjects.<type>.auditReads` logs the reads that go through the blocks' read functions, but a plain PostgREST select on the record's table calls no function and is not logged (ADR 0134). Since 0.107.0 an authorization provider can list a table under `readLogged`, which routes reads through its own logged function (ADR 1327), so a provider that does this closes the gap already and the type then has `auditReads` turned off. An app without such a provider still had no way to close it except by hand.

## Decision

`blocks.subjects.options.reads.gate: true` closes the gap for every type with `auditReads`. The `subjects` block then adds, for each audited type's table, a restrictive select policy `bsb_read_gate` for `anon` and `authenticated` with `using (false)`, and enables row level security on it. It also adds `subject_read(subject_type, subject_id, purpose)`, a security definer function that checks `can_subject(..., 'read')`, returns the record as jsonb and calls `record_subject_read`, so the read writes the audit entry with the NEN 7513 fields. A missing record, or one the caller may not read, returns null and logs nothing. The service role and the table owner bypass the policy, so the blocks' security definer read functions are unaffected. The option defaults to false, so existing apps change nothing. A table the provider lists in `readLogged` already has `auditReads` off and gets no gate.

## Alternatives considered

- **pgaudit with a session variable for the purpose.** It logs to the Postgres log, not the audit table, cannot carry the purpose through PostgREST and needs an extension that hosted projects do not all allow.
- **Revoke `select` on the table.** It breaks security invoker functions that join the table and leaves no place for a policy to be reviewed; a restrictive policy shows up in `pg_policies` and in pgTAP.
- **Gate by default.** A care app that selects its client table through the Data API would stop working on upgrade. The gate is opt in and the care preset documents it.

## Consequences

An app that turns the gate on reads a record only through `subject_read`, the blocks' functions or its own functions. A Data API insert with `returning`, or an update by filter, also needs to see the row and is refused, so such an app writes through functions. A list screen still needs its own security definer function that calls `record_subject_read`. Revisit this if a provider covers the care tables with `readLogged`, in which case the gate is redundant, or if a list read function with filters is wanted in the block.
