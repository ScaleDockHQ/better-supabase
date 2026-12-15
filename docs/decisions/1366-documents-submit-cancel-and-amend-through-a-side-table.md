# 1366: Documents submit, cancel and amend through a side table

- Status: accepted
- Date: 2026-12-11
- Summary: Documents submit, cancel and amend through a side table, and a submitted record is read-only for every role

## Context

Invoices, quotes, timesheets and payroll runs each have their own status
column and their own rule for when a row stops changing. An accountant needs
one rule for all of them: a submitted document is read-only, a mistake is
fixed by cancelling it and amending it into a copy, and the copy stays linked
to the original. ERPNext calls this docstatus 0, 1 and 2. The first design
added a `docstatus` column to every document table, which would have changed
every one of those modules, their goldens and their upgrade steps, and left
the app's own tables out.

## Decision

- The `document-lifecycle` block keeps the state in its own table,
  `lifecycle_documents`, one row per record: `document_type`, `document_id`,
  `docstatus` (0, 1 or 2), the record's `name`, the original's `root_name`,
  the `amendment` count and `amended_from`. A record with no row is a draft.
- `blocks.document-lifecycle.on` names the record types. Each type gets row
  guard triggers on its table and its child tables. After submit the guard
  refuses every write for every role, including the service role, with
  `DOCUMENT_LIFECYCLE_LOCKED` (PT409). `freeze` locks the listed columns only
  and `allow` locks all but the listed ones. A submitted or cancelled record
  cannot be deleted, and a child row follows its parent's state.
- The presets `invoice`, `quote`, `timesheet` and `payroll_run` read the
  installed block, and any other type uses `config.recordTypes` or its own
  `table`.
- `submit_document`, `cancel_document` and `amend_document` need
  `document_lifecycle.submit`, `.cancel` and `.amend`. Each checks
  `document_lifecycle.read` on the record first, so an unreadable record is
  not found rather than forbidden. Amend clones the row and its children with
  `jsonb_populate_record`, applies `reset` and `skip`, and names the copy
  `<root>-<n>`. A partial unique index allows one live amendment per
  cancelled original.
- With `document-links` installed, cancel checks and releases links.

## Alternatives considered

- A `docstatus` column on every document table. It reads naturally, but it
  rewrites other blocks' tables and cannot cover an app's own tables.
- Triggers on the host tables only, with no state table. The amendment chain,
  the cancel reason and the audit of who submitted would have no home.
- A freeze that only the app's roles obey. A security-definer or service role
  path could then still edit a submitted invoice, which is what auditors ask
  about.

## Consequences

A submitted document is read-only without a change to any existing block.
The cost is that the status of a built-in module such as `invoices` stays in
its own column, so the app reads two places for "is this document final".
Moving the state into those modules is possible later and would turn the
state table into a view. A type's `freeze` list has to be kept in step with
the columns its table gains.
