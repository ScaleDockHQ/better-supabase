-- better-supabase module: invoices
-- @bsb-block-data invoices
-- @bsb-hash sha256:8dcfe122465039b745a17a17ffff830e45f6c178dd59856296d3c81ae0cb3af7
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Open items store v4: rows for unallocated payments and future issue dates.
select "better_supabase"."rebuild_open_items_of"(x.tenant) from (
  select "tenant_id" as tenant from "better_supabase"."invoices"
  union
  select "tenant_id" from "better_supabase"."ledger_accounts" where "managed_by" = 'invoices' and "holder_type" = 'invoice_party'
) x;


insert into "better_supabase"."automation_defaults" ("key", "block", "subject_type", "trigger", "name", "description", "actions", "enabled")
values ('invoices.order_to_invoice', 'invoices', 'order', 'order.fulfilled', 'Invoice each fulfilled order', 'Creates a draft invoice for what the order delivered and no invoice has yet, for the order''s buyer.', '[{"kind":"invoices.from_order"}]'::jsonb, false)
on conflict ("key") do update set "subject_type" = excluded."subject_type", "trigger" = excluded."trigger", "name" = excluded."name", "description" = excluded."description", "actions" = excluded."actions", "enabled" = excluded."enabled", "block" = excluded."block", "updated_at" = now();

insert into better_supabase.blocks (name, version, mode)
values ('invoices', 6, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
