-- @bsb-migration module_data 0.113.0
-- better-supabase add --adopt: the rows and settings of quotes, invoices, document-links that no data migration holds yet.

set lock_timeout = '5s';

-- quotes
insert into "better_supabase"."automation_defaults" ("key", "block", "subject_type", "trigger", "name", "description", "actions", "enabled")
values ('quotes.deal_to_quote', 'quotes', 'deal', 'deal.closed', 'Draft a quote for each won deal', 'Creates a draft quote for the won deal, linked created_from the deal, so a won deal drafts one quote.', '[{"kind":"quotes.from_deal","config":{"targetType":"quote"}}]'::jsonb, false)
on conflict ("key") do update set "subject_type" = excluded."subject_type", "trigger" = excluded."trigger", "name" = excluded."name", "description" = excluded."description", "actions" = excluded."actions", "enabled" = excluded."enabled", "block" = excluded."block", "updated_at" = now();

-- invoices
insert into "better_supabase"."automation_defaults" ("key", "block", "subject_type", "trigger", "name", "description", "actions", "enabled")
values ('invoices.order_to_invoice', 'invoices', 'order', 'order.fulfilled', 'Invoice each fulfilled order', 'Creates a draft invoice for what the order delivered and no invoice has yet, for the order''s buyer.', '[{"kind":"invoices.from_order"}]'::jsonb, false)
on conflict ("key") do update set "subject_type" = excluded."subject_type", "trigger" = excluded."trigger", "name" = excluded."name", "description" = excluded."description", "actions" = excluded."actions", "enabled" = excluded."enabled", "block" = excluded."block", "updated_at" = now();

-- document-links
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
