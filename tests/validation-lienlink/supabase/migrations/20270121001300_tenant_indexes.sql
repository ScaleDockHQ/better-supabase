-- squawk-ignore-file ban-concurrent-index-creation-in-transaction
-- The Supabase CLI sends this file without a transaction block, so each
-- concurrent build runs on its own (.squawk.toml assumes one per file).
set lock_timeout = '5s';

create index concurrently if not exists attachment_versions_tenant_idx on better_supabase.attachment_versions using btree (tenant_id);
