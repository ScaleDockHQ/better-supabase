-- better-supabase module: document-links
-- @bsb-block-data document-links
-- @bsb-hash sha256:00e1a4aba6638f645895697bbd6074c7e7528557c4d2c44a882ffc75624c5033
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Lineage the blocks kept in their own columns and in created_from relations.
-- The quantity check is off while it is copied: what was billed before was
-- billed, even where a line has shrunk since. One block, so a failure leaves
-- the check on.
do $$
begin
  alter table "better_supabase"."document_links" disable trigger "bsb_document_links_check";
  insert into "better_supabase"."document_links" ("tenant_id", "source_type", "source_id", "source_line_id", "target_type", "target_id", "target_line_id", "quantity", "created_at", "kind")
  select f.tenant, f.source_type, f.source_id, f.source_line, f.target_type, f.target_id, f.target_line, f.quantity, coalesce(f.created_at, now()),
    case when f.source_line is null then 'lineage' else 'copy' end
  from (
    select s.tenant, case s.source_type when 'task' then 'work_item' else s.source_type end as source_type, s.source_id, s.source_line,
      case s.target_type when 'task' then 'work_item' else s.target_type end as target_type, s.target_id, s.target_line, s.quantity, s.created_at
    from (
      select x."tenant_id", x."origin_type", x."origin_id"::text, null::text, 'purchase_order', x."id"::text, null::text, null::numeric, x."created_at"
      from "better_supabase"."purchase_orders" x where x."origin_id" is not null and x."origin_type" is not null
    ) s(tenant, source_type, source_id, source_line, target_type, target_id, target_line, quantity, created_at)
  ) f
  where not (f.source_type = f.target_type and f.source_id = f.target_id)
    and f.source_type ~ '^[a-z][a-z0-9_-]{0,62}$' and length(f.source_id) between 1 and 200
    and not exists (
      select 1 from "better_supabase"."document_links" x
      where x."tenant_id" = f.tenant and x."target_type" = f.target_type and x."target_id" = f.target_id
        and x."source_type" = f.source_type and x."source_id" = f.source_id
        and (f.source_line is null or x."source_line_id" is not distinct from f.source_line)
    );

  insert into "better_supabase"."document_links" ("tenant_id", "source_type", "source_id", "source_line_id", "target_type", "target_id", "target_line_id", "quantity", "created_at", "kind")
  select f.tenant, f.source_type, f.source_id, f.source_line, f.target_type, f.target_id, f.target_line, f.quantity, coalesce(f.created_at, now()),
    case when f.source_line is null then 'lineage' else 'copy' end
  from (
    select s.tenant, case s.source_type when 'task' then 'work_item' else s.source_type end as source_type, s.source_id, s.source_line,
      case s.target_type when 'task' then 'work_item' else s.target_type end as target_type, s.target_id, s.target_line, s.quantity, s.created_at
    from (
      select x."tenant_id", 'purchase_requisition', x."id"::text, null::text, 'purchase_order', x."purchase_order_id"::text, null::text, null::numeric, x."created_at"
      from "better_supabase"."purchase_requisitions" x where x."purchase_order_id" is not null
    ) s(tenant, source_type, source_id, source_line, target_type, target_id, target_line, quantity, created_at)
  ) f
  where not (f.source_type = f.target_type and f.source_id = f.target_id)
    and f.source_type ~ '^[a-z][a-z0-9_-]{0,62}$' and length(f.source_id) between 1 and 200
    and not exists (
      select 1 from "better_supabase"."document_links" x
      where x."tenant_id" = f.tenant and x."target_type" = f.target_type and x."target_id" = f.target_id
        and x."source_type" = f.source_type and x."source_id" = f.source_id
        and (f.source_line is null or x."source_line_id" is not distinct from f.source_line)
    );

  insert into "better_supabase"."document_links" ("tenant_id", "source_type", "source_id", "source_line_id", "target_type", "target_id", "target_line_id", "quantity", "created_at", "kind")
  select f.tenant, f.source_type, f.source_id, f.source_line, f.target_type, f.target_id, f.target_line, f.quantity, coalesce(f.created_at, now()),
    case when f.source_line is null then 'lineage' else 'copy' end
  from (
    select s.tenant, case s.source_type when 'task' then 'work_item' else s.source_type end as source_type, s.source_id, s.source_line,
      case s.target_type when 'task' then 'work_item' else s.target_type end as target_type, s.target_id, s.target_line, s.quantity, s.created_at
    from (
      select x."tenant_id", x."origin_type", x."origin_id"::text, null::text, 'order', x."id"::text, null::text, null::numeric, x."placed_at"
      from "better_supabase"."orders" x where x."origin_id" is not null and x."origin_type" is not null
    ) s(tenant, source_type, source_id, source_line, target_type, target_id, target_line, quantity, created_at)
  ) f
  where not (f.source_type = f.target_type and f.source_id = f.target_id)
    and f.source_type ~ '^[a-z][a-z0-9_-]{0,62}$' and length(f.source_id) between 1 and 200
    and not exists (
      select 1 from "better_supabase"."document_links" x
      where x."tenant_id" = f.tenant and x."target_type" = f.target_type and x."target_id" = f.target_id
        and x."source_type" = f.source_type and x."source_id" = f.source_id
        and (f.source_line is null or x."source_line_id" is not distinct from f.source_line)
    );

  insert into "better_supabase"."document_links" ("tenant_id", "source_type", "source_id", "source_line_id", "target_type", "target_id", "target_line_id", "quantity", "created_at", "kind")
  select f.tenant, f.source_type, f.source_id, f.source_line, f.target_type, f.target_id, f.target_line, f.quantity, coalesce(f.created_at, now()),
    case when f.source_line is null then 'lineage' else 'copy' end
  from (
    select s.tenant, case s.source_type when 'task' then 'work_item' else s.source_type end as source_type, s.source_id, s.source_line,
      case s.target_type when 'task' then 'work_item' else s.target_type end as target_type, s.target_id, s.target_line, s.quantity, s.created_at
    from (
      select x."tenant_id", 'quote', x."quote_id"::text, null::text, 'order', x."id"::text, null::text, null::numeric, x."placed_at"
      from "better_supabase"."orders" x where x."quote_id" is not null
    ) s(tenant, source_type, source_id, source_line, target_type, target_id, target_line, quantity, created_at)
  ) f
  where not (f.source_type = f.target_type and f.source_id = f.target_id)
    and f.source_type ~ '^[a-z][a-z0-9_-]{0,62}$' and length(f.source_id) between 1 and 200
    and not exists (
      select 1 from "better_supabase"."document_links" x
      where x."tenant_id" = f.tenant and x."target_type" = f.target_type and x."target_id" = f.target_id
        and x."source_type" = f.source_type and x."source_id" = f.source_id
        and (f.source_line is null or x."source_line_id" is not distinct from f.source_line)
    );

  insert into "better_supabase"."document_links" ("tenant_id", "source_type", "source_id", "source_line_id", "target_type", "target_id", "target_line_id", "quantity", "created_at", "kind")
  select f.tenant, f.source_type, f.source_id, f.source_line, f.target_type, f.target_id, f.target_line, f.quantity, coalesce(f.created_at, now()),
    case when f.source_line is null then 'lineage' else 'copy' end
  from (
    select s.tenant, case s.source_type when 'task' then 'work_item' else s.source_type end as source_type, s.source_id, s.source_line,
      case s.target_type when 'task' then 'work_item' else s.target_type end as target_type, s.target_id, s.target_line, s.quantity, s.created_at
    from (
      select x."tenant_id", x."origin_type", x."origin_id"::text, null::text, 'quote', x."id"::text, null::text, null::numeric, x."created_at"
      from "better_supabase"."quotes" x where x."origin_id" is not null and x."origin_type" is not null
    ) s(tenant, source_type, source_id, source_line, target_type, target_id, target_line, quantity, created_at)
  ) f
  where not (f.source_type = f.target_type and f.source_id = f.target_id)
    and f.source_type ~ '^[a-z][a-z0-9_-]{0,62}$' and length(f.source_id) between 1 and 200
    and not exists (
      select 1 from "better_supabase"."document_links" x
      where x."tenant_id" = f.tenant and x."target_type" = f.target_type and x."target_id" = f.target_id
        and x."source_type" = f.source_type and x."source_id" = f.source_id
        and (f.source_line is null or x."source_line_id" is not distinct from f.source_line)
    );

  insert into "better_supabase"."document_links" ("tenant_id", "source_type", "source_id", "source_line_id", "target_type", "target_id", "target_line_id", "quantity", "created_at", "kind")
  select f.tenant, f.source_type, f.source_id, f.source_line, f.target_type, f.target_id, f.target_line, f.quantity, coalesce(f.created_at, now()),
    case when f.source_line is null then 'lineage' else 'copy' end
  from (
    select s.tenant, case s.source_type when 'task' then 'work_item' else s.source_type end as source_type, s.source_id, s.source_line,
      case s.target_type when 'task' then 'work_item' else s.target_type end as target_type, s.target_id, s.target_line, s.quantity, s.created_at
    from (
      select x."tenant_id", 'order', l."order_id"::text, x."order_line_id"::text, 'invoice', x."invoice_id"::text, null::text, sum(x."quantity")::numeric, min(x."created_at")
      from "better_supabase"."invoice_line_sources" x join "better_supabase"."order_lines" l on l."id" = x."order_line_id"
      group by x."tenant_id", l."order_id", x."order_line_id", x."invoice_id"
    ) s(tenant, source_type, source_id, source_line, target_type, target_id, target_line, quantity, created_at)
  ) f
  where not (f.source_type = f.target_type and f.source_id = f.target_id)
    and f.source_type ~ '^[a-z][a-z0-9_-]{0,62}$' and length(f.source_id) between 1 and 200
    and not exists (
      select 1 from "better_supabase"."document_links" x
      where x."tenant_id" = f.tenant and x."target_type" = f.target_type and x."target_id" = f.target_id
        and x."source_type" = f.source_type and x."source_id" = f.source_id
        and (f.source_line is null or x."source_line_id" is not distinct from f.source_line)
    );

  insert into "better_supabase"."document_links" ("tenant_id", "source_type", "source_id", "source_line_id", "target_type", "target_id", "target_line_id", "quantity", "created_at", "kind")
  select f.tenant, f.source_type, f.source_id, f.source_line, f.target_type, f.target_id, f.target_line, f.quantity, coalesce(f.created_at, now()),
    case when f.source_line is null then 'lineage' else 'copy' end
  from (
    select s.tenant, case s.source_type when 'task' then 'work_item' else s.source_type end as source_type, s.source_id, s.source_line,
      case s.target_type when 'task' then 'work_item' else s.target_type end as target_type, s.target_id, s.target_line, s.quantity, s.created_at
    from (
      select x."tenant_id", 'shipment', x."source_id"::text, null::text, 'invoice', x."invoice_id"::text, null::text, null::numeric, min(x."created_at")
      from "better_supabase"."invoice_line_sources" x where x."source" = 'shipment' group by x."tenant_id", x."source_id", x."invoice_id"
    ) s(tenant, source_type, source_id, source_line, target_type, target_id, target_line, quantity, created_at)
  ) f
  where not (f.source_type = f.target_type and f.source_id = f.target_id)
    and f.source_type ~ '^[a-z][a-z0-9_-]{0,62}$' and length(f.source_id) between 1 and 200
    and not exists (
      select 1 from "better_supabase"."document_links" x
      where x."tenant_id" = f.tenant and x."target_type" = f.target_type and x."target_id" = f.target_id
        and x."source_type" = f.source_type and x."source_id" = f.source_id
        and (f.source_line is null or x."source_line_id" is not distinct from f.source_line)
    );

  insert into "better_supabase"."document_links" ("tenant_id", "source_type", "source_id", "source_line_id", "target_type", "target_id", "target_line_id", "quantity", "created_at", "kind")
  select f.tenant, f.source_type, f.source_id, f.source_line, f.target_type, f.target_id, f.target_line, f.quantity, coalesce(f.created_at, now()),
    case when f.source_line is null then 'lineage' else 'copy' end
  from (
    select s.tenant, case s.source_type when 'task' then 'work_item' else s.source_type end as source_type, s.source_id, s.source_line,
      case s.target_type when 'task' then 'work_item' else s.target_type end as target_type, s.target_id, s.target_line, s.quantity, s.created_at
    from (
      select x."tenant_id", 'time_entry', x."entry_id"::text, null::text, 'invoice', x."invoice_id"::text, null::text, null::numeric, x."created_at"
      from "better_supabase"."time_invoice_entries" x
    ) s(tenant, source_type, source_id, source_line, target_type, target_id, target_line, quantity, created_at)
  ) f
  where not (f.source_type = f.target_type and f.source_id = f.target_id)
    and f.source_type ~ '^[a-z][a-z0-9_-]{0,62}$' and length(f.source_id) between 1 and 200
    and not exists (
      select 1 from "better_supabase"."document_links" x
      where x."tenant_id" = f.tenant and x."target_type" = f.target_type and x."target_id" = f.target_id
        and x."source_type" = f.source_type and x."source_id" = f.source_id
        and (f.source_line is null or x."source_line_id" is not distinct from f.source_line)
    );

  insert into "better_supabase"."document_links" ("tenant_id", "source_type", "source_id", "source_line_id", "target_type", "target_id", "target_line_id", "quantity", "created_at", "kind")
  select f.tenant, f.source_type, f.source_id, f.source_line, f.target_type, f.target_id, f.target_line, f.quantity, coalesce(f.created_at, now()),
    case when f.source_line is null then 'lineage' else 'copy' end
  from (
    select s.tenant, case s.source_type when 'task' then 'work_item' else s.source_type end as source_type, s.source_id, s.source_line,
      case s.target_type when 'task' then 'work_item' else s.target_type end as target_type, s.target_id, s.target_line, s.quantity, s.created_at
    from (
      select x."tenant_id", x."origin_type", x."origin_id"::text, null::text, 'invoice', x."id"::text, null::text, null::numeric, x."created_at"
      from "better_supabase"."invoices" x where x."origin_id" is not null and x."origin_type" is not null
    ) s(tenant, source_type, source_id, source_line, target_type, target_id, target_line, quantity, created_at)
  ) f
  where not (f.source_type = f.target_type and f.source_id = f.target_id)
    and f.source_type ~ '^[a-z][a-z0-9_-]{0,62}$' and length(f.source_id) between 1 and 200
    and not exists (
      select 1 from "better_supabase"."document_links" x
      where x."tenant_id" = f.tenant and x."target_type" = f.target_type and x."target_id" = f.target_id
        and x."source_type" = f.source_type and x."source_id" = f.source_id
        and (f.source_line is null or x."source_line_id" is not distinct from f.source_line)
    );

  insert into "better_supabase"."document_links" ("tenant_id", "source_type", "source_id", "source_line_id", "target_type", "target_id", "target_line_id", "quantity", "created_at", "kind")
  select f.tenant, f.source_type, f.source_id, f.source_line, f.target_type, f.target_id, f.target_line, f.quantity, coalesce(f.created_at, now()),
    case when f.source_line is null then 'lineage' else 'copy' end
  from (
    select s.tenant, case s.source_type when 'task' then 'work_item' else s.source_type end as source_type, s.source_id, s.source_line,
      case s.target_type when 'task' then 'work_item' else s.target_type end as target_type, s.target_id, s.target_line, s.quantity, s.created_at
    from (
      select x."tenant_id", 'invoice', x."original_id"::text, null::text, 'invoice', x."id"::text, null::text, null::numeric, x."created_at"
      from "better_supabase"."invoices" x where x."original_id" is not null
    ) s(tenant, source_type, source_id, source_line, target_type, target_id, target_line, quantity, created_at)
  ) f
  where not (f.source_type = f.target_type and f.source_id = f.target_id)
    and f.source_type ~ '^[a-z][a-z0-9_-]{0,62}$' and length(f.source_id) between 1 and 200
    and not exists (
      select 1 from "better_supabase"."document_links" x
      where x."tenant_id" = f.tenant and x."target_type" = f.target_type and x."target_id" = f.target_id
        and x."source_type" = f.source_type and x."source_id" = f.source_id
        and (f.source_line is null or x."source_line_id" is not distinct from f.source_line)
    );

  insert into "better_supabase"."document_links" ("tenant_id", "source_type", "source_id", "source_line_id", "target_type", "target_id", "target_line_id", "quantity", "created_at", "kind")
  select f.tenant, f.source_type, f.source_id, f.source_line, f.target_type, f.target_id, f.target_line, f.quantity, coalesce(f.created_at, now()),
    case when f.source_line is null then 'lineage' else 'copy' end
  from (
    select s.tenant, case s.source_type when 'task' then 'work_item' else s.source_type end as source_type, s.source_id, s.source_line,
      case s.target_type when 'task' then 'work_item' else s.target_type end as target_type, s.target_id, s.target_line, s.quantity, s.created_at
    from (
      select x."tenant_id", 'purchase_order', x."purchase_order_id"::text, null::text, 'invoice', x."id"::text, null::text, null::numeric, x."created_at"
      from "better_supabase"."invoices" x where x."purchase_order_id" is not null
    ) s(tenant, source_type, source_id, source_line, target_type, target_id, target_line, quantity, created_at)
  ) f
  where not (f.source_type = f.target_type and f.source_id = f.target_id)
    and f.source_type ~ '^[a-z][a-z0-9_-]{0,62}$' and length(f.source_id) between 1 and 200
    and not exists (
      select 1 from "better_supabase"."document_links" x
      where x."tenant_id" = f.tenant and x."target_type" = f.target_type and x."target_id" = f.target_id
        and x."source_type" = f.source_type and x."source_id" = f.source_id
        and (f.source_line is null or x."source_line_id" is not distinct from f.source_line)
    );

  insert into "better_supabase"."document_links" ("tenant_id", "source_type", "source_id", "source_line_id", "target_type", "target_id", "target_line_id", "quantity", "created_at", "kind")
  select f.tenant, f.source_type, f.source_id, f.source_line, f.target_type, f.target_id, f.target_line, f.quantity, coalesce(f.created_at, now()),
    case when f.source_line is null then 'lineage' else 'copy' end
  from (
    select s.tenant, case s.source_type when 'task' then 'work_item' else s.source_type end as source_type, s.source_id, s.source_line,
      case s.target_type when 'task' then 'work_item' else s.target_type end as target_type, s.target_id, s.target_line, s.quantity, s.created_at
    from (
      select x."tenant_id", x."origin_type", x."origin_id"::text, null::text, 'employee', x."id"::text, null::text, null::numeric, x."created_at"
      from "better_supabase"."employees" x where x."origin_id" is not null and x."origin_type" is not null
    ) s(tenant, source_type, source_id, source_line, target_type, target_id, target_line, quantity, created_at)
  ) f
  where not (f.source_type = f.target_type and f.source_id = f.target_id)
    and f.source_type ~ '^[a-z][a-z0-9_-]{0,62}$' and length(f.source_id) between 1 and 200
    and not exists (
      select 1 from "better_supabase"."document_links" x
      where x."tenant_id" = f.tenant and x."target_type" = f.target_type and x."target_id" = f.target_id
        and x."source_type" = f.source_type and x."source_id" = f.source_id
        and (f.source_line is null or x."source_line_id" is not distinct from f.source_line)
    );

  insert into "better_supabase"."document_links" ("tenant_id", "source_type", "source_id", "source_line_id", "target_type", "target_id", "target_line_id", "quantity", "created_at", "kind")
  select f.tenant, f.source_type, f.source_id, f.source_line, f.target_type, f.target_id, f.target_line, f.quantity, coalesce(f.created_at, now()),
    case when f.source_line is null then 'lineage' else 'copy' end
  from (
    select s.tenant, case s.source_type when 'task' then 'work_item' else s.source_type end as source_type, s.source_id, s.source_line,
      case s.target_type when 'task' then 'work_item' else s.target_type end as target_type, s.target_id, s.target_line, s.quantity, s.created_at
    from (
      select x."tenant_id", 'rfq', x."id"::text, null::text, 'purchase_order', x."purchase_order_id"::text, null::text, null::numeric, x."created_at"
      from "better_supabase"."rfqs" x where x."purchase_order_id" is not null
    ) s(tenant, source_type, source_id, source_line, target_type, target_id, target_line, quantity, created_at)
  ) f
  where not (f.source_type = f.target_type and f.source_id = f.target_id)
    and f.source_type ~ '^[a-z][a-z0-9_-]{0,62}$' and length(f.source_id) between 1 and 200
    and not exists (
      select 1 from "better_supabase"."document_links" x
      where x."tenant_id" = f.tenant and x."target_type" = f.target_type and x."target_id" = f.target_id
        and x."source_type" = f.source_type and x."source_id" = f.source_id
        and (f.source_line is null or x."source_line_id" is not distinct from f.source_line)
    );

  insert into "better_supabase"."document_links" ("tenant_id", "source_type", "source_id", "source_line_id", "target_type", "target_id", "target_line_id", "quantity", "created_at", "kind")
  select f.tenant, f.source_type, f.source_id, f.source_line, f.target_type, f.target_id, f.target_line, f.quantity, coalesce(f.created_at, now()),
    case when f.source_line is null then 'lineage' else 'copy' end
  from (
    select s.tenant, case s.source_type when 'task' then 'work_item' else s.source_type end as source_type, s.source_id, s.source_line,
      case s.target_type when 'task' then 'work_item' else s.target_type end as target_type, s.target_id, s.target_line, s.quantity, s.created_at
    from (
      select x."tenant_id", x."subject_type", x."subject_id"::text, null::text, 'payment', x."id"::text, null::text, null::numeric, x."created_at"
      from "better_supabase"."payments" x where x."subject_type" is not null and x."subject_id" is not null
    ) s(tenant, source_type, source_id, source_line, target_type, target_id, target_line, quantity, created_at)
  ) f
  where not (f.source_type = f.target_type and f.source_id = f.target_id)
    and f.source_type ~ '^[a-z][a-z0-9_-]{0,62}$' and length(f.source_id) between 1 and 200
    and not exists (
      select 1 from "better_supabase"."document_links" x
      where x."tenant_id" = f.tenant and x."target_type" = f.target_type and x."target_id" = f.target_id
        and x."source_type" = f.source_type and x."source_id" = f.source_id
        and (f.source_line is null or x."source_line_id" is not distinct from f.source_line)
    );

  insert into "better_supabase"."document_links" ("tenant_id", "source_type", "source_id", "source_line_id", "target_type", "target_id", "target_line_id", "quantity", "created_at", "kind")
  select f.tenant, f.source_type, f.source_id, f.source_line, f.target_type, f.target_id, f.target_line, f.quantity, coalesce(f.created_at, now()),
    case when f.source_line is null then 'lineage' else 'copy' end
  from (
    select s.tenant, case s.source_type when 'task' then 'work_item' else s.source_type end as source_type, s.source_id, s.source_line,
      case s.target_type when 'task' then 'work_item' else s.target_type end as target_type, s.target_id, s.target_line, s.quantity, s.created_at
    from (
      select x."tenant_id", x."target_type", x."target_id"::text, null::text, x."source_type", x."source_id"::text, null::text, null::numeric, x."created_at"
      from "better_supabase"."relations" x where x."kind" = 'created_from'
    ) s(tenant, source_type, source_id, source_line, target_type, target_id, target_line, quantity, created_at)
  ) f
  where not (f.source_type = f.target_type and f.source_id = f.target_id)
    and f.source_type ~ '^[a-z][a-z0-9_-]{0,62}$' and length(f.source_id) between 1 and 200
    and not exists (
      select 1 from "better_supabase"."document_links" x
      where x."tenant_id" = f.tenant and x."target_type" = f.target_type and x."target_id" = f.target_id
        and x."source_type" = f.source_type and x."source_id" = f.source_id
        and (f.source_line is null or x."source_line_id" is not distinct from f.source_line)
    );
  alter table "better_supabase"."document_links" enable trigger "bsb_document_links_check";
end;
$$;
update "better_supabase"."document_links" x set "released_at" = now(), "release_reason" = 'document cancelled'
from "better_supabase"."purchase_orders" d
where x."target_type" = 'purchase_order' and x."released_at" is null and d."id"::text = x."target_id"
  and d."status"::text in ('cancelled');

update "better_supabase"."document_links" x set "released_at" = now(), "release_reason" = 'document cancelled'
from "better_supabase"."orders" d
where x."target_type" = 'order' and x."released_at" is null and d."id"::text = x."target_id"
  and d."status"::text in ('cancelled');

update "better_supabase"."document_links" x set "released_at" = now(), "release_reason" = 'document cancelled'
from "better_supabase"."quotes" d
where x."target_type" = 'quote' and x."released_at" is null and d."id"::text = x."target_id"
  and d."status"::text in ('withdrawn');

update "better_supabase"."document_links" x set "released_at" = now(), "release_reason" = 'document cancelled'
from "better_supabase"."invoices" d
where x."target_type" = 'invoice' and x."released_at" is null and d."id"::text = x."target_id"
  and d."status"::text in ('void');

update "better_supabase"."document_links" x set "released_at" = now(), "release_reason" = 'document cancelled'
from "better_supabase"."work_orders" d
where x."target_type" = 'work_order' and x."released_at" is null and d."id"::text = x."target_id"
  and d."status"::text in ('cancelled');

update "better_supabase"."document_links" x set "released_at" = now(), "release_reason" = 'document cancelled'
from "better_supabase"."shipments" d
where x."target_type" = 'shipment' and x."released_at" is null and d."id"::text = x."target_id"
  and d."status"::text in ('cancelled');

update "better_supabase"."document_links" x set "released_at" = now(), "release_reason" = 'document cancelled'
from "better_supabase"."payments" d
where x."target_type" = 'payment' and x."released_at" is null and d."id"::text = x."target_id"
  and d."status"::text in ('failed', 'cancelled');

insert into better_supabase.blocks (name, version, mode)
values ('document-links', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
