-- squawk-ignore-file ban-concurrent-index-creation-in-transaction
-- The Supabase CLI sends this file without a transaction block, so each
-- concurrent build runs on its own (.squawk.toml assumes one per file).
-- Built concurrently so writes keep going while each index builds, with a
-- lock_timeout so no build waits behind a long query.
set lock_timeout = '5s';

CREATE INDEX CONCURRENTLY IF NOT EXISTS iteration_snapshots_tenant_idx ON better_supabase.iteration_snapshots USING btree (tenant_id, iteration_id, day);

CREATE INDEX CONCURRENTLY IF NOT EXISTS milestones_tenant_idx ON better_supabase.milestones USING btree (tenant_id, work_project_id, rank);
