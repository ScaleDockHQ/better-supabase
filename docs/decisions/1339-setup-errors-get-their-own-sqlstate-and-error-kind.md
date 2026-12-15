# 1339: Setup errors get their own SQLSTATE and error kind

- Status: accepted
- Date: 2026-12-10
- Summary: Setup errors a tenant administrator must fix raise SQLSTATE `BSCFG` and map to the `configuration` error kind, not `not_found`

## Context

Block functions raised a missing setup, such as books with no journal of the
type a document posts in or no account for a role, with `P0002`
(`no_data_found`). `mapDbError` maps `P0002` to `not_found` and the adapters
answer 404, so an app showed "that item no longer exists" for an invoice
payment that failed because the organization's chart of accounts was
incomplete. The record existed; the tenant's setup was what an administrator
had to fix.

## Decision

- `misconfigured(hint, message)` in `src/sql/shared.ts` raises SQLSTATE
  `BSCFG` with the hint. A block uses it when the tenant's setup can't serve
  the call, and keeps `P0002` for a record that doesn't exist.
- `DbErrorKinds` gains `configuration` (status 409, problem type
  `https://bettersupabase.com/problems/configuration`, title "Setup
  incomplete"). `mapDbError` maps `BSCFG` to it and keeps the hint. PowerSync
  uploads discard it, chat adapters report `CONFLICT` and durable workflow
  steps treat it as permanent.
- The accounting block raises `ACCOUNTING_ROLE_UNMAPPED`,
  `ACCOUNTING_JOURNAL_NOT_FOUND`, `ACCOUNTING_FX_ACCOUNT_MISSING`,
  `ACCOUNTING_ACCOUNT_ROLE_MISSING` and `ACCOUNTING_SUSPENSE_REQUIRED` with
  it. Other blocks move their setup errors as they are touched.

## Alternatives considered

- `PT409` and the `conflict` kind: PostgREST would answer 409 too, but apps
  treat a conflict as "reload and try again", which never fixes a setup.
- `55000` (`object_not_in_prerequisite_state`): it maps to `unexpected`, and
  the blocks already use it for record state.
- A `PT4xx` code so PostgREST answers the same status: no 4xx status means
  "the tenant's setup is incomplete", and every `PT` code is read as a
  status by PostgREST.

## Consequences

An app with an exhaustive `createErrorMessages` map or `switch` over
`DbErrorKind` adds a `configuration` case. A client that calls the function
through PostgREST directly gets HTTP 400 with the hint; the typed client and
the server adapters answer 409.
