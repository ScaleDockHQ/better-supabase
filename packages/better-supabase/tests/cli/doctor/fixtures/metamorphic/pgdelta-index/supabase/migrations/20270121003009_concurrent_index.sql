set lock_timeout = '5s';

CREATE INDEX CONCURRENTLY IF NOT EXISTS accounting_allocation_rules_tenant_idx ON better_supabase.accounting_allocation_rules USING btree (tenant_id);
