set lock_timeout = '5s';

create index concurrently if not exists attachment_versions_tenant_idx on better_supabase.attachment_versions using btree (tenant_id);
