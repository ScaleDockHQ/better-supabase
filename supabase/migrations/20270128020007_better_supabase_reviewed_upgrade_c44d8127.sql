-- @bsb-migration reviewed_upgrade 0.128.0
-- better-supabase upgrade: steps pg-delta can't express (renames, backfills, expression changes).
-- Review them before you apply this migration; the module files hold everything else.
-- destructive: reviewed

-- workflow-sdk: version 11 to 12. Keys workflow_run_keys on the tenant and the key, and drops the run key functions without a tenant
alter table workflow.workflow_run_keys add column if not exists tenant_id text not null default '';
update workflow.workflow_run_keys k set tenant_id = coalesce(r.attributes ->> 'bsb.tenant', '')
  from workflow.workflow_runs r
  where r.id = k.run_id and k.tenant_id = '' and coalesce(r.attributes ->> 'bsb.tenant', '') <> '';
-- squawk-ignore ban-drop-constraint
alter table workflow.workflow_run_keys drop constraint if exists workflow_run_keys_pkey;
-- squawk-ignore adding-serial-primary-key-field
alter table workflow.workflow_run_keys add constraint workflow_run_keys_pkey primary key (tenant_id, key);
do $$ begin drop function if exists "better_supabase"."workflow_claim_run_key"(text, interval); exception when dependent_objects_still_exist then null; end $$;

do $$ begin drop function if exists "better_supabase"."workflow_set_run_key"(text, text); exception when dependent_objects_still_exist then null; end $$;

do $$ begin drop function if exists "better_supabase"."workflow_release_run_key"(text); exception when dependent_objects_still_exist then null; end $$;

