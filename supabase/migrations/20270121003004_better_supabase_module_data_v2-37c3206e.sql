-- @bsb-migration module_data 0.107.0
-- better-supabase add --adopt: the rows and settings of accounting that no data migration holds yet.

set lock_timeout = '5s';

-- accounting
select "better_supabase"."ensure_accounting_defaults"(x."tenant_id") from "better_supabase"."accounting_settings" x;
