-- squawk-ignore-file ban-concurrent-index-creation-in-transaction
-- The Supabase CLI sends this file without a transaction block, so each
-- concurrent build runs on its own (.squawk.toml assumes one per file).
-- Built concurrently so writes keep going while each index builds, with a
-- lock_timeout so no build waits behind a long query.
set lock_timeout = '5s';

CREATE INDEX CONCURRENTLY IF NOT EXISTS workflow_runs_data_retention_idx ON workflow.workflow_runs USING btree (completed_at) WHERE ((completed_at IS NOT NULL) AND (expired_at IS NULL));

CREATE INDEX CONCURRENTLY IF NOT EXISTS workflow_runs_retention_idx ON workflow.workflow_runs USING btree (completed_at) WHERE (completed_at IS NOT NULL);
