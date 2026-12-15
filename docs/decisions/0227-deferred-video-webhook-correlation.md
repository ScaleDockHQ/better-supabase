# 0227: Video webhook correlation table

- Status: superseded by [1156](1156-media-routes-and-video-jobs.md)
- Date: 2026-11-03
- Summary: Video webhook correlation table: superseded by the app-owned `VideoJobStore` of ADR 1156
- Decided: 2026-12-06

## Context

Provider video jobs finish by webhook and need a record that links the job to a
file.

## Decision

Not built as a table. ADR 1156 keeps video jobs in an app-owned
`VideoJobStore` that `createVideoRoutes` reads when the provider's webhook
arrives, and it rejects a new SQL module for jobs.

## Consequences

None beyond ADR 1156.
