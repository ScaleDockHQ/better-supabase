# 1302: Housekeeping prunes pg_cron run details and Supabase Auth tables

- Status: accepted
- Date: 2026-12-07
- Summary: Housekeeping prunes `cron.job_run_details`, revoked refresh tokens and expired sessions every hour

## Context

pg_cron writes one row to `cron.job_run_details` for every run and never
deletes it. A job every 10 seconds adds 8,640 rows a day. Supabase Auth keeps
revoked refresh tokens, sessions whose `not_after` has passed and its audit log
forever too. A busy project grows these tables by about 108 KB per active
session per day, and the sessions table slows every token refresh as it grows.
The housekeeping block already runs maintenance jobs that other blocks
contribute, but nothing owned these tables.

## Decision

The housekeeping block adds two jobs of its own, each run every hour by
`better_supabase.maintenance()`:

- `better_supabase.purge_cron_run_details(older_than, batch)` deletes run
  details older than 7 days, 10,000 rows per statement. It does nothing when
  pg_cron is not installed.
- `better_supabase.prune_auth_tables(...)` deletes revoked refresh tokens older
  than 1 day and sessions whose `not_after` passed more than 3 days ago. It
  deletes audit log entries only when `audit_log_older_than` is set, because a
  project may need them for compliance.

Both functions are granted to `service_role` only. They are security invoker
and delete with the rights of `maintenance()`, which is security definer, so
the block adds no definer function.

## Alternatives considered

A `cron.schedule` per table in each project: every project would write the same
statements and forget one. Lowering `cron.log_run` to off: it loses the failure
details that `doctor` reads. Deleting the Auth audit log by default: some
projects keep it as their sign-in record.

## Consequences

Installs with the housekeeping block stop growing these tables after the next
maintenance run. The first run on a large table deletes in batches of 10,000
rows, so it can take several runs to catch up. A project that keeps refresh
tokens for audit purposes must remove the job from its maintenance contributions.
